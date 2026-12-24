//! One app-owned model, no agent, provider connections, tools or routing.
//! Only an explicit download can use the network, and only for a bundled pin.
use anyhow::{Context, Result, ensure};
use fritz_gguf::{
    download::download_file,
    hugging_face::Repository,
    literal_text,
    native::{LocalMemoryWarning, Model, gguf_metadata},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    ffi::{c_char, c_void},
    path::{Path, PathBuf},
    slice,
    sync::{Arc, LazyLock},
    time::Duration,
};

const CATALOG: &str = include_str!(concat!(env!("OUT_DIR"), "/models.json"));
static PINS: LazyLock<Vec<Pin>> =
    LazyLock::new(|| serde_json::from_str(CATALOG).expect("local model pins"));

#[derive(Deserialize)]
struct Pin {
    id: String,
    file: String,
    size: u64,
    repository: String,
    revision: String,
    source_file: Option<String>,
    sha256: String,
    architecture: String,
    context: usize,
    disable_thinking: bool,
}

fn pin(id: &str) -> Result<&'static Pin> {
    PINS.iter()
        .find(|pin| pin.id == id)
        .context("Choose a local model in Models.")
}

#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "lowercase", deny_unknown_fields)]
enum Request {
    Download {
        directory: PathBuf,
        model: String,
    },
    Chat {
        directory: PathBuf,
        model: String,
        messages: Vec<Message>,
    },
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Message {
    role: Role,
    content: String,
}

#[derive(Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Role {
    User,
    Assistant,
}

struct Loaded {
    path: PathBuf,
    model: Arc<Model>,
    disable_thinking: bool,
}

#[derive(Default)]
pub struct Session {
    loaded: Option<Loaded>,
}

impl Session {
    async fn load(&mut self, directory: &Path, id: &str, emit: &impl Fn(Value)) -> Result<&Loaded> {
        let selected = Path::new(id);
        let (path, pin) = if selected.is_absolute() {
            ensure!(
                selected
                    .extension()
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("gguf")),
                "Choose a GGUF chat model."
            );
            (selected.to_owned(), None)
        } else {
            let pin = pin(id)?;
            (directory.join(&pin.file), Some(pin))
        };
        ensure!(
            path.is_file(),
            "This model is missing. Choose another file or download it in Models."
        );
        if self
            .loaded
            .as_ref()
            .is_none_or(|loaded| loaded.path != path)
        {
            // Release the old Metal allocation before sizing or loading the new one.
            self.loaded = None;
            emit(json!({"type":"loading","fraction":0}));
            let (architecture, context, disable_thinking) = if let Some(pin) = pin {
                (pin.architecture.clone(), pin.context, pin.disable_thinking)
            } else {
                let (architecture, context) = gguf_metadata(&path).await?;
                (architecture, context as usize, true)
            };
            let context = context.min(32_768);
            let model = Model::load_with_context_fit(
                &path, context, context.min(4096), true, Some(&architecture), false, false,
                |fraction| emit(json!({"type":"loading","fraction":fraction})),
            ).await.map_err(|error| {
                if error.is::<LocalMemoryWarning>() {
                    anyhow::anyhow!("There isn’t enough memory for this model. Close other apps or choose a smaller model.")
                } else { error }
            })?;
            self.loaded = Some(Loaded {
                path,
                model,
                disable_thinking,
            });
        }
        Ok(self.loaded.as_ref().unwrap())
    }

    async fn run(&mut self, request: Request, emit: &(impl Fn(Value) + Sync)) -> Result<()> {
        match request {
            Request::Download { directory, model } => {
                ensure!(
                    directory.is_absolute(),
                    "Choose an absolute model directory."
                );
                let pin = pin(&model)?;
                let url = Repository::parse(&pin.repository)?.download_url(
                    &pin.revision,
                    pin.source_file.as_deref().unwrap_or(&pin.file),
                );
                download_file(
                    &directory,
                    url.as_str(),
                    &pin.file,
                    pin.size,
                    &pin.sha256,
                    emit,
                )
                .await?;
            }
            Request::Chat {
                directory,
                model,
                mut messages,
            } => {
                ensure!(
                    directory.is_absolute(),
                    "Choose an absolute model directory."
                );
                ensure!(
                    messages.len() % 2 == 1
                        && messages.iter().enumerate().all(|(i, message)| {
                            (message.role == Role::User) == (i % 2 == 0)
                                && !message.content.trim().is_empty()
                        }),
                    "The conversation is incomplete. Start a new chat."
                );
                ensure!(
                    messages.len() <= 1001
                        && messages.iter().map(|m| m.content.len()).sum::<usize>() <= 2_000_000,
                    "This conversation is too large. Start a new chat."
                );
                for message in &mut messages {
                    message.content = literal_text(&message.content);
                }
                let loaded = self.load(&directory, &model, emit).await?;
                emit(json!({"type":"generating"}));
                let result = loaded.model.chat(json!({
                    "messages":messages,
                    "disable_thinking":loaded.disable_thinking,
                    "limit":(loaded.model.context_size / 2).clamp(1, 2048),
                    "reuse_prompt":true
                }), emit).await.map_err(|error| {
                    if error.to_string().contains("exceed the model context") {
                        anyhow::anyhow!("This conversation exceeds the model’s context. Shorten your message or start a new chat.")
                    } else { error }
                })?;
                let content = result["content"]
                    .as_str()
                    .filter(|s| !s.trim().is_empty())
                    .context(
                        "The model returned no text. Try a shorter question or another model.",
                    )?;
                emit(json!({"type":"complete","text":content,"truncated":result["truncated"]}));
            }
        }
        Ok(())
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn fitz_roy_catalog() -> *const c_char {
    concat!(include_str!(concat!(env!("OUT_DIR"), "/models.json")), "\0")
        .as_ptr()
        .cast()
}

#[unsafe(no_mangle)]
pub extern "C" fn fitz_roy_create() -> *mut Session {
    Box::into_raw(Box::new(Session::default()))
}

/// # Safety
/// The session was returned by fitz_roy_create and has no other users.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fitz_roy_destroy(session: *mut Session) {
    unsafe { drop(Box::from_raw(session)) }
}

