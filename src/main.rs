#[cfg(target_os = "macos")]
mod channel_chat;
#[path = "entrypoints/chat.rs"]
mod chat_entrypoint;
#[cfg(target_os = "macos")]
mod cloudflare;
#[path = "entrypoints/decision.rs"]
mod decision_entrypoint;
mod personal_memory;
#[cfg(target_os = "macos")]
mod speech_language;
#[cfg(target_os = "macos")]
mod whatsapp;

use fritz::{config, decision, decision_client, harness_client, local, provider};

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};
use config::{Connection, ProviderKind};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::{self, Write},
    sync::Arc,
};
use tokio::io::{AsyncWriteExt, BufReader};
use uuid::Uuid;

#[derive(Parser)]
#[command(name = "fritz", version, about = "Fritz native chat agent and CLI")]
struct Cli {
    /// Run the private newline-delimited JSON transport used by Fritz.app.
    #[arg(long, hide = true)]
    agent: bool,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// List or explicitly download Fritz's built-in local models.
    LocalModels {
        #[command(subcommand)]
        command: LocalModelCommand,
    },
    /// Install or inspect local decision models (no daemon).
    DecisionModels {
        #[command(subcommand)]
        command: DecisionModelCommand,
    },
    /// Evaluate typed decision questions from a JSON file, or stdin with "-".
    Decide {
        #[arg(long)]
        connection: String,
        #[arg(default_value = "-")]
        request: String,
    },
    /// List saved provider connections (never prints keys).
    Providers,
    /// Add a provider. Read a key from stdin with --api-key-stdin.
    AddProvider {
        #[arg(long)]
        name: String,
        #[arg(long, value_enum)]
        provider: ProviderKind,
        #[arg(long)]
        base_url: Option<String>,
        #[arg(long, default_value = "")]
        model: String,
        #[arg(long)]
        api_key_stdin: bool,
        #[arg(long)]
        default: bool,
    },
    /// Remove a provider connection and its saved key.
    RemoveProvider { connection: String },
    /// Set the default provider connection.
    DefaultProvider { connection: String },
    /// Discover models for a connection (uses the default when omitted).
    Models {
        #[arg(long)]
        connection: Option<String>,
    },
    /// Send a prompt; output streams to stdout. With no prompt, read stdin.
    Chat {
        prompt: Option<String>,
        #[arg(long)]
        connection: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long, value_parser = ["none", "on", "minimal", "low", "medium", "high", "xhigh", "max"])]
        effort: Option<String>,
        #[arg(long, value_parser = ["standard", "priority", "flex"])]
        speed: Option<String>,
        /// Attach a folder for this request.
        #[arg(long)]
        folder: Option<String>,
        /// Folder tools to allow (default: read-only). Commands run with your user permissions.
        #[arg(long, value_enum, requires = "folder")]
        folder_access: Option<fritz::tools::FolderAccess>,
        #[arg(long, default_value_t = 24, value_parser = clap::value_parser!(u32).range(1..=40))]
        max_turns: u32,
    },
}

#[derive(Subcommand)]
enum LocalModelCommand {
    /// Show the pinned catalog and file-presence installation status.
    List { model: Option<String> },
    /// Download and verify a model; progress is newline-delimited JSON.
    Install { model: String },
    /// Serve installed models through an Ollama-compatible API on loopback.
    Serve {
        #[arg(long, default_value_t = 11435)]
        port: u16,
        /// Restrict this listener to one installed model.
        #[arg(long)]
        model: Option<String>,
        /// Private app supervision over stdin/stdout.
        #[arg(long, hide = true)]
        managed: bool,
    },
}

#[derive(Subcommand)]
enum DecisionModelCommand {
    List { model: Option<String> },
    Install { model: String },
}

fn models_service() -> Result<fritz::models_service::ModelsService> {
    Ok(fritz::models_service::ModelsService::new(
        config::RegistryStore::new(config::data_dir()),
        config::CredentialStore::new(config::keychain_service())?,
        local::models::ModelStore::new(config::models_dir()?),
        decision::local::ModelStore::new(config::models_dir()?),
        config::ModelLocationStore::new(config::data_dir()),
    ))
}
fn save(
    connection: Connection,
    api_key: Option<String>,
    make_default: bool,
) -> Result<config::Registry> {
    models_service()?.save(connection, api_key, make_default)
}
fn remove(id: Uuid) -> Result<config::Registry> {
    models_service()?.remove(id)
}

