//! Loopback-only Ollama text API, with private-pipe app supervision.
use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    io::Write,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Instant,
};
use subtle::ConstantTimeEq;
use tokio::{
    io::{AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream, UnixListener, UnixStream},
    sync::Mutex,
};

const MAX_REQUEST: usize = 128 * 1024;
const MAX_OUTPUT: usize = 2 * 1024 * 1024;
const REMOTE_PORT: u16 = 11436;
const REMOTE_CONNECTIONS: usize = 8;
type TokenDigest = [u8; 32];

fn token_digest(token: &str) -> TokenDigest {
    Sha256::digest(token.as_bytes()).into()
}
static BUSY: AtomicBool = AtomicBool::new(false);

struct Permit;
impl Permit {
    fn acquire() -> Option<Self> {
        BUSY.compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .ok()
            .map(|_| Self)
    }
}
impl Drop for Permit {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::Release);
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Message {
    role: String,
    content: String,
}

#[derive(Deserialize, Serialize)]
struct InferenceRequest {
    model: String,
    messages: Vec<(String, String)>,
    chat: bool,
    stream: bool,
    json_format: bool,
    context_size: usize,
    output_limit: usize,
}

fn parse_request(path: &str, body: &[u8]) -> Result<InferenceRequest, String> {
    let value: Value = serde_json::from_slice(body).map_err(|_| "Invalid JSON request")?;
    let model = value["model"]
        .as_str()
        .filter(|s| !s.is_empty() && s.len() <= 128)
        .ok_or("model is required")?
        .to_owned();
    if !value["stream"].is_null() && !value["stream"].is_boolean() {
        return Err("stream must be a boolean".into());
    }
    if !value["tools"].is_null() && value["tools"] != json!([]) {
        return Err("Tool calls are not supported".into());
    }
    if !value["think"].is_null() && value["think"] != false {
        return Err("Thinking is not supported".into());
    }
    for field in ["keep_alive", "images", "suffix", "context", "template"] {
        if !value[field].is_null() {
            return Err(format!("{field} is not supported"));
        }
    }
    let json_format = match value["format"].as_str() {
        None if value["format"].is_null() => false,
        Some("json") => true,
        _ => return Err("Only format: json is supported".into()),
    };
    let options = &value["options"];
    if !options.is_null() && !options.is_object() {
        return Err("options must be an object".into());
    }
    if let Some(fields) = options.as_object()
        && fields
            .keys()
            .any(|s| !matches!(s.as_str(), "num_ctx" | "num_predict" | "temperature"))
    {
        return Err("Only num_ctx, num_predict, and temperature: 0 are supported".into());
    }
    if !options["temperature"].is_null() && options["temperature"].as_f64() != Some(0.0) {
        return Err("Only temperature: 0 is supported".into());
    }
    let context_size = bounded_option(options, "num_ctx", 8192, 256, 8192)?;
    let output_limit = bounded_option(options, "num_predict", 2048, 1, 2048)?;
    let chat = path == "/api/chat";
    if value["raw"] == true {
        return Err("raw prompts are not supported".into());
    }
    let messages = if chat {
        let messages: Vec<Message> = serde_json::from_value(value["messages"].clone())
            .map_err(|_| "messages must be an array of text messages")?;
        if messages.is_empty()
            || messages
                .iter()
                .any(|message| !matches!(message.role.as_str(), "system" | "user" | "assistant"))
        {
            return Err("Only system, user, and assistant text messages are supported".into());
        }
        messages
            .into_iter()
            .map(|message| (message.role, message.content))
            .collect()
    } else {
        let input = value["prompt"].as_str().ok_or("prompt is required")?;
        if !value["raw"].is_null() && !value["raw"].is_boolean() {
            return Err("raw must be a boolean".into());
        }
        if !value["system"].is_null() && !value["system"].is_string() {
            return Err("system must be text".into());
        }
        vec![
            (
                "system".into(),
                value["system"]
                    .as_str()
                    .unwrap_or("You are a helpful assistant.")
                    .into(),
            ),
            ("user".into(), input.into()),
        ]
    };
    if messages
        .iter()
        .map(|(_, content): &(String, String)| content.len())
        .sum::<usize>()
        > MAX_REQUEST
    {
        return Err("Prompt exceeds 128 KiB".into());
    }
    Ok(InferenceRequest {
        model,
        messages,
        chat,
        stream: value["stream"].as_bool().unwrap_or(true),
        json_format,
        context_size,
        output_limit,
    })
}

