//! Persist verified Hub downloads in the Fritz model inventory.
use super::{ContextLimit, Manifest, ModelStore};
use crate::state::rusqlite::{OptionalExtension, params};
use anyhow::{Context, Result};
pub(crate) use fritz_gguf::hugging_face::lookup;
use fritz_gguf::hugging_face::{HUB, Repository, resolve};
use reqwest::Url;
use serde_json::{Value, json};
use std::path::Path;

const GIB: u64 = 1024 * 1024 * 1024;

pub(super) fn download_url(pin: &Manifest) -> Result<Url> {
    Ok(Repository::parse(&pin.repository)?.download_url(
        &pin.revision,
        pin.source_file.as_deref().unwrap_or(&pin.file),
    ))
}

pub(crate) async fn import(
    store: &ModelStore,
    repository: &str,
    revision: &str,
    file: &str,
    emit: &(impl Fn(Value) + Sync),
) -> Result<Value> {
    let download = resolve(repository, revision, file).await?;
    let directory = store.directory_for(&download.id);
    let mut pin = Manifest {
        name: download.name.clone(),
        file: download.filename(),
        id: download.id.clone(),
        architecture: String::new(),
        disable_thinking: false,
        limit: ContextLimit { context: 0 },
        quantization: None,
        repository: download.repository.clone(),
        revision: download.revision.clone(),
        ollama_tag: None,
        status: None,
        source_file: Some(download.source_file.clone()),
        shards: vec![],
        size: download.size,
        sha256: download.sha256.clone(),
    };
    pin.ensure_available()?;
    let (architecture, context) = download.install(directory, emit).await?;
    pin.architecture = architecture;
    pin.limit.context = context;
    save(&pin, directory)?;
    Ok(json!({"modelId":pin.id,"installed":true}))
}

fn database() -> Result<crate::state::rusqlite::Connection> {
    Ok(crate::config::model_locations::database(&crate::config::data_dir())?.into_connection())
}

fn save(pin: &Manifest, directory: &Path) -> Result<()> {
    let directory = directory.canonicalize()?;
    let directory = directory
        .to_str()
        .context("Choose a model folder with a valid Unicode path.")?;
    let mut database = database()?;
    let transaction = database.transaction()?;
    transaction.execute(
        "INSERT INTO imported_local_models VALUES (?1, ?2) ON CONFLICT(id) DO NOTHING",
        params![pin.id, serde_json::to_string(pin)?],
    )?;
    transaction.execute(
        "INSERT INTO model_locations VALUES (?1, ?2) ON CONFLICT(model_id) DO UPDATE SET directory = excluded.directory",
        params![pin.id, directory],
    )?;
    transaction.commit()?;
    Ok(())
}

pub(crate) fn catalog() -> Result<Vec<Manifest>> {
    let database = database()?;
    let mut query = database.prepare("SELECT manifest FROM imported_local_models ORDER BY id")?;
    let rows = query.query_map([], |row| row.get::<_, String>(0))?;
    rows.map(|row| Ok(serde_json::from_str(&row?)?)).collect()
}

pub(super) fn manifest(id: &str) -> Result<Manifest> {
    let value: Option<String> = database()?
        .query_row(
            "SELECT manifest FROM imported_local_models WHERE id = ?1",
            [id],
            |row| row.get(0),
        )
        .optional()?;
    let value = value.with_context(|| format!("Unknown Fritz local model: {id}"))?;
    Ok(serde_json::from_str(&value)?)
}

pub(super) fn descriptor(pin: &Manifest) -> Value {
    json!({
        "id":pin.id,"name":pin.name,"family":pin.repository,"category":"llm","size":pin.size,
        "memory_gb": pin.size.div_ceil(GIB) + 4,
        "license_url":format!("{HUB}/{}",pin.repository),
        "limit":pin.limit,
    })
}
