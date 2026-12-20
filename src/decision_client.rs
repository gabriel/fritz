//! Run typed decision requests in a separate child process over private pipes.

use crate::{
    config::{self, Connection, CredentialStore, ProviderKind},
    decision::{DecisionRequest, DecisionResponse, HarnessBackend, HarnessInput, Question, local},
    harness_client::read_line,
};
use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{collections::BTreeMap, path::Path, process::Stdio, time::Duration};
use tokio::io::{AsyncWriteExt, BufReader};

mod resident;
pub use resident::DecisionSessions;

pub(crate) const TOOL_NAME: &str = "evaluate_decision";
pub(crate) const TOOL_RELAY_TIMEOUT: Duration = Duration::from_secs(130);
const INSTALL_GUIDANCE: &str =
    "Download a Decision model in Local Models or add a decision provider in Remote Models.";

pub(crate) const TOOL_DESCRIPTION: &str = "Ask the user's chosen decision model for a probability, a choice among named options, or a score over ordered levels. Use only for a relevant judgment and include only evidence needed for the question. The selected model may be remote.";
pub(crate) fn tool_schema() -> Value {
    json!({
        "type":"object",
        "properties":{
            "state":{"type":"string","description":"Evidence needed to answer the question."},
            "question":{"type":"string","description":"The judgment to make."},
            "kind":{"type":"string","enum":["noul","choice","score"],"description":"Use noul for yes/no probability, choice for named options, or score for an ordered scale."},
            "options":{"type":"array","items":{"type":"string"},"description":"Choice labels or score levels ordered from lowest to highest. Omit for noul."}
        },
        "required":["state","question","kind"],
        "additionalProperties":false
    })
}

fn decision_executable() -> Result<std::path::PathBuf> {
    Ok(std::env::current_exe()?
        .parent()
        .context("Missing executable directory")?
        .join("fritz-decision-harness"))
}

pub async fn evaluate(input: HarnessInput) -> Result<DecisionResponse> {
    evaluate_with_input(&decision_executable()?, input).await
}

// A standard OpenAI connection can also serve the Decisions API. Never
// repurpose a custom chat endpoint or change its saved model or provider.
fn decision_adapter(connection: &Connection) -> ProviderKind {
    if connection.provider == ProviderKind::Openai
        && connection.base_url() == ProviderKind::Openai.default_url()
    {
        ProviderKind::OpenaiDecisions
    } else {
        connection.provider
    }
}

