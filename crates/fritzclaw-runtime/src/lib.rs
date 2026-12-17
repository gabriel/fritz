//! FritzClaw execution with host-owned prompts, storage and provider IO.
//! Dropping a run drops its in-flight work; hosts must propagate cancellation
//! to any work they spawn.

use anyhow::{Result, bail};
use serde_json::Value;
use std::{future::Future, time::Duration};

use message::Message;
pub use rig_core::{completion::ToolDefinition, message};

mod runtime;
pub use runtime::{run, run_for_answer};

#[derive(Clone, Debug)]
pub struct ToolCall {
    pub id: String,
    pub name: String,
    pub arguments: String,
}

/// Model-facing output. Provider adapters must preserve images or reject them
/// explicitly; serializing image bytes as prose is not a supported conversion.
#[derive(Clone, Debug)]
pub struct Image {
    pub media_type: String,
    pub base64: String,
}

#[derive(Clone, Debug)]
pub struct ToolResult {
    pub value: Value,
    pub images: Vec<Image>,
    pub failed: bool,
}

impl ToolResult {
    pub fn json(value: Value, failed: bool) -> Self {
        Self {
            value,
            images: Vec::new(),
            failed,
        }
    }
}

pub struct Turn {
    pub calls: Vec<ToolCall>,
    pub text: String,
}

/// Keeps provider-native history, including opaque reasoning/signatures.
pub trait Model {
    /// Initial conversation for the agent. Provider-specific history,
    /// including opaque reasoning, remains in the adapter used by `turn`.
    fn conversation(&self) -> Vec<Message>;
    /// Optional bounded conversation view. Adapters update their native history
    /// first; the run keeps its tool-resolution state and uses this view for policy.
    fn compact_conversation(&mut self) -> Result<Option<Vec<Message>>> {
        Ok(None)
    }
    /// Host policy inspects the current typed conversation before tool selection
    /// or provider IO.
    fn prepare(&mut self, _history: &[Message], _prompt: &Message, _turn: usize) -> Result<()> {
        Ok(())
    }
    fn turn(&mut self, tools: &[ToolDefinition]) -> impl Future<Output = Result<Turn>>;
    fn results(&mut self, results: Vec<(ToolCall, ToolResult)>) -> Result<()>;
}

/// The host may change the advertised tool set between model turns.
/// The harness validates the entire returned batch against that turn's set
/// before executing anything. Tool-specific policy remains in `execute`.
pub trait Host {
    /// Shared limits for hosts that coordinate multiple runs. Reserve each batch
    /// before the first call so a budget failure cannot partially execute it.
    fn reserve_turn(&self) -> Result<()> {
        Ok(())
    }
    fn reserve_calls(&self, _count: usize) -> Result<()> {
        Ok(())
    }

    fn tools(&self) -> Result<Vec<ToolDefinition>>;
    fn execute(&self, call: &ToolCall) -> impl Future<Output = Result<ToolResult>>;

    /// By default, an unavailable tool stops the run. A host may return a
    /// model-facing error to allow correction. This callback must not execute
    /// the rejected tool. If any call is unavailable, the whole batch is skipped.
    fn unavailable_tool(&self, call: &ToolCall) -> Result<ToolResult> {
        bail!(
            "The model requested an unavailable tool: {}. No tools in this batch were executed.",
            call.name
        )
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Limits {
    pub model_turns: usize,
    pub tool_calls: usize,
    pub deadline: Duration,
}
