//! Read-only macOS memory telemetry for the local chat supervisor.
use anyhow::{Context, Result, anyhow, ensure};
use std::{ffi::CStr, mem::MaybeUninit, time::Duration};

const NORMAL: u32 = 0x01; // DISPATCH_MEMORYPRESSURE_NORMAL
const WARNING: u32 = 0x02; // DISPATCH_MEMORYPRESSURE_WARN
const SWAP_GROWTH_LIMIT: u64 = 128 * 1024 * 1024;
const SAMPLE_INTERVAL: Duration = Duration::from_millis(500);
const PRESSURE_ERROR: &str = "Fritz stopped local chat because macOS reported critical memory pressure. Wait for it to ease and try a smaller Context Budget in Settings → Harness.";

pub(super) struct Sample {
    level: u32,
    swap_used: u64,
}

impl Sample {
    pub(super) fn read() -> Result<Self> {
        Ok(Self {
            // XNU exports the current pressure as dispatch memory-pressure flags.
            level: read_sysctl(c"kern.memorystatus_vm_pressure_level")
                .context("Could not read macOS memory pressure for local chat")?,
            swap_used: read_sysctl::<libc::xsw_usage>(c"vm.swapusage")
                .context("Could not read macOS swap usage for local chat")?
                .xsu_used,
        })
    }

    fn allows_chat(&self) -> bool {
        matches!(self.level, NORMAL | WARNING)
    }

    pub(super) fn ensure_start(&self) -> Result<()> {
        ensure!(
            self.allows_chat(),
            "Fritz paused local chat because macOS is under critical memory pressure. Close other memory-intensive apps or wait for memory pressure to ease, then retry."
        );
        Ok(())
    }

    pub(super) async fn watch(initial: Option<Self>) -> anyhow::Error {
        let Some(initial) = initial else {
            return std::future::pending().await;
        };
        let mut guard = Guard::new(initial.swap_used);
        loop {
            tokio::time::sleep(SAMPLE_INTERVAL).await;
            if let Err(error) = Self::read().and_then(|sample| guard.check(sample)) {
                return error;
            }
        }
    }
}

struct Guard {
    lowest_swap: u64,
}

impl Guard {
    fn new(initial_swap: u64) -> Self {
        Self {
            lowest_swap: initial_swap,
        }
    }

    fn check(&mut self, sample: Sample) -> Result<()> {
        ensure!(sample.allows_chat(), "{PRESSURE_ERROR}");
        self.lowest_swap = self.lowest_swap.min(sample.swap_used);
        ensure!(
            sample.swap_used - self.lowest_swap < SWAP_GROWTH_LIMIT,
            "Fritz stopped local chat because swap usage increased. Try a smaller Context Budget in Settings → Harness."
        );
        Ok(())
    }
}

// Callers only use integer types or the matching C layout for the named sysctl.
fn read_sysctl<T: Copy>(name: &CStr) -> std::io::Result<T> {
    let mut value = MaybeUninit::<T>::uninit();
    let mut len = size_of::<T>();
    // SAFETY: sysctl writes at most len bytes to the provided buffer.
    let status = unsafe {
        libc::sysctlbyname(
            name.as_ptr(),
            value.as_mut_ptr().cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if status != 0 {
        return Err(std::io::Error::last_os_error());
    }
    if len != size_of::<T>() {
        return Err(std::io::Error::other(anyhow!(
            "Unexpected size for {name:?}"
        )));
    }
    // SAFETY: the kernel wrote the entire matching C value on success.
    Ok(unsafe { value.assume_init() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_chat_tolerates_warnings_until_pressure_or_swap_requires_stop() {
        let existing_swap = 6 * 1024 * 1024 * 1024;
        let sample = |level, swap_used| Sample { level, swap_used };

        let mut guard = Guard::new(existing_swap);
        assert!(sample(WARNING, existing_swap).ensure_start().is_ok());
        assert!(guard.check(sample(WARNING, existing_swap)).is_ok());
        assert!(sample(0x04, existing_swap).ensure_start().is_err());
        assert!(guard.check(sample(0x04, existing_swap)).is_err());

        let lower = existing_swap - SWAP_GROWTH_LIMIT;
        assert!(guard.check(sample(NORMAL, lower)).is_ok());
        assert!(guard.check(sample(WARNING, existing_swap - 1)).is_ok());
        let error = guard.check(sample(WARNING, existing_swap)).unwrap_err();
        assert!(error.to_string().contains("swap usage increased"));
    }
}
