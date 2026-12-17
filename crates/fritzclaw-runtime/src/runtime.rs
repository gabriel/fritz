//! Bounded turn progression and ordered tool dispatch adapted from ZeroClaw 0.9.0.
//! See docs/fritzclaw.md for source provenance and license.

use crate::{Host, Limits, Model, ToolCall, ToolDefinition, ToolResult};
use anyhow::{Context, Result, bail, ensure};
use rig_core::message::{
    AssistantContent, AssistantMessage, CallId, Message, ToolName, ToolResultContent, UserContent,
};
use serde_json::{Value, json};
use std::collections::HashSet;

/// Drive the host and provider in the same task. Dropping a run also drops the
/// active provider request or tool future.
pub async fn run(model: &mut impl Model, host: &impl Host, limits: Limits) -> Result<()> {
    run_for_answer(model, host, limits).await.map(drop)
}

/// Return only the final tool-free answer, excluding text emitted alongside earlier calls.
pub async fn run_for_answer(
    model: &mut impl Model,
    host: &impl Host,
    limits: Limits,
) -> Result<String> {
    ensure!(
        limits.model_turns > 0 && !limits.deadline.is_zero(),
        "Model-turn limit and deadline must be positive."
    );
    match tokio::time::timeout(limits.deadline, run_turn(model, host, limits)).await {
        Ok(result) => result,
        Err(_) => bail!(
            "The run reached its deadline. Review the activity and send a follow-up to continue."
        ),
    }
}

async fn run_turn(model: &mut impl Model, host: &impl Host, limits: Limits) -> Result<String> {
    let mut history = model.conversation();
    let mut prompt = history
        .pop()
        .context("A conversation must contain a message.")?;
    let mut remaining_tools = limits.tool_calls;

    for iteration in 0..limits.model_turns {
        let turn_number = iteration + 1;
        if let Some(mut compacted) = model.compact_conversation()? {
            prompt = compacted
                .pop()
                .context("Compacted conversation is empty.")?;
            history = compacted;
        }

        model.prepare(&history, &prompt, turn_number)?;
        let definitions = host.tools()?;
        let names = tool_names(&definitions)?;
        host.reserve_turn()?;
        let turn = model.turn(&definitions).await?;

        if turn.calls.is_empty() {
            ensure!(
                !turn.text.trim().is_empty(),
                "The model returned no text or tool calls."
            );
            return Ok(turn.text);
        }

        ensure!(
            turn.calls.len() <= remaining_tools,
            "The run reached its {}-tool limit. Review the activity and send a follow-up to continue.",
            limits.tool_calls
        );
        ensure!(
            turn_number < limits.model_turns,
            "The run reached its model-turn limit. Pending tool calls were not executed. Review the activity and send a follow-up to continue."
        );
        let assistant = assistant_message(&turn.text, &turn.calls)?;
        host.reserve_calls(turn.calls.len())?;
        remaining_tools -= turn.calls.len();
        history.push(prompt);
        history.push(assistant);
        let results = dispatch_batch(host, turn.calls, &names).await?;
        prompt = receipt_message(&results)?;
        model.results(results)?;
    }

    bail!("The run reached its model-turn limit.")
}

fn tool_names(definitions: &[ToolDefinition]) -> Result<HashSet<String>> {
    let mut names = HashSet::new();
    for definition in definitions {
        ensure!(
            definition.parameters.is_object(),
            "Tool parameters must be a JSON schema object."
        );
        ensure!(
            !definition.name.is_empty() && names.insert(definition.name.to_string()),
            "Tool names must be nonempty and unique."
        );
    }
    Ok(names)
}

fn assistant_message(text: &str, calls: &[ToolCall]) -> Result<Message> {
    let mut ids = HashSet::new();
    let mut content = Vec::new();
    if !text.is_empty() {
        content.push(AssistantContent::text(text));
    }
    for call in calls {
        ensure!(
            !call.id.is_empty() && ids.insert(&call.id),
            "Tool call IDs must be nonempty and unique within a turn."
        );
        let arguments = serde_json::from_str::<serde_json::Map<String, Value>>(&call.arguments)
            .context("Invalid tool arguments; no tools executed.")?;
        content.push(AssistantContent::tool_call(
            &call.id,
            ToolName::new(&call.name)?,
            Value::Object(arguments),
        ));
    }
    Ok(Message::Assistant(AssistantMessage::new(content)))
}

async fn dispatch_batch(
    host: &impl Host,
    calls: Vec<ToolCall>,
    names: &HashSet<String>,
) -> Result<Vec<(ToolCall, ToolResult)>> {
    let rejected = calls.iter().any(|call| !names.contains(&call.name));
    let mut results = Vec::with_capacity(calls.len());
    for call in calls {
        let result = if !rejected {
            host.execute(&call).await?
        } else if names.contains(&call.name) {
            ToolResult::json(
                json!({"error":"A tool in this batch was unavailable. No tools in the batch were executed."}),
                true,
            )
        } else {
            host.unavailable_tool(&call)?
        };
        results.push((call, result));
    }
    Ok(results)
}

fn receipt_message(results: &[(ToolCall, ToolResult)]) -> Result<Message> {
    use rig_core::message::{ImageMediaType, MimeType};
    let content = results
        .iter()
        .map(|(call, result)| {
            let mut output = vec![match &result.value {
                Value::String(text) => ToolResultContent::text(text),
                value => ToolResultContent::json(value.clone()),
            }];
            for image in &result.images {
                output.push(ToolResultContent::image_base64(
                    &image.base64,
                    Some(
                        ImageMediaType::from_mime_type(&image.media_type)
                            .context("Unsupported image media type.")?,
                    ),
                    None,
                ));
            }
            Ok(UserContent::tool_result(
                CallId::from_wire(&call.id),
                ToolName::new(&call.name)?,
                output,
            ))
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(Message::User { content })
}
