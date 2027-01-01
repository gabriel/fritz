//! Serialized ownership and cancellation for the bundled llama.cpp C++ boundary.
use anyhow::{Context, Result, bail};
use serde_json::Value;
use std::{
    ffi::{CStr, CString, c_char, c_void},
    path::{Path, PathBuf},
    ptr::NonNull,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};
use tokio::sync::mpsc;

#[derive(Debug)]
pub struct LocalMemoryWarning {
    pub can_use_8_bit_kv_cache: bool,
    pub failure: Option<MemoryFailure>,
}

/// Preserve the observation behind the final rejection, even after unloading.
#[derive(Debug, Clone, Copy, serde::Serialize)]
#[serde(tag = "reason", content = "fit", rename_all = "camelCase")]
pub enum MemoryFailure {
    System(FitEstimate),
    Metal(FitEstimate),
    Pressure,
}

impl std::fmt::Display for LocalMemoryWarning {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("The local model and its requested context do not fit available memory. Close other apps, reduce the context budget or choose a smaller model.")
    }
}

impl std::error::Error for LocalMemoryWarning {}

// Shared with LoadWarning in chat-fit.h. Keep LocalMemoryWarning as the
// downcast target for callers that can try another fit.
#[repr(C)]
#[derive(Default)]
struct LoadWarning {
    required: u64,
    limit: u64,
    reason: i32,
}

impl LoadWarning {
    fn into_error(self, fit: FitEstimate) -> anyhow::Error {
        let warning = anyhow::Error::new(LocalMemoryWarning {
            can_use_8_bit_kv_cache: self.reason == 2,
            failure: match self.reason {
                3 => Some(MemoryFailure::System(fit)),
                4 => Some(MemoryFailure::Metal(fit)),
                5 => Some(MemoryFailure::Pressure),
                _ => None,
            },
        });
        let resource = match self.reason {
            3 => "unified memory",
            4 => "Metal",
            5 => return warning.context("Memory pressure is critical or could not be checked. Try again when memory is available."),
            _ => return warning,
        };
        let budget = self.limit as f64 / 1_073_741_824.0;
        let extra = self.required.saturating_sub(self.limit).div_ceil(1 << 20);
        warning.context(format!(
            "The model and chat exceed the current {budget:.2} GiB {resource} budget by about {extra} MiB. Close other apps or choose a smaller model."
        ))
    }
}

/// The rendered prompt plus requested output would exceed the active window.
/// This is returned before decoding or streaming any part of the response.
#[derive(Debug)]
pub struct ContextOverflow {
    pub required_tokens: usize,
}

impl std::fmt::Display for ContextOverflow {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("The local conversation and requested output exceed the model context. Compact the conversation or reduce output size.")
    }
}

impl std::error::Error for ContextOverflow {}

pub const REVISION: &str = "6a72ead8115d17ffe8d37bd32d49cd1135548f96";

/// How to fit the requested context to the available system and Metal memory.
/// Existing callers passing a bool retain the fixed or automatic policy.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum ContextFit {
    Fixed,
    Automatic,
    /// Keep the largest safe chat window. Permit smaller microbatches and,
    /// when needed, Q8_0 KV. An explicit 8-bit request stays 8-bit.
    Adaptive,
    /// Admit the minimum window with bounded paging at normal or warning
    /// pressure, then check free and cached memory for a larger context with
    /// the weights loaded. Only normal pressure can raise the Metal budget.
    Pageable,
    /// Require the requested window and cache with a 128-token physical
    /// batch. Apply the bounded pageable budget without searching for a fit.
    Exact128,
    /// Like Exact128 with a 512-token physical batch.
    Exact512,
}

impl From<bool> for ContextFit {
    fn from(automatic: bool) -> Self {
        if automatic {
            Self::Automatic
        } else {
            Self::Fixed
        }
    }
}

