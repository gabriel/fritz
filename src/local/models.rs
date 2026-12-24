//! The app ships the inference runtime and manifest, but downloads weights only
//! after an explicit install request in provider setup. Debug apps share model storage across checkouts.
use anyhow::{Result, anyhow};
pub(crate) use fritz_gguf::download::download_file;
use fritz_gguf::download::hash_prefix;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    borrow::Cow,
    path::{Path, PathBuf},
};

pub(crate) mod hugging_face;

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Manifest {
    pub id: String,
    pub name: String,
    pub disable_thinking: bool,
    pub architecture: String,
    pub(crate) limit: ContextLimit,
    pub(crate) quantization: Option<String>,
    pub(crate) file: String,
    repository: String,
    revision: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    ollama_tag: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    status: Option<String>,
    #[serde(default)]
    source_file: Option<String>,
    pub size: u64,
    pub sha256: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub(crate) struct ContextLimit {
    pub context: u32,
}

impl Manifest {
    // Keep known IDs resolvable for saved connections and storage relocation.
    // An imported copy of the same incompatible blob cannot run either.
    fn unavailable(&self) -> bool {
        self.status.as_deref() == Some("unavailable")
            || (self.id.starts_with("hf-")
                && all_pins().iter().any(|pin| {
                    pin.sha256 == self.sha256 && pin.status.as_deref() == Some("unavailable")
                }))
    }

    fn ensure_available(&self) -> Result<()> {
        if self.unavailable() {
            anyhow::bail!(
                "{} is incompatible with this version of Fritz. Choose another GGUF in Local Models.",
                self.name
            );
        }
        Ok(())
    }

    fn download_url(&self) -> Result<reqwest::Url> {
        if self.ollama_tag.is_none() {
            return hugging_face::download_url(self);
        }

        let mut url = reqwest::Url::parse("https://registry.ollama.ai/v2/")?;
        url.path_segments_mut()
            .expect("Ollama registry URL has path segments")
            .pop_if_empty()
            .extend(self.repository.split('/'))
            .extend(["blobs", &format!("sha256:{}", self.sha256)]);
        Ok(url)
    }
}

/// The same supported pins exposed by ModelStore inventory, excluding imports.
pub fn catalog() -> &'static [Manifest] {
    let pins = all_pins();
    &pins[..pins.partition_point(|pin| pin.status.as_deref() != Some("unavailable"))]
}

pub(crate) fn all_pins() -> &'static [Manifest] {
    #[derive(Deserialize)]
    struct Inventory {
        models: Vec<Manifest>,
    }
    #[derive(Deserialize)]
    struct Catalog {
        local_chat: Inventory,
    }
    static CATALOG: std::sync::OnceLock<Vec<Manifest>> = std::sync::OnceLock::new();
    CATALOG.get_or_init(|| {
        let mut pins = serde_json::from_str::<Catalog>(crate::MODEL_CATALOG_JSON)
            .expect("checked-in local model catalog")
            .local_chat
            .models;
        // Preserve display order within the supported portion of the catalog.
        pins.sort_by_key(|pin| pin.status.as_deref() == Some("unavailable"));
        pins
    })
}

pub fn manifest(id: &str) -> Result<Cow<'static, Manifest>> {
    if id.starts_with("hf-") {
        return hugging_face::manifest(id).map(Cow::Owned);
    }
    all_pins()
        .iter()
        .find(|model| model.id == id)
        .map(Cow::Borrowed)
        .ok_or_else(|| anyhow!("Unknown Fritz local model: {id}"))
}

/// Flat model files in a host-selected Models directory. Downloads verify before publication.
#[derive(Clone, Debug)]
pub struct ModelStore {
    directory: PathBuf,
    model_directories: std::collections::BTreeMap<String, PathBuf>,
}

impl ModelStore {
    pub fn new(directory: impl Into<PathBuf>) -> Self {
        Self {
            directory: directory.into(),
            model_directories: Default::default(),
        }
    }

    pub fn with_model_directories(
        mut self,
        directories: std::collections::BTreeMap<String, PathBuf>,
    ) -> Self {
        self.model_directories = directories;
        self
    }

    pub fn default_directory(&self) -> &std::path::Path {
        &self.directory
    }

    pub fn configured() -> Result<Self> {
        Ok(Self {
            directory: crate::config::models_dir()?,
            model_directories: crate::config::model_directories()?,
        })
    }

    pub(crate) fn directory_for(&self, model_id: &str) -> &Path {
        self.model_directories
            .get(model_id)
            .map(PathBuf::as_path)
            .unwrap_or(&self.directory)
    }

