//! Import user files and install catalog models using the bundled runtime.
use super::{ContextLimit, Manifest, hugging_face::save};
use crate::local::bundled_ollama::{Server, gguf_files, validate_gguf};
use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::path::Path;

pub(crate) async fn gguf(
    store: &super::ModelStore,
    path: &Path,
    emit: &(impl Fn(Value) + Sync),
) -> Result<Value> {
    ensure!(path.is_absolute(), "Choose a local GGUF file.");
    let path = path
        .canonicalize()
        .context("The selected file is unavailable")?;
    let parts = gguf_files(&path)?;
    let path = &parts[0];
    let filename = path
        .file_name()
        .and_then(|name| name.to_str())
        .context("Choose a file with a Unicode name")?;
    let directory = path
        .parent()
        .context("The GGUF storage folder is unavailable")?;
    emit(json!({"type":"progress","status":"checking","downloaded":0,"total":0}));
    let mut hash = Sha256::new();
    let mut size = 0;
    for file in &parts {
        let file = crate::model_storage::use_file(file)?;
        validate_gguf(&file)?;
        let bytes = file.metadata()?.len();
        size += bytes;
        if parts.len() > 1 {
            hash.update(bytes.to_be_bytes());
        }
        super::hash_prefix(&file, bytes, &mut hash).await?;
    }
    let sha256 = hex::encode(hash.finalize());
    let id = format!("gguf-{sha256}");
    let (architecture, limit) = registered_metadata(store, &id, path).await?;
    let pin = Manifest {
        id,
        name: path
            .file_stem()
            .and_then(|name| name.to_str())
            .unwrap_or(filename)
            .to_owned(),
        disable_thinking: false,
        architecture,
        limit,
        quantization: None,
        file: filename.to_owned(),
        repository: "Imported GGUF".into(),
        revision: sha256.clone(),
        ollama_tag: None,
        source_file: None,
        size,
        sha256,
    };
    save(&pin, directory)?;
    Ok(json!({"modelId":pin.id,"installed":true}))
}

pub(crate) async fn ollama(
    store: &super::ModelStore,
    listing_id: &str,
    emit: &(impl Fn(Value) + Sync),
) -> Result<Value> {
    #[derive(Deserialize)]
    struct Catalog {
        ollama_local: Inventory,
    }
    #[derive(Deserialize)]
    struct Inventory {
        models: Vec<Listing>,
    }
    #[derive(Deserialize)]
    struct Listing {
        id: String,
        name: String,
        family: String,
        capabilities: Vec<String>,
        reference_variant: Option<Variant>,
    }
    #[derive(Deserialize)]
    struct Variant {
        tag: String,
    }

    let catalog: Catalog = serde_json::from_str(crate::MODEL_CATALOG_JSON)?;
    let listing = catalog
        .ollama_local
        .models
        .into_iter()
        .find(|entry| entry.id == listing_id)
        .context("Choose a model from the Ollama Library.")?;
    ensure!(
        !listing
            .capabilities
            .iter()
            .any(|capability| matches!(capability.as_str(), "embedding" | "decision"))
            && !matches!(listing_id, "phonon" | "glm-ocr" | "deepseek-ocr"),
        "Choose a chat model from the Ollama Library."
    );
    let variant = listing
        .reference_variant
        .context("This model has no local Ollama variant.")?;
    let tag = format!("{listing_id}:{}", variant.tag);
    emit(json!({"type":"progress","status":"checking","downloaded":0,"total":0}));
    let server = Server::start(store.ollama_directory(), false).await?;
    let installed = server.pull(&tag, emit).await?;
    let info = server.show(&tag).await?;
    let (architecture, limit) = model_metadata(&info)?;
    let id = format!("ollama-{listing_id}");
    let pin = Manifest {
        id,
        name: listing.name,
        disable_thinking: false,
        architecture,
        limit,
        quantization: None,
        file: String::new(),
        repository: listing.family,
        revision: installed.digest.clone(),
        ollama_tag: None,
        source_file: Some(tag),
        size: installed.size,
        sha256: installed.digest,
    };
    save(&pin, &store.ollama_directory().join("models"))?;
    Ok(json!({"modelId":pin.id,"installed":true}))
}

pub(super) async fn registered_metadata(
    store: &super::ModelStore,
    id: &str,
    path: &Path,
) -> Result<(String, ContextLimit)> {
    let server = Server::start(store.ollama_directory(), false).await?;
    let name = server.register_gguf(id, path).await?;
    let info = server.show(&name).await?;
    model_metadata(&info)
}

fn model_metadata(info: &Value) -> Result<(String, ContextLimit)> {
    let architecture = info["model_info"]["general.architecture"]
        .as_str()
        .or_else(|| info["details"]["family"].as_str())
        .unwrap_or_default()
        .to_owned();
    let key = format!("{architecture}.context_length");
    let context = info["model_info"][key]
        .as_u64()
        .and_then(|value| u32::try_from(value).ok())
        .filter(|&value| value > 0)
        .unwrap_or(8192);
    ensure!(
        info["capabilities"]
            .as_array()
            .is_some_and(|items| items.iter().any(|item| item == "completion")),
        "Ollama did not report chat completion support for this model."
    );
    Ok((
        architecture,
        ContextLimit {
            context,
            automatic_target: Some(context.min(8192)),
        },
    ))
}