/// Matches FitEstimate in chat-fit.h. Metal bytes are included in system bytes.
/// Both estimates exclude the resident weights during a context transfer.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FitEstimate {
    pub system_bytes: u64,
    pub system_limit_bytes: u64,
    pub metal_bytes: u64,
    pub metal_limit_bytes: u64,
    pub transfer_bytes: u64,
    pub context_tokens: u32,
    pub microbatch_tokens: u32,
    pub quantized: bool,
    pub pageable: bool,
    pub expanded_metal: bool,
    pub checked_after_load: bool,
    pub minimum_context_tokens: u32,
    pub target_context_tokens: u32,
    pub context_system_limit_bytes: u64,
    pub context_metal_limit_bytes: u64,
}

impl FitEstimate {
    fn unmeasured(&self) -> bool {
        self.context_tokens == 0
    }
}

/// Buffer sizes at load time, excluding on-demand mappings from the weight count.
/// Matches ModelMemory in bridge.cpp.
#[repr(C)]
#[derive(Clone, Copy, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelMemory {
    pub weight_bytes: u64,
    pub context_bytes: u64,
    pub compute_bytes: u64,
    pub mapped_bytes: u64,
    pub context_tokens: u32,
    pub batch_tokens: u32,
    pub microbatch_tokens: u32,
    pub allocated_tokens: u32,
    pub quantized: bool,
    #[serde(skip_serializing_if = "FitEstimate::unmeasured")]
    pub fit: FitEstimate,
    pub previous_context_tokens: u32,
    pub previous_buffer_bytes: u64,
}

unsafe extern "C" {
    fn fl_model_load(
        path: *const c_char,
        context: i32,
        minimum_context: i32,
        fit: ContextFit,
        chat: bool,
        inkling_loop: bool,
        qwen4: bool,
        quantize_kv_cache: bool,
        allow_memory_overcommit: bool,
        cancel: extern "C" fn(*mut c_void) -> bool,
        data: *mut c_void,
        report: extern "C" fn(f32, *mut c_void),
        output: *mut c_void,
        memory: *mut ModelMemory,
        memory_warning: *mut LoadWarning,
        error: *mut *mut c_char,
    ) -> *mut c_void;
    fn fl_model_free(model: *mut c_void);
    fn fl_resize_chat(
        model: *mut c_void,
        path: *const c_char,
        target: u32,
        idle_minimum: u32,
        cancel: extern "C" fn(*mut c_void) -> bool,
        data: *mut c_void,
        memory: *mut ModelMemory,
    ) -> bool;
    fn fl_has_tool_template(model: *const c_void) -> bool;
    fn fl_gguf_metadata(path: *const c_char) -> *mut c_char;
    fn fl_string_free(value: *mut c_char);
    fn fl_chat(
        model: *mut c_void,
        request: *const c_char,
        cancel: extern "C" fn(*mut c_void) -> bool,
        data: *mut c_void,
        emit: extern "C" fn(*mut c_void, *const c_char) -> bool,
        output: *mut c_void,
    ) -> *mut c_char;
}
#[cfg(feature = "decision")]
unsafe extern "C" {
    fn fl_tokenize(model: *mut c_void, text: *const c_char, special: bool) -> *mut c_char;
    fn fl_logits(
        model: *mut c_void,
        ids: *const u32,
        n: usize,
        first: u32,
        count: usize,
        cancel: extern "C" fn(*mut c_void) -> bool,
        data: *mut c_void,
    ) -> *mut c_char;
    fn fl_pplx_metadata(path: *const c_char) -> *mut c_char;
    fn fl_decision_readouts(
        model: *mut c_void,
        ids: *const u32,
        n: usize,
        marker: u32,
        labels: *const u32,
        count: usize,
        cancel: extern "C" fn(*mut c_void) -> bool,
        data: *mut c_void,
    ) -> *mut c_char;
}

struct Handle(NonNull<c_void>);
// A handle moves between workers only while protected by Model's mutex.
// Native operations and destruction never run concurrently for one handle.
unsafe impl Send for Handle {}
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe { fl_model_free(self.0.as_ptr()) }
    }
}
pub struct Model {
    inner: Mutex<Handle>,
    pub context_size: usize,
    pub memory: ModelMemory,
    pub has_tool_template: bool,
    storage_use: std::fs::File,
    growth_path: Option<PathBuf>,
    force_quantized: bool,
}

