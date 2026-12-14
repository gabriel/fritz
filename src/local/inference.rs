//! In-process inference for Fritz's pinned GGUFs via llama.cpp.
use super::native::Model;
use anyhow::{Context, Result};
use std::path::PathBuf;
use std::sync::Arc;
use tokio::sync::OnceCell;

#[derive(Debug)]
pub(crate) struct LocalMemoryWarning {
    pub can_use_8_bit_kv_cache: bool,
}

impl std::fmt::Display for LocalMemoryWarning {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("The model and its minimum context exceed the Automatic memory budget. Loading it may slow your Mac or fail if memory runs out.")
    }
}

impl std::error::Error for LocalMemoryWarning {}

pub struct Engine {
    pub(crate) model_id: String,
    path: PathBuf,
    context_size: usize,
    minimum_context: usize,
    automatic_context: bool,
    quantize_kv_cache: bool,
    allow_memory_overcommit: bool,
    model: OnceCell<Arc<Model>>,
}

impl Engine {
    pub fn model_id(&self) -> &str {
        &self.model_id
    }

    pub(crate) fn context_size(&self) -> usize {
        self.context_size
    }

    pub async fn installed(model_id: &str) -> Result<Self> {
        Self::installed_with_context(model_id, super::LEGACY_CHAT_CONTEXT_TOKENS as usize).await
    }

    pub(crate) async fn installed_with_context(
        model_id: &str,
        context_size: usize,
    ) -> Result<Self> {
        let mut engine =
            Self::installed_in(&super::models::ModelStore::configured()?, model_id).await?;
        engine.context_size = context_size;
        Ok(engine)
    }

    pub async fn installed_in_with_context(
        store: &super::models::ModelStore,
        model_id: &str,
        context_size: usize,
    ) -> Result<Self> {
        let mut engine = Self::installed_in(store, model_id).await?;
        engine.context_size = context_size;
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
        let target = requested.unwrap_or(maximum).min(maximum);
        engine.context_size = usize::try_from(target)?;
        engine.quantize_kv_cache = quantize_kv_cache;
        engine.automatic_context = requested.is_none();
        engine.minimum_context = if engine.automatic_context {
            engine
                .context_size
                .min(super::LEGACY_CHAT_CONTEXT_TOKENS as usize)
        } else {
            engine.context_size
        };
        Ok(engine)
    }

    /// Prepare the allocation retained by an explicitly started chat harness.
    #[doc(hidden)]
    pub async fn prepare_chat(
        model_id: &str,
        context: crate::harness::ContextSettings,
        quantize_kv_cache: bool,
        allow_memory_overcommit: bool,
        progress: impl FnMut(f32),
    ) -> Result<(Self, usize)> {
        context.validate()?;
        let store = super::models::ModelStore::configured()?;
        let mut engine =
            Self::for_chat(&store, model_id, context.context_tokens, quantize_kv_cache).await?;
        engine.allow_memory_overcommit = allow_memory_overcommit;
        let context_size = engine.model_with_progress(progress).await?.context_size;
        Ok((engine, context_size))
    }

    /// Resolve present model files without loading them or accessing the network.
    pub async fn installed_in(store: &super::models::ModelStore, model_id: &str) -> Result<Self> {
        Ok(Self {
            model_id: model_id.to_owned(),
            path: store.installed_path(model_id).await?,
            context_size: super::LEGACY_CHAT_CONTEXT_TOKENS
                .min(super::models::manifest(model_id)?.limit.context)
                as usize,
            minimum_context: 0,
            automatic_context: false,
            quantize_kv_cache: false,
            allow_memory_overcommit: false,
            model: OnceCell::new(),
        })
    }

    pub(crate) async fn model(&self) -> Result<&Arc<Model>> {
        self.model_with_progress(|_| {}).await
    }

    pub(crate) async fn model_with_progress(
        &self,
        progress: impl FnMut(f32),
    ) -> Result<&Arc<Model>> {
        let architecture = &super::models::manifest(&self.model_id)?.architecture;
        let loaded = self
            .model
            .get_or_try_init(|| {
                Model::load_with_context_fit(
                    &self.path,
                    self.context_size,
                    self.minimum_context,
                    self.automatic_context,
                    Some(architecture),
                    self.quantize_kv_cache,
                    self.allow_memory_overcommit,
                    progress,
                )
            })
            .await;
        if self.minimum_context == 0 {
            loaded.context("Could not load the installed GGUF with llama.cpp")
        } else {
            loaded
        }
    }

    pub async fn unload(self) {
        // A cancelled inference stream can leave its blocking worker unwinding.
        // Wait for that worker's last reference before reporting the model unloaded.
        if let Some(model) = self.model.get() {
            while Arc::strong_count(model) > 1 {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
        }
        drop(self);
    }
}

#[cfg(test)]
mod tests {
    use super::Engine;
    use crate::local::models;

    #[tokio::test]
    async fn automatic_probes_the_model_limit_and_respects_fixed_budgets() -> anyhow::Result<()> {
        let directory = tempfile::tempdir()?;
        let store = models::ModelStore::new(directory.path());
        for (id, maximum) in [
            ("qwen4-35b-a3b-iq3_xxs", 1_048_576),
            ("inkling-2-mini-iq4_nl", 1_048_576),
            ("qwen2.5-1.5b-instruct-q4_k_m", 8_192),
        ] {
            let pin = models::manifest(id)?;
            std::fs::File::create(directory.path().join(&pin.file))?;

            let automatic = Engine::for_chat(&store, id, None, true).await?;
            assert_eq!(automatic.context_size(), maximum, "{id}");
            let fixed = Engine::for_chat(&store, id, Some(32_768), true).await?;
            assert_eq!(fixed.context_size(), maximum.min(32_768), "{id}");
        }
        Ok(())
    }
}
