use anyhow::{Context, Result, ensure};
use async_trait::async_trait;
use fritz::{config::ProviderKind, harness::ContextInput, tools};
use serde_json::{Value, json};
use std::{sync::Arc, time::Duration};
use uuid::Uuid;
use zeroclaw_api::{
    attribution::ToolKind,
    memory_traits::Memory,
    model_provider::ModelProvider,
    tool::{Tool, ToolResult},
};
use zeroclaw_config::{
    multi_agent::{AgentMemoryConfig, AgentWorkspaceConfig, MemoryBackendKind},
    schema::{
        AliasedAgentConfig, Config, CustomModelProviderConfig, ModelProviderConfig,
        RiskProfileConfig, RuntimeProfileConfig,
    },
};
use zeroclaw_providers::compatible::{AuthStyle, OpenAiCompatibleModelProvider};
use zeroclaw_runtime::{
    agent::{Agent, TurnEvent},
    composition::{
        MemoryRequest, MemorySource, ProviderRequest, ProviderSource, RuntimeCapabilities,
        ToolRequest, ToolSource, defaults::NoOutboundChannels,
    },
    observability::NoopObserver,
};

const ALIAS: &str = "fritz";
const READ_FILE: &str = "read_file";

pub(super) async fn run(wire: ContextInput, emit: fn(Value)) -> Result<()> {
    let ContextInput { input, options } = wire;
    let request = input.request;
    let connection = input.connection;
    connection.validate()?;
    let endpoint = reqwest::Url::parse(connection.base_url())?;
    ensure!(
        connection.provider == ProviderKind::OpenaiCompatible
            && input.api_key.is_none()
            && matches!(endpoint.scheme(), "http" | "https")
            && endpoint.username().is_empty()
            && endpoint.password().is_none()
            && endpoint
                .host_str()
                .is_some_and(|host| matches!(host, "127.0.0.1" | "[::1]")),
        "The ZeroClaw probe requires a keyless OpenAI-compatible loopback endpoint."
    );
    ensure!(
        connection.id.to_string() == request.connection_id.to_lowercase()
            && !request.model.trim().is_empty()
            && (2..=40).contains(&request.max_turns),
        "The ZeroClaw probe requires a matching connection, model, and 2–40 model turns."
    );
    ensure!(
        !options.uses_host_tools()
            && options.context.is_none()
            && options.instructions.is_none()
            && options.personal_memory.is_empty()
            && request.effort.is_none()
            && request.speed.is_none(),
        "The ZeroClaw probe accepts only an ordinary chat or an attached folder for read_file."
    );
    let [message] = request.messages.as_slice() else {
        anyhow::bail!("The ZeroClaw probe accepts a single prompt.");
    };
    ensure!(
        message.role == "user" && message.tools.is_empty() && !message.content.trim().is_empty(),
        "The ZeroClaw probe requires a nonblank user prompt."
    );
    let folder = request
        .project_path
        .as_deref()
        .map(tools::Workspace::new)
        .transpose()?
        .map(Arc::new);
    let scratch =
        tempfile::tempdir().context("Could not create an isolated ZeroClaw workspace.")?;
    let mut config = Config {
        data_dir: scratch.path().into(),
        config_path: scratch.path().join("config.toml"),
        ..Config::default()
    };
    config.memory.auto_save = false;
    config.memory.response_cache_enabled = false;
    config.providers.models.custom.insert(
        ALIAS.into(),
        CustomModelProviderConfig {
            base: ModelProviderConfig {
                model: Some(request.model),
                ..ModelProviderConfig::default()
            },
        },
    );
    config.risk_profiles.insert(
        ALIAS.into(),
        RiskProfileConfig {
            auto_approve: vec![READ_FILE.into()],
            ..RiskProfileConfig::default()
        },
    );
    config.runtime_profiles.insert(
        ALIAS.into(),
        RuntimeProfileConfig {
            max_tool_iterations: request.max_turns.saturating_sub(1),
            ..RuntimeProfileConfig::default()
        },
    );
    config.agents.insert(
        ALIAS.into(),
        AliasedAgentConfig {
            model_provider: format!("custom.{ALIAS}").into(),
            risk_profile: ALIAS.into(),
            runtime_profile: ALIAS.into(),
            memory: AgentMemoryConfig {
                backend: MemoryBackendKind::None,
            },
            workspace: AgentWorkspaceConfig {
                path: Some(scratch.path().into()),
                ..AgentWorkspaceConfig::default()
            },
            ..AliasedAgentConfig::default()
        },
    );
    let provider = OpenAiCompatibleModelProvider::builder(ALIAS)
        .display_name("Fritz ZeroClaw Probe")
        .base_url(endpoint.as_str())
        .auth_style(AuthStyle::Bearer)
        .with_native_tools(true)
        .build();
    let capabilities = RuntimeCapabilities {
        providers: Arc::new(ProbeProvider(Arc::new(provider))),
        memory: Arc::new(NoMemory),
        tools: Arc::new(ProbeTools { folder, emit }),
        channels: Arc::new(NoOutboundChannels),
        observer: Arc::new(NoopObserver),
    };
    let work = async {
        let mut agent = Box::pin(Agent::from_config_with_capabilities(
            &config,
            ALIAS,
            &capabilities,
            None,
        ))
        .await
        .context("Could not start the ZeroClaw probe.")?;
        let (tx, mut rx) = tokio::sync::mpsc::channel(32);
        let cancellation = tokio_util::sync::CancellationToken::new();
        let _cancel_when_dropped = cancellation.clone().drop_guard();
        let mut turn = Box::pin(agent.turn_streamed(&message.content, tx, Some(cancellation)));
        let mut streamed = false;
        let result = loop {
            tokio::select! {
                result = &mut turn => break result,
                Some(event) = rx.recv() => stream_event(event, emit, &mut streamed),
            }
        };
        while let Ok(event) = rx.try_recv() {
            stream_event(event, emit, &mut streamed);
        }
        let (text, _) = result?;
        if !streamed && !text.is_empty() {
            emit(json!({"type":"delta", "text":text}));
        }
        Ok(())
    };
    tokio::time::timeout(Duration::from_secs(600), work)
        .await
        .context("The ZeroClaw probe exceeded its deadline.")?
}

