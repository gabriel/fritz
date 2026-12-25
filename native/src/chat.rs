//! The two desktop clients share the same automatic chat policy. A host
//! retains its own conversation, cancellation and compaction policy.
use crate::native::{ContextFit, Model};
use anyhow::{Result, ensure};
use serde_json::Value;
use std::{
    path::Path,
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ChatWindow {
    pub target: usize,
    pub minimum: usize,
}

impl ChatWindow {
    pub const MAXIMUM: usize = 262_144;

    pub fn initial(model_limit: usize) -> Self {
        let target = 32_768.min(model_limit);
        Self {
            target,
            minimum: target.min(4096),
        }
    }

    /// An explicit budget keeps its size. The batch and cache can still adapt.
    pub fn fixed(requested: usize, model_limit: usize) -> Self {
        let target = requested.min(model_limit);
        Self {
            target,
            minimum: target,
        }
    }

    /// The requirement is measured by llama.cpp after applying the template
    /// and includes the output allowance. A host may retry before decoding.
    pub fn expanded(required: usize, model_limit: usize) -> Option<Self> {
        let maximum = Self::MAXIMUM.min(model_limit);
        if required == 0 || required > maximum {
            return None;
        }
        Some(Self {
            target: required.next_power_of_two().min(maximum),
            minimum: required,
        })
    }

    /// Supply the resident model only when expanding an unchanged selection.
    /// A transfer consumes it. If that fails the old allocation is released
    /// before measuring a fresh fit for the entire rendered prompt.
    pub async fn load(
        self,
        path: &Path,
        architecture: &str,
        force_quantized: bool,
        previous: Option<Arc<Model>>,
        progress: impl FnMut(f32),
    ) -> Result<Arc<Model>> {
        ensure!(
            self.minimum > 0 && self.minimum <= self.target,
            "Invalid chat window"
        );
        if let Some(model) = previous
            && model.can_expand(path, force_quantized)
            && let Some(grown) = model.try_grow_chat(self.target).await?
        {
            return Ok(grown);
        }
        Model::load_with_context_fit(
            path,
            self.target,
            self.minimum,
            ContextFit::Adaptive,
            Some(architecture),
            force_quantized,
            false,
            progress,
        )
        .await
    }
}

/// Both measurements include prompt processing and exclude model loading.
#[derive(Debug, Clone, Copy, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatTiming {
    pub elapsed: f64,
    pub first_text: Option<f64>,
}

impl Model {
    pub async fn timed_chat(
        self: &Arc<Self>,
        request: Value,
        emit: &(impl Fn(Value) + Sync),
    ) -> Result<(Value, ChatTiming)> {
        let first_text = OnceLock::new();
        let start = Instant::now();
        let result = self
            .chat(request, &|event| {
                if event["type"] == "delta" && event["text"].as_str().is_some_and(|s| !s.is_empty())
                {
                    first_text.get_or_init(|| start.elapsed());
                }
                emit(event);
            })
            .await?;
        Ok((
            result,
            ChatTiming {
                elapsed: start.elapsed().as_secs_f64(),
                first_text: first_text.get().map(Duration::as_secs_f64),
            },
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::ChatWindow;

    #[test]
    fn automatic_windows_start_small_and_retain_the_entire_requirement() {
        assert_eq!(
            ChatWindow::initial(1024),
            ChatWindow {
                target: 1024,
                minimum: 1024
            }
        );
        assert_eq!(
            ChatWindow::initial(1_048_576),
            ChatWindow {
                target: 32_768,
                minimum: 4096
            }
        );
        assert_eq!(
            ChatWindow::expanded(35_001, 1_048_576),
            Some(ChatWindow {
                target: 65_536,
                minimum: 35_001
            })
        );
        assert_eq!(ChatWindow::expanded(35_001, 48_000).unwrap().target, 48_000);
        assert!(ChatWindow::expanded(0, 8192).is_none());
        assert!(ChatWindow::expanded(1025, 1024).is_none());
        assert!(ChatWindow::expanded(262_145, 1_048_576).is_none());
        assert_eq!(
            ChatWindow::fixed(83_000, 65_536),
            ChatWindow {
                target: 65_536,
                minimum: 65_536
            }
        );
        assert_eq!(ChatWindow::fixed(524_288, 1_048_576).minimum, 524_288);
    }
}