type Emit = extern "C" fn(*mut c_void, *const u8, usize);
type Cancelled = extern "C" fn(*mut c_void) -> bool;

struct Callbacks {
    context: *mut c_void,
    emit: Emit,
    cancelled: Cancelled,
}

// The host supplies a thread-safe stream continuation and cancellation flag.
// No callback or borrowed buffer survives the synchronous request.
unsafe impl Sync for Callbacks {}

impl Callbacks {
    fn send(&self, event: Value) {
        if !(self.cancelled)(self.context) {
            let bytes = event.to_string();
            (self.emit)(self.context, bytes.as_ptr(), bytes.len());
        }
    }
}

/// # Safety
/// The caller holds exclusive access to a live session. The input buffer and
/// thread-safe callback context must stay valid until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fitz_roy_request(
    session: *mut Session,
    input: *const u8,
    len: usize,
    context: *mut c_void,
    emit: Emit,
    cancelled: Cancelled,
) {
    let callbacks = Callbacks {
        context,
        emit,
        cancelled,
    };
    let result = (|| -> Result<()> {
        ensure!(
            !input.is_null() && !session.is_null(),
            "Missing local chat input."
        );
        let request = serde_json::from_slice(unsafe { slice::from_raw_parts(input, len) })
            .context("Invalid local model request.")?;
        let session = unsafe { &mut *session };
        // Dropping a cancelled request signals the shared native worker. The
        // runtime joins it before Swift can reuse the session or release it.
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?;
        runtime.block_on(async {
            let send = |event| callbacks.send(event);
            let mut poll = tokio::time::interval(Duration::from_millis(40));
            tokio::select! {
                biased;
                _ = async { while !cancelled(context) { poll.tick().await; } } => Ok(()),
                result = session.run(request, &send) => result,
            }
        })
    })();
    if let Err(error) = result {
        callbacks.send(json!({"type":"error","message":error.to_string()}));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_allow_plain_dialogue_only() {
        let chat = json!({
            "operation": "chat", "directory": "/models", "model": "/models/chat.gguf",
            "messages": [{"role":"user", "content":"Hello"}]
        });
        serde_json::from_value::<Request>(chat.clone()).unwrap();
        for key in ["tools", "endpoint", "provider", "orchestration"] {
            let mut extra = chat.clone();
            extra[key] = json!(true);
            assert!(serde_json::from_value::<Request>(extra).is_err());
        }
        for role in ["system", "developer", "tool"] {
            let mut extra = chat.clone();
            extra["messages"][0]["role"] = json!(role);
            assert!(serde_json::from_value::<Request>(extra).is_err());
        }
    }

    #[tokio::test]
    async fn external_model_ids_cannot_start_inference_or_downloads() {
        let root = tempfile::tempdir().unwrap();
        let directory = root.path().to_owned();
        let mut session = Session::default();
        let source: Value =
            serde_json::from_str(include_str!("../../../Sources/Fritz/ModelCatalog.json")).unwrap();
        let mut excluded = vec![
            "https://example.invalid/chat",
            "localhost:11434",
            "relative.gguf",
        ];
        for model in source["local_chat"]["models"].as_array().unwrap() {
            if !model["ollama_tag"].is_null() || model["category"] != "llm" {
                excluded.push(model["id"].as_str().unwrap());
            }
        }
        for id in excluded {
            // A wrongly accepted pin would otherwise start an actual download.
            assert!(pin(id).is_err(), "unexpected local pin {id}");
            let chat = Request::Chat {
                directory: directory.clone(),
                model: id.into(),
                messages: vec![Message {
                    role: Role::User,
                    content: "Hi".into(),
                }],
            };
            let download = Request::Download {
                directory: directory.clone(),
                model: id.into(),
            };
            for request in [chat, download] {
                assert!(
                    session
                        .run(request, &|_| panic!("work started for {id}"))
                        .await
                        .is_err()
                );
            }
        }
        assert_eq!(directory.read_dir().unwrap().count(), 0);
    }
}
