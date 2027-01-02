//! Optional, pinned chat downloads. Only the GGUF subset is linked into the host.
use crate::{
    download::{Verification, download_file_with_verification},
    hugging_face::Repository,
};
use anyhow::{Context, Result};
use serde::Deserialize;
use serde_json::Value;
use std::{path::Path, sync::LazyLock};

use model_catalog::updates::{self, Feed};
pub use model_catalog::{BUNDLED_VERSION, CHAT_MODELS, updates::MAX_BYTES};

#[derive(Deserialize)]
pub struct ChatModel {
    pub id: String,
    pub file: String,
    pub architecture: String,
    pub context: usize,
    disable_thinking: bool,
    #[serde(default)]
    reasoning_options: Vec<Value>,
    size: u64,
    repository: String,
    revision: String,
    source_file: Option<String>,
    #[serde(default)]
    shards: Vec<crate::download::Shard>,
    sha256: String,
}

/// Session-owned pins. The host serializes replacement with downloads and
/// inference, so a running model never borrows from a replaced catalog.
pub struct ChatCatalog {
    version: u64,
    models: Vec<ChatModel>,
}

impl Default for ChatCatalog {
    fn default() -> Self {
        Self {
            version: BUNDLED_VERSION,
            models: serde_json::from_slice(CHAT_MODELS.to_bytes())
                .expect("checked-in GGUF chat catalog"),
        }
    }
}

impl ChatCatalog {
    pub fn find(&self, id: &str) -> Result<&ChatModel> {
        self.models
            .iter()
            .find(|model| model.id == id)
            .context("Choose a local chat model.")
    }

    pub fn apply(&mut self, signed: &[u8]) -> Result<u64> {
        self.apply_with(signed, |_| Ok(()))
            .map(|(version, ())| version)
    }

    /// Decode host-specific inventories from the same authenticated snapshot.
    /// Any decoding error leaves the current version and GGUF pins untouched.
    pub fn apply_with<T>(
        &mut self,
        signed: &[u8],
        decode: impl FnOnce(&Value) -> Result<T>,
    ) -> Result<(u64, T)> {
        let update =
            updates::verify(signed, Feed::Hancho, self.version).map_err(anyhow::Error::msg)?;
        let extra = decode(&update.data)?;
        Ok((self.replace(update)?, extra))
    }

    fn replace(&mut self, mut update: updates::Update) -> Result<u64> {
        let models = serde_json::from_value(update.data["models"].take())?;
        *self = Self {
            version: update.version,
            models,
        };
        Ok(self.version)
    }
}

pub fn chat_model(id: &str) -> Result<&'static ChatModel> {
    static MODELS: LazyLock<ChatCatalog> = LazyLock::new(ChatCatalog::default);
    MODELS.find(id)
}

impl ChatModel {
    pub fn thinking(&self, effort: Option<&str>) -> Result<Value> {
        let option = self
            .reasoning_options
            .iter()
            .find(|o| o["default"].is_string());
        crate::thinking::settings(option, effort, self.disable_thinking)
    }

    pub fn installed(&self, directory: &Path) -> bool {
        directory.join(&self.file).is_file()
            && crate::download::shards_present(directory, &self.shards)
    }

    pub async fn download(&self, directory: &Path, emit: &(impl Fn(Value) + Sync)) -> Result<()> {
        self.download_with_verification(directory, Verification::Sha256, emit)
            .await
    }

    pub async fn download_with_verification(
        &self,
        directory: &Path,
        verification: Verification,
        emit: &(impl Fn(Value) + Sync),
    ) -> Result<()> {
        if !self.shards.is_empty() {
            return crate::download::download_shards_with_verification(
                directory,
                &self.repository,
                &self.revision,
                &self.shards,
                verification,
                emit,
            )
            .await;
        }
        let url = Repository::parse(&self.repository)?.download_url(
            &self.revision,
            self.source_file.as_deref().unwrap_or(&self.file),
        );
        download_file_with_verification(
            directory,
            url.as_str(),
            &self.file,
            self.size,
            &self.sha256,
            verification,
            emit,
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replacement_is_typed_transactional_and_session_local() {
        let mut catalog = ChatCatalog::default();
        let mut models: Vec<Value> = serde_json::from_slice(CHAT_MODELS.to_bytes()).unwrap();
        // Exercise a legacy single-file update. Split models arrive in a
        // separate array on the wire and are merged by updates::verify.
        models.retain(|m| m.get("shards").is_none());
        let mut extra = models[0].clone();
        extra["id"] = "additional-gguf".into();
        extra["file"] = "additional.gguf".into();
        models.push(extra);
        let version = BUNDLED_VERSION + 1;
        let data = serde_json::json!({"models":models, "native_schema":1, "native_feed":"hancho", "catalog_version":version});
        updates::validate(&data, Feed::Hancho).unwrap();
        assert!(catalog.apply(data.to_string().as_bytes()).is_err());
        assert!(
            catalog
                .apply_with::<()>(data.to_string().as_bytes(), |_| {
                    panic!("unsigned inventory reached the host decoder")
                })
                .is_err()
        );
        assert!(catalog.find("additional-gguf").is_err());
        assert_eq!(
            catalog.replace(updates::Update { version, data }).unwrap(),
            version
        );
        assert!(chat_model("additional-gguf").is_err());
        assert!(
            catalog
                .replace(updates::Update {
                    version: version + 1,
                    data: serde_json::json!({"models":[{}]})
                })
                .is_err()
        );
        assert_eq!(
            catalog.find("additional-gguf").unwrap().file,
            "additional.gguf"
        );
        assert_eq!(catalog.version, version);
    }

    #[test]
    fn chat_downloads_exclude_external_and_unavailable_models() {
        let source: Value = serde_json::from_str(model_catalog::JSON).unwrap();
        let mut allowed = 0;
        for section in ["local_chat", "local_decision", "ollama_local"] {
            for entry in source[section]["models"].as_array().unwrap() {
                let id = entry["id"].as_str().unwrap();
                if section != "local_chat"
                    || entry["ollama_tag"].is_string()
                    || entry["status"] == "unavailable"
                    || entry["runtime_verified"] == false
                    || entry["category"] != "llm"
                {
                    assert!(chat_model(id).is_err(), "unexpected chat pin {id}");
                } else {
                    let model = chat_model(id).unwrap();
                    Repository::parse(&model.repository).unwrap();
                    assert!(model.size > 0 && model.context > 0);
                    assert_eq!(model.file, entry["file"]);
                    assert!(model.thinking(None).unwrap()["disable_thinking"].is_boolean());
                    assert!(model.thinking(Some("invalid")).is_err());
                    allowed += 1;
                }
            }
        }
        let published: Vec<Value> = serde_json::from_slice(CHAT_MODELS.to_bytes()).unwrap();
        assert_eq!(published.len(), allowed);
        assert!(allowed > 0);
    }
}