struct Cancellation(Arc<AtomicBool>);
impl Drop for Cancellation {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Release);
    }
}
extern "C" fn cancelled(data: *mut c_void) -> bool {
    // Native code borrows the flag only for the duration of its synchronous call.
    unsafe { (&*data.cast::<AtomicBool>()).load(Ordering::Acquire) }
}
fn flag_pointer(flag: &AtomicBool) -> *mut c_void {
    (flag as *const AtomicBool).cast_mut().cast()
}
extern "C" fn report_load_progress(fraction: f32, output: *mut c_void) {
    // The synchronous native load borrows the worker's sender.
    let sender = unsafe { &*output.cast::<mpsc::UnboundedSender<f32>>() };
    let _ = sender.send(fraction);
}
fn text(value: *mut c_char) -> Result<String> {
    if value.is_null() {
        bail!("The local runtime returned no response.");
    }
    let result = unsafe { CStr::from_ptr(value) }.to_str().map(str::to_owned);
    unsafe { fl_string_free(value) };
    result.context("The local runtime returned invalid UTF-8")
}
fn response(value: *mut c_char) -> Result<Value> {
    parse_response(&text(value)?)
}
fn parse_response(text: &str) -> Result<Value> {
    let value: Value = serde_json::from_str(text).context("Invalid local runtime response")?;
    if let Some(error) = value["error"].as_str() {
        if error == "context_overflow" {
            let required_tokens = value["required_tokens"]
                .as_u64()
                .context("Missing local context requirement")?;
            return Err(ContextOverflow {
                required_tokens: required_tokens.try_into()?,
            }
            .into());
        }
        bail!("{error}");
    }
    Ok(value)
}
pub async fn gguf_metadata(path: &Path) -> Result<(String, u32)> {
    let model_file = crate::storage::use_file(path)?;
    let path = CString::new(path.as_os_str().as_encoded_bytes())?;
    worker(move |_| {
        let _model_file = model_file;
        let value = response(unsafe { fl_gguf_metadata(path.as_ptr()) })?;
        let architecture = value["architecture"]
            .as_str()
            .context("Missing GGUF architecture")?;
        let context = value["context"].as_u64().context("Missing GGUF context")?;
        Ok((architecture.to_owned(), u32::try_from(context)?))
    })
    .await
}

#[cfg(feature = "decision")]
pub async fn pplx_metadata(path: &Path) -> Result<Value> {
    let model_file = crate::storage::use_file(path)?;
    let path = CString::new(path.as_os_str().as_encoded_bytes())?;
    worker(move |_| {
        let _model_file = model_file;
        response(unsafe { fl_pplx_metadata(path.as_ptr()) })
    })
    .await
}

