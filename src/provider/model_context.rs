use crate::config::{Connection, ProviderKind};
use fritz_provider::{ContextSource, ModelContext};
use rig_core::{catalog::Catalog, providers::registry::ProviderId};
use serde_json::Value;
use std::sync::OnceLock;

fn tokens(value: &Value) -> Option<u32> {
    value
        .as_u64()
        .and_then(|value| u32::try_from(value).ok())
        .filter(|&value| value > 0)
}

fn catalog() -> &'static Value {
    static CATALOG: OnceLock<Value> = OnceLock::new();
    CATALOG.get_or_init(|| {
        serde_json::from_str(crate::MODEL_CATALOG_JSON).expect("checked-in model catalog")
    })
}

/// Only options with a reviewed default are enabled in the bundled client.
pub(crate) fn reasoning_option(kind: ProviderKind, model: &str) -> Option<&'static Value> {
    let catalog = catalog();
    let providers = &catalog["model_info"]["providers"];
    let entry = match kind {
        ProviderKind::Fritz => catalog["local_chat"]["models"]
            .as_array()?
            .iter()
            .find(|m| m["id"] == model)?,
        ProviderKind::Ollama => {
            let (name, tag) = model.split_once(':').unwrap_or((model, "latest"));
            let entry = catalog["ollama_local"]["models"]
                .as_array()?
                .iter()
                .find(|m| {
                    m["id"]
                        .as_str()
                        .is_some_and(|id| id.eq_ignore_ascii_case(name))
                })?;
            return entry["reasoning_options"].as_array()?.iter().find(|o| {
                o["default"].is_string()
                    && o["tags"].as_array().is_some_and(|tags| {
                        tags.iter()
                            .any(|t| t.as_str().is_some_and(|t| t.eq_ignore_ascii_case(tag)))
                    })
            });
        }
        ProviderKind::Anthropic => &providers["anthropic"]["models"][model],
        ProviderKind::Gemini => &providers["gemini"]["models"][model],
        ProviderKind::Openrouter => &providers["openrouter"]["models"][model],
        _ => return None,
    };
    entry["reasoning_options"]
        .as_array()?
        .iter()
        .find(|o| o["default"].is_string())
}

/// Custom endpoints can use a familiar ID with a completely different model.
pub(crate) fn worker_metadata(connection: &Connection, model: &str) -> &'static Value {
    if connection.is_bedrock_runtime() {
        return bedrock_runtime_model(model);
    }
    if connection.base_url() != connection.provider.default_url() {
        return &Value::Null;
    }
    let provider = match connection.provider {
        ProviderKind::Openai => "openai",
        ProviderKind::Anthropic => "anthropic",
        ProviderKind::Gemini => "gemini",
        ProviderKind::Openrouter => "openrouter",
        _ => return &Value::Null,
    };
    &catalog()["model_info"]["providers"][provider]["models"][model]
}

pub(crate) fn emulates_tools(connection: &Connection, model: &str) -> bool {
    if connection.provider != ProviderKind::Openrouter
        || connection.base_url() != connection.provider.default_url()
    {
        return false;
    }
    let entry = &catalog()["model_info"]["providers"]["openrouter"]["models"][model];
    entry["tool_call"] == false
        && entry["structured_output"] == true
        && entry["modalities"]["output"]
            .as_array()
            .is_some_and(|values| values.iter().any(|v| v == "text"))
}

pub(super) fn bedrock_runtime_model(model: &str) -> &'static Value {
    &catalog()["model_info"]["providers"]["amazon-bedrock-runtime"]["models"][model]
}

pub(crate) fn bundled(connection: &Connection, model: &str) -> ModelContext {
    let catalog = catalog();
    let local_entry = |category: &str| {
        catalog[category]["models"]
            .as_array()
            .and_then(|models| models.iter().find(|row| row["id"] == model))
    };
    match connection.provider {
        ProviderKind::Fritz => {
            let pin = crate::local::models::manifest(model).ok();
            return ModelContext {
                window_tokens: pin.map(|pin| pin.limit.context),
                source: ContextSource::Fritz,
                ..Default::default()
            };
        }
        ProviderKind::Ollaya => {
            let input_tokens =
                local_entry("local_decision").and_then(|row| tokens(&row["limit"]["input"]));
            return ModelContext {
                input_tokens,
                source: if input_tokens.is_some() {
                    ContextSource::Fritz
                } else {
                    ContextSource::Unknown
                },
                ..Default::default()
            };
        }
        _ => {}
    }
    if connection.is_bedrock_runtime() {
        let limit = &bedrock_runtime_model(model)["limit"];
        let window_tokens = tokens(&limit["context"]);
        return ModelContext {
            window_tokens,
            output_tokens: tokens(&limit["output"]),
            source: if window_tokens.is_some() {
                ContextSource::Catalog
            } else {
                ContextSource::Unknown
            },
            ..Default::default()
        };
    }
    let provider = match connection.provider {
        ProviderKind::Openai => "openai",
        ProviderKind::Anthropic => "anthropic",
        ProviderKind::Gemini => "gemini",
        ProviderKind::Openrouter => "openrouter",
        _ => return ModelContext::default(),
    };
    if connection.base_url() != connection.provider.default_url() {
        return ModelContext::default();
    }
    let entry = &catalog["model_info"]["providers"][provider]["models"][model]["limit"];
    let reviewed = if provider == "openai" {
        &catalog["reviewed_openai"]["models"][model]["limit"]
    } else {
        &Value::Null
    };
    let vendor = if provider == "gemini" {
        "google"
    } else {
        provider
    };
    let rig = ProviderId::catalog(vendor)
        .and_then(|provider| Catalog::builtin().get(provider, model))
        .map(|entry| entry.spec);
    let window_tokens = tokens(&reviewed["context"])
        .or_else(|| tokens(&entry["context"]))
        .or_else(|| rig.and_then(|spec| spec.context_window));
    let input_tokens =
        tokens(&entry["input"]).or_else(|| rig.and_then(|spec| spec.max_input_tokens));
    let output_tokens = tokens(&reviewed["output"])
        .or_else(|| tokens(&entry["output"]))
        .or_else(|| rig.and_then(|spec| spec.output_limit()));
    ModelContext {
        window_tokens,
        input_tokens,
        output_tokens,
        source: if window_tokens.or(input_tokens).or(output_tokens).is_some() {
            ContextSource::Catalog
        } else {
            ContextSource::Unknown
        },
        ..Default::default()
    }
}
