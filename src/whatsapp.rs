//! Fritz's private-pipe adapter for the shared WhatsApp service and chat harness.
use anyhow::{Context, Result, ensure};
use fritz::{config, harness_client::LocalSessions, provider};
use fritz_integrations::whatsapp::{Config, WhatsAppService};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

const MESSAGE_LIMIT: usize = 4096;
const REPLY_NAME: &str = "Fritz";
// The shared service adds the reply name followed by a colon and space.
const REPLY_LIMIT: usize = MESSAGE_LIMIT - REPLY_NAME.len() - 2;
static SERVICE: OnceLock<WhatsAppService> = OnceLock::new();

#[derive(Deserialize)]
struct Request {
    method: String,
    path: String,
    #[serde(default)]
    body: Option<Value>,
}

pub async fn request(params: Value) -> Result<Value> {
    let Request { method, path, body } = serde_json::from_value(params)?;
    ensure!(
        path == "whatsapp" || path.starts_with("whatsapp/"),
        "Unknown WhatsApp route."
    );
    // The shared service owns a separate runtime for its linked-device client.
    tokio::task::spawn_blocking(move || {
        let service = SERVICE.get_or_init(|| {
            WhatsAppService::new(Config {
                keychain_service: format!("{}.whatsapp", config::keychain_service()),
                app_name: "Fritz".into(),
                reply_name: REPLY_NAME.into(),
                command_prefix: "/fritz".into(),
            })
            .expect("Fritz ships a valid WhatsApp configuration")
        });
        Ok(service.request(&fritz_integrations::Request {
            method,
            path: format!("/v1/{path}"),
            body: body
                .map(|value| serde_json::to_vec(&value))
                .transpose()?
                .unwrap_or_default(),
        })?)
    })
    .await?
}

pub async fn chat(params: &Value, sessions: &LocalSessions) -> Result<Value> {
    let prompt = params["text"]
        .as_str()
        .map(str::trim)
        .filter(|text| !text.is_empty() && text.chars().count() <= MESSAGE_LIMIT)
        .context("Send a message of 1–4096 characters after /fritz.")?;
    let connection = config::find(None).context("Choose a default chat provider in Fritz.")?;
    ensure!(
        !connection.provider.is_native() && !connection.model_id.trim().is_empty(),
        "Choose an API-based default chat model in Fritz to reply from WhatsApp."
    );
    let request = provider::ChatRequest {
        connection_id: connection.id.to_string(),
        model: connection.model_id,
        messages: vec![provider::Message {
            role: "user".into(),
            content: prompt.into(),
            tools: vec![],
        }],
        effort: None,
        speed: None,
        project_path: None,
        max_turns: 1,
    };
    let reply = Mutex::new((String::new(), REPLY_LIMIT + 1));
    let outcome = tokio::time::timeout(
        Duration::from_secs(120),
        sessions.send_remote(request, Default::default(), None, |event| {
            if event["type"] == "delta"
                && let Some(text) = event["text"].as_str()
            {
                let mut buffer = reply.lock().unwrap();
                let (reply, remaining) = &mut *buffer;
                for character in text.chars().take(*remaining) {
                    reply.push(character);
                    *remaining -= 1;
                }
            }
        }),
    )
    .await
    .context("The chat model took too long to reply.")?;
    // Provider bodies can contain details intended only for the local app.
    ensure!(
        outcome.is_ok(),
        "The default chat model could not reply. Check the model in Fritz."
    );
    let (mut reply, remaining) = reply.into_inner().unwrap();
    if remaining == 0 {
        reply =
            reply.chars().take(4000).collect::<String>() + "\n[Response shortened for WhatsApp.]";
    }
    ensure!(
        !reply.trim().is_empty(),
        "The chat model returned an empty response."
    );
    Ok(json!({"text": reply}))
}