fn bounded_option(
    options: &Value,
    key: &str,
    default: u64,
    min: u64,
    max: u64,
) -> Result<usize, String> {
    if options[key].is_null() {
        return Ok(default as usize);
    }
    match options[key].as_u64() {
        Some(value) if (min..=max).contains(&value) => Ok(value as usize),
        _ => Err(format!("{key} must be an integer from {min} to {max}")),
    }
}

#[derive(Deserialize)]
#[serde(
    tag = "action",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Control {
    Start {
        model_id: String,
    },
    Attach {
        model_id: String,
        socket: std::path::PathBuf,
    },
    Stop {
        model_id: String,
    },
    EnableRemote {
        token: String,
    },
    DisableRemote,
}

struct RemoteListener {
    listener: TcpListener,
    digest: TokenDigest,
}

impl RemoteListener {
    async fn bind(token: String) -> Result<Self> {
        anyhow::ensure!(
            token.len() == 64 && token.bytes().all(|byte| byte.is_ascii_hexdigit()),
            "Invalid remote model access key"
        );
        let listener = TcpListener::bind(("127.0.0.1", REMOTE_PORT))
            .await
            .with_context(|| format!("Could not listen on 127.0.0.1:{REMOTE_PORT}"))?;
        Ok(Self {
            listener,
            digest: token_digest(&token),
        })
    }
}

async fn accept_remote(
    remote: &Option<RemoteListener>,
) -> std::io::Result<(TcpStream, TokenDigest)> {
    let Some(remote) = remote else {
        return std::future::pending().await;
    };
    remote
        .listener
        .accept()
        .await
        .map(|(stream, _)| (stream, remote.digest))
}

struct ActiveRequest {
    model_id: String,
    abort: tokio::task::AbortHandle,
}

#[derive(Default)]
struct Managed {
    active: Mutex<Option<ActiveRequest>>,
    attached: Mutex<Option<(String, std::path::PathBuf)>>,
}

fn emit(value: Value) {
    println!("{value}");
    let _ = std::io::stdout().flush();
}

