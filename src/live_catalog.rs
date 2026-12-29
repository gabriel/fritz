//! Immutable catalog snapshots. A request can keep its selected pins while the
//! agent installs a release for subsequent requests and newly spawned harnesses.
use crate::{decision, local, provider::RemoteDecisionModel};
use anyhow::{Context, Result, ensure};
use fritz_provider::OpenAIModelCatalog;
use model_catalog::updates::{self, Feed};
use serde::Deserialize;
use serde_json::Value;
use std::{
    collections::HashMap,
    fs::{self, File},
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex, OnceLock, RwLock},
};

const FILENAME: &str = "model-catalog-v2.signed";

pub(crate) struct Catalog {
    version: u64,
    pub json: Value,
    pub chat: Arc<[local::models::Manifest]>,
    pub supported: Arc<[local::models::Manifest]>,
    pub decisions: Vec<decision::local::Pin>,
    pub remote: HashMap<String, RemoteDecisionModel>,
    pub openai: OpenAIModelCatalog,
}

impl Catalog {
    fn parse(json: Value) -> Result<Self> {
        let version = json["catalog_version"]
            .as_u64()
            .context("Missing catalog version")?;
        let chat: Vec<local::models::Manifest> =
            Deserialize::deserialize(&json["local_chat"]["models"])?;
        let supported = chat
            .iter()
            .filter(|pin| pin.is_supported())
            .cloned()
            .collect();
        let decisions: Vec<decision::local::Manifest> =
            Deserialize::deserialize(&json["local_decision"]["models"])?;
        let remote: HashMap<String, RemoteDecisionModel> =
            Deserialize::deserialize(&json["remote_decision"])?;
        for key in ["jev", "openai-decisions"] {
            ensure!(
                remote.get(key).is_some_and(|m| !m.id.is_empty()),
                "Missing decision provider {key}"
            );
        }
        let openai = OpenAIModelCatalog::parse(&json)?;
        Ok(Self {
            version,
            json,
            chat: chat.into(),
            supported,
            decisions: decisions.into_iter().map(Arc::new).collect(),
            remote,
            openai,
        })
    }
}

static ACTIVE: LazyLock<RwLock<Arc<Catalog>>> = LazyLock::new(|| {
    // model-catalog builds this typed input from the pinned SQLite database.
    let data = serde_json::from_str(model_catalog::JSON).expect("checked-in catalog");
    RwLock::new(Arc::new(
        Catalog::parse(data).expect("checked-in catalog sections"),
    ))
});

pub(crate) fn current() -> Arc<Catalog> {
    ACTIVE.read().expect("catalog lock").clone()
}

fn read(path: &Path) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?
        .take(updates::MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn decode(bytes: &[u8], minimum: u64) -> Result<Catalog> {
    let update = updates::verify(bytes, Feed::Fritz, minimum).map_err(anyhow::Error::msg)?;
    Catalog::parse(update.data)
}

/// Offline startup for the CLI, agent and private harnesses. No network or
/// application-supplied paths are accepted in this process.
pub fn restore() {
    CACHE.get_or_init(|| crate::config::workspace_dir().join(FILENAME));
    refresh_if_changed();
}

static CACHE: OnceLock<PathBuf> = OnceLock::new();

/// The app's separate Local API process may outlive many releases. Only
/// check at request boundaries, and only in processes opted in by main().
pub(crate) fn refresh_if_changed() {
    static SEEN: Mutex<Option<(u64, i64, i64)>> = Mutex::new(None);
    let Some(path) = CACHE.get() else { return };
    let Ok(meta) = path.symlink_metadata() else {
        return;
    };
    let identity = (meta.ino(), meta.mtime(), meta.mtime_nsec());
    let mut seen = SEEN.lock().expect("catalog identity");
    if !meta.is_file() || *seen == Some(identity) {
        return;
    }
    if let Ok(bytes) = read(path)
        && let Ok(catalog) = decode(&bytes, model_catalog::BUNDLED_VERSION)
    {
        let mut active = ACTIVE.write().expect("catalog lock");
        if catalog.version > active.version {
            *active = Arc::new(catalog);
        }
    }
    *seen = Some(identity);
}

/// Only a successfully validated release is made durable. Persist the exact
/// bytes we checked, even if the staged file changes during validation.
pub fn activate(version: u64) -> Result<u64> {
    let directory = crate::config::workspace_dir();
    let pending = directory.join(format!("{FILENAME}.pending"));
    let bytes = read(&pending)?;
    let replacement = decode(&bytes, current().version)?;
    ensure!(
        replacement.version == version,
        "Catalog version changed during activation"
    );
    let mut file = tempfile::NamedTempFile::new_in(&directory)?;
    file.write_all(&bytes)?;
    file.as_file().sync_all()?;
    let mut active = ACTIVE.write().expect("catalog lock");
    ensure!(
        version > active.version,
        "A newer catalog is already installed"
    );
    file.persist(directory.join(FILENAME))?;
    *active = Arc::new(replacement);
    let _ = fs::remove_file(pending);
    Ok(version)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replacement_requires_a_signature_and_all_native_sections() {
        let original = current();
        let mut data = original.json.clone();
        data["catalog_version"] = (original.version + 1).into();
        data["local_chat"]["models"][0]["id"] = "extra-chat".into();
        data["local_decision"]["models"][0]["id"] = "extra-decision".into();
        data["remote_decision"]["jev"]["id"] = "new-jev".into();
        assert!(decode(&serde_json::to_vec(&data).unwrap(), original.version).is_err());
        let candidate = Catalog::parse(data.clone()).unwrap();
        assert_eq!(candidate.chat[0].id, "extra-chat");
        assert_eq!(candidate.decisions[0].id, "extra-decision");
        assert_eq!(candidate.remote["jev"].id, "new-jev");
        for field in [
            "local_chat",
            "local_decision",
            "reviewed_openai",
            "remote_decision",
        ] {
            let mut invalid = data.clone();
            invalid[field] = Value::Null;
            assert!(Catalog::parse(invalid).is_err());
        }
        assert!(Arc::ptr_eq(&current(), &original));
    }
}