fn stream_event(event: TurnEvent, emit: fn(Value), streamed: &mut bool) {
    if let TurnEvent::Chunk { delta } = event
        && !delta.is_empty()
    {
        *streamed = true;
        emit(json!({"type":"delta", "text":delta}));
    }
}

struct ProbeProvider(Arc<dyn ModelProvider>);
impl ProviderSource for ProbeProvider {
    fn model_provider(&self, _: &ProviderRequest<'_>) -> Result<Arc<dyn ModelProvider>> {
        Ok(self.0.clone())
    }
}

struct NoMemory;
#[async_trait]
impl MemorySource for NoMemory {
    async fn memory(&self, _: &MemoryRequest<'_>) -> Result<Arc<dyn Memory>> {
        Ok(Arc::new(zeroclaw_memory::NoneMemory::new(ALIAS)))
    }
}

struct ProbeTools {
    folder: Option<Arc<tools::Workspace>>,
    emit: fn(Value),
}
impl ToolSource for ProbeTools {
    fn tools(&self, _: &ToolRequest<'_>) -> Result<Vec<Box<dyn Tool>>> {
        let Some(folder) = &self.folder else {
            return Ok(Vec::new());
        };
        let schema = tools::definitions()
            .into_iter()
            .find(|tool| tool["name"] == READ_FILE)
            .context("Missing Fritz read_file schema.")?;
        Ok(vec![Box::new(ReadFile {
            folder: folder.clone(),
            description: schema["description"]
                .as_str()
                .context("Missing description")?
                .into(),
            parameters: schema["parameters"].clone(),
            emit: self.emit,
        })])
    }
}

struct ReadFile {
    folder: Arc<tools::Workspace>,
    description: String,
    parameters: Value,
    emit: fn(Value),
}
zeroclaw_api::tool_attribution!(ReadFile, ToolKind::Plugin);

#[async_trait]
impl Tool for ReadFile {
    fn name(&self) -> &str {
        READ_FILE
    }
    fn description(&self) -> &str {
        &self.description
    }
    fn parameters_schema(&self) -> Value {
        self.parameters.clone()
    }

    async fn execute(&self, args: Value) -> Result<ToolResult> {
        let event_id = Uuid::new_v4();
        (self.emit)(
            json!({"type":"tool_start", "toolCallId":event_id, "name":READ_FILE, "summary":"Read project file"}),
        );
        let result = self.folder.execute(READ_FILE, args).await;
        (self.emit)(
            json!({"type":"tool_end", "toolCallId":event_id, "name":READ_FILE, "success":result.is_ok()}),
        );
        Ok(match result {
            Ok(value) => ToolResult::ok(value),
            Err(error) => ToolResult::err(error.to_string()),
        })
    }
}
