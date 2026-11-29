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
}

pub fn browser_tool_definitions() -> Vec<Value> {
    let tab =
        json!({"type":"string","description":"ID of a browser tab referenced in this message."});
    let element = json!({"type":"string","description":"Element ID returned by the latest inspect_page call for this tab."});
    [
        ("inspect_page", "Read visible text and find labeled controls in a referenced browser tab.", json!({"tab":tab}), json!(["tab"])),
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
    let tabs = Arc::new(tabs.iter().map(|tab| tab.id.clone()).collect::<Vec<_>>());
    for definition in browser_tool_definitions() {
        let name = definition["name"].as_str().unwrap().to_owned();
        let relay = relay.clone();
        let tabs = tabs.clone();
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
