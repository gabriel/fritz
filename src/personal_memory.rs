use anyhow::{Context, Result, ensure};
use fritz::config;
use fritzclaw_memory::PersonalMemory;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder, File, OpenOptions},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
};
use uuid::Uuid;

const ENTRY_BYTES: usize = 1024;
const TOTAL_BYTES: usize = 4096;
const ENTRY_LIMIT: usize = 24;

#[derive(Deserialize, Serialize)]
struct Entry {
    id: Uuid,
    text: String,
}

pub(crate) async fn dispatch(method: String, params: Value) -> Result<Value> {
    // Keep the profile lock across the entire blocking read/modify/write,
    // even if the caller stops waiting for the result.
    tokio::task::spawn_blocking(move || handle(&method, params)).await?
}

fn handle(method: &str, params: Value) -> Result<Value> {
    let (_lock, memory) = open()?;
    match method {
        "memory.list" => {}
        "memory.save" => {
            let mut entry: Entry = serde_json::from_value(params)?;
            entry.text = entry.text.trim().to_owned();
            ensure!(
                !entry.text.is_empty() && entry.text.len() <= ENTRY_BYTES,
                "Enter a memory of up to 1 KB."
            );
            let entries = entries(&memory)?;
            let others = entries.iter().filter(|saved| saved.id != entry.id);
            ensure!(
                others.clone().count() < ENTRY_LIMIT
                    && others.map(|saved| saved.text.len()).sum::<usize>() + entry.text.len()
                        <= TOTAL_BYTES,
                "Memory can hold up to 24 entries totaling 4 KB. Shorten or delete an entry to make room."
            );
            memory.save(entry.id, &entry.text)?;
        }
        "memory.delete" => {
            let id: Uuid = serde_json::from_value(params["id"].clone())?;
            memory.delete(id)?;
        }
        _ => anyhow::bail!("Unknown memory method: {method}"),
    }
    Ok(json!({"entries": entries(&memory)?}))
}

pub(crate) async fn snapshot() -> Result<Vec<String>> {
    tokio::task::spawn_blocking(|| {
        let (_lock, memory) = open()?;
        Ok(entries(&memory)?
            .into_iter()
            .map(|entry| entry.text)
            .collect())
    })
    .await?
}

fn entries(memory: &PersonalMemory) -> Result<Vec<Entry>> {
    memory
        .entries()?
        .into_iter()
        .map(|(key, text)| {
            Ok(Entry {
                id: Uuid::parse_str(&key).context("Invalid saved memory identifier.")?,
                text,
            })
        })
        .collect()
}

// Serialize read/modify/write limits across agents using the same profile.
fn open() -> Result<(File, PersonalMemory)> {
    let root = config::data_dir().join("personal-memory");
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&root)?;
    fs::set_permissions(&root, fs::Permissions::from_mode(0o700))?;
    let lock = OpenOptions::new()
        .create(true)
        .read(true)
        .write(true)
        .truncate(false)
        .mode(0o600)
        .open(root.join("fritz.lock"))?;
    fs2::FileExt::lock_exclusive(&lock).context("Could not lock the personal memory store.")?;
    let memory =
        PersonalMemory::open(&root).context("Could not open the personal memory store.")?;
    Ok((lock, memory))
}