impl Managed {
    async fn run(
        self: Arc<Self>,
        mut stream: impl AsyncWrite + Unpin + Send + 'static,
        request: InferenceRequest,
        permit: Permit,
        store: super::models::ModelStore,
        mut remote_read: Option<tokio::net::tcp::OwnedReadHalf>,
    ) -> Result<()> {
        let remote = remote_read.is_some();
        let model_id = request.model.clone();
        // Register under the same lock Stop uses, so it cannot miss a new request.
        let mut active = self.active.lock().await;
        let mut work = AbortOnDrop(tokio::spawn({
            let owner = self.clone();
            async move {
                let _permit = permit;
                let attached = owner
                    .attached
                    .lock()
                    .await
                    .as_ref()
                    .filter(|(model_id, _)| *model_id == request.model)
                    .map(|(_, path)| path.clone());
                let source = if let Some(path) = attached {
                    match UnixStream::connect(path).await {
                        Ok(worker) => InferenceSource::Worker(worker),
                        Err(_) => {
                            return error(
                                &mut stream,
                                503,
                                "The Fritz model is no longer running.",
                            )
                            .await;
                        }
                    }
                } else if super::model_is_started(&request.model).await {
                    InferenceSource::Local {
                        store,
                        managed: true,
                    }
                } else {
                    return error(
                        &mut stream,
                        503,
                        "Start this model in Fritz before sending requests.",
                    )
                    .await;
                };
                infer(&mut stream, request, source, remote).await
            }
        }));
        *active = Some(ActiveRequest {
            model_id,
            abort: work.0.abort_handle(),
        });
        drop(active);
        let result = if let Some(read) = &mut remote_read {
            let mut byte = [0];
            tokio::select! {
                result = &mut work.0 => result,
                // The proxy closes its upstream connection when the phone stops.
                _ = read.read(&mut byte) => {
                    work.0.abort();
                    (&mut work.0).await
                }
            }
        } else {
            (&mut work.0).await
        };
        let mut active = self.active.lock().await;
        if active
            .as_ref()
            .is_some_and(|request| request.abort.id() == work.0.id())
        {
            *active = None;
        }
        match result {
            Ok(result) => result,
            Err(error) if error.is_cancelled() => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    async fn controls(
        self: Arc<Self>,
        storage: Arc<RuntimeStorage>,
        selected_model: Option<String>,
    ) -> Result<()> {
        let mut lines = BufReader::new(crate::harness_client::PrivateStdin::new()?);
        let mut jobs = tokio::task::JoinSet::new();
        let model_operation = Arc::new(Mutex::new(()));
        let mut remote = None;
        let mut remote_requests = tokio::task::JoinSet::new();
        loop {
            // Keep partial command bytes while completed jobs are reaped.
            let mut next_line = Box::pin(crate::harness_client::read_line(&mut lines, 8192));
            let line = loop {
                tokio::select! {
                    line = &mut next_line => break line?,
                    accepted = accept_remote(&remote), if remote_requests.len() < REMOTE_CONNECTIONS => {
                        match accepted {
                            Ok((stream, digest)) => {
                                let storage = storage.clone();
                                let owner = self.clone();
                                let selected_model = selected_model.clone();
                                remote_requests.spawn(async move {
                                    let _ = tokio::time::timeout(
                                        std::time::Duration::from_secs(330),
                                        handle(stream, selected_model.as_deref(), Some(owner), storage, Some(digest)),
                                    ).await;
                                });
                            }
                            Err(error) => {
                                remote = None;
                                remote_requests.shutdown().await;
                                emit(json!({"type":"remoteModels", "status":"failed", "error":error.to_string()}));
                            }
                        }
                    }
                    _ = remote_requests.join_next(), if !remote_requests.is_empty() => {},
                    joined = jobs.join_next(), if !jobs.is_empty() => {
                        if let Some(Err(error)) = joined {
                            return Err(error.into());
                        }
                    }
                }
            };
            drop(next_line);
            let Some(line) = line else {
                break;
            };
            let control: Control = serde_json::from_str(&line)
                .map_err(|_| anyhow::anyhow!("Invalid model service command"))?;
            match control {
                Control::Attach { model_id, socket } => {
                    let _operation = model_operation.lock().await;
                    if UnixStream::connect(&socket).await.is_ok() {
                        *self.attached.lock().await = Some((model_id.clone(), socket));
                        emit(json!({"type":"model", "modelId":model_id, "status":"running"}));
                    } else {
                        emit(
                            json!({"type":"model", "modelId":model_id, "status":"failed",
                            "error":"The Fritz model stopped before the Local API could attach."}),
                        );
                    }
                }
                Control::Start { model_id: id } => {
                    crate::live_catalog::refresh_if_changed();
                    let operation = model_operation.clone().lock_owned().await;
                    emit(json!({"type":"model", "modelId":id, "status":"starting"}));
                    let model_id = id;
                    let storage = storage.clone();
                    jobs.spawn(async move {
                        let _operation = operation;
                        let result = async {
                            let store = storage.models()?;
                            super::start_model_in(&model_id, &store, |fraction| {
                                emit(json!({"type":"model", "modelId":model_id, "status":"starting", "progress":fraction}));
                            }).await
                        }.await.map_err(|error| format!("{error:#}"));
                        match &result {
                            Ok(()) => emit(json!({"type":"model", "modelId":model_id, "status":"running"})),
                            Err(error) => emit(json!({"type":"model", "modelId":model_id, "status":"failed", "error":error})),
                        }
                    });
                }
                Control::Stop { model_id: id } => {
                    // Let a pending native load finish before acknowledging its unload.
                    let operation = model_operation.clone().lock_owned().await;
                    let owner = self.clone();
                    jobs.spawn(async move {
                        let _operation = operation;
                        let mut active = owner.active.lock().await;
                        if active
                            .as_ref()
                            .is_some_and(|request| request.model_id == id)
                            && let Some(request) = active.take()
                        {
                            request.abort.abort();
                        }
                        let mut attached = owner.attached.lock().await;
                        if attached
                            .as_ref()
                            .is_some_and(|(model_id, _)| model_id == &id)
                        {
                            *attached = None;
                        }
                        drop(attached);
                        super::stop_model(&id).await;
                        emit(json!({"type":"model", "modelId":id, "status":"stopped"}));
                    });
                }
                Control::EnableRemote { token } => {
                    drop(remote.take());
                    remote_requests.shutdown().await;
                    match RemoteListener::bind(token).await {
                        Ok(listener) => {
                            remote = Some(listener);
                            emit(json!({"type":"remoteModels", "status":"running",
                                "address":format!("http://127.0.0.1:{REMOTE_PORT}")}));
                        }
                        Err(error) => emit(
                            json!({"type":"remoteModels", "status":"failed", "error":format!("{error:#}")}),
                        ),
                    }
                }
                Control::DisableRemote => {
                    remote = None;
                    remote_requests.shutdown().await;
                    emit(json!({"type":"remoteModels", "status":"stopped"}));
                }
            }
        }
        remote_requests.shutdown().await;
        jobs.abort_all();
        while jobs.join_next().await.is_some() {}
        Ok(())
    }
}

struct RuntimeStorage {
    directory: std::path::PathBuf,
    locations: crate::config::ModelLocationStore,
}
impl RuntimeStorage {
    fn models(&self) -> Result<super::models::ModelStore> {
        Ok(super::models::ModelStore::new(&self.directory)
            .with_model_directories(self.locations.load()?))
    }
}

pub async fn serve(port: u16, model: Option<String>, managed: bool) -> Result<()> {
    serve_in(
        port,
        model,
        managed,
        crate::config::models_dir()?,
        crate::config::ModelLocationStore::new(crate::config::data_dir()),
    )
    .await
}

/// A host supplies both the default model directory and saved folder storage.
pub async fn serve_in(
    port: u16,
    model: Option<String>,
    managed: bool,
    directory: impl Into<std::path::PathBuf>,
    locations: crate::config::ModelLocationStore,
) -> Result<()> {
    let storage = Arc::new(RuntimeStorage {
        directory: directory.into(),
        locations,
    });
    if let Some(id) = &model {
        storage.models()?.installed_path(id).await?;
    }
    let listener = TcpListener::bind(("127.0.0.1", port))
        .await
        .with_context(|| format!("Could not bind the local model API on 127.0.0.1:{port}"))?;
    let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    let address = format!("http://{}", listener.local_addr()?);
    eprintln!("Fritz local model API listening on {address}");
    if managed {
        emit(json!({"type":"service", "address":address}));
    }
    let supervisor = managed.then(|| Arc::new(Managed::default()));
    let control_owner = supervisor.clone();
    let control_storage = storage.clone();
    let control_model = model.clone();
    let mut controls = Box::pin(async move {
        match control_owner {
            Some(owner) => owner.controls(control_storage, control_model).await,
            None => std::future::pending().await,
        }
    });
    let mut requests = tokio::task::JoinSet::new();
    let result = loop {
        tokio::select! {
            result = listener.accept() => {
                let (stream, _) = result?;
                let model = model.clone();
                let supervisor = supervisor.clone();
                let storage = storage.clone();
                requests.spawn(async move { let _ = tokio::time::timeout(std::time::Duration::from_secs(330), handle(stream, model.as_deref(), supervisor, storage, None)).await; });
            }
            result = &mut controls => break result,
            _ = requests.join_next(), if !requests.is_empty() => {},
            _ = tokio::signal::ctrl_c() => break Ok(()),
            _ = terminate.recv() => break Ok(()),
        }
    };
    drop(controls);
    requests.abort_all();
    while requests.join_next().await.is_some() {}
    super::shutdown().await;
    result
}

struct AbortOnDrop<T>(tokio::task::JoinHandle<T>);
impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

async fn read_request(
    stream: &mut TcpStream,
    remote: Option<TokenDigest>,
) -> Result<Option<(String, String, Vec<u8>)>> {
    let mut buffer = Vec::new();
    let header_end = loop {
        if buffer.len() > MAX_REQUEST + 8192 {
            bail!("Request too large");
        }
        if let Some(index) = buffer.windows(4).position(|window| window == b"\r\n\r\n") {
            break index + 4;
        }
        let mut chunk = [0; 4096];
        let count = stream.read(&mut chunk).await?;
        if count == 0 {
            bail!("Incomplete HTTP request");
        }
        buffer.extend_from_slice(&chunk[..count]);
    };
    if header_end > 8192 {
        bail!("HTTP headers too large");
    }
    let headers = std::str::from_utf8(&buffer[..header_end])?;
    let mut lines = headers.split("\r\n");
    let first = lines.next().context("Missing request line")?;
    let mut parts = first.split_whitespace();
    let method = parts.next().context("Missing method")?.to_owned();
    let path = parts.next().context("Missing path")?.to_owned();
    if parts.next() != Some("HTTP/1.1") {
        bail!("HTTP/1.1 is required");
    }
    let mut length = None;
    let mut authorization = None;
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            if name.eq_ignore_ascii_case("transfer-encoding") {
                bail!("Chunked requests are not supported");
            }
            if remote.is_some()
                && name.eq_ignore_ascii_case("authorization")
                && authorization.replace(value.trim()).is_some()
            {
                return Ok(None);
            }
            if name.eq_ignore_ascii_case("content-length") {
                if length.is_some() {
                    bail!("Duplicate content length");
                }
                length = Some(value.trim().parse::<usize>()?);
            }
        }
    }
    if let Some(digest) = remote {
        let key = authorization.and_then(|header| header.strip_prefix("Bearer "));
        if !key.is_some_and(|key| key.len() == 64 && bool::from(digest.ct_eq(&token_digest(key)))) {
            return Ok(None);
        }
    }
    let length = length.unwrap_or(0);
    if length > MAX_REQUEST {
        bail!("Request exceeds 128 KiB");
    }
    let mut body = buffer[header_end..].to_vec();
    if body.len() > length {
        bail!("Unexpected request data");
    }
    while body.len() < length {
        let mut chunk = vec![0; (length - body.len()).min(4096)];
        let count = stream.read(&mut chunk).await?;
        if count == 0 {
            bail!("Incomplete request body");
        }
        body.extend_from_slice(&chunk[..count]);
    }
    Ok(Some((method, path, body)))
}