pub fn connection_input(connection: Connection, request: DecisionRequest) -> Result<HarnessInput> {
    let adapter = decision_adapter(&connection);
    adapter.validate_decision_model(&request.model)?;
    let (backend, api_key, model_store) = match adapter {
        ProviderKind::Jev => (
            HarnessBackend::Jev { endpoint: None },
            config::key(connection.id)?,
            None,
        ),
        ProviderKind::OpenaiDecisions => (
            HarnessBackend::Openai {
                endpoint: Some(format!("{}/decisions", connection.base_url())),
            },
            config::key(connection.id)?,
            None,
        ),
        ProviderKind::Ollaya => {
            local::manifest(&request.model)?;
            (
                HarnessBackend::Ollaya,
                None,
                Some(local::ModelStore::configured()?.configuration()),
            )
        }
        _ => bail!("Choose a decision-model connection."),
    };
    Ok(HarnessInput {
        request,
        backend,
        api_key,
        model_store,
    })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ModelOption {
    id: String,
    name: String,
    model_id: String,
    #[serde(skip)]
    connection: Option<Connection>,
}

async fn available_models(
    store: &local::ModelStore,
    include_shared: bool,
    selected: Option<&str>,
) -> Result<Vec<ModelOption>> {
    let mut local_models = local::catalog().iter().collect::<Vec<_>>();
    local_models.sort_by_key(|model| model.size);
    let mut options = Vec::new();
    for model in local_models {
        if selected.is_some_and(|id| id != format!("local:{}", model.id)) {
            continue;
        }
        if store.is_installed(model).await {
            options.push(ModelOption {
                id: format!("local:{}", model.id),
                name: model.name.clone(),
                model_id: model.id.clone(),
                connection: None,
            });
        }
    }
    if selected.is_some_and(|id| id.starts_with("local:")) {
        return Ok(options);
    }
    let credentials = CredentialStore::new(config::keychain_service())?;
    for connection in config::load()?.connections {
        if selected.is_some_and(|id| id != format!("remote:{}", connection.id)) {
            continue;
        }
        // A chat key alone must not opt automatic memories into remote judgments.
        if !include_shared && connection.provider == ProviderKind::Openai {
            continue;
        }
        let Some(model) = crate::provider::remote_decision_model(decision_adapter(&connection))
        else {
            continue;
        };
        if credentials.has_key(connection.id)? {
            options.push(ModelOption {
                id: format!("remote:{}", connection.id),
                name: connection.name.clone(),
                model_id: model.id.clone(),
                connection: Some(connection),
            });
        }
    }
    Ok(options)
}

pub async fn has_models_for(preference: &str) -> Result<bool> {
    Ok(!available_models(
        &local::ModelStore::configured()?,
        preference != "automatic",
        None,
    )
    .await?
    .is_empty())
}

pub async fn list_models() -> Result<Value> {
    let models = available_models(&local::ModelStore::configured()?, true, None).await?;
    Ok(json!({"models":models,"installGuidance":INSTALL_GUIDANCE}))
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum QuestionKind {
    Noul,
    Choice,
    Score,
}

pub(crate) async fn run_tool(
    sessions: &DecisionSessions,
    preference: &str,
    args: Value,
) -> Result<Value> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Arguments {
        state: String,
        question: String,
        kind: QuestionKind,
        #[serde(default)]
        options: Vec<String>,
    }
    let args: Arguments =
        serde_json::from_value(args).context("Invalid decision tool arguments.")?;
    let instructions = json!(args.question);
    let question = match args.kind {
        QuestionKind::Noul => {
            anyhow::ensure!(
                args.options.is_empty(),
                "Omit options for a yes/no probability."
            );
            Question::Noul {
                instructions,
                criteria: None,
            }
        }
        QuestionKind::Choice => {
            let count = args.options.len();
            let criteria: BTreeMap<_, _> = args
                .options
                .into_iter()
                .map(|option| (option.clone(), Value::String(option)))
                .collect();
            anyhow::ensure!(criteria.len() == count, "Use distinct decision options.");
            Question::Choice {
                instructions,
                criteria,
            }
        }
        QuestionKind::Score => {
            anyhow::ensure!(
                args.options.iter().all(|option| !option.trim().is_empty()),
                "Use nonempty score levels."
            );
            Question::Score {
                instructions,
                criteria: args.options.into_iter().map(Value::String).collect(),
            }
        }
    };
    anyhow::ensure!(
        !args.state.trim().is_empty(),
        "Supply evidence for the decision."
    );
    let response = evaluate_selected(
        sessions,
        preference,
        json!(args.state),
        BTreeMap::from([("judgment".into(), question)]),
    )
    .await?;
    Ok(serde_json::to_value(response)?)
}

/// Resolve the workspace preference identically for chat tools and app-owned judgments.
pub async fn evaluate_selected(
    sessions: &DecisionSessions,
    preference: &str,
    state: Value,
    questions: BTreeMap<String, Question>,
) -> Result<DecisionResponse> {
    Ok(
        evaluate_with_provider(sessions, preference, state, questions)
            .await?
            .1,
    )
}

pub(crate) async fn evaluate_with_provider(
    sessions: &DecisionSessions,
    preference: &str,
    state: Value,
    questions: BTreeMap<String, Question>,
) -> Result<(ProviderKind, DecisionResponse)> {
    let store = local::ModelStore::configured()?;
    let models = available_models(
        &store,
        preference != "automatic",
        (preference != "automatic").then_some(preference),
    )
    .await?;
    let model = if preference == "automatic" {
        anyhow::ensure!(
            !models.is_empty(),
            "No decision models are available for Automatic. {INSTALL_GUIDANCE}"
        );
        let running = sessions.running_model().map(|model| format!("local:{model}"));
        models.iter().find(|model| running.as_ref() == Some(&model.id))
            .or_else(|| models.first())
    } else {
        models.iter().find(|model| model.id == preference)
    }.context("The selected decision model is unavailable. Choose a routing model in Project Settings or a chat decision model in Settings → Tools.")?;
    let request = DecisionRequest {
        state,
        model: model.model_id.clone(),
        questions,
    };
    request.validate()?;
    if let Some(connection) = &model.connection {
        let response = evaluate(connection_input(connection.clone(), request)?).await?;
        return Ok((decision_adapter(connection), response));
    }
    let input = HarnessInput {
        request,
        backend: HarnessBackend::Ollaya,
        api_key: None,
        model_store: Some(store.configuration()),
    };
    Ok((
        ProviderKind::Ollaya,
        sessions.evaluate_local(input, true).await?,
    ))
}

pub async fn evaluate_with_input(
    executable: &Path,
    input: HarnessInput,
) -> Result<DecisionResponse> {
    evaluate_in_slot(executable, input, None).await
}

async fn evaluate_in_slot(
    executable: &Path,
    input: HarnessInput,
    slot: Option<(resident::LocalActivity, tokio::sync::OwnedMutexGuard<()>)>,
) -> Result<DecisionResponse> {
    input.validate()?;
    let request = input.request.clone();
    let mut child = tokio::process::Command::new(executable)
        .arg("evaluate")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .context("Could not start fritz-decision-harness.")?;
    let mut stdin = child.stdin.take().unwrap();
    let stdout = child.stdout.take().unwrap();
    // Keep the status and slot until the child exits, even on request cancellation.
    let reaper = tokio::spawn(async move {
        let _slot = slot;
        child.wait().await
    });
    let mut bytes = serde_json::to_vec(&input)?;
    bytes.push(b'\n');
    stdin.write_all(&bytes).await?;
    stdin.flush().await?;
    let mut reader = BufReader::new(stdout);
    let line = read_line(&mut reader, 2_000_000).await?;
    drop(stdin);
    let status = reaper.await??;
    let line = line.context("The decision harness disconnected before answering.")?;
    let event: Value = serde_json::from_str(&line).context("Invalid decision harness event.")?;
    match event["type"].as_str() {
        Some("result") if status.success() => {
            let response: DecisionResponse = serde_json::from_value(event["result"].clone())?;
            response.validate_for(&request)?;
            Ok(response)
        }
        Some("error") => bail!(
            "{}",
            event["message"]
                .as_str()
                .unwrap_or("The decision harness failed.")
        ),
        Some("cancelled") => bail!("The decision request was cancelled."),
        _ => bail!("The decision harness returned an unexpected event."),
    }
}