#[derive(Deserialize)]
struct Request {
    id: String,
    method: String,
    #[serde(default)]
    params: Value,
}

async fn dispatch(
    request: &Request,
    sessions: &harness_client::LocalSessions,
    host: Option<Arc<fritz::harness::ToolRelay>>,
    emit: impl Fn(Value) + Sync,
) -> Result<Value> {
    let params = &request.params;
    if request.method == "catalog.activate" {
        let version = params["version"]
            .as_u64()
            .context("A catalog version is required.")?;
        let installed =
            tokio::task::spawn_blocking(move || fritz::live_catalog::activate(version)).await??;
        return Ok(json!({"version":installed}));
    }
    #[cfg(target_os = "macos")]
    match request.method.as_str() {
        "cloudflare.subdomain" | "cloudflare.create" | "cloudflare.deploy" => {
            return cloudflare::request(&request.method, params).await;
        }
        "integrations.request" => return speech_language::request(params, emit).await,
        "whatsapp.request" => return whatsapp::request(params.clone()).await,
        "channel.chat" => return channel_chat::chat(params, sessions).await,
        _ => {}
    }
    let _storage_read = if matches!(
        request.method.as_str(),
        "localModels.install" | "localModels.huggingFaceImport" | "decisionModels.install"
    ) {
        Some(fritz::model_storage::read_settings(&config::data_dir())?)
    } else {
        None
    };
    if request.method.starts_with("modelStorage.") {
        return fritz::model_storage::dispatch(&request.method, params, &emit).await;
    }
    if request.method == "memory.generate" {
        return personal_memory::generate(&sessions.decisions, params.clone()).await;
    }
    if matches!(
        request.method.as_str(),
        "memory.list" | "memory.save" | "memory.delete"
    ) {
        return personal_memory::dispatch(request.method.clone(), params.clone()).await;
    }
    #[cfg(target_os = "macos")]
    if request.method == "providers.list" {
        config::migration::import_workspace_providers().context(
            "Could not import this build's previous providers. Check Keychain access and retry.",
        )?;
    }
    if let Some(result) = models_service()?
        .dispatch(&request.method, params, &emit)
        .await?
    {
        return Ok(result);
    }
    match request.method.as_str() {
        "health" => Ok(json!({"name":"fritz","version":env!("CARGO_PKG_VERSION")})),
        "tools.list" => Ok(fritz::tools::catalog()),
        "chat" | "chat.preview" => {
            for retired in [
                "projectPath",
                "projectAccess",
                "projectId",
                "threadId",
                "inboxId",
                "recallPastChats",
            ] {
                if params.get(retired).is_some() {
                    bail!("Unsupported chat parameter: {retired}");
                }
            }
            let mut options: fritz::harness::ChatOptions = serde_json::from_value(params.clone())?;
            options.personal_memory = if params["includePersonalMemory"].as_bool() == Some(true) {
                personal_memory::snapshot().await?
            } else {
                Vec::new()
            };
            if let Some(preference) = options.decision_tool_model.as_deref()
                && !decision_client::has_models_for(preference).await?
            {
                options.decision_tool_model = None;
            }
            let chat = serde_json::from_value(params.clone())?;
            if request.method == "chat.preview" {
                return fritz::harness::preview_chat(chat, options);
            }
            if let Some(id) = params["localSessionId"].as_str() {
                sessions.send(id, chat, options, host, emit).await?;
            } else {
                sessions.send_remote(chat, options, host, emit).await?;
            }
            Ok(json!({}))
        }
        "decisions.models" => decision_client::list_models().await,
        "decisions.watchLocal" => {
            let mut activity = sessions.decisions.watch_local();
            loop {
                emit(json!({"type":"decision_activity","modelId":*activity.borrow_and_update()}));
                activity.changed().await?;
            }
        }
        "decisions.evaluate" => {
            let connection_id = params["connectionId"].as_str();
            let input: decision::HarnessInput = if let Some(id) = connection_id {
                let connection = config::find(Some(id))?;
                let request = serde_json::from_value(params["request"].clone())?;
                decision_client::connection_input(connection, request)?
            } else {
                serde_json::from_value(params.clone())?
            };
            let response = if matches!(input.backend, decision::HarnessBackend::Ollaya) {
                sessions
                    .decisions
                    .evaluate_local(input, connection_id.is_some())
                    .await?
            } else {
                decision_client::evaluate(input).await?
            };
            Ok(serde_json::to_value(response)?)
        }
        _ => bail!("Unknown agent method: {}", request.method),
    }
}