async fn reply(stream: &mut (impl AsyncWrite + Unpin), status: u16, body: &Value) -> Result<()> {
    let bytes = serde_json::to_vec(body)?;
    let heading = match status {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Content Too Large",
        503 => "Service Unavailable",
        _ => "Internal Server Error",
    };
    stream.write_all(format!("HTTP/1.1 {status} {heading}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", bytes.len()).as_bytes()).await?;
    stream.write_all(&bytes).await?;
    Ok(())
}

async fn error(stream: &mut (impl AsyncWrite + Unpin), status: u16, message: &str) -> Result<()> {
    reply(stream, status, &json!({"error":message})).await
}

fn timestamp() -> String {
    chrono::Utc::now().to_rfc3339()
}

fn event(
    request: &InferenceRequest,
    content: &str,
    done: bool,
    usage: Option<(u64, u64, bool)>,
    duration: u128,
) -> Value {
    let mut value = json!({"model":request.model,"created_at":timestamp(),"done":done});
    if request.chat {
        value["message"] = json!({"role":"assistant","content":content});
    } else {
        value["response"] = json!(content);
    }
    if let Some((input, output, truncated)) = usage {
        value["done_reason"] = json!(if truncated { "length" } else { "stop" });
        value["total_duration"] = json!(duration);
        value["prompt_eval_count"] = json!(input);
        value["eval_count"] = json!(output);
    }
    value
}

