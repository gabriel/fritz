//! Read-only macOS memory telemetry for the local chat supervisor.
use anyhow::{Context, Result, anyhow, ensure};
use std::{ffi::CStr, mem::MaybeUninit, time::Duration};

const NORMAL: u32 = 0x01; // DISPATCH_MEMORYPRESSURE_NORMAL
const SAMPLE_INTERVAL: Duration = Duration::from_millis(250);

/// Retain the cause across the supervisor and chat streams. The app can
/// recover an unanswered draft without parsing a localized message.
#[derive(Debug, Clone, Copy)]
pub(super) struct MemoryStop(&'static str);
impl std::fmt::Display for MemoryStop {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}
impl std::error::Error for MemoryStop {}

pub(super) struct Pressure(u32);

impl Pressure {
    pub(super) fn read() -> Result<Self> {
        // XNU exports the current pressure as dispatch memory-pressure flags.
        read_sysctl(c"kern.memorystatus_vm_pressure_level")
            .map(Self)
            .context(MemoryStop(
                "Could not read macOS memory pressure for local chat.",
            ))
    }

    fn allows_chat(&self) -> bool {
        self.0 == NORMAL
    }

    pub(super) fn ensure_start(&self) -> Result<()> {
        ensure!(
            self.allows_chat(),
            MemoryStop(
                "Fritz paused local chat because macOS is under memory pressure. Close other apps or wait and try again."
            )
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
            MemoryStop(
                "Fritz stopped local chat because macOS reported memory pressure. Close other apps or choose a smaller model, then retry."
            )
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
    fn local_chat_only_starts_and_continues_at_normal_pressure() {
        assert!(Pressure(NORMAL).ensure_start().is_ok());
        assert!(Pressure(NORMAL).ensure_continue().is_ok());
        for level in [0, 0x02, 0x04, 0x03, u32::MAX] {
            assert!(Pressure(level).ensure_start().is_err());
            let error = Pressure(level).ensure_continue().unwrap_err();
            assert!(error.is::<MemoryStop>());
            let event = super::super::error_event(&error);
            assert_eq!(event["memoryPressure"], true);
            assert!(event.get("canUse8BitKVCache").is_none());
        }
    }
}
