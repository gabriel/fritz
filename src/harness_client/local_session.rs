//! The agent supervises local model workers that serve independent chat turns.
use super::{
    chat_input, harness_executable,
    memory::{MemoryStop, Pressure},
    read_line, resolve_host_tool,
};
use crate::{config, decision_client::DecisionSessions, harness, provider::ChatRequest};
use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::HashMap,
    ffi::CString,
    fmt, io,
    os::unix::fs::PermissionsExt,
    os::unix::process::ExitStatusExt,
    process::{ExitStatus, Stdio},
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    io::{AsyncBufRead, AsyncBufReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    sync::{mpsc, watch},
};

#[doc(hidden)]
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalStart {
    pub connection_id: Option<String>,
    pub model: String,
    #[serde(default)]
    pub share_local_api: bool,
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

#[derive(Debug)]
enum WorkerFailure {
    Disconnected(&'static str),
    Reported(String),
}

impl fmt::Display for WorkerFailure {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Disconnected(message) => formatter.write_str(message),
            Self::Reported(message) => formatter.write_str(message),
        }
    }
}

impl std::error::Error for WorkerFailure {}

fn log_failure(error: &anyhow::Error, worker_pid: Option<u32>) {
    // Worker-provided text can contain private file paths or request data.
    let reason = match error.downcast_ref::<WorkerFailure>() {
        Some(WorkerFailure::Reported(_)) => {
            "The worker reported an error; see the chat banner.".to_owned()
        }
        _ => error.to_string(),
    };
    let worker = worker_pid.map_or_else(String::new, |pid| format!(" (worker {pid})"));
    if let Ok(message) = CString::new(format!("Fritz local chat{worker}: {reason}")) {
        // SAFETY: The format string and its single C string argument are valid for the call.
        unsafe { libc::syslog(libc::LOG_ERR, c"%s".as_ptr(), message.as_ptr()) };
    }
}

fn describe_exit(status: ExitStatus) -> String {
    if let Some(signal) = status.signal() {
        format!("signal {signal}")
    } else {
        format!(
            "exit code {}",
            status.code().expect("Unix exit status without a signal")
        )
    }
}

async fn write_worker(stdin: &mut (impl AsyncWrite + Unpin), bytes: &[u8]) -> Result<()> {
    match stdin.write_all(bytes).await {
        Err(error) if error.kind() == io::ErrorKind::BrokenPipe => {
            Err(WorkerFailure::Disconnected(
                "The local chat worker disconnected while Fritz was sending it a request.",
            )
            .into())
        }
        result => result.context("Fritz could not write to the local chat worker."),
    }
}

async fn read_turn_events(
    stdout: &mut (impl AsyncBufRead + Unpin),
    stdin: &mut (impl AsyncWrite + Unpin),
    host: Option<&harness::ToolRelay>,
    options: &harness::ChatOptions,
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
                    write_worker(stdin, b"\n").await?;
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
                let message = event["message"]
                    .as_str()
                    .unwrap_or("The local chat harness failed.")
                    .to_owned();
                terminal = Some(Err(WorkerFailure::Reported(message).into()));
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
                        write_worker(stdin, b"\n").await?;
                        cancelled = true;
                        cancel_deadline = Some(tokio::time::Instant::now() + Duration::from_secs(3));
                        continue;
                    }
                    result = resolve_host_tool(event, host, options, decisions, |event| {
                        let _ = output.send(Ok(event));
                    }) => result,
                };
                if output.is_closed() {
                    write_worker(stdin, b"\n").await?;
                    cancelled = true;
                    cancel_deadline = Some(tokio::time::Instant::now() + Duration::from_secs(3));
                    continue;
                }
                let mut bytes = serde_json::to_vec(
                    &serde_json::json!({"type":"host_tool_result","toolCallId":id,"result":result}),
                )?;
                bytes.push(b'\n');
                write_worker(stdin, &bytes).await?;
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
    sessions: Mutex<HashMap<String, Session>>,
    pub decisions: DecisionSessions,
}

#[derive(Clone)]
struct Session {
    turns: mpsc::Sender<Turn>,
    termination: watch::Receiver<Option<EndReason>>,
}

#[derive(Clone)]
enum EndReason {
    Pressure(MemoryStop),
    Other(String),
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
        if let Some(id) = &start.connection_id {
            let connection = config::find(Some(id))?;
            ensure!(
                connection.provider == config::ProviderKind::Fritz,
                "Choose a Fritz local model."
            );
        } else {
            ensure!(start.share_local_api, "Choose a Fritz local model.");
        }
        Pressure::read()
            .and_then(|pressure| pressure.ensure_start())
            .inspect_err(|error| log_failure(error, None))?;
        let executable = harness_executable().inspect_err(|error| log_failure(error, None))?;
        // The private directory stays owned by the supervisor, including if the worker crashes.
        let socket_directory = start
            .share_local_api
            .then(|| {
                tempfile::Builder::new()
                    .permissions(std::fs::Permissions::from_mode(0o700))
                    .tempdir()
            })
            .transpose()?;
        let api_socket = socket_directory
            .as_ref()
            .map(|directory| directory.path().join("inference"));
        let mut command = tokio::process::Command::new(executable);
        command.arg("local-session");
        if let Some(socket) = &api_socket {
            command.arg("--api-socket").arg(socket);
        }
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .context("Could not start the local chat worker.")
            .inspect_err(|error| log_failure(error, None))?;
        let worker_pid = child.id();
        let mut stdin = child.stdin.take().unwrap();
        let mut stdout = BufReader::new(child.stdout.take().unwrap());

