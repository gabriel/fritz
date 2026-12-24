//! Optional, pinned chat downloads. Only the GGUF subset is linked into the host.
use crate::{download::download_file, hugging_face::Repository};
use anyhow::{Context, Result};
use serde::Deserialize;
use serde_json::Value;
use std::{ffi::CStr, path::Path, sync::LazyLock};

/// UTF-8 JSON for native hosts, including model display and memory metadata.
pub const CHAT_MODELS: &CStr = match CStr::from_bytes_with_nul(
    concat!(
        include_str!(concat!(env!("OUT_DIR"), "/chat-models.json")),
        "\0"
    )
    .as_bytes(),
) {
    Ok(json) => json,
    Err(_) => panic!("invalid GGUF chat catalog"),
};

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
    sha256: String,
}

pub fn chat_model(id: &str) -> Result<&'static ChatModel> {
    static MODELS: LazyLock<Vec<ChatModel>> = LazyLock::new(|| {
        serde_json::from_slice(CHAT_MODELS.to_bytes()).expect("checked-in GGUF chat catalog")
    });
    MODELS
        .iter()
        .find(|model| model.id == id)
        .context("Choose a local chat model.")
}

impl ChatModel {
    pub fn thinking(&self, effort: Option<&str>) -> Result<Value> {
        let option = self
            .reasoning_options
            .iter()
            .find(|o| o["default"].is_string());
        crate::thinking::settings(option, effort, self.disable_thinking)
    }

    pub async fn download(&self, directory: &Path, emit: &(impl Fn(Value) + Sync)) -> Result<()> {
        let url = Repository::parse(&self.repository)?.download_url(
            &self.revision,
            self.source_file.as_deref().unwrap_or(&self.file),
        );
        download_file(
            directory,
            url.as_str(),
            &self.file,
            self.size,
            &self.sha256,
            emit,
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chat_downloads_exclude_external_and_unavailable_models() {
        let source: Value =
            serde_json::from_str(include_str!("../../Sources/Fritz/ModelCatalog.json")).unwrap();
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
