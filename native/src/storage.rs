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
    if let Err(error) = FileExt::try_lock_shared(&file)
        && !allow_unlocked(&error, || is_nfs(&file))
    {
        return Err(error).context("Model storage is being moved. Retry after the move finishes.");
    }
    Ok(file)
}

tokio::task_local! {
    static NFS_EVAL_WARNED: std::cell::Cell<bool>;
}

/// Allow a headless evaluator to read immutable NFS weights when the server
/// cannot supply locks. Only applies to shared file locks in this future.
pub async fn with_nfs_eval_reads<F: Future>(eval: F) -> F::Output {
    NFS_EVAL_WARNED
        .scope(std::cell::Cell::new(false), eval)
        .await
}

fn allow_unlocked(error: &std::io::Error, on_nfs: impl FnOnce() -> bool) -> bool {
    if error.raw_os_error() != Some(libc::ENOLCK) {
        return false;
    }
    NFS_EVAL_WARNED.try_with(|warned| {
        if !on_nfs() {
            return false;
        }
        if !warned.replace(true) {
            eprintln!("Warning: NFS locking unavailable (ENOLCK). Keep model files unchanged during evaluation.");
        }
        true
    }).unwrap_or(false)
}

#[cfg(target_os = "macos")]
fn is_nfs(file: &File) -> bool {
    use std::os::fd::AsRawFd;
    let mut info = std::mem::MaybeUninit::<libc::statfs>::uninit();
    // SAFETY: fstatfs initializes the supplied buffer on success.
    unsafe {
        libc::fstatfs(file.as_raw_fd(), info.as_mut_ptr()) == 0
            && info
                .assume_init()
                .f_fstypename
                .starts_with(&b"nfs\0".map(|byte| byte as libc::c_char))
    }
}

#[cfg(not(target_os = "macos"))]
fn is_nfs(_: &File) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn only_nfs_eval_reads_tolerate_unavailable_locks() {
        let unavailable = std::io::Error::from_raw_os_error(libc::ENOLCK);
        assert!(!allow_unlocked(&unavailable, || true));
        with_nfs_eval_reads(async {
            assert!(!allow_unlocked(&unavailable, || false));
            for errno in [libc::EWOULDBLOCK, libc::EACCES, libc::EIO] {
                assert!(!allow_unlocked(
                    &std::io::Error::from_raw_os_error(errno),
                    || true
                ));
            }
            assert!(allow_unlocked(&unavailable, || true));
            assert!(allow_unlocked(&unavailable, || true));
            let local = tempfile::NamedTempFile::new().unwrap();
            assert!(!is_nfs(local.as_file()));
            local.as_file().try_lock_exclusive().unwrap();
            assert!(use_file(local.path()).is_err());
        })
        .await;
        assert!(!allow_unlocked(&unavailable, || true));
    }
}
