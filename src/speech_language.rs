//! Private desktop RPC. These requests are separate from the model's tool relay.
use anyhow::{Result, anyhow};
use base64::{Engine, engine::general_purpose::STANDARD};
use fritz_integrations::speech_language::{Client, Http, Operation, Reply};
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Params {
    key: String,
    request: Operation,
}

pub async fn request(params: &Value, emit: impl Fn(Value)) -> Result<Value> {
    // Serde diagnostics can quote untrusted values, including credentials.
    let Params { key, request } =
        Params::deserialize(params).map_err(|_| anyhow!("Invalid speech or language request."))?;
    let http = Http::new()?;
    let client = Client::new(&http, &key)?;
    Ok(match request.run(&client).await? {
        Reply::Translation(text) => json!({"translation":text}),
        Reply::Languages(rows) => json!({"languages":rows}),
        Reply::Voices(voices) => json!({"voices":voices}),
        Reply::Audio(bytes) => {
            // Keep each line bounded even for a 16 MiB MP3. Never send audio to chat.
            for chunk in bytes.chunks(48 * 1024) {
                emit(json!({"type":"integration_audio","text":STANDARD.encode(chunk)}));
                tokio::task::yield_now().await;
            }
            json!({"audioBytes":bytes.len()})
        }
    })
}