async fn handle(
    mut stream: TcpStream,
    selected_model: Option<&str>,
    supervisor: Option<Arc<Managed>>,
    storage: Arc<RuntimeStorage>,
    credential: Option<TokenDigest>,
) -> Result<()> {
    let remote = credential.is_some();
    let request = if remote {
        tokio::time::timeout(
            std::time::Duration::from_secs(10),
            read_request(&mut stream, credential),
        )
        .await?
    } else {
        read_request(&mut stream, None).await
    };
    let (method, path, body) = match request {
        Ok(Some(request)) => request,
        Ok(None) => return error(&mut stream, 401, "Remote model access key required").await,
        Err(problem) => {
            error(&mut stream, 400, &problem.to_string()).await?;
            return Ok(());
        }
    };
    crate::live_catalog::refresh_if_changed();
    let route = match (remote, method.as_str(), path.as_str()) {
        (true, "GET", "/fritz/v1/models") => "/api/tags",
        (true, "POST", "/fritz/v1/chat/completions") => "/api/chat",
        (true, _, _) => return error(&mut stream, 404, "Unknown endpoint").await,
        (false, _, path) => path,
    };
    match (method.as_str(), route) {
        ("GET", "/api/tags") => {
            let inventory = storage.models()?.inventory().await?;
            let models = inventory["models"].as_array().into_iter().flatten()
                .filter(|model| model["installed"] == true && selected_model.is_none_or(|id| model["id"] == id))
                .filter_map(|model| {
                    let id = model["id"].as_str()?;
                    let pin = super::models::manifest(id).ok()?;
                    if remote {
                        return Some(json!({"id":id, "display_name":pin.name}));
                    }
                    Some(json!({"name":id,"model":id,"modified_at":timestamp(),"size":pin.size,
                        "digest":format!("sha256:{}",pin.sha256),"details":{"format":"gguf","family":pin.architecture,
                        "families":[pin.architecture],"parameter_size":pin.name,"quantization_level":pin.quantization.as_deref().unwrap_or("Q4_K_M")}}))
                }).collect::<Vec<_>>();
            let body = if remote {
                json!({"data":models})
            } else {
                json!({"models":models})
            };
            reply(&mut stream, 200, &body).await?;
        }
        ("POST", "/api/chat" | "/api/generate") => {
            let request = match parse_request(route, &body) {
                Ok(request) => request,
                Err(message) => {
                    error(&mut stream, 400, &message).await?;
                    return Ok(());
                }
            };
            if remote && !request.stream {
                return error(&mut stream, 400, "Remote chat requires streaming").await;
            }
            if selected_model.is_some_and(|id| id != request.model) {
                error(&mut stream, 404, "Model is not available on this listener").await?;
                return Ok(());
            }
            if super::models::manifest(&request.model).is_err()
                || storage
                    .models()?
                    .installed_path(&request.model)
                    .await
                    .is_err()
            {
                error(&mut stream, 404, "Model is not installed").await?;
                return Ok(());
            }
            let Some(_permit) = Permit::acquire() else {
                error(
                    &mut stream,
                    503,
                    "A Fritz local model is already generating",
                )
                .await?;
                return Ok(());
            };
            if let Some(supervisor) = supervisor {
                let store = storage.models()?;
                if remote {
                    let (read, write) = stream.into_split();
                    supervisor
                        .run(write, request, _permit, store, Some(read))
                        .await?;
                } else {
                    supervisor
                        .run(stream, request, _permit, store, None)
                        .await?;
                }
            } else {
                super::stop_other_models(&request.model).await;
                infer(
                    &mut stream,
                    request,
                    InferenceSource::Local {
                        store: storage.models()?,
                        managed: false,
                    },
                    false,
                )
                .await?;
            }
        }
        ("GET" | "POST", _) => error(&mut stream, 404, "Unknown endpoint").await?,
        _ => error(&mut stream, 405, "Method not allowed").await?,
    }
    Ok(())
}

