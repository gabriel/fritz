//! Read-only macOS memory telemetry for the local chat supervisor.
use anyhow::{Context, Result, anyhow, ensure};
use std::{ffi::CStr, mem::MaybeUninit, time::Duration};

const NORMAL: u32 = 0x01; // DISPATCH_MEMORYPRESSURE_NORMAL
const WARNING: u32 = 0x02; // DISPATCH_MEMORYPRESSURE_WARN
const SAMPLE_INTERVAL: Duration = Duration::from_millis(500);

pub(super) struct Pressure(u32);

impl Pressure {
    pub(super) fn read() -> Result<Self> {
        // XNU exports the current pressure as dispatch memory-pressure flags.
        read_sysctl(c"kern.memorystatus_vm_pressure_level")
            .map(Self)
            .context("Could not read macOS memory pressure for local chat")
    }

    fn allows_chat(&self) -> bool {
        matches!(self.0, NORMAL | WARNING)
    }

    pub(super) fn ensure_start(&self) -> Result<()> {
        ensure!(
            self.allows_chat(),
            "Fritz paused local chat because macOS is under critical memory pressure. Close other memory-intensive apps or wait for memory pressure to ease, then retry."
        );
        Ok(())
    }

    pub(super) async fn watch() -> anyhow::Error {
        loop {
            tokio::time::sleep(SAMPLE_INTERVAL).await;
            if let Err(error) = Self::read().and_then(|pressure| pressure.ensure_continue()) {
                return error;
            }
        }
    }
    fn ensure_continue(&self) -> Result<()> {
        ensure!(
            self.allows_chat(),
            "Fritz stopped local chat because macOS reported critical memory pressure. Close memory-intensive apps or choose a smaller local model, then retry once memory pressure eases."
        );
        Ok(())
    }
}

fn read_sysctl(name: &CStr) -> std::io::Result<u32> {
    let mut value = MaybeUninit::<u32>::uninit();
    let mut len = size_of::<u32>();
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
    if len != size_of::<u32>() {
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
    fn local_chat_allows_normal_and_warning_pressure_but_stops_at_critical() {
        for level in [NORMAL, WARNING] {
            assert!(Pressure(level).ensure_start().is_ok());
            assert!(Pressure(level).ensure_continue().is_ok());
        }
        let critical = Pressure(0x04); // DISPATCH_MEMORYPRESSURE_CRITICAL
        assert!(critical.ensure_start().is_err());
        assert!(critical.ensure_continue().is_err());
    }
}
