//! The agent supervises local model workers that serve independent chat turns.
use super::{chat_input, harness_executable, memory::Sample, read_line, resolve_host_tool};
use crate::{config, decision_client::DecisionSessions, harness, provider::ChatRequest};
use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::HashMap,
    process::Stdio,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt, BufReader},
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
    host: Option<Arc<harness::ToolRelay>>,
    output: mpsc::UnboundedSender<Result<Value>>,
}

async fn read_turn_events(
    stdout: &mut (impl AsyncBufRead + Unpin),
    stdin: &mut (impl AsyncWrite + Unpin),
    host: Option<&harness::ToolRelay>,
    decision_model: Option<&str>,
    decisions: &DecisionSessions,
    output: &mpsc::UnboundedSender<Result<Value>>,
) -> Result<Option<Result<()>>> {
    let mut terminal = None;
    let mut cancelled = false;
    let mut cancel_deadline = None;

    loop {
        let read = read_line(stdout, 1_000_000);
        tokio::pin!(read);
        let line = if cancelled {
            tokio::time::timeout_at(
                cancel_deadline.expect("cancellation has a deadline"),
                &mut read,
            )
            .await
            .context("The local chat harness did not acknowledge cancellation.")??
        } else {
            tokio::select! {
                biased;
                line = &mut read => line?,
                _ = output.closed() => {
                    stdin.write_all(b"\n").await?;
                    cancelled = true;
                    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
                    cancel_deadline = Some(deadline);
                    tokio::time::timeout_at(deadline, &mut read)
                        .await
                        .context("The local chat harness did not acknowledge cancellation.")??
                }
            }
        };
        let Some(line) = line else {
            return Ok(terminal);
        };
        let event: Value = serde_json::from_str(&line).context("Invalid local harness event.")?;
        match event["type"].as_str() {
            Some("result") => {
                terminal = Some(Ok(()));
                break;
            }
            Some("error") => {
                terminal = Some(Err(anyhow::anyhow!(
                    event["message"]
                        .as_str()
                        .unwrap_or("The local chat harness failed.")
                        .to_owned()
                )));
                break;
            }
            Some("cancelled") => {
                terminal = Some(Err(anyhow::anyhow!("The local chat was cancelled.")));
                break;
            }
            Some("host_tool_call") => {
                if cancelled {
                    continue;
                }
                let id = event["toolCallId"]
                    .as_str()
                    .context("Missing local host tool call ID.")?
                    .to_owned();
                let result = tokio::select! {
                    biased;
                    _ = output.closed() => {
                        stdin.write_all(b"\n").await?;
                        cancelled = true;
                        cancel_deadline = Some(tokio::time::Instant::now() + Duration::from_secs(3));
                        continue;
                    }
                    result = resolve_host_tool(event, host, decision_model, decisions, |event| {
                        let _ = output.send(Ok(event));
                    }) => result,
                };
                if output.is_closed() {
                    stdin.write_all(b"\n").await?;
                    cancelled = true;
                    cancel_deadline = Some(tokio::time::Instant::now() + Duration::from_secs(3));
                    continue;
                }
                let mut bytes = serde_json::to_vec(
                    &serde_json::json!({"type":"host_tool_result","toolCallId":id,"result":result}),
                )?;
                bytes.push(b'\n');
                stdin.write_all(&bytes).await?;
            }
            Some(
                "delta" | "usage" | "activity" | "model_loading" | "tool_start" | "tool_end"
                | "context_compacted" | "context_usage" | "model_wait",
            ) => {
                let _ = output.send(Ok(event));
            }
            _ => bail!("Unexpected local harness event."),
        }
    }
    Ok(terminal)
}

#[doc(hidden)]
#[derive(Default)]
pub struct LocalSessions {
    sessions: Mutex<HashMap<String, mpsc::Sender<Turn>>>,
    pub decisions: DecisionSessions,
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
    pub async fn start(
        &self,
        id: &str,
        start: LocalStart,
        mut stop: tokio::sync::oneshot::Receiver<()>,
        emit: impl Fn(Value),
    ) -> Result<bool> {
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
            emit(ready);

            loop {
                let turn = tokio::select! {
                    turn = turns.recv() => turn.context("The local chat session closed.")?,
                    _ = stdout.fill_buf() => bail!("The local chat harness disconnected."),
                };
                if turn.output.is_closed() {
                    continue;
                }
                let mut bytes = serde_json::to_vec(&turn.input)?;
                bytes.push(b'\n');
                stdin.write_all(&bytes).await?;
                let terminal = read_turn_events(
                    &mut stdout,
                    &mut stdin,
                    turn.host.as_deref(),
                    turn.input.options.decision_tool_model.as_deref(),
                    &self.decisions,
                    &turn.output,
                )
                .await?;
                let result =
                    terminal.context("The local chat harness disconnected during inference.")?;
                let _ = turn
                    .output
                    .send(result.map(|()| serde_json::json!({"type":"result"})));
            }
        };
        let result = tokio::select! {
            biased;
            _ = &mut stop => Ok(true),
            error = Sample::watch(Some(sample)) => Err(error),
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
        options: harness::ChatOptions,
        host: Option<Arc<harness::ToolRelay>>,
        emit: impl Fn(Value),
    ) -> Result<()> {
        let input = chat_input(request, options)?;
        ensure!(
            input.input.connection.provider == config::ProviderKind::Fritz,
            "Choose a Fritz local model."
        );
        let sender = self
            .sessions
            .lock()
            .unwrap()
            .get(id)
            .cloned()
            .context("Start the selected local model before sending.")?;
        let (output, mut events) = mpsc::unbounded_channel();
        sender
            .send(Turn {
                input,
                host,
                output,
            })
            .await
            .context("The local chat stopped before the turn could start.")?;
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