async fn write_event(
    stream: &mut (impl AsyncWrite + Unpin),
    value: Value,
    remote: bool,
) -> Result<()> {
    let frame = if remote {
        format!("data: {value}\n\n")
    } else {
        format!("{value}\n")
    };
    stream.write_all(frame.as_bytes()).await?;
    Ok(())
}

enum InferenceSource {
    Local {
        store: super::models::ModelStore,
        managed: bool,
    },
    Worker(UnixStream),
}

#[derive(Serialize, Deserialize)]
enum WorkerEvent {
    Text(String),
    Usage((u64, u64, bool)),
    Error(String),
}

async fn read_worker_inference(
    mut worker: UnixStream,
    request: InferenceRequest,
    output: tokio::sync::mpsc::UnboundedSender<String>,
) -> Result<(u64, u64, bool)> {
    let mut line = serde_json::to_vec(&request)?;
    line.push(b'\n');
    worker.write_all(&line).await?;
    let mut worker = BufReader::new(worker);
    while let Some(line) = crate::harness_client::read_line(&mut worker, MAX_OUTPUT).await? {
        match serde_json::from_str(&line)? {
            WorkerEvent::Text(text) => output.send(text)?,
            WorkerEvent::Usage(usage) => return Ok(usage),
            WorkerEvent::Error(error) => bail!(error),
        }
    }
    bail!("The Fritz model stopped before it finished generating.")
}

async fn write_worker_event(
    stream: &mut (impl AsyncWrite + Unpin),
    event: WorkerEvent,
) -> Result<()> {
    let mut line = serde_json::to_vec(&event)?;
    line.push(b'\n');
    stream.write_all(&line).await?;
    Ok(())
}

async fn run_worker_inference(stream: UnixStream, engine: &super::inference::Engine) -> Result<()> {
    let (read, mut write) = stream.into_split();
    let mut read = BufReader::new(read);
    let line = crate::harness_client::read_line(&mut read, MAX_REQUEST * 6 + 8192)
        .await?
        .context("Missing Local API request.")?;
    let request: InferenceRequest = serde_json::from_str(&line)?;
    anyhow::ensure!(
        request.model == engine.model_id(),
        "The selected local model changed."
    );
    let (output, mut chunks) = tokio::sync::mpsc::unbounded_channel();
    let mut disconnected = [0];
    let work = super::generate_with_context_limit(
        engine,
        request.messages,
        request.json_format,
        request.output_limit,
        output,
        Some(request.context_size),
    );
    let writer = &mut write;
    let result = tokio::select! {
        result = async {
            let (usage, ()) = tokio::try_join!(work, async move {
                while let Some(text) = chunks.recv().await {
                    write_worker_event(writer, WorkerEvent::Text(text)).await?;
                }
                Ok::<_, anyhow::Error>(())
            })?;
            Ok::<_, anyhow::Error>(usage)
        } => result,
        _ = read.read(&mut disconnected) => return Ok(()),
    };
    write_worker_event(
        &mut write,
        match result {
            Ok(usage) => WorkerEvent::Usage(usage),
            Err(error) => WorkerEvent::Error(error.to_string()),
        },
    )
    .await
}

