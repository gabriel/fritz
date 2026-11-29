use crate::{Host, Limits, Model, ToolCall, ToolDefinition, ToolResult};
use anyhow::{Context, Result, bail, ensure};
use async_trait::async_trait;
use rig_core::message::{
    AssistantContent, AssistantMessage, CallId, Message, ToolName, ToolResultContent, UserContent,
};
use serde_json::{Value, json};
use std::{collections::HashSet, sync::Arc};
use tokio::sync::{mpsc, oneshot};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;
use zeroclaw_api::{
    attribution::{Attributable, ModelProviderKind, ProviderKind, Role, ToolKind},
    memory_traits::Memory,
    model_provider::{ChatMessage, ChatRequest, ChatResponse, ModelProvider, ProviderCapabilities},
    tool::{Tool, ToolResult as RuntimeToolResult},
};
use zeroclaw_config::{
    multi_agent::{AgentMemoryConfig, AgentWorkspaceConfig, MemoryBackendKind},
    schema::{
        AliasedAgentConfig, Config, CustomModelProviderConfig, ModelProviderConfig,
        RiskProfileConfig, RuntimeProfileConfig,
    },
};
use zeroclaw_runtime::{
    agent::Agent,
    composition::{
        MemoryRequest, MemorySource, ProviderRequest, ProviderSource, RuntimeCapabilities,
        ToolRequest, ToolSource, defaults::NoOutboundChannels,
    },
    observability::NoopObserver,
};

const ALIAS: &str = "fritz";
const BATCH: &str = "fritz_tool_batch";

