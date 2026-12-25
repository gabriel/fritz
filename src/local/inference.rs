//! In-process inference for Fritz's pinned GGUFs via llama.cpp.
use super::native::{LocalMemoryWarning, Model};
use anyhow::{Context, Result};
use fritz_gguf::chat::ChatWindow;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::sync::{Mutex, MutexGuard};

pub struct Engine {
    pub(crate) model_id: String,
    path: PathBuf,
    initial: ChatWindow,
    automatic_limit: Option<usize>,
    quantize_kv_cache: bool,
    model: Mutex<Option<Arc<Model>>>,
}

impl Engine {
    pub fn model_id(&self) -> &str {
        &self.model_id
    }

    pub(crate) fn context_size(&self) -> usize {
        self.initial.target
    }

    pub(crate) fn expansion(&self, required: usize) -> Option<ChatWindow> {
        ChatWindow::expanded(required, self.automatic_limit?)
    }

    pub async fn installed(model_id: &str) -> Result<Self> {
        Self::installed_with_context(model_id, super::LEGACY_CHAT_CONTEXT_TOKENS as usize).await
    }

    pub(crate) async fn installed_with_context(
        model_id: &str,
        context_size: usize,
    ) -> Result<Self> {
        Self::installed_in_with_context(
            &super::models::ModelStore::configured()?,
            model_id,
            context_size,
        )
        .await
    }

    pub async fn installed_in_with_context(
        store: &super::models::ModelStore,
        model_id: &str,
        context_size: usize,
    ) -> Result<Self> {
        // Independent API clients retain their requested token cap. They use
        // the same memory checks and cache choices as a fixed chat budget.
        Self::for_chat(store, model_id, Some(context_size.try_into()?), false).await
    }

    pub(crate) async fn for_chat(
        store: &super::models::ModelStore,
        model_id: &str,
        requested: Option<u64>,
        quantize_kv_cache: bool,
    ) -> Result<Self> {
        let maximum = super::models::manifest(model_id)?.limit.context as usize;
        let initial = match requested {
            None => ChatWindow::initial(maximum),
            Some(tokens) => ChatWindow::fixed(usize::try_from(tokens)?, maximum),
        };
        Ok(Self {
            model_id: model_id.to_owned(),
            path: store.installed_path(model_id).await?,
            initial,
            automatic_limit: requested.is_none().then_some(maximum),
            quantize_kv_cache,
            model: Mutex::new(None),
        })
    }

    /// Prepare the allocation retained by an explicitly started chat harness.
    #[doc(hidden)]
    pub async fn prepare_chat(
        model_id: &str,
        context: crate::harness::ContextSettings,
        quantize_kv_cache: bool,
        progress: impl FnMut(f32),
    ) -> Result<(Self, super::native::ModelMemory)> {
        context.validate()?;
        let store = super::models::ModelStore::configured()?;
        let engine =
            Self::for_chat(&store, model_id, context.context_tokens, quantize_kv_cache).await?;
        let memory = engine.model_with_progress(progress).await?.memory;
        Ok((engine, memory))
    }

    /// Resolve present model files without loading them or accessing the network.
    pub async fn installed_in(store: &super::models::ModelStore, model_id: &str) -> Result<Self> {
        Self::installed_in_with_context(store, model_id, super::LEGACY_CHAT_CONTEXT_TOKENS as usize)
            .await
    }

    pub(crate) async fn model(&self) -> Result<LoadedModel<'_>> {
        self.model_with_progress(|_| {}).await
    }

    pub(crate) async fn model_with_progress(
        &self,
        progress: impl FnMut(f32),
    ) -> Result<LoadedModel<'_>> {
        // The same engine can also serve Fritz’s Local API. Keep the allocation
        // locked through a call and its optional resize, including the gap
        // between releasing the previous context and making the next one.
        let mut slot = self.model.lock().await;
        if slot.is_none() {
            *slot = Some(self.load_initial(progress).await?);
        }
        Ok(LoadedModel { engine: self, slot })
    }

    async fn load_initial(&self, progress: impl FnMut(f32)) -> Result<Arc<Model>> {
        let architecture = &super::models::manifest(&self.model_id)?.architecture;
        match self
            .initial
            .load(
                &self.path,
                architecture,
                self.quantize_kv_cache,
                None,
                progress,
            )
            .await
        {
            Err(error) if !error.is::<LocalMemoryWarning>() => {
                Err(error).context("Could not load the installed GGUF with llama.cpp")
            }
            other => other,
        }
    }

    pub async fn unload(self) {
        // A cancelled inference stream can leave its blocking worker unwinding.
        // Wait for that worker's last reference before reporting the model unloaded.
        if let Some(model) = self.model.into_inner() {
            while Arc::strong_count(&model) > 1 {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
        }
    }
}

/// Exclusive for the lifetime of one native call, including any pre-decode
/// context expansion. A cancelled resize leaves an empty, reloadable slot.
pub(crate) struct LoadedModel<'a> {
    engine: &'a Engine,
    slot: MutexGuard<'a, Option<Arc<Model>>>,
}

impl std::ops::Deref for LoadedModel<'_> {
    type Target = Arc<Model>;
    fn deref(&self) -> &Self::Target {
        self.slot.as_ref().expect("loaded local model")
    }
}

impl LoadedModel<'_> {
    pub(super) async fn grow(
        mut self,
        window: ChatWindow,
        mut progress: impl FnMut(f32),
    ) -> Result<Self> {
        let engine = self.engine;
        let architecture = &super::models::manifest(&engine.model_id)?.architecture;
        let result = window
            .load(
                &engine.path,
                architecture,
                engine.quantize_kv_cache,
                self.slot.take(),
                &mut progress,
            )
            .await;
        *self.slot = Some(match result {
            Ok(model) => model,
            // Re-establish a safe window for the harness’s configured
            // compaction path. Never start an over-budget model.
            Err(error) if error.is::<LocalMemoryWarning>() => engine.load_initial(progress).await?,
            Err(error) => return Err(error),
        });
        Ok(self)
    }
}

#[cfg(test)]
mod tests {
    use super::Engine;
    use crate::local::models;

    #[tokio::test]
    async fn automatic_starts_small_and_grows_but_fixed_budgets_never_grow() -> anyhow::Result<()> {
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
            assert_eq!(automatic.context_size(), maximum.min(32_768), "{id}");
            assert_eq!(automatic.initial.minimum, 4096);
            assert!(automatic.quantize_kv_cache);
            assert_eq!(
                automatic.expansion(35_001).map(|w| w.target),
                (maximum >= 35_001).then_some(65_536),
                "{id}"
            );
            assert!(automatic.expansion(262_145).is_none());
            let fixed = Engine::for_chat(&store, id, Some(32_768), true).await?;
            assert_eq!(fixed.context_size(), maximum.min(32_768), "{id}");
            assert_eq!(fixed.initial.minimum, fixed.context_size());
            assert!(fixed.expansion(35_001).is_none());
            let api = Engine::installed_in(&store, id).await?;
            assert_eq!(api.context_size(), 8192);
            assert_eq!(api.initial.minimum, 8192);
            assert!(api.expansion(35_001).is_none());
        }
        Ok(())
    }
}