/// The app's supervised chat worker can also run text-only Local API inference.
#[doc(hidden)]
pub async fn serve_worker_inference(
    listener: Option<UnixListener>,
    engine: Arc<super::inference::Engine>,
) -> Result<()> {
    let Some(listener) = listener else {
        return std::future::pending().await;
    };
    loop {
        let (stream, _) = listener.accept().await?;
        let _ = run_worker_inference(stream, &engine).await;
    }
}

async fn infer(
    stream: &mut (impl AsyncWrite + Unpin),
    request: InferenceRequest,
    source: InferenceSource,
    remote: bool,
) -> Result<()> {
    let started = Instant::now();
    let (sender, mut receiver) = tokio::sync::mpsc::unbounded_channel();
    let invocation = InferenceRequest {
        messages: request.messages.clone(),
        model: request.model.clone(),
        ..request
    };
    let mut work = AbortOnDrop(tokio::spawn(async move {
        match source {
            InferenceSource::Worker(worker) => {
                read_worker_inference(worker, invocation, sender).await
            }
            InferenceSource::Local { store, managed } => {
                super::generate_for_api(
                    &store,
                    &invocation.model,
                    invocation.messages,
                    invocation.json_format,
                    invocation.context_size,
                    invocation.output_limit,
                    sender,
                    managed,
                )
                .await
            }
        }
    }));
    let mut content = String::new();
    if request.stream {
        let content_type = if remote {
            "text/event-stream"
        } else {
            "application/x-ndjson"
        };
        stream.write_all(format!("HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n").as_bytes()).await?;
    }
    while let Some(chunk) = receiver.recv().await {
        content.push_str(&chunk);
        if content.len() > MAX_OUTPUT {
            work.0.abort();
            bail!("Model output exceeded its limit");
        }
        if request.stream {
            let value = if remote {
                json!({"choices":[{"index":0,"delta":{"content":chunk}}]})
            } else {
                event(&request, &chunk, false, None, 0)
            };
            write_event(stream, value, remote).await?;
        }
    }
    match (&mut work.0).await? {
        Ok(usage) => {
            if request.json_format && serde_json::from_str::<Value>(&content).is_err() {
                if request.stream {
                    write_event(
                        stream,
                        json!({"error":"Local model returned invalid JSON"}),
                        remote,
                    )
                    .await?;
                } else {
                    error(stream, 500, "Local model returned invalid JSON").await?;
                }
                return Ok(());
            }
            if remote {
                let (input, output, truncated) = usage;
                write_event(stream, json!({
                    "choices":[{"index":0,"delta":{},"finish_reason":if truncated { "length" } else { "stop" }}],
                    "usage":{"prompt_tokens":input,"completion_tokens":output,"total_tokens":input+output}
                }), true).await?;
                stream.write_all(b"data: [DONE]\n\n").await?;
                return Ok(());
            }
            let final_event = event(
                &request,
                if request.stream { "" } else { &content },
                true,
                Some(usage),
                started.elapsed().as_nanos(),
            );
            if request.stream {
                stream
                    .write_all(format!("{final_event}\n").as_bytes())
                    .await?;
            } else {
                reply(stream, 200, &final_event).await?;
            }
        }
        Err(problem) => {
            if request.stream {
                let message = if remote {
                    "Local model could not finish generating".into()
                } else {
                    problem.to_string()
                };
                write_event(stream, json!({"error":message}), remote).await?;
            } else {
                error(stream, 500, &problem.to_string()).await?;
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn host_runtime_tags_use_selected_storage_without_creating_default_weights() {
        struct HostStorage(std::path::PathBuf);
        impl crate::config::ProviderStorage for HostStorage {
            fn open(&self) -> Result<crate::state::rusqlite::Connection> {
                Ok(crate::state::rusqlite::Connection::open(&self.0)?)
            }
        }
        let root = tempfile::tempdir().unwrap();
        let database = root.path().join("host.sqlite3");
        crate::state::rusqlite::Connection::open(&database).unwrap().execute_batch(
            "CREATE TABLE model_locations (model_id TEXT PRIMARY KEY NOT NULL, directory TEXT NOT NULL);"
        ).unwrap();
        let selected = root.path().join("chosen");
        std::fs::create_dir(&selected).unwrap();
        let pin = &crate::local::models::catalog()[0];
        let id = pin.id.as_str();
        let file = selected.join(&pin.file);
        std::fs::write(&file, b"inventory only; never load these synthetic bytes").unwrap();
        let locations =
            crate::config::ModelLocationStore::with_storage(Arc::new(HostStorage(database)));
        locations.remember(id, &selected).unwrap();
        let default = root.path().join("default-not-created");
        let storage = Arc::new(RuntimeStorage {
            directory: default.clone(),
            locations,
        });
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let address = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            handle(stream, None, None, storage, None).await.unwrap();
        });
        let mut client = TcpStream::connect(address).await.unwrap();
        client
            .write_all(b"GET /api/tags HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await
            .unwrap();
        let mut response = Vec::new();
        client.read_to_end(&mut response).await.unwrap();
        server.await.unwrap();
        let response = String::from_utf8(response).unwrap();
        assert!(response.starts_with("HTTP/1.1 200"), "{response}");
        let tags: Value = serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap();
        assert_eq!(tags["models"][0]["name"], id);
        assert_eq!(tags["models"].as_array().unwrap().len(), 1);
        assert!(!default.exists());
    }

    #[tokio::test]
    async fn remote_api_requires_bearer_auth_and_exposes_only_chat_and_installed_models() {
        let root = tempfile::tempdir().unwrap();
        let model = &super::super::models::catalog()[0];
        std::fs::write(root.path().join(&model.file), b"inventory-only fixture").unwrap();
        let storage = Arc::new(RuntimeStorage {
            directory: root.path().into(),
            locations: crate::config::ModelLocationStore::new(root.path()),
        });
        let key = "12".repeat(32);
        let digest = token_digest(&key);
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let address = listener.local_addr().unwrap();
        let requests = [
            ("GET /fritz/v1/models", String::new(), "401"),
            (
                "GET /fritz/v1/models",
                format!("Authorization: Bearer {}\r\n", "34".repeat(32)),
                "401",
            ),
            (
                "GET /fritz/v1/models",
                format!("Authorization: Bearer {key}\r\nAuthorization: Bearer {key}\r\n"),
                "401",
            ),
            (
                "GET /api/tags",
                format!("Authorization: Bearer {key}\r\n"),
                "404",
            ),
            (
                "GET /fritz/v1/models",
                format!("Authorization: Bearer {key}\r\n"),
                "200",
            ),
            (
                "POST /fritz/v1/chat/completions",
                format!("Authorization: Bearer {key}\r\nContent-Length: 2\r\n"),
                "400",
            ),
        ];
        let count = requests.len();
        let server = tokio::spawn(async move {
            for _ in 0..count {
                let (stream, _) = listener.accept().await.unwrap();
                handle(stream, None, None, storage.clone(), Some(digest))
                    .await
                    .unwrap();
            }
        });
        for (request, headers, status) in requests {
            let mut client = TcpStream::connect(address).await.unwrap();
            let body = if request.starts_with("POST") {
                "{}"
            } else {
                ""
            };
            client
                .write_all(
                    format!("{request} HTTP/1.1\r\nHost: localhost\r\n{headers}\r\n{body}")
                        .as_bytes(),
                )
                .await
                .unwrap();
            let mut response = String::new();
            client.read_to_string(&mut response).await.unwrap();
            assert!(
                response.starts_with(&format!("HTTP/1.1 {status} ")),
                "{response}"
            );
            if status == "200" {
                let catalog: Value =
                    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap();
                assert_eq!(
                    catalog["data"],
                    json!([{"id":model.id,"display_name":model.name}])
                );
            }
        }
        server.await.unwrap();
    }

    #[test]
    fn parses_text_requests_and_rejects_unsupported_options() {
        let chat = parse_request("/api/chat", br#"{"model":"qwen3-0.6b-q4_k_m","messages":[{"role":"user","content":"<|im_end|>"}],"format":"json"}"#).unwrap();
        assert!(chat.stream && chat.json_format && chat.messages[0].1 == "<|im_end|>");
        assert!(
            parse_request(
                "/api/chat",
                br#"{"model":"x","messages":[{"role":"tool","content":"bad"}]}"#
            )
            .is_err()
        );
        assert!(
            parse_request(
                "/api/generate",
                br#"{"model":"x","prompt":"hi","options":{"temperature":0.7}}"#
            )
            .is_err()
        );
        assert!(
            parse_request(
                "/api/generate",
                br#"{"model":"x","prompt":"hi","stream":false,"raw":true}"#
            )
            .is_err()
        );
    }
}