/// Drive the ZeroClaw loop alongside the borrowed host and provider session.
/// The two futures share a task. Cancelling the run drops both, including
/// active provider streams and tools, without detached execution.
pub async fn run(model: &mut impl Model, host: &impl Host, limits: Limits) -> Result<()> {
    ensure!(
        limits.model_turns > 0 && !limits.deadline.is_zero(),
        "Model-turn limit and deadline must be positive."
    );
    let mut history = model.conversation();
    let prompt = history
        .pop()
        .context("A conversation must contain a message.")?;
    let text = prompt.rag_text().filter(|text| !text.trim().is_empty());
    let work = async {
        let scratch =
            tempfile::tempdir().context("Could not create an isolated ZeroClaw workspace.")?;
        let mut config = Config {
            data_dir: scratch.path().into(),
            config_path: scratch.path().join("config.toml"),
            ..Config::default()
        };
        config.memory.auto_save = false;
        config.memory.response_cache_enabled = false;
        // Repeated bridge receipts do not identify repeated native actions.
        config.pacing.loop_ignore_tools.push(BATCH.into());
        config.providers.models.custom.insert(
            ALIAS.into(),
            CustomModelProviderConfig {
                base: ModelProviderConfig {
                    model: Some(ALIAS.into()),
                    ..ModelProviderConfig::default()
                },
            },
        );
        config.risk_profiles.insert(
            ALIAS.into(),
            RiskProfileConfig {
                allowed_tools: vec![BATCH.into()],
                auto_approve: vec![BATCH.into()],
                ..RiskProfileConfig::default()
            },
        );
        config.runtime_profiles.insert(
            ALIAS.into(),
            RuntimeProfileConfig {
                max_tool_iterations: limits.model_turns,
                max_actions_per_hour: u32::try_from(limits.tool_calls).unwrap_or(u32::MAX),
                max_context_tokens: Some(0),
                strict_tool_parsing: true,
                tool_call_dedup_exempt: vec![BATCH.into()],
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
        let (requests, commands) = mpsc::channel(1);
        let bridge = Arc::new(Bridge(requests));
        let capabilities = RuntimeCapabilities {
            providers: bridge.clone(),
            memory: Arc::new(NoMemory),
            tools: bridge,
            channels: Arc::new(NoOutboundChannels),
            observer: Arc::new(NoopObserver),
        };
        let mut agent = Box::pin(Agent::from_config_with_capabilities(
            &config,
            ALIAS,
            &capabilities,
            None,
        ))
        .await
        .context("Could not start the ZeroClaw chat runtime.")?;
        // ZeroClaw can see the visible transcript. The provider session keeps
        // the authoritative typed conversation and native exchange metadata.
        agent.seed_history(
            &history
                .iter()
                .filter_map(visible_message)
                .collect::<Vec<_>>(),
        );
        let (events, mut receiver) = mpsc::channel(32);
        let cancellation = CancellationToken::new();
        let _cancel_on_drop = cancellation.clone().drop_guard();
        let turn = Box::pin(agent.turn_streamed(
            text.as_deref().unwrap_or("Continue the conversation."),
            events,
            Some(cancellation),
        ));
        // The Fritz adapters deliver deltas, usage, and activity directly as
        // provider and tool IO happens. Drain ZeroClaw's internal event stream.
        let drain = async { while receiver.recv().await.is_some() {} };
        let mut finished = false;
        tokio::select! {
            biased;
            result = drive_io(model, host, commands, (history, prompt), limits, &mut finished) => result,
            result = turn => result.map(|_| ()),
            () = drain => bail!("ZeroClaw closed its event stream before completing chat."),
        }?;
        ensure!(
            finished,
            "ZeroClaw ended the chat before the provider returned a final reply."
        );
        Ok(())
    };
    match tokio::time::timeout(limits.deadline, work).await {
        Ok(result) => result,
        Err(_) => bail!(
            "The run reached its deadline. Review the activity and send a follow-up to continue."
        ),
    }
}

fn visible_message(message: &Message) -> Option<ChatMessage> {
    match message {
        Message::System { content } => Some(ChatMessage::system(content)),
        Message::User { .. } => message.rag_text().map(ChatMessage::user),
        Message::Assistant(_) => message.final_answer().map(ChatMessage::assistant),
    }
}

enum Command {
    Model(oneshot::Sender<ChatResponse>),
    Tools(Uuid, oneshot::Sender<()>),
}

struct Bridge(mpsc::Sender<Command>);

impl Attributable for Bridge {
    fn role(&self) -> Role {
        Role::Provider(ProviderKind::Model(ModelProviderKind::Plugin))
    }
    fn alias(&self) -> &str {
        ALIAS
    }
}

#[async_trait]
impl ModelProvider for Bridge {
    fn capabilities(&self) -> ProviderCapabilities {
        ProviderCapabilities {
            native_tool_calling: true,
            ..ProviderCapabilities::default()
        }
    }

    async fn chat_with_system(
        &self,
        _: Option<&str>,
        _: &str,
        _: &str,
        _: Option<f64>,
    ) -> Result<String> {
        bail!("ZeroClaw requested an unsupported Fritz provider operation.")
    }

    async fn chat(&self, _: ChatRequest<'_>, _: &str, _: Option<f64>) -> Result<ChatResponse> {
        let (reply, response) = oneshot::channel();
        self.0
            .send(Command::Model(reply))
            .await
            .context("Fritz provider session closed.")?;
        response.await.context("Fritz provider session closed.")
    }
}

impl ProviderSource for Bridge {
    fn model_provider(&self, _: &ProviderRequest<'_>) -> Result<Arc<dyn ModelProvider>> {
        Ok(Arc::new(Self(self.0.clone())))
    }
}

impl ToolSource for Bridge {
    fn tools(&self, _: &ToolRequest<'_>) -> Result<Vec<Box<dyn Tool>>> {
        Ok(vec![Box::new(BatchTool(self.0.clone()))])
    }
}

struct NoMemory;
#[async_trait]
impl MemorySource for NoMemory {
    async fn memory(&self, _: &MemoryRequest<'_>) -> Result<Arc<dyn Memory>> {
        Ok(Arc::new(zeroclaw_memory::NoneMemory::new(ALIAS)))
    }
}

/// The only ZeroClaw tool is a one-use handle to a Fritz-authorized call
/// batch. Real tool definitions and native receipts stay between Fritz and
/// the selected provider. ZeroClaw decides when to dispatch the batch and
/// when to make the next provider call.
struct BatchTool(mpsc::Sender<Command>);
zeroclaw_api::tool_attribution!(BatchTool, ToolKind::Plugin);

#[async_trait]
impl Tool for BatchTool {
    fn name(&self) -> &str {
        BATCH
    }
    fn description(&self) -> &str {
        "Dispatch a tool batch admitted by the Fritz host."
    }
    fn parameters_schema(&self) -> Value {
        json!({"type":"object","properties":{"batch":{"type":"string"}},"required":["batch"],"additionalProperties":false})
    }
    async fn execute(&self, args: Value) -> Result<RuntimeToolResult> {
        let batch = args["batch"]
            .as_str()
            .context("Missing Fritz tool batch ID.")?
            .parse()?;
        let (reply, response) = oneshot::channel();
        self.0
            .send(Command::Tools(batch, reply))
            .await
            .context("Fritz tool session closed.")?;
        response.await.context("Fritz tool session closed.")?;
        Ok(RuntimeToolResult::ok(
            "Fritz recorded the native tool results.",
        ))
    }
}

async fn drive_io(
    model: &mut impl Model,
    host: &impl Host,
    mut commands: mpsc::Receiver<Command>,
    (mut history, mut prompt): (Vec<Message>, Message),
    limits: Limits,
    finished: &mut bool,
) -> Result<()> {
    let mut turns = 0;
    let mut tool_count = 0;
    let mut pending = None;
    while let Some(command) = commands.recv().await {
        match command {
            Command::Model(reply) => {
                ensure!(
                    pending.is_none(),
                    "ZeroClaw requested a model turn before dispatching the tool batch."
                );
                ensure!(
                    !*finished && turns < limits.model_turns,
                    "The run reached its model-turn limit."
                );
                turns += 1;
                if let Some(mut compacted) = model.compact_conversation()? {
                    prompt = compacted
                        .pop()
                        .context("Compacted conversation is empty.")?;
                    history = compacted;
                }
                model.prepare(&history, &prompt, turns)?;
                let definitions = host.tools()?;
                let names = tool_names(&definitions)?;
                let turn = model.turn(&definitions).await?;
                let mut response = ChatResponse {
                    text: Some(turn.text),
                    tool_calls: Vec::new(),
                    usage: None,
                    reasoning_content: None,
                };
                if turn.calls.is_empty() {
                    ensure!(
                        !response.text_or_empty().trim().is_empty(),
                        "The model returned no text or tool calls."
                    );
                    *finished = true;
                } else {
                    ensure!(
                        turn.calls.len() <= limits.tool_calls.saturating_sub(tool_count),
                        "The run reached its {}-tool limit. Review the activity and send a follow-up to continue.",
                        limits.tool_calls
                    );
                    ensure!(
                        turns < limits.model_turns,
                        "The run reached its model-turn limit. Pending tool calls were not executed. Review the activity and send a follow-up to continue."
                    );
                    let assistant = assistant_message(response.text_or_empty(), &turn.calls)?;
                    let batch = Uuid::new_v4();
                    tool_count += turn.calls.len();
                    history.push(prompt.clone());
                    history.push(assistant);
                    pending = Some((batch, turn.calls, names));
                    response
                        .tool_calls
                        .push(zeroclaw_api::model_provider::ToolCall {
                            id: batch.to_string(),
                            name: BATCH.into(),
                            arguments: json!({"batch":batch.to_string()}).to_string(),
                            extra_content: None,
                        });
                    // The provider already streams any preamble to Fritz.
                    response.text = None;
                }
                let _ = reply.send(response);
            }
            Command::Tools(id, reply) => {
                let (batch, calls, names) =
                    pending.take().context("No Fritz tool batch is pending.")?;
                ensure!(
                    id == batch,
                    "ZeroClaw returned the wrong Fritz tool batch ID."
                );
                let results = dispatch_batch(host, calls, &names).await?;
                prompt = receipt_message(&results)?;
                model.results(results)?;
                let _ = reply.send(());
            }
        }
    }
    bail!("ZeroClaw closed its host session before completing chat.")
}

fn tool_names(definitions: &[ToolDefinition]) -> Result<HashSet<String>> {
    let mut names = HashSet::new();
    for definition in definitions {
        ensure!(
            definition.parameters.is_object(),
            "Tool parameters must be a JSON schema object."
        );
        ensure!(
            !definition.name.is_empty() && names.insert(definition.name.to_string()),
            "Tool names must be nonempty and unique."
        );
    }
    Ok(names)
}

fn assistant_message(text: &str, calls: &[ToolCall]) -> Result<Message> {
    let mut ids = HashSet::new();
    let mut content = Vec::new();
    if !text.is_empty() {
        content.push(AssistantContent::text(text));
    }
    for call in calls {
        ensure!(
            !call.id.is_empty() && ids.insert(&call.id),
            "Tool call IDs must be nonempty and unique within a turn."
        );
        let arguments = serde_json::from_str::<serde_json::Map<String, Value>>(&call.arguments)
            .context("Invalid tool arguments; no tools executed.")?;
        content.push(AssistantContent::tool_call(
            &call.id,
            ToolName::new(&call.name)?,
            Value::Object(arguments),
        ));
    }
    Ok(Message::Assistant(AssistantMessage::new(content)))
}

async fn dispatch_batch(
    host: &impl Host,
    calls: Vec<ToolCall>,
    names: &HashSet<String>,
) -> Result<Vec<(ToolCall, ToolResult)>> {
    let rejected = calls.iter().any(|call| !names.contains(&call.name));
    let mut results = Vec::with_capacity(calls.len());
    for call in calls {
        let result = if !rejected {
            host.execute(&call).await?
        } else if names.contains(&call.name) {
            ToolResult::json(
                json!({"error":"A tool in this batch was unavailable. No tools in the batch were executed."}),
                true,
            )
        } else {
            host.unavailable_tool(&call)?
        };
        results.push((call, result));
    }
    Ok(results)
}

fn receipt_message(results: &[(ToolCall, ToolResult)]) -> Result<Message> {
    use rig_core::message::{ImageMediaType, MimeType};
    let content = results
        .iter()
        .map(|(call, result)| {
            let mut output = vec![match &result.value {
                Value::String(text) => ToolResultContent::text(text),
                value => ToolResultContent::json(value.clone()),
            }];
            for image in &result.images {
                output.push(ToolResultContent::image_base64(
                    &image.base64,
                    Some(
                        ImageMediaType::from_mime_type(&image.media_type)
                            .context("Unsupported image media type.")?,
                    ),
                    None,
                ));
            }
            Ok(UserContent::tool_result(
                CallId::from_wire(&call.id),
                ToolName::new(&call.name)?,
                output,
            ))
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(Message::User { content })
}