    pub async fn installed_path(&self, model_id: &str) -> Result<PathBuf> {
        let pin = manifest(model_id)?;
        pin.ensure_available()?;
        let path = self.directory_for(model_id).join(&pin.file);
        if path.is_file() {
            Ok(path)
        } else {
            Err(anyhow!(format!(
                "{} is not installed. Choose it in the chat model picker or open Models → Local Models to download it.",
                pin.name
            )))
        }
    }
}

pub async fn download(model_id: &str, emit: &(impl Fn(Value) + Sync)) -> Result<()> {
    ModelStore::configured()?.download(model_id, emit).await
}

impl ModelStore {
    pub async fn download(&self, model_id: &str, emit: &(impl Fn(Value) + Sync)) -> Result<()> {
        let pin = manifest(model_id)?;
        pin.ensure_available()?;
        let url = pin.download_url()?;
        download_to(self.directory_for(model_id), url.as_str(), &pin, emit).await
    }
}

async fn download_to(
    directory: &Path,
    url: &str,
    pin: &Manifest,
    emit: &(impl Fn(Value) + Sync),
) -> Result<()> {
    download_file(directory, url, &pin.file, pin.size, &pin.sha256, emit).await
}

pub async fn inventory() -> Result<Value> {
    ModelStore::configured()?.inventory().await
}

pub async fn inventory_model(id: &str) -> Result<Value> {
    ModelStore::configured()?.inventory_model(id).await
}

impl ModelStore {
    pub async fn inventory(&self) -> Result<Value> {
        let mut imports = hugging_face::catalog()?;
        imports.retain(|pin| !pin.unavailable());
        let mut inventory = self
            .inventory_for(catalog().iter().chain(imports.iter()))
            .await?;
        inventory["importedModels"] = json!(
            imports
                .iter()
                .map(hugging_face::descriptor)
                .collect::<Vec<_>>()
        );
        Ok(inventory)
    }

    pub async fn inventory_model(&self, id: &str) -> Result<Value> {
        let pin = manifest(id)?;
        pin.ensure_available()?;
        self.inventory_for(std::iter::once(pin.as_ref())).await
    }

    async fn inventory_for<'a>(&self, pins: impl Iterator<Item = &'a Manifest>) -> Result<Value> {
        let mut models = Vec::new();
        for pin in pins {
            let directory = self.directory_for(&pin.id);
            let path = directory.join(&pin.file);
            let installed = path.is_file();
            models.push(
                json!({"id":pin.id,"name":pin.name,"size":pin.size,"installed":installed,
                    "path":installed.then_some(path), "directory":directory}),
            );
        }
        Ok(json!({"models":models}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn imports_of_incompatible_artifacts_are_blocked_by_digest() {
        let mut imported = manifest("ollama-medgemma-latest-d1d201b9e957")
            .unwrap()
            .into_owned();
        imported.status = None;
        imported.id = format!("hf-{}", imported.sha256);
        assert!(imported.ensure_available().is_err());
        imported.sha256 = "0".repeat(64);
        imported.id = format!("hf-{}", imported.sha256);
        assert!(imported.ensure_available().is_ok());
    }

    #[test]
    fn catalog_pins_are_complete_unique_and_confined_to_model_directories() {
        let mut ids = std::collections::HashSet::new();
        let mut paths = std::collections::HashSet::new();
        for pin in all_pins() {
            assert!(ids.insert(&pin.id));
            assert!(
                pin.id
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b".-_".contains(&c))
            );
            if pin.ollama_tag.is_some() {
                assert_eq!(pin.revision.len(), 64);
                let url = pin.download_url().unwrap();
                assert_eq!(url.host_str(), Some("registry.ollama.ai"));
                assert_eq!(
                    url.path(),
                    format!("/v2/{}/blobs/sha256:{}", pin.repository, pin.sha256)
                );
            } else {
                assert_eq!(pin.revision.len(), 40);
            }
            assert!(pin.revision.bytes().all(|c| c.is_ascii_hexdigit()));
            assert_eq!(pin.sha256.len(), 64);
            assert!(pin.sha256.bytes().all(|c| c.is_ascii_hexdigit()));
            assert_eq!(Path::new(&pin.file).components().count(), 1);
            assert!(pin.size > 0);
            assert!(paths.insert(&pin.file));
            assert!(pin.limit.context > 0);
        }
        assert!(manifest("../../outside").is_err());
        assert!(manifest("unknown").is_err());
    }
}
