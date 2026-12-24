//! Translate the selected reasoning level into llama.cpp template arguments.
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};

pub fn checked_effort<'a, 'b: 'a>(
    option: Option<&'b Value>,
    requested: Option<&'a str>,
) -> Result<Option<(&'a str, &'b Value)>> {
    let Some(effort) = requested.or_else(|| option?["default"].as_str()) else {
        return Ok(None);
    };
    let option = option.context("Unsupported reasoning effort for this model.")?;
    let supported = if option["type"] == "toggle" {
        matches!(effort, "none" | "on")
    } else {
        option["values"]
            .as_array()
            .is_some_and(|values| values.iter().any(|value| value == effort))
    };
    ensure!(supported, "Unsupported reasoning effort for this model.");
    Ok(Some((effort, option)))
}

pub fn settings(
    option: Option<&Value>,
    requested: Option<&str>,
    disable_thinking: bool,
) -> Result<Value> {
    let Some((effort, option)) = checked_effort(option, requested)? else {
        return Ok(json!({"disable_thinking": disable_thinking}));
    };
    let mut settings = json!({"disable_thinking": effort == "none"});
    // Most templates switch thinking off with enable_thinking alone. Inkling
    // and North also expect an explicit string in reasoning_effort.
    if effort == "none" {
        if let Some(value) = option["off_value"].as_str() {
            settings["reasoning_effort"] = json!(value);
        }
    } else if effort != "on" {
        let parameter = option["parameter"].as_str().unwrap_or("reasoning_effort");
        settings[parameter] = json!(effort);
    }
    Ok(settings)
}
