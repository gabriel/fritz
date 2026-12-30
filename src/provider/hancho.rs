//! Hancho shares its resident model across the Ollama metadata and OpenAI chat APIs.
use super::{Connection, ContextSource, Model, ModelContext, ProviderKind, checked};
use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::json;
use std::time::Duration;

#[derive(Deserialize)]
struct Running {
    model: String,
    context_length: u32,
}

#[derive(Deserialize)]
struct ProcessList {
    models: Vec<Running>,
}

#[derive(Deserialize)]
struct Details {
    capabilities: Vec<String>,
}

pub(crate) async fn discover(connection: &Connection, key: Option<&str>) -> Result<Vec<Model>> {
    let base = connection.base_url();
    let port = base
        .strip_prefix("http://127.0.0.1:")
        .and_then(|rest| rest.strip_suffix("/v1"))
        .and_then(|port| port.parse::<u16>().ok())
        .filter(|port| *port >= 1024)
        .context("Use the OpenAI base URL from Hancho’s Local API settings.")?;
    ensure!(
        connection.provider == ProviderKind::OpenaiCompatible,
        "Use the OpenAI-compatible adapter for Hancho."
    );
    let key = key
        .filter(|key| !key.is_empty())
        .context("Enter a Local API key from Hancho.")?;
    let host = format!("http://127.0.0.1:{port}");
    let client = fritz_provider::client_for(&reqwest::Url::parse(&host)?)?;
    let timeout = Duration::from_secs(4);
    let response = checked(
        client
            .get(format!("{host}/api/ps"))
            .bearer_auth(key)
            .timeout(timeout),
    )
    .await?;
    let listing: ProcessList = response.json().await?;
    let [running] = listing.models.as_slice() else {
        ensure!(
            listing.models.is_empty(),
            "Expected one running Hancho model."
        );
        return Ok(vec![]);
    };
    ensure!(
        !running.model.trim().is_empty() && running.context_length > 0,
        "Invalid running model in Hancho."
    );
    let details: Details = checked(
        client
            .post(format!("{host}/api/show"))
            .bearer_auth(key)
            .timeout(timeout)
            .json(&json!({"model":running.model})),
    )
    .await?
    .json()
    .await?;
    Ok(vec![Model {
        id: running.model.clone(),
        display_name: running.model.clone(),
        created_at: None,
        supports_tools: Some(details.capabilities.iter().any(|item| item == "tools")),
        context: ModelContext {
            effective_window_tokens: Some(running.context_length),
            source: ContextSource::Provider,
            ..Default::default()
        },
    }])
}