struct AgentJob {
    task: tokio::task::JoinHandle<()>,
    is_local: bool,
    host: Option<Arc<fritz::harness::ToolRelay>>,
    stop_local: Option<tokio::sync::oneshot::Sender<()>>,
}

async fn agent() -> Result<()> {
    let (sender, mut receiver) = tokio::sync::mpsc::unbounded_channel::<Value>();
    let writer = tokio::spawn(async move {
        let mut stdout = tokio::io::stdout();
        while let Some(event) = receiver.recv().await {
            let mut bytes = serde_json::to_vec(&event)?;
            bytes.push(b'\n');
            stdout.write_all(&bytes).await?;
            stdout.flush().await?;
        }
        Ok::<_, anyhow::Error>(())
    });
    let mut input = BufReader::new(tokio::io::stdin());
    let sessions = Arc::new(harness_client::LocalSessions::default());
    let mut jobs: HashMap<String, AgentJob> = HashMap::new();
    // Only the private Mac site upload carries up to 16 MiB as base64.
    let max_line = if cfg!(target_os = "macos") {
        24 << 20
    } else {
        3_000_000
    };
    while let Some(line) = harness_client::read_line(&mut input, max_line).await? {
        jobs.retain(|_, job| !job.task.is_finished());
        let request: Request = match serde_json::from_str(&line) {
            Ok(request) => request,
            Err(_) => {
                let _ =
                    sender.send(json!({"id":"","type":"error","message":"Invalid request JSON."}));
                continue;
            }
        };
        if line.len() > 3_000_000 && request.method != "cloudflare.deploy" {
            let _ =
                sender.send(json!({"id":request.id,"type":"error","message":"Request too large."}));
            continue;
        }
        drop(line);
        if jobs.contains_key(&request.id) {
            let _ = sender.send(
                json!({"id":request.id,"type":"error","message":"Request ID is already active."}),
            );
            continue;
        }
        if request.method == "cancel" {
            if let Some(target) = request.params["requestId"].as_str()
                && let Some(job) = jobs.get_mut(target)
            {
                if let Some(stop) = job.stop_local.take() {
                    // The start request stays active until the child exits.
                    let _ = stop.send(());
                } else if !job.is_local {
                    let job = jobs.remove(target).unwrap();
                    job.task.abort();
                    let _ = job.task.await;
                    let _ = sender.send(json!({"id":target,"type":"cancelled"}));
                }
            }
            let _ = sender.send(json!({"id":request.id,"type":"result","result":{}}));
            continue;
        }
        if request.method == "chat.toolResult" {
            let result = (|| {
                let target = request.params["requestId"]
                    .as_str()
                    .context("Missing chat request ID.")?;
                let id = request.params["toolCallId"]
                    .as_str()
                    .context("Missing host tool call ID.")?;
                let reply = &request.params["result"];
                let host = jobs.get(target).and_then(|job| job.host.as_ref());
                anyhow::ensure!(
                    reply.is_object()
                        && reply.to_string().len() <= 65_536
                        && host.is_some_and(|host| host.reply(id, reply.clone())),
                    "No matching host tool call."
                );
                Ok(json!({}))
            })();
            let _ = sender.send(envelope(&request.id, result));
            continue;
        }
        let tx = sender.clone();
        // Registry mutations finish in request order; network operations can be cancelled.
        if request.method.starts_with("providers.") {
            let result = dispatch(&request, &sessions, None, |_| {}).await;
            let _ = tx.send(envelope(&request.id, result));
        } else {
            let sessions = sessions.clone();
            let id = request.id.clone();
            let is_local = matches!(
                request.method.as_str(),
                "chat.startLocal" | "decisions.startLocal"
            );
            let host = (request.method == "chat"
                && (request.params["includeCalendar"].as_bool() == Some(true)
                    || request.params["desktopTools"]
                        .as_array()
                        .is_some_and(|tools| !tools.is_empty())
                    || request.params["browserTabs"]
                        .as_array()
                        .is_some_and(|tabs| !tabs.is_empty())))
            .then(|| Arc::new(fritz::harness::ToolRelay::default()));
            let relay = host.clone();
            let (stop_local, stopped) = is_local.then(tokio::sync::oneshot::channel).unzip();
            let task = tokio::spawn(async move {
                let emit = |mut event: Value| {
                    event["id"] = json!(request.id);
                    let _ = tx.send(event);
                };
                let response = if let Some(stop) = stopped {
                    let outcome = async {
                        if request.method == "decisions.startLocal" {
                            let model = request.params["modelId"]
                                .as_str()
                                .context("Choose a local decision model.")?;
                            return sessions
                                .decisions
                                .start(&request.id, model.to_owned(), stop, emit)
                                .await;
                        }
                        let start = serde_json::from_value(request.params)?;
                        sessions.start(&request.id, start, stop, emit).await
                    }
                    .await;
                    match outcome {
                        Ok(true) => json!({"id":request.id,"type":"cancelled"}),
                        outcome => envelope(&request.id, outcome.map(|_| json!({}))),
                    }
                } else {
                    envelope(
                        &request.id,
                        dispatch(&request, &sessions, relay, emit).await,
                    )
                };
                let _ = tx.send(response);
            });
            jobs.insert(
                id,
                AgentJob {
                    task,
                    is_local,
                    host,
                    stop_local,
                },
            );
        }
    }
    for job in jobs.values_mut() {
        if let Some(stop) = job.stop_local.take() {
            let _ = stop.send(());
        } else if !job.is_local {
            job.task.abort();
        }
    }
    for (_, job) in jobs {
        let _ = job.task.await;
    }
    drop(sender);
    writer.await??;
    Ok(())
}

