//! Shared advisory locks for weights, resumable installs and Fritz storage moves.
use anyhow::{Context, Result};
use fs2::FileExt;
use std::{
    fs::{File, OpenOptions},
    path::Path,
};

pub fn lock(path: &Path, exclusive: bool) -> Result<File> {
    std::fs::create_dir_all(path.parent().context("Missing model storage folder")?)?;
    let file = OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(path)?;
    let result = if exclusive {
        file.try_lock_exclusive()
    } else {
        FileExt::try_lock_shared(&file)
    };
    result.context(
        "Model storage is in use. Finish downloads and stop affected local models, then try again.",
    )?;
    Ok(file)
}
pub(crate) fn use_directory(directory: &Path) -> Result<File> {
    lock(&directory.join(".fritz-storage-use.lock"), false)
}
pub fn use_file(path: &Path) -> Result<File> {
    let file = File::open(path).context("Could not open the local model file.")?;
    FileExt::try_lock_shared(&file)
        .context("Model storage is being moved. Retry after the move finishes.")?;
    Ok(file)
}