async fn worker<T: Send + 'static>(
    action: impl FnOnce(&AtomicBool) -> Result<T> + Send + 'static,
) -> Result<T> {
    let cancellation = Cancellation(Arc::new(AtomicBool::new(false)));
    let flag = cancellation.0.clone();
    let result = tokio::task::spawn_blocking(move || action(&flag))
        .await
        .context("The local inference worker failed")?;
    drop(cancellation);
    result
}
enum Message {
    Event(Value),
    Done(Result<Value>),
}
extern "C" fn event(data: *mut c_void, payload: *const c_char) -> bool {
    std::panic::catch_unwind(|| {
        let output = unsafe { &*data.cast::<mpsc::UnboundedSender<Message>>() };
        let bytes = unsafe { CStr::from_ptr(payload) }.to_bytes();
        serde_json::from_slice(bytes).is_ok_and(|value| output.send(Message::Event(value)).is_ok())
    })
    .unwrap_or(false)
}
impl Model {
    #[allow(clippy::too_many_arguments)]
    pub async fn load_with_context_fit(
        path: &Path,
        context: usize,
        minimum_context: usize,
        fit: impl Into<ContextFit>,
        chat_architecture: Option<&str>,
        quantize_kv_cache: bool,
        allow_memory_overcommit: bool,
        mut progress: impl FnMut(f32),
    ) -> Result<Arc<Self>> {
        let storage_use = crate::storage::use_file(path)?;
        let source = path.to_owned();
        let path = CString::new(path.as_os_str().as_encoded_bytes())?;
        let context = i32::try_from(context).context("Invalid local context size")?;
        anyhow::ensure!(context > 0, "Invalid local context size");
        let minimum_context =
            i32::try_from(minimum_context).context("Invalid minimum local context size")?;
        anyhow::ensure!(
            minimum_context <= context,
            "Invalid minimum local context size"
        );
        let fit = fit.into();
        let chat = chat_architecture.is_some();
        if matches!(fit, ContextFit::Exact128 | ContextFit::Exact512) {
            anyhow::ensure!(
                chat && minimum_context == context && context >= 512 && !allow_memory_overcommit,
                "An exact chat allocation requires equal context bounds of at least 512 tokens and no memory overcommit."
            );
        }
        anyhow::ensure!(
            !matches!(fit, ContextFit::Adaptive | ContextFit::Pageable)
                || (chat && minimum_context > 0 && !allow_memory_overcommit),
            "Adaptive fitting requires a chat model, a positive minimum context and no memory overcommit."
        );
        let inkling_loop = chat_architecture == Some("inkling2_loop");
        let qwen4 = chat_architecture == Some("qwen4exp");
        let (output, mut updates) = mpsc::unbounded_channel::<f32>();
        let load = worker(move |flag| {
            let mut error = std::ptr::null_mut();
            let mut memory = ModelMemory::default();
            let mut memory_warning = LoadWarning::default();
            let value = unsafe {
                fl_model_load(
                    path.as_ptr(),
                    context,
                    minimum_context,
                    fit,
                    chat,
                    inkling_loop,
                    qwen4,
                    quantize_kv_cache,
                    allow_memory_overcommit,
                    cancelled,
                    flag_pointer(flag),
                    report_load_progress,
                    (&output as *const mpsc::UnboundedSender<f32>)
                        .cast_mut()
                        .cast(),
                    &mut memory,
                    &mut memory_warning,
                    &mut error,
                )
            };
            let Some(value) = NonNull::new(value) else {
                if memory_warning.reason != 0 && error.is_null() {
                    return Err(memory_warning.into_error(memory.fit));
                }
                bail!(
                    "{}",
                    text(error).unwrap_or_else(|_| "Local model loading failed".into())
                );
            };
            Ok(Arc::new(Self {
                has_tool_template: unsafe { fl_has_tool_template(value.as_ptr()) },
                context_size: memory.context_tokens as usize,
                memory,
                inner: Mutex::new(Handle(value)),
                storage_use,
                growth_path: (matches!(fit, ContextFit::Adaptive | ContextFit::Pageable)
                    && !inkling_loop)
                    .then_some(source),
                force_quantized: quantize_kv_cache,
            }))
        });
        tokio::pin!(load);
        loop {
            tokio::select! {
                biased;
                Some(fraction) = updates.recv() => progress(fraction),
                result = &mut load => return result,
            }
        }
    }

    pub(crate) fn can_expand(&self, path: &Path, force_quantized: bool) -> bool {
        self.growth_path.as_deref() == Some(path) && self.force_quantized == force_quantized
    }

    /// Consume a fitted chat model after an exact-prefix overflow. When the
    /// state transfer is unsupported or too large, drop it before a normal refit.
    pub async fn try_grow_chat(self: Arc<Self>, target: usize) -> Result<Option<Arc<Self>>> {
        self.resize_chat(target, 0).await
    }

    /// Resize between turns, keeping the same weights and KV precision.
    /// A declined change returns the original model. None means an allocation
    /// failed after releasing the old context and the host must clear its status.
    pub async fn resize_idle_chat(
        self: Arc<Self>,
        minimum: usize,
        target: usize,
    ) -> Result<Option<Arc<Self>>> {
        anyhow::ensure!(
            minimum > 0 && minimum <= target,
            "Invalid idle context range"
        );
        self.resize_chat(target, minimum).await
    }

