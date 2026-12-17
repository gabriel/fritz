//! Own the agent's single local-decision slot independently of local chat.
use super::{decision_executable, evaluate_in_slot};
use crate::{
    decision::{DecisionRequest, DecisionResponse, HarnessInput, local::ModelStore},
    harness_client::read_line,
};
use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use std::{
    process::Stdio,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    sync::{OwnedMutexGuard, mpsc, oneshot, watch},
};

#[doc(hidden)]
#[derive(Default)]
pub struct DecisionSessions {
    slot: Arc<tokio::sync::Mutex<()>>,
    active: Mutex<Option<Active>>,
    evaluating: watch::Sender<Option<String>>,
}

pub(super) struct LocalActivity(watch::Sender<Option<String>>);

impl Drop for LocalActivity {
    fn drop(&mut self) {
        self.0.send_replace(None);
    }
}

#[derive(Clone)]
struct Active {
    model: String,
    jobs: mpsc::Sender<Evaluation>,
}

struct Evaluation {
    request: DecisionRequest,
    reply: oneshot::Sender<Result<DecisionResponse>>,
}

struct Registration<'a>(&'a DecisionSessions);

impl Drop for Registration<'_> {
    fn drop(&mut self) {
        self.0.active.lock().unwrap().take();
    }
}

impl DecisionSessions {
    pub fn watch_local(&self) -> watch::Receiver<Option<String>> {
        self.evaluating.subscribe()
    }

    fn begin_evaluation(&self, model: &str) -> LocalActivity {
        self.evaluating.send_replace(Some(model.to_owned()));
        LocalActivity(self.evaluating.clone())
    }

    pub(super) fn running_model(&self) -> Option<String> {
        self.active
            .lock()
            .unwrap()
            .as_ref()
            .map(|active| active.model.clone())
    }

    fn acquire(&self) -> Result<OwnedMutexGuard<()>> {
        Arc::clone(&self.slot).try_lock_owned().context(
            "Another local decision model is starting, running, or stopping. Stop it or wait for the current judgment to finish.",
        )
    }

    pub async fn evaluate_local(
        &self,
        input: HarnessInput,
        use_resident: bool,
    ) -> Result<DecisionResponse> {
        input.validate()?;
        let active = self.active.lock().unwrap().clone();
        if use_resident && let Some(active) = active {
            ensure!(
                active.model == input.request.model,
                "Stop the running local decision model or choose it in Settings → Orchestration before using another local decision model."
            );
            let (reply, result) = oneshot::channel();
            active
                .jobs
                .try_send(Evaluation {
                    request: input.request,
                    reply,
                })
                .map_err(|_| {
                    anyhow::anyhow!(
                        "The local decision model is busy or stopping. Try again when it is ready."
                    )
                })?;
            return result
                .await
                .context("The local decision model stopped before answering.")?;
        }
        let slot = self.acquire()?;
        let activity = self.begin_evaluation(&input.request.model);
        evaluate_in_slot(&decision_executable()?, input, Some((activity, slot))).await
    }

    pub async fn start(
        &self,
        id: &str,
        model: String,
        mut stop: oneshot::Receiver<()>,
        emit: impl Fn(Value),
    ) -> Result<bool> {
        let _slot = self.acquire()?;
        let store = ModelStore::configured()?;
        let mut child = tokio::process::Command::new(decision_executable()?)
            .args(["resident", "--managed"])
            .kill_on_drop(true)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .context("Could not start the local decision harness.")?;
        let mut stdin = child.stdin.take().unwrap();
        let mut stdout = BufReader::new(child.stdout.take().unwrap());
        let process_id = child.id();

        let run = async {
            let mut message = serde_json::to_vec(&json!({
                "type":"open", "version":1, "id":id, "model":model, "modelStore":store.configuration(),
            }))?;
            message.push(b'\n');
            stdin.write_all(&message).await?;
            let opened = read_event(&mut stdout).await?;
            check_error(&opened)?;
            ensure!(
                opened["type"] == "opened"
                    && opened["version"] == 1
                    && opened["id"] == id
                    && opened["sessionId"] == id
                    && opened["generation"] == 0
                    && opened["loaded"] == true,
                "Invalid local decision startup response."
            );
            let (jobs, mut queue) = mpsc::channel::<Evaluation>(1);
            *self.active.lock().unwrap() = Some(Active { model, jobs });
            let _registration = Registration(self);
            emit(json!({"type":"decision_ready","processId":process_id}));
            let mut generation = 0_u64;
            loop {
                let mut job = tokio::select! {
                    job = queue.recv() => job.context("The local decision queue closed.")?,
                    _ = stdout.fill_buf() => bail!("The local decision harness disconnected."),
                };
                if job.reply.is_closed() {
                    continue;
                }
                let _activity = self.begin_evaluation(&job.request.model);
                generation += 1;
                let job_id = generation.to_string();
                let result = tokio::select! {
                    biased;
                    _ = job.reply.closed() => return Ok(true),
                    result = async {
                        let mut message = serde_json::to_vec(&json!({
                            "type":"evaluate", "version":1, "id":job_id, "generation":generation,
                            "request":job.request,
                        }))?;
                        message.push(b'\n');
                        stdin.write_all(&message).await?;
                        let event = read_event(&mut stdout).await?;
                        check_error(&event)?;
                        ensure!(
                            event["type"] == "result" && event["version"] == 1 && event["id"] == job_id
                                && event["sessionId"] == id && event["generation"] == generation,
                            "Invalid resident decision result."
                        );
                        let response: DecisionResponse = serde_json::from_value(event["result"].clone())?;
                        response.validate_for(&job.request)?;
                        Ok::<_, anyhow::Error>(response)
                    } => result,
                };
                match result {
                    Ok(response) => {
                        let _ = job.reply.send(Ok(response));
                    }
                    Err(error) => {
                        let _ = job.reply.send(Err(anyhow::anyhow!("{error}")));
                        return Err(error);
                    }
                }
            }
        };
        // The slot stays occupied until the previous child's weights have been released.
        let outcome = tokio::select! {
            biased;
            _ = &mut stop => Ok(true),
            result = run => result,
        };
        drop(stdin);
        match tokio::time::timeout(Duration::from_secs(3), child.wait()).await {
            Ok(status) => {
                status?;
            }
            Err(_) => {
                child.kill().await?;
            }
        }
        outcome
    }
}

async fn read_event(reader: &mut (impl tokio::io::AsyncBufRead + Unpin)) -> Result<Value> {
    let line = read_line(reader, 2_000_000)
        .await?
        .context("The local decision harness disconnected.")?;
    serde_json::from_str(&line).context("Invalid local decision harness event.")
}

fn check_error(event: &Value) -> Result<()> {
    if event["type"] == "error" {
        bail!(
            "{}",
            event["message"]
                .as_str()
                .unwrap_or("The local decision harness failed.")
        );
    }
    Ok(())
}
