//! Fritz's private-pipe adapter for the shared WhatsApp service.
use anyhow::{Result, ensure};
use fritz::config;
use fritz_integrations::whatsapp::{Config, WhatsAppService};
use serde::Deserialize;
use serde_json::Value;
use std::sync::OnceLock;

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
                keychain_service: format!("{}.whatsapp", config::session_keychain_service()),
                app_name: "Fritz".into(),
                reply_name: "Fritz".into(),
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