    async fn resize_chat(
        self: Arc<Self>,
        target: usize,
        idle_minimum: usize,
    ) -> Result<Option<Arc<Self>>> {
        use std::os::unix::fs::MetadataExt;
        let idle = idle_minimum > 0;
        let mut model = match Arc::try_unwrap(self) {
            Ok(model) => model,
            Err(shared) => return Ok(idle.then_some(shared)),
        };
        let Some(source) = model.growth_path.as_ref() else {
            return Ok(idle.then(|| Arc::new(model)));
        };
        // Probe the very same file that owns these weights. An atomic file
        // replacement must go through the normal load path instead.
        let same_file = || -> std::io::Result<bool> {
            let locked = model.storage_use.metadata()?;
            let current = std::fs::metadata(source)?;
            Ok((locked.dev(), locked.ino()) == (current.dev(), current.ino()))
        };
        match same_file() {
            Ok(true) => {}
            _ if idle => return Ok(Some(Arc::new(model))),
            Ok(false) => return Ok(None),
            Err(error) => return Err(error.into()),
        }
        let source = CString::new(source.as_os_str().as_encoded_bytes())?;
        let target = u32::try_from(target).context("Invalid local context size")?;
        let idle_minimum = u32::try_from(idle_minimum).context("Invalid context minimum")?;
        worker(move |flag| {
            let handle = model
                .inner
                .get_mut()
                .map_err(|_| anyhow::anyhow!("Local model lock failed"))?;
            // No other worker can observe a partially replaced context. If the
            // native call fails the only handle is destroyed on this worker.
            let usable = unsafe {
                fl_resize_chat(
                    handle.0.as_ptr(),
                    source.as_ptr(),
                    target,
                    idle_minimum,
                    cancelled,
                    flag_pointer(flag),
                    &mut model.memory,
                )
            };
            if !usable {
                return Ok(None);
            }
            model.context_size = model.memory.context_tokens as usize;
            Ok(Some(Arc::new(model)))
        })
        .await
    }

    pub async fn chat(
        self: &Arc<Self>,
        request: Value,
        emit: &(impl Fn(Value) + Sync),
    ) -> Result<Value> {
        let cancellation = Cancellation(Arc::new(AtomicBool::new(false)));
        let flag = cancellation.0.clone();
        let model = self.clone();
        let input = CString::new(serde_json::to_vec(&request)?)?;
        let (output, mut events) = mpsc::unbounded_channel();
        tokio::task::spawn_blocking(move || {
            let result = (|| {
                let handle = model
                    .inner
                    .lock()
                    .map_err(|_| anyhow::anyhow!("Local model lock failed"))?;
                response(unsafe {
                    fl_chat(
                        handle.0.as_ptr(),
                        input.as_ptr(),
                        cancelled,
                        flag_pointer(&flag),
                        event,
                        (&output as *const mpsc::UnboundedSender<Message>)
                            .cast_mut()
                            .cast(),
                    )
                })
            })();
            // The caller may immediately free and refit this model on overflow.
            drop(model);
            let _ = output.send(Message::Done(result));
        });
        while let Some(message) = events.recv().await {
            match message {
                Message::Event(value) => emit(value),
                Message::Done(result) => return result,
            }
        }
        bail!("The local inference worker disconnected")
    }
}

#[cfg(feature = "decision")]
impl Model {
    pub async fn load(
        path: &Path,
        context: usize,
        chat_architecture: Option<&str>,
    ) -> Result<Arc<Self>> {
        Self::load_with_context_fit(
            path,
            context,
            0,
            false,
            chat_architecture,
            false,
            false,
            |_| {},
        )
        .await
    }

