//! Read-only Linear integration on the desktop agent's private transport.
mod queries;

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use reqwest::{Client, Url};
use security_framework::passwords::{
    delete_generic_password, get_generic_password, set_generic_password,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::time::{Duration, Instant};
use tokio::sync::Mutex;
use uuid::Uuid;

const CALLBACK: &str = "fritz://linear/oauth/callback";
const ACCOUNT: &str = "oauth-v1";
const TOKEN_URL: &str = "https://api.linear.app/oauth/token";
static LOCK: Mutex<()> = Mutex::const_new(());
static PENDING: Mutex<Option<Consent>> = Mutex::const_new(None);

struct Consent {
    client_id: String,
    state: String,
    verifier: String,
    started: Instant,
}
#[derive(Deserialize, Serialize)]
struct Tokens {
    access_token: String,
    refresh_token: String,
    expires_in: i64,
}
#[derive(Deserialize, Serialize)]
struct Connection {
    client_id: String,
    tokens: Tokens,
    expires_at: i64,
    identity: Value,
}

fn service() -> String {
    format!("{}.linear", fritz::config::keychain_service())
}
fn load() -> Result<Option<Connection>> {
    match get_generic_password(&service(), ACCOUNT) {
        Ok(bytes) => Ok(Some(
            serde_json::from_slice(&bytes).context("Invalid Linear Keychain record")?,
        )),
        Err(err) if err.code() == -25300 => Ok(None),
        Err(err) => Err(err.into()),
    }
}
fn save(connection: &Connection) -> Result<()> {
    set_generic_password(&service(), ACCOUNT, &serde_json::to_vec(connection)?)?;
    Ok(())
}
fn field<'a>(params: &'a Value, name: &str) -> Result<&'a str> {
    params[name]
        .as_str()
        .filter(|s| !s.is_empty())
        .with_context(|| format!("Missing Linear {name}"))
}
fn client() -> Result<Client> {
    Ok(Client::builder()
        .timeout(Duration::from_secs(30))
        .redirect(reqwest::redirect::Policy::none())
        .build()?)
}
async fn token(params: &[(&str, &str)]) -> Result<Tokens> {
    let response = client()?.post(TOKEN_URL).form(params).send().await?;
    ensure!(
        response.status().is_success(),
        "Linear authorization failed ({}). Reconnect in Settings.",
        response.status()
    );
    Ok(response.json().await?)
}
async fn graphql(access: &str, query: &str, variables: &Value) -> Result<Value> {
    let response = client()?
        .post("https://api.linear.app/graphql")
        .bearer_auth(access)
        .json(&json!({"query":query,"variables":variables}))
        .send()
        .await?;
    let status = response.status();
    let reset = response
        .headers()
        .get("x-ratelimit-requests-reset")
        .and_then(|h| h.to_str().ok())
        .unwrap_or("")
        .to_owned();
    if status.as_u16() == 401 {
        bail!("Linear authorization expired. Reconnect in Settings.")
    }
    let body: Value = response.json().await?;
    if status.as_u16() == 429
        || body["errors"].as_array().is_some_and(|errors| {
            errors
                .iter()
                .any(|e| e["extensions"]["code"] == "RATELIMITED")
        })
    {
        bail!("Linear rate limit reached. Retry after the limit resets. {reset}");
    }
    ensure!(
        status.is_success() && body.get("errors").is_none() && body["data"].is_object(),
        "Linear could not read this resource ({}). Check your connection and access.",
        status
    );
    Ok(body["data"].clone())
}
pub async fn request(method: &str, params: &Value) -> Result<Value> {
    // Serialize rotating tokens, account replacement and disconnect in this agent.
    let _guard = LOCK.lock().await;
    match method {
        "linear.status" => return Ok(json!({"connection":load()?.map(|c|c.identity)})),
        "linear.begin" => {
            let client_id = field(params, "clientID")?.to_owned();
            let state = Uuid::new_v4().to_string();
            let verifier = format!("{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple());
            let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
            let mut url = Url::parse("https://linear.app/oauth/authorize")?;
            url.query_pairs_mut().extend_pairs([
                ("response_type", "code"),
                ("scope", "read"),
                ("redirect_uri", CALLBACK),
                ("client_id", &client_id),
                ("state", &state),
                ("code_challenge", &challenge),
                ("code_challenge_method", "S256"),
            ]);
            *PENDING.lock().await = Some(Consent {
                client_id,
                state,
                verifier,
                started: Instant::now(),
            });
            return Ok(json!({"url":url.as_str()}));
        }
        "linear.finish" => {
            let consent = PENDING
                .lock()
                .await
                .take()
                .context("Start Linear sign-in again.")?;
            ensure!(
                consent.started.elapsed() < Duration::from_secs(600)
                    && field(params, "state")? == consent.state,
                "Linear authorization expired or state did not match."
            );
            let tokens = token(&[
                ("grant_type", "authorization_code"),
                ("client_id", &consent.client_id),
                ("redirect_uri", CALLBACK),
                ("code", field(params, "code")?),
                ("code_verifier", &consent.verifier),
            ])
            .await?;
            let data = graphql(
                &tokens.access_token,
                "query { viewer { id } organization { id name } }",
                &json!({}),
            )
            .await?;
            let identity = json!({"viewer":field(&data["viewer"],"id")?,"organization":field(&data["organization"],"id")?,"name":field(&data["organization"],"name")?});
            save(&Connection {
                client_id: consent.client_id,
                expires_at: chrono::Utc::now().timestamp() + tokens.expires_in,
                tokens,
                identity: identity.clone(),
            })?;
            return Ok(json!({"connection":identity}));
        }
        "linear.disconnect" => {
            *PENDING.lock().await = None;
            match delete_generic_password(&service(), ACCOUNT) {
                Ok(()) => {}
                Err(e) if e.code() == -25300 => {}
                Err(e) => return Err(e.into()),
            }
            return Ok(json!({}));
        }
        _ => {}
    }
    let query = queries::operation(method, params)?;
    let mut connection = load()?.context("Connect Linear in Settings.")?;
    ensure!(
        params["connection"] == connection.identity,
        "Linear account changed. Reopen the view."
    );
    if connection.expires_at <= chrono::Utc::now().timestamp() + 60 {
        let tokens = token(&[
            ("grant_type", "refresh_token"),
            ("client_id", &connection.client_id),
            ("refresh_token", &connection.tokens.refresh_token),
        ])
        .await?;
        connection.expires_at = chrono::Utc::now().timestamp() + tokens.expires_in;
        connection.tokens = tokens;
        save(&connection)?;
    }
    graphql(
        &connection.tokens.access_token,
        &query,
        &params["variables"],
    )
    .await
}
