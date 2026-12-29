use super::host_tools::ToolRelay;
use anyhow::{Context, ensure};
use fritz_harness::tools::{DynamicTool, ToolExecutionError, ToolOutput, ToolSet};
use page_observation::PageObservation;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::sync::Arc;
use std::time::Duration;

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct BrowserTab {
    pub id: String,
    title: String,
    url: String,
    #[serde(default, rename = "nativeObservation")]
    native_observation: bool,
    #[serde(
        default,
        rename = "observationOnly",
        skip_serializing_if = "std::ops::Not::not"
    )]
    observation_only: bool,
}

pub fn browser_tool_definitions() -> Vec<Value> {
    let tab =
        json!({"type":"string","description":"ID of a browser tab referenced in this message."});
    let element = json!({"type":"string","maxLength":80,"description":"Full ref from the latest inspection of this tab."});
    let cursor = json!({"type":"string","maxLength":80,"description":"The latest next_cursor for omitted content. Omit when using reveal."});
    let reveal = json!({"type":"string","maxLength":80,"description":"Scroll this offscreen ref into view and inspect again without clicking. Omit when using cursor."});
    [
        ("read_page", "Read the main document using native browser accessibility. Use this for page text, labeled controls, and their current state. For action target IDs use inspect_page.", json!({"tab":tab}), json!(["tab"])),
        ("inspect_page", "Find controls by group, name and state. Use ref to click, state.editable=true to fill. Reveal offscreen refs first. Every inspection replaces the previous refs. Leave protected steps (handoff) to the user.", json!({"tab":tab,"cursor":cursor,"reveal":reveal}), json!(["tab"])),
        ("click_element", "Click a visible control by ref once. Inspect the result. A dispatched click alone cannot confirm success.", json!({"tab":tab,"element":element}), json!(["tab","element"])),
        ("fill_field", "Fill one visible editable field by ref. Check accepted and inspect again. Submission is separate. Never provide passwords, verification codes or payment details.", json!({"tab":tab,"element":element,"value":{"type":"string","maxLength":4000}}), json!(["tab","element","value"])),
    ].into_iter().map(|(name, description, properties, required)| json!({"name":name,"description":description,"parameters":{"type":"object","properties":properties,"required":required,"additionalProperties":false}})).collect()
}

#[derive(Deserialize)]
struct Inspection {
    #[serde(flatten)]
    page: PageObservation,
    next_cursor: Option<String>,
    handoff: bool,
}

// Use one renderer for both kinds of observations. Only the interactive
// inspection can offer a continuation or request a human handoff.
fn render_observation(name: &str, reply: Value) -> anyhow::Result<Value> {
    let (page, cursor, handoff) = if name == "inspect_page" {
        let inspection: Inspection =
            serde_json::from_value(reply).context("Invalid interactive page inspection")?;
        (inspection.page, inspection.next_cursor, inspection.handoff)
    } else {
        let page = serde_json::from_value(reply).context("Invalid native page observation")?;
        (page, None, false)
    };
    let text = page.render_tree().map_err(anyhow::Error::msg)?;
    let mut result = json!({"url":page.url, "text":text, "truncated":page.truncated});
    if let Some(cursor) = cursor {
        ensure!(
            page.truncated && cursor == page.snapshot_id,
            "Invalid inspection continuation"
        );
        result["next_cursor"] = Value::String(cursor);
    }
    if handoff {
        result["handoff"] = Value::Bool(true);
    }
    Ok(result)
}

pub(super) fn register(
    registry: &mut ToolSet,
    tabs: &[BrowserTab],
    relay: &Arc<ToolRelay>,
    emit: fn(Value),
) {
    let native_tabs = Arc::new(
        tabs.iter()
            .filter(|tab| tab.native_observation)
            .map(|tab| tab.id.clone())
            .collect::<Vec<_>>(),
    );
    let interactive_tabs = Arc::new(
        tabs.iter()
            .filter(|tab| !tab.observation_only)
            .map(|tab| tab.id.clone())
            .collect::<Vec<_>>(),
    );
    for definition in browser_tool_definitions() {
        let name = definition["name"].as_str().unwrap().to_owned();
        let relay = relay.clone();
        let tabs = if name == "read_page" {
            native_tabs.clone()
        } else {
            interactive_tabs.clone()
        };
        if tabs.is_empty() {
            continue;
        }
        registry.add_dynamic_tool(DynamicTool::new(
            fritz_harness::message::ToolName::new(&name).expect("Fritz tool names are nonempty"),
            definition["description"].as_str().unwrap(),
            definition["parameters"].clone(),
            move |args: Value| {
                let relay = relay.clone();
                let tabs = tabs.clone();
                let name = name.clone();
                Box::pin(async move {
                    let result = async {
                        let tab = args["tab"].as_str().context("Choose a referenced tab ID.")?;
                        ensure!(tabs.iter().any(|id| id == tab), "Choose a referenced tab ID.");
                        let reply = relay
                            .request(json!({"type":"host_tool_call","name":name,"details":args.to_string()}), Duration::from_secs(15), emit)
                            .await?;
                        if matches!(name.as_str(), "read_page" | "inspect_page") && reply.get("error").is_none() {
                            return render_observation(&name, reply);
                        }
                        Ok::<_, anyhow::Error>(reply)
                    }.await.unwrap_or_else(|error| json!({"error":error.to_string()}));
                    let output = ToolOutput::json(result.clone());
                    if let Some(error) = result["error"].as_str() {
                        Err(ToolExecutionError::other(error.to_owned()).with_model_output(output))
                    } else {
                        Ok(output)
                    }
                })
            },
        ));
    }
}
