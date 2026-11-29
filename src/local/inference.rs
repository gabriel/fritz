//! Text inference runs through the app-bundled Ollama server.
use super::bundled_ollama::{Server, validate_gguf};
use anyhow::{Context, Result, bail, ensure};
use futures_util::StreamExt;
use serde_json::{Value, json};
use std::path::PathBuf;

enum Source {
    Gguf(PathBuf),
    Ollama(String),
}
use tokio::sync::OnceCell;

pub struct Engine {
    model_id: String,
    source: Source,
    ollama_directory: PathBuf,
    context_size: usize,
    quantize_kv_cache: bool,
    model: OnceCell<Model>,
}

pub(super) struct Model {
    server: Server,
    name: String,
    pub(super) context_size: usize,
    pub(super) allocated_bytes: Option<usize>,
    _storage: Option<std::fs::File>,
}

impl Engine {
    pub fn model_id(&self) -> &str {
        &self.model_id
    }

    pub(crate) fn context_size(&self) -> usize {
        self.context_size
    }

    pub async fn installed(model_id: &str) -> Result<Self> {
        Self::installed_in(&super::models::ModelStore::configured()?, model_id).await
    }

    pub async fn installed_in_with_context(
        store: &super::models::ModelStore,
        model_id: &str,
        context_size: usize,
    ) -> Result<Self> {
        let mut engine = Self::installed_in(store, model_id).await?;
        engine.context_size =
            context_size.min(super::models::manifest(model_id)?.limit.context as usize);
        Ok(engine)
    }

    pub(crate) async fn for_chat(
        store: &super::models::ModelStore,
        model_id: &str,
        requested: Option<u64>,
        quantize_kv_cache: bool,
    ) -> Result<Self> {
        let pin = super::models::manifest(model_id)?;
        let mut engine = Self::installed_in(store, model_id).await?;
        let maximum = u64::from(pin.limit.context);
        let automatic = pin.limit.automatic_target.unwrap_or(pin.limit.context);
        engine.context_size =
            usize::try_from(requested.unwrap_or(u64::from(automatic)).min(maximum))?;
        engine.quantize_kv_cache = quantize_kv_cache;
        Ok(engine)
    }

    #[doc(hidden)]
    pub async fn prepare_chat(
        model_id: &str,
        context: crate::harness::ContextSettings,
        quantize_kv_cache: bool,
        progress: impl FnMut(f32),
    ) -> Result<(Self, usize, Option<usize>)> {
        context.validate()?;
        let store = super::models::ModelStore::configured()?;
        let engine =
            Self::for_chat(&store, model_id, context.context_tokens, quantize_kv_cache).await?;
        let model = engine.model_with_progress(progress).await?;
        let (context_size, allocated_bytes) = (model.context_size, model.allocated_bytes);
        Ok((engine, context_size, allocated_bytes))
    }

    /// Resolve present model files without loading them or accessing the network.
    pub async fn installed_in(store: &super::models::ModelStore, model_id: &str) -> Result<Self> {
        let pin = super::models::manifest(model_id)?;
        let source = if let Some(tag) = pin.managed_ollama_tag() {
            Source::Ollama(tag.to_owned())
        } else {
            Source::Gguf(store.installed_path(model_id).await?)
        };
        Ok(Self {
            model_id: model_id.to_owned(),
            source,
            ollama_directory: store.ollama_directory().to_owned(),
            context_size: super::LEGACY_CHAT_CONTEXT_TOKENS
                .min(super::models::manifest(model_id)?.limit.context)
                as usize,
            quantize_kv_cache: false,
            model: OnceCell::new(),
        })
    }

    pub(super) async fn model(&self) -> Result<&Model> {
        self.model_with_progress(|_| {}).await
    }

    pub(super) async fn model_with_progress(
        &self,
        mut progress: impl FnMut(f32),
    ) -> Result<&Model> {
        self.model
            .get_or_try_init(|| async {
                let storage = match &self.source {
                    Source::Gguf(path) => {
                        let file = crate::model_storage::use_file(path)?;
                        validate_gguf(&file)?;
                        Some(file)
                    }
                    Source::Ollama(_) => None,
                };
                let server = Server::start(&self.ollama_directory, self.quantize_kv_cache).await?;
                let name = match &self.source {
                    Source::Gguf(path) => server.register_gguf(&self.model_id, path).await?,
                    Source::Ollama(tag) => tag.clone(),
                };
                let response: Value = server
                    .post(
                        "/api/chat",
                        &json!({
                            "model":name, "messages":[], "stream":false, "keep_alive":-1,
                            "options":{"num_ctx":self.context_size}
                        }),
                    )
                    .await?
                    .json()
                    .await?;
                ensure!(
                    response["done"] == true,
                    "Ollama did not finish loading the local model"
                );
                let (tokens, allocated_bytes) = server.allocation(&name).await?;
                progress(1.0);
                Ok(Model {
                    server,
                    name,
                    context_size: tokens.unwrap_or(self.context_size),
                    allocated_bytes,
                    _storage: storage,
                })
            })
            .await
    }

