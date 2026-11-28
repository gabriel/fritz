//! The agent owns explicitly started, thread-scoped local chat processes.
use super::{chat_input, harness_executable, memory::Sample, read_events, read_line};
use crate::{config, harness, provider::ChatRequest};
use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::HashMap,
    process::Stdio,
    sync::{
        Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    sync::mpsc,
};

#[doc(hidden)]
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalStart {
    pub connection_id: String,
    pub model: String,
    #[serde(default)]
    pub context: harness::ContextSettings,
    #[serde(default, rename = "quantizeKVCache")]
    pub quantize_kv_cache: bool,
}

struct Turn {
    input: harness::ContextInput,
    output: mpsc::UnboundedSender<Result<Value>>,
}

#[doc(hidden)]
#[derive(Default)]
pub struct LocalSessions {
    sessions: Mutex<HashMap<String, mpsc::Sender<Turn>>>,
}

struct Registration<'a> {
    sessions: &'a LocalSessions,
    id: &'a str,
}

impl Drop for Registration<'_> {
    fn drop(&mut self) {
        self.sessions.sessions.lock().unwrap().remove(self.id);
    }
}

impl LocalSessions {
    pub async fn start(&self, id: &str, start: LocalStart, emit: impl Fn(Value)) -> Result<()> {
        let connection = config::find(Some(&start.connection_id))?;
        ensure!(
            connection.provider == config::ProviderKind::Fritz,
            "Choose a Fritz local model."
        );
        let sample = Sample::read()?;
        sample.ensure_start()?;
        let mut child = tokio::process::Command::new(harness_executable()?)
            .arg("local-session")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .context("Could not start the local chat harness.")?;
        let mut stdin = child.stdin.take().unwrap();
        let mut stdout = BufReader::new(child.stdout.take().unwrap());

        // EOF cancels native work and folder actions. Bound cleanup even when the
        // agent cancels this start request and drops the session supervisor.
        let (lifetime, dropped) = tokio::sync::oneshot::channel::<()>();
        let reaper = tokio::spawn(async move {
            tokio::select! {
                status = child.wait() => status,
                _ = dropped => match tokio::time::timeout(Duration::from_secs(3), child.wait()).await {
                    Ok(status) => status,
                    Err(_) => {
                        child.kill().await?;
                        child.wait().await
                    }
                }
            }
        });
        let starting = AtomicBool::new(true);
        let work = async {
            let mut bytes = serde_json::to_vec(&start)?;
            bytes.push(b'\n');
            stdin.write_all(&bytes).await?;
            let ready = loop {
                let line = read_line(&mut stdout, 1_000_000)
                    .await?
                    .context("The local chat harness disconnected during startup.")?;
                let event: Value = serde_json::from_str(&line)?;
                match event["type"].as_str() {
                    Some("error") => bail!(
                        "{}",
                        event["message"]
                            .as_str()
                            .unwrap_or("Could not start the local model.")
                    ),
                    Some("activity") if event["contextTokens"].is_u64() => break event,
                    Some("model_loading") => emit(event),
                    _ => bail!("Unexpected local chat startup event."),
                }
            };
            let (sender, mut turns) = mpsc::channel(1);
            self.sessions.lock().unwrap().insert(id.to_owned(), sender);
            let _registration = Registration { sessions: self, id };
            starting.store(false, Ordering::Relaxed);
            emit(ready);

            loop {
                let turn = tokio::select! {
                    turn = turns.recv() => turn.context("The local chat session closed.")?,
                    _ = stdout.fill_buf() => bail!("The local chat harness disconnected."),
                };
                let exchange = async {
                    let mut bytes = serde_json::to_vec(&turn.input)?;
                    bytes.push(b'\n');
                    stdin.write_all(&bytes).await?;
                    read_events(&mut stdout, |event| {
                        let _ = turn.output.send(Ok(event));
                    })
                    .await?
                    .context("The local chat harness disconnected during inference.")
                };
                let result = tokio::select! {
                    result = exchange => result?,
                    _ = turn.output.closed() => return Ok(()),
                };
                let _ = turn
                    .output
                    .send(result.map(|()| serde_json::json!({"type":"result"})));
            }
        };
        let result = tokio::select! {
            biased;
            error = Sample::watch(Some(sample), &starting) => Err(error),
            result = work => result,
        };
        drop(stdin);
        drop(lifetime);
        reaper.await??;
        result
    }

    pub async fn send(
        &self,
        id: &str,
        request: ChatRequest,
        context: Option<harness::ContextSettings>,
        emit: impl Fn(Value),
    ) -> Result<()> {
        let input = chat_input(request, context)?;
        let sender = self
            .sessions
            .lock()
            .unwrap()
            .get(id)
            .cloned()
            .context("Start the selected local model before sending.")?;
        let (output, mut events) = mpsc::unbounded_channel();
        sender
            .try_send(Turn { input, output })
            .context("The local chat is busy or stopped.")?;
        while let Some(event) = events.recv().await {
            let event = event?;
            if event["type"] == "result" {
                return Ok(());
            }
            emit(event);
        }
        bail!("The local chat stopped before completing the response.")
    }
}