        // EOF cancels native work and folder actions. Bound cleanup even when the
        // agent cancels this start request and drops the session supervisor.
        let (lifetime, dropped) = tokio::sync::oneshot::channel::<()>();
        let mut reaper = tokio::spawn(async move {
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
        let (terminated, termination) = watch::channel(None);
        let mut registration = None;
        let work = async {
            let mut bytes = serde_json::to_vec(&start)?;
            bytes.push(b'\n');
            write_worker(&mut stdin, &bytes).await?;
            let mut ready = loop {
                let line =
                    read_line(&mut stdout, 1_000_000)
                        .await?
                        .ok_or(WorkerFailure::Disconnected(
                            "The local chat worker disconnected during startup.",
                        ))?;
                let event: Value =
                    serde_json::from_str(&line).context("Invalid local chat startup event.")?;
                match event["type"].as_str() {
                    Some("error") => {
                        let message = event["message"]
                            .as_str()
                            .unwrap_or("Could not start the local model.");
                        return Err(WorkerFailure::Reported(message.to_owned()).into());
                    }
                    Some("activity") if event["contextTokens"].is_u64() => break event,
                    Some("model_loading") => emit(event),
                    _ => bail!("Unexpected local chat startup event."),
                }
            };
            if let Some(socket) = &api_socket {
                ready["localApiSocket"] = serde_json::json!(socket);
            }
            let (sender, mut turns) = mpsc::channel(1);
            self.sessions.lock().unwrap().insert(
                id.to_owned(),
                Session {
                    turns: sender,
                    termination,
                },
            );
            registration = Some(Registration { sessions: self, id });
            emit(ready);

            loop {
                let turn = tokio::select! {
                    turn = turns.recv() => turn.context("The local chat session closed.")?,
                    output = stdout.fill_buf() => {
                        if output?.is_empty() {
                            return Err(WorkerFailure::Disconnected(
                                "The local chat worker disconnected while idle.",
                            ).into());
                        }
                        bail!("The local chat worker sent unexpected output while idle.");
                    }
                };
                if turn.output.is_closed() {
                    continue;
                }
                let mut bytes = serde_json::to_vec(&turn.input)?;
                bytes.push(b'\n');
                write_worker(&mut stdin, &bytes).await?;
                let terminal = read_turn_events(
                    &mut stdout,
                    &mut stdin,
                    turn.host.as_deref(),
                    &turn.input.options,
                    &self.decisions,
                    &turn.output,
                )
                .await?;
                let result = terminal.ok_or(WorkerFailure::Disconnected(
                    "The local chat worker disconnected while generating the reply.",
                ))?;
                if let Err(error) = &result
                    && error.is::<WorkerFailure>()
                {
                    log_failure(error, worker_pid);
                }
                let _ = turn
                    .output
                    .send(result.map(|()| serde_json::json!({"type":"result"})));
            }
        };
        let mut result = tokio::select! {
            biased;
            _ = &mut stop => Ok(true),
            error = Pressure::watch() => Err(error),
            result = work => result,
        };
        // On pipe closure, give a worker that is already exiting time to report its
        // status. Cleanup can itself stop the worker, so inspect the status first.
        let exit = if matches!(
            result
                .as_ref()
                .err()
                .and_then(|error| error.downcast_ref::<WorkerFailure>()),
            Some(WorkerFailure::Disconnected(_))
        ) {
            tokio::time::timeout(Duration::from_millis(250), &mut reaper)
                .await
                .ok()
        } else {
            None
        };
        if let Some(Ok(Ok(status))) = &exit
            && let Err(error) = &result
        {
            result = Err(anyhow::anyhow!("{error} ({})", describe_exit(*status)));
        }

        // A turn can lose its event sender before the supervisor gets here.
        // Publish the cause for active and queued turns before unregistering.
        let reason = match &result {
            Ok(_) => EndReason::Other("The local model was stopped.".to_owned()),
            Err(error) => {
                log_failure(error, worker_pid);
                match error.downcast_ref::<MemoryStop>() {
                    Some(stop) => EndReason::Pressure(*stop),
                    None => EndReason::Other(error.to_string()),
                }
            }
        };
        terminated.send_replace(Some(reason));
        drop(registration);
        drop(stdin);
        drop(lifetime);
        let cleanup = match exit {
            Some(status) => status,
            None => reaper.await,
        };
        if let Err(error) = cleanup
            .context("Could not join the local chat worker cleanup.")
            .and_then(|status| status.context("Could not reap the local chat worker."))
        {
            log_failure(&error, worker_pid);
            result?;
            return Err(error);
        }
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
        Pressure::read()?.ensure_start()?;
        let input = chat_input(request, options)?;
        ensure!(
            input.input.connection.provider == config::ProviderKind::Fritz,
            "Choose a Fritz local model."
        );
        let mut session = self
            .sessions
            .lock()
            .unwrap()
            .get(id)
            .cloned()
            .context("Start the selected local model before sending.")?;
        let (output, mut events) = mpsc::unbounded_channel();
        if session
            .turns
            .send(Turn {
                input,
                host,
                output,
            })
            .await
            .is_ok()
        {
            while let Some(event) = events.recv().await {
                let event = event?;
                if event["type"] == "result" {
                    return Ok(());
                }
                emit(event);
            }
        }
        let reason = session.termination.wait_for(Option::is_some).await
            .context("The local chat supervisor ended without reporting a reason. Restart the model and try again.")?;
        match reason.as_ref().expect("the session published a reason") {
            EndReason::Pressure(stop) => Err((*stop).into()),
            EndReason::Other(message) => bail!("{message}"),
        }
    }
}
