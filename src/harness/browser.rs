use super::host_tools::ToolRelay;
use anyhow::{Context, ensure};
use fritz_harness::tools::{DynamicTool, ToolExecutionError, ToolOutput, ToolSet};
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
    let element = json!({"type":"string","description":"Element ID returned by the latest inspect_page call for this tab."});
    [
        ("read_page", "Read the main document using native browser accessibility. Use this for page text, labeled controls, and their current state. For action target IDs use inspect_page.", json!({"tab":tab}), json!(["tab"])),
        ("inspect_page", "Find element IDs for clicking or filling controls. For read-only questions use read_page when available.", json!({"tab":tab}), json!(["tab"])),
        ("click_element", "Click a control returned by inspect_page. Inspect again after changes to the page.", json!({"tab":tab,"element":element}), json!(["tab","element"])),
        ("fill_field", "Fill a text field returned by inspect_page. The tool does not submit the form.", json!({"tab":tab,"element":element,"value":{"type":"string","maxLength":4000}}), json!(["tab","element","value"])),
    ].into_iter().map(|(name, description, properties, required)| json!({"name":name,"description":description,"parameters":{"type":"object","properties":properties,"required":required,"additionalProperties":false}})).collect()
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
                        if name == "read_page" && reply.get("error").is_none() {
                            let page: page_observation::PageObservation = serde_json::from_value(reply)
                                .context("Invalid native page observation")?;
                            return Ok(json!({"url":page.url, "text":page_observation::semantic_markdown(&page),
                                "controls":page.controls,"truncated":page.truncated}));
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