    pub async fn unload(self) {
        if let Some(model) = self.model.into_inner() {
            model.server.stop().await;
        }
    }
}

impl Model {
    pub(super) async fn chat(
        &self,
        request: Value,
        emit: &(impl Fn(Value) + Sync),
    ) -> Result<Value> {
        let context = request["context_limit"]
            .as_u64()
            .unwrap_or(self.context_size as u64);
        let mut payload = json!({
            "model": self.name, "messages": request["messages"], "stream": true, "keep_alive": -1,
            "truncate": false, "shift": false,
            "options": {"num_ctx": context, "num_predict": request["limit"], "temperature": 0},
        });
        if let Some(tools) = request["tools"]
            .as_array()
            .filter(|tools| !tools.is_empty())
        {
            payload["tools"] = json!(tools);
        }
        if request["disable_thinking"] == true {
            payload["think"] = json!(false);
        }
        if request["json_format"] == true {
            payload["format"] = json!("json");
        }
        let response = self
            .server
            .post("/api/chat", &payload)
            .await
            .map_err(|error| {
                let text = error.to_string().to_lowercase();
                if text.contains("context")
                    && (text.contains("exceed") || text.contains("too long"))
                {
                    crate::provider::ContextOverflow.into()
                } else {
                    error
                }
            })?;
        let mut stream = response.bytes_stream();
        let mut pending = Vec::new();
        let mut content = String::new();
        let mut calls = Vec::new();
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.context("Bundled Ollama stopped streaming")?;
            for piece in chunk.split_inclusive(|byte| *byte == b'\n') {
                pending.extend_from_slice(piece);
                ensure!(
                    pending.len() <= 2_000_000,
                    "An Ollama response event exceeded 2 MB"
                );
                if !piece.ends_with(b"\n") {
                    continue;
                }
                if pending.iter().all(|byte| byte.is_ascii_whitespace()) {
                    pending.clear();
                    continue;
                }
                let event: Value =
                    serde_json::from_slice(&pending).context("Invalid Ollama response event")?;
                pending.clear();
                if let Some(error) = event["error"].as_str() {
                    bail!("Ollama: {error}");
                }
                if let Some(text) = event["message"]["content"]
                    .as_str()
                    .filter(|text| !text.is_empty())
                {
                    content.push_str(text);
                    emit(json!({"type":"delta","text":text}));
                }
                if let Some(found) = event["message"]["tool_calls"].as_array() {
                    calls.extend(found.iter().cloned());
                }
                if event["done"] == true {
                    return Ok(json!({
                        "content":content, "tool_calls":calls,
                        "input_tokens":event["prompt_eval_count"].as_u64().unwrap_or(0),
                        "output_tokens":event["eval_count"].as_u64().unwrap_or(0),
                        "truncated":event["done_reason"] == "length",
                    }));
                }
            }
        }
        bail!("The bundled Ollama server closed the response before finishing")
    }
}
#[cfg(test)]
mod tests {
    use super::Engine;
    use crate::local::models;

    #[tokio::test]
    async fn inkling_starts_smaller_on_automatic_and_honors_fixed_context() -> anyhow::Result<()> {
        let directory = tempfile::tempdir()?;
        let store = models::ModelStore::new(directory.path());
        for id in ["inkling-2-mini-iq4_nl", "inkling-2-mini-ud-iq3_xxs"] {
            let pin = models::manifest(id)?;
            std::fs::File::create(directory.path().join(&pin.file))?;

            let automatic = Engine::for_chat(&store, id, None, true).await?;
            assert_eq!(automatic.context_size(), 16_384);
            let fixed = Engine::for_chat(&store, id, Some(32_768), true).await?;
            assert_eq!(fixed.context_size(), 32_768);
        }
        Ok(())
    }
}