fn envelope(id: &str, result: Result<Value>) -> Value {
    match result {
        Ok(result) => json!({"id":id,"type":"result","result":result}),
        Err(error) => {
            let mut event = harness_client::error_event(&error);
            event["id"] = json!(id);
            event
        }
    }
}

#[tokio::main]
async fn main() {
    fritz::live_catalog::restore();
    // The app bundles one executable with harness aliases. Inspect argv[0],
    // since current_exe() resolves the symlink back to the shared executable.
    let invocation = std::env::args_os().next().map(std::path::PathBuf::from);
    match invocation.as_deref().and_then(std::path::Path::file_name) {
        Some(name) if name == "fritz-harness" => {
            chat_entrypoint::run_main().await;
            return;
        }
        Some(name) if name == "fritz-decision-harness" => {
            decision_entrypoint::run_main().await;
            return;
        }
        _ => {}
    }
    let result = run().await;
    local::shutdown().await;
    if let Err(error) = result {
        eprintln!("fritz: {error:#}");
        std::process::exit(1);
    }
}
async fn run() -> Result<()> {
    let cli = Cli::parse();
    if cli.agent {
        return agent().await;
    }
    match cli.command {
        Some(Command::LocalModels { command }) => match command {
            LocalModelCommand::List { model } => {
                let inventory = match model {
                    Some(id) => local::models::inventory_model(&id).await?,
                    None => local::models::inventory().await?,
                };
                println!("{}", serde_json::to_string_pretty(&inventory)?);
            }
            LocalModelCommand::Install { model } => {
                local::models::download(&model, &|event| {
                    println!("{event}");
                    let _ = io::stdout().flush();
                })
                .await?;
            }
            LocalModelCommand::Serve {
                port,
                model,
                managed,
            } => local::ollama::serve(port, model, managed).await?,
        },
        Some(Command::DecisionModels { command }) => {
            let store = decision::local::ModelStore::configured()?;
            match command {
                DecisionModelCommand::List { model } => println!(
                    "{}",
                    serde_json::to_string_pretty(&store.inventory(model.as_deref()).await?)?
                ),
                DecisionModelCommand::Install { model } => {
                    store
                        .download(&model, &|event| {
                            println!("{event}");
                            let _ = io::stdout().flush();
                        })
                        .await?
                }
            }
        }
        Some(Command::Decide {
            connection,
            request,
        }) => {
            let bytes = if request == "-" {
                std::io::read_to_string(io::stdin())?
            } else {
                std::fs::read_to_string(request)?
            };
            let request: decision::DecisionRequest = serde_json::from_str(&bytes)?;
            let result = dispatch(&Request { id: "cli-decision".into(), method: "decisions.evaluate".into(),
                params: json!({"connectionId":config::find(Some(&connection))?.id,"request":request}) }, &harness_client::LocalSessions::default(), None, |_| {}).await?;
            println!("{}", serde_json::to_string_pretty(&result)?);
        }
        None => {
            use clap::CommandFactory;
            Cli::command().print_help()?;
            println!();
        }
        Some(Command::Providers) => println!("{}", serde_json::to_string_pretty(&config::load()?)?),
        Some(Command::AddProvider {
            name,
            provider,
            base_url,
            model,
            api_key_stdin,
            default,
        }) => {
            let key = if api_key_stdin {
                Some(std::io::read_to_string(io::stdin())?.trim().to_owned())
            } else {
                None
            };
            let connection = Connection {
                id: Uuid::new_v4(),
                name,
                provider,
                base_url,
                model_id: model,
            };
            println!(
                "{}",
                serde_json::to_string_pretty(&save(connection, key, default)?)?
            );
        }
        Some(Command::RemoveProvider { connection }) => {
            remove(config::find(Some(&connection))?.id)?;
        }
        Some(Command::DefaultProvider { connection }) => {
            let connection = config::find(Some(&connection))?;
            if connection.provider.category() != config::ModelCategory::Llm {
                bail!("Only an LLM provider can be the default chat provider.");
            }
            let id = connection.id;
            config::update(|registry| {
                registry.default_connection_id = Some(id);
                Ok(())
            })?;
        }
        Some(Command::Models { connection }) => println!(
            "{}",
            serde_json::to_string_pretty(
                &provider::discover(&config::find(connection.as_deref())?, None).await?
            )?
        ),
        Some(Command::Chat {
            prompt,
            connection,
            model,
            effort,
            speed,
            folder,
            folder_access,
            max_turns,
        }) => {
            let connection = config::find(connection.as_deref())?;
            let model = model.unwrap_or(connection.model_id);
            if model.is_empty() {
                bail!("Pass --model with a model ID from `fritz models`.");
            }
            let prompt = prompt
                .map(Ok)
                .unwrap_or_else(|| std::io::read_to_string(io::stdin()))
                .context("Could not read the prompt.")?;
            if prompt.trim().is_empty() {
                bail!("Enter a prompt.");
            }
            let folder = folder
                .map(|path| {
                    std::fs::canonicalize(path)
                        .map(|p| p.to_string_lossy().into_owned())
                        .context("Could not open the folder.")
                })
                .transpose()?;
            let context = (connection.provider == config::ProviderKind::Fritz)
                .then(fritz::harness::ContextSettings::default);
            harness_client::chat_with_host_tools(
                provider::ChatRequest {
                    connection_id: connection.id.to_string(),
                    model,
                    messages: vec![provider::Message {
                        role: "user".into(),
                        content: prompt,
                        tools: vec![],
                        images: vec![],
                    }],
                    effort,
                    speed,
                    folder_path: folder,
                    max_turns: max_turns as usize,
                },
                fritz::harness::ChatOptions {
                    context,
                    folder_access: folder_access.unwrap_or_default(),
                    ..Default::default()
                },
                None,
                |event| {
                    if event["type"] == "tool_start" {
                        eprintln!(
                            "[{}] {}",
                            event["name"].as_str().unwrap_or("tool"),
                            event["summary"].as_str().unwrap_or("")
                        );
                    }
                    if event["type"] == "delta"
                        && let Some(text) = event["text"].as_str()
                    {
                        print!("{text}");
                        let _ = io::stdout().flush();
                    }
                },
            )
            .await?;
            println!();
        }
    }
    Ok(())
}
