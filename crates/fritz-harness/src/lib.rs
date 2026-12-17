//! Fritz's tool registry, Responses schema, and FritzClaw execution contracts.

pub use fritzclaw_runtime::{
    Host, Image, Limits, Model, ToolCall, ToolDefinition, ToolResult, Turn, message, run,
    run_for_answer,
};
pub use rig_agent::tool as tools;
pub use rig_core::providers::openai::responses_api::ResponsesToolDefinition;
