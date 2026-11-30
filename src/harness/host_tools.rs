use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{sync::Mutex, time::Duration};
use tokio::sync::oneshot;
use uuid::Uuid;

struct Pending {
    id: String,
    sender: Option<oneshot::Sender<Value>>,
}

/// The harness dispatches tools sequentially. Each pipe hop admits only the
/// reply for its own outstanding call and drops the slot on timeout or cancellation.
#[doc(hidden)]
#[derive(Default)]
pub struct ToolRelay(Mutex<Option<Pending>>);

struct ActiveCall<'a>(&'a ToolRelay);

impl Drop for ActiveCall<'_> {
    fn drop(&mut self) {
        (self.0).0.lock().unwrap().take();
    }
}

impl ToolRelay {
    pub async fn request(
        &self,
        mut event: Value,
        timeout: Duration,
        emit: impl FnOnce(Value),
    ) -> Result<Value> {
        let id = Uuid::new_v4().to_string();
        let (sender, receiver) = oneshot::channel();
        {
            let mut pending = self.0.lock().unwrap();
            ensure!(pending.is_none(), "A host tool call is already active.");
            *pending = Some(Pending {
                id: id.clone(),
                sender: Some(sender),
            });
        }
        let _active = ActiveCall(self);
        event["toolCallId"] = json!(id);
        emit(event);
        tokio::time::timeout(timeout, receiver)
            .await
            .context("The host tool timed out.")?
            .context("The host tool disconnected.")
    }

    pub fn reply(&self, id: &str, result: Value) -> bool {
        let mut slot = self.0.lock().unwrap();
        slot.as_mut()
            .filter(|pending| pending.id == id)
            .and_then(|pending| pending.sender.take())
            .is_some_and(|sender| sender.send(result).is_ok())
    }
}

pub(super) fn register_past_chat_search(
    registry: &mut fritz_harness::tools::ToolSet,
    relay: &std::sync::Arc<ToolRelay>,
    emit: fn(Value),
) {
    register_app_tool(
        registry,
        relay,
        emit,
        "search_past_chats",
        "Find relevant passages in other active chats in this project and return excerpts with source URLs.",
        json!({
            "type":"object",
            "properties":{"query":{"type":"string","minLength":1,"maxLength":120}},
            "required":["query"],"additionalProperties":false
        }),
    );
}

pub(super) fn register_calendar(
    registry: &mut fritz_harness::tools::ToolSet,
    relay: &std::sync::Arc<ToolRelay>,
    emit: fn(Value),
) {
    register_app_tool(
        registry,
        relay,
        emit,
        "read_calendar_events",
        "Read events from the user's selected calendars for a local date range of at most seven days.",
        json!({
            "type":"object",
            "properties":{
                "startDate":{"type":"string","description":"Inclusive local date in YYYY-MM-DD."},
                "endDate":{"type":"string","description":"Exclusive local date in YYYY-MM-DD."}
            },
            "required":["startDate","endDate"],"additionalProperties":false
        }),
    );
}

pub(super) fn register_decision(
    registry: &mut fritz_harness::tools::ToolSet,
    relay: &std::sync::Arc<ToolRelay>,
    emit: fn(Value),
) {
    use crate::decision_client;
    register_app_tool(
        registry,
        relay,
        emit,
        decision_client::TOOL_NAME,
        decision_client::TOOL_DESCRIPTION,
        decision_client::tool_schema(),
    );
}

fn register_app_tool(
    registry: &mut fritz_harness::tools::ToolSet,
    relay: &std::sync::Arc<ToolRelay>,
    emit: fn(Value),
    name: &'static str,
    description: &'static str,
    schema: Value,
) {
    use fritz_harness::message::ToolName;
    use fritz_harness::tools::{DynamicTool, ToolExecutionError, ToolOutput};

    let relay = relay.clone();
    let timeout = if name == crate::decision_client::TOOL_NAME {
        crate::decision_client::TOOL_RELAY_TIMEOUT
    } else {
        Duration::from_secs(15)
    };
    registry.add_dynamic_tool(DynamicTool::new(
        ToolName::new(name).expect("Fritz tool names are nonempty"),
        description,
        schema,
        move |args: Value| {
            let relay = relay.clone();
            Box::pin(async move {
                let result = relay
                    .request(
                        json!({"type":"host_tool_call","name":name,"details":args.to_string()}),
                        timeout,
                        emit,
                    )
                    .await
                    .unwrap_or_else(|error| json!({"error":error.to_string()}));
                let output = ToolOutput::json(result.clone());
                if let Some(error) = result["error"].as_str() {
                    return Err(
                        ToolExecutionError::other(error.to_owned()).with_model_output(output)
                    );
                }
                Ok(output)
            })
        },
    ));
}
