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