    pub async fn tokenize(self: &Arc<Self>, input: String, special: bool) -> Result<Vec<u32>> {
        let model = self.clone();
        let input = CString::new(input)?;
        worker(move |flag| {
            let handle = model
                .inner
                .lock()
                .map_err(|_| anyhow::anyhow!("Local model lock failed"))?;
            if flag.load(Ordering::Acquire) {
                bail!("Local inference cancelled");
            }
            let result =
                response(unsafe { fl_tokenize(handle.0.as_ptr(), input.as_ptr(), special) })?;
            Ok(serde_json::from_value(result["tokens"].clone())?)
        })
        .await
    }
    pub async fn logits(
        self: &Arc<Self>,
        tokens: Vec<u32>,
        first: u32,
        count: usize,
    ) -> Result<Vec<f32>> {
        let model = self.clone();
        worker(move |flag| {
            let handle = model
                .inner
                .lock()
                .map_err(|_| anyhow::anyhow!("Local model lock failed"))?;
            let result = response(unsafe {
                fl_logits(
                    handle.0.as_ptr(),
                    tokens.as_ptr(),
                    tokens.len(),
                    first,
                    count,
                    cancelled,
                    flag_pointer(flag),
                )
            })?;
            Ok(serde_json::from_value(result["logits"].clone())?)
        })
        .await
    }
    pub async fn decision_readouts(
        self: &Arc<Self>,
        tokens: Vec<u32>,
        marker: u32,
        labels: Vec<u32>,
    ) -> Result<Vec<Vec<f32>>> {
        let model = self.clone();
        worker(move |flag| {
            let handle = model
                .inner
                .lock()
                .map_err(|_| anyhow::anyhow!("Local model lock failed"))?;
            let result = response(unsafe {
                fl_decision_readouts(
                    handle.0.as_ptr(),
                    tokens.as_ptr(),
                    tokens.len(),
                    marker,
                    labels.as_ptr(),
                    labels.len(),
                    cancelled,
                    flag_pointer(flag),
                )
            })?;
            Ok(serde_json::from_value(result["logits"].clone())?)
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fit_warnings_preserve_the_retry_signal_and_describe_the_limiting_budget() {
        for (reason, resource) in [(3, "unified memory"), (4, "Metal")] {
            let error = LoadWarning {
                required: (13 << 30) + (80 << 20) + 1,
                limit: 13 << 30,
                reason,
            }
            .into_error(FitEstimate {
                context_tokens: 4096,
                minimum_context_tokens: 4096,
                target_context_tokens: 32768,
                microbatch_tokens: 128,
                quantized: true,
                ..Default::default()
            });
            let failure = error.downcast_ref::<LocalMemoryWarning>().unwrap().failure;
            let event = serde_json::to_value(failure).unwrap();
            assert_eq!(
                event["reason"],
                if reason == 3 { "system" } else { "metal" }
            );
            assert_eq!(event["fit"]["microbatchTokens"], 128);
            assert_eq!(event["fit"]["quantized"], true);
            assert_eq!(event["fit"]["minimumContextTokens"], 4096);
            assert_eq!(event["fit"]["targetContextTokens"], 32768);
            assert_eq!(event["fit"]["checkedAfterLoad"], false);
            assert!(
                error
                    .to_string()
                    .contains(&format!("13.00 GiB {resource} budget by about 81 MiB"))
            );
        }
        let q8 = LoadWarning {
            reason: 2,
            ..Default::default()
        }
        .into_error(FitEstimate::default());
        assert!(
            q8.downcast_ref::<LocalMemoryWarning>()
                .unwrap()
                .can_use_8_bit_kv_cache
        );
    }

    #[test]
    fn only_a_measured_context_overflow_reports_the_required_window() {
        let error =
            parse_response(r#"{"error":"context_overflow","required_tokens":35001}"#).unwrap_err();
        assert_eq!(
            error
                .downcast_ref::<ContextOverflow>()
                .unwrap()
                .required_tokens,
            35001
        );
        for text in [
            r#"{"error":"context_overflow"}"#,
            r#"{"error":"failed","required_tokens":35001}"#,
        ] {
            assert!(!parse_response(text).unwrap_err().is::<ContextOverflow>());
        }
    }
}
