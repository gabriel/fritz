use anyhow::{Context, Result, ensure};
use fritz::config;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder, File, OpenOptions},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
};
use tokio::sync::OnceCell;
use uuid::Uuid;
use zeroclaw_memory::{Memory, MemoryCategory, SqliteMemory};

const ENTRY_BYTES: usize = 1024;
const TOTAL_BYTES: usize = 4096;
const ENTRY_LIMIT: usize = 24;
static BACKEND: OnceCell<SqliteMemory> = OnceCell::const_new();

#[derive(Deserialize, Serialize)]
struct Entry {
    id: Uuid,
    text: String,
}

pub(crate) async fn dispatch(method: String, params: Value) -> Result<Value> {
    // ZeroClaw drives SQLite on blocking workers. Keep the profile lock until
    // they finish even if a settings view stops waiting for the result.
    tokio::spawn(async move { handle(&method, params).await }).await?
}

async fn handle(method: &str, params: Value) -> Result<Value> {
    let (_lock, memory) = open().await?;
    match method {
        "memory.list" => {}
        "memory.save" => {
            let mut entry: Entry = serde_json::from_value(params)?;
            entry.text = entry.text.trim().to_owned();
            ensure!(
                !entry.text.is_empty() && entry.text.len() <= ENTRY_BYTES,
                "Enter a memory of up to 1 KB."
            );
            let entries = entries(memory).await?;
            let others = entries.iter().filter(|saved| saved.id != entry.id);
            ensure!(
                others.clone().count() < ENTRY_LIMIT
                    && others.map(|saved| saved.text.len()).sum::<usize>() + entry.text.len()
                        <= TOTAL_BYTES,
                "Memory can hold up to 24 entries totaling 4 KB. Shorten or delete an entry to make room."
            );
            store(memory, &entry).await?;
        }
        "memory.delete" => {
            let id: Uuid = serde_json::from_value(params["id"].clone())?;
            memory.forget(&id.to_string()).await?;
        }
        _ => anyhow::bail!("Unknown memory method: {method}"),
    }
    Ok(json!({"entries": entries(memory).await?}))
}

pub(crate) async fn snapshot() -> Result<Vec<String>> {
    tokio::spawn(async {
        let (_lock, memory) = open().await?;
        Ok(entries(memory)
            .await?
            .into_iter()
            .map(|entry| entry.text)
            .collect())
    })
    .await?
}

async fn entries(memory: &SqliteMemory) -> Result<Vec<Entry>> {
    memory
        .list(Some(&MemoryCategory::Core), None)
        .await?
        .into_iter()
        .map(|record| {
            Ok(Entry {
                id: Uuid::parse_str(&record.key).context("Invalid saved memory identifier.")?,
                text: record.content,
            })
        })
        .collect()
}

async fn store(memory: &SqliteMemory, entry: &Entry) -> Result<()> {
    memory
        .store(
            &entry.id.to_string(),
            &entry.text,
            MemoryCategory::Core,
            None,
        )
        .await
}

// Serialize read-modify-write limits across agents using the same profile.
async fn open() -> Result<(File, &'static SqliteMemory)> {
    let root = config::data_dir().join("personal-memory");
    let (lock, root) = tokio::task::spawn_blocking(move || -> Result<_> {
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
        fs2::FileExt::lock_exclusive(&lock)?;
        Ok((lock, root))
    })
    .await?
    .context("Could not lock the personal memory store.")?;
    let memory = BACKEND
        .get_or_try_init(|| async {
            tokio::task::spawn_blocking(move || SqliteMemory::new("fritz", &root)).await?
        })
        .await
        .context("Could not open the personal memory store.")?;
    Ok((lock, memory))
}
