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
use std::sync::Mutex as SyncMutex;
use std::time::{Duration, Instant};
use std::{
    fs::{File, OpenOptions},
    os::unix::fs::OpenOptionsExt,
    path::PathBuf,
};
use tokio::sync::Mutex;
use uuid::Uuid;

const CALLBACK: &str = "fritz://linear/oauth/callback";
const ACCOUNT: &str = "oauth-v1";
const TOKEN_URL: &str = "https://api.linear.app/oauth/token";
static RATE_RESET: SyncMutex<i64> = SyncMutex::new(0);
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
    #[serde(default)]
    scope: Option<Scope>,
}
#[derive(Deserialize, Serialize)]
#[serde(untagged)]
enum Scope {
    Text(String),
    List(Vec<String>),
}
impl Tokens {
    fn can_write(&self) -> bool {
        let has = |scope: &str| match &self.scope {
            Some(Scope::Text(text)) => text
                .split(|c: char| c.is_whitespace() || c == ',')
                .any(|s| s == scope),
            Some(Scope::List(scopes)) => scopes.iter().any(|s| s == scope),
            None => false,
        };
        has("write") || (has("issues:create") && has("comments:create"))
    }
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
// Every Fritz agent sharing this Keychain service must serialize rotation and revocation,
// even when the app's SQLite data directory is overridden.
fn credential_lock() -> Result<File> {
    let directory = PathBuf::from(std::env::var_os("HOME").context("Missing user home directory")?)
        .join("Library/Caches/dev.fritz.linear");
    std::fs::create_dir_all(&directory)?;
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(directory.join(service()))?;
    fs2::FileExt::try_lock_exclusive(&file)
        .context("Another Fritz process is using this Linear account. Try again.")?;
    Ok(file)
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
    if let Err(error) = response.error_for_status_ref() {
        return Err(error).context("Linear authorization failed. Reconnect in Settings.");
    }
    ensure!(
        response.status().is_success(),
        "Linear authorization failed ({}). Reconnect in Settings.",
        response.status()
    );
    Ok(response.json().await?)
}
async fn graphql(access: &str, query: &str, variables: &Value) -> Result<Value> {
    let now = chrono::Utc::now().timestamp();
    let reset = *RATE_RESET.lock().expect("rate limit lock");
    ensure!(
        now >= reset,
        "Linear rate limit reached. Retry after {}.",
        chrono::DateTime::from_timestamp(reset, 0).unwrap_or_default()
    );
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
        .and_then(|s| s.parse::<i64>().ok())
        .map(|ms| ms / 1000 + 1);
    let retry_after = response
        .headers()
        .get("retry-after")
        .and_then(|h| h.to_str().ok())
        .and_then(|s| s.parse::<i64>().ok())
        .and_then(|delay| now.checked_add(delay));
    let limited = || {
        let until = retry_after
            .or(reset)
            .filter(|t| *t > now)
            .unwrap_or(now + 60);
        *RATE_RESET.lock().expect("rate limit lock") = until;
        anyhow::anyhow!(
            "Linear rate limit reached. Retry after {}.",
            chrono::DateTime::from_timestamp(until, 0).unwrap_or_default()
        )
    };
    if status.as_u16() == 429 {
        return Err(limited());
    }
    if status.as_u16() == 401 {
        bail!("Linear authorization expired. Reconnect in Settings.");
    }
    if status.as_u16() == 403 || status.as_u16() == 404 {
        bail!("Linear resource unavailable.");
    }
    let body: Value = response.json().await?;
    if let Some(errors) = body["errors"].as_array() {
        for error in errors {
            match error["extensions"]["code"].as_str() {
                Some("RATELIMITED") => return Err(limited()),
                Some("FORBIDDEN" | "NOT_FOUND" | "ENTITY_NOT_FOUND") => {
                    bail!("Linear resource unavailable.")
                }
                Some("AUTHENTICATION_ERROR") => {
                    bail!("Linear authorization expired. Reconnect in Settings.")
                }
                _ => {}
            }
            if error["extensions"]["type"] == "entity not found" {
                bail!("Linear resource unavailable.");
            }
        }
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
    let _credential_lock = credential_lock()?;
    match method {
        "linear.status" => {
            let connection = load()?;
            return Ok(json!({
                "canWrite": connection.as_ref().is_some_and(|c| c.tokens.can_write()),
                "connection": connection.map(|c| c.identity)
            }));
        }
        "linear.begin" => {
            let client_id = field(params, "clientID")?.to_owned();
            let state = Uuid::new_v4().to_string();
            let verifier = format!("{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple());
            let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
            let mut url = Url::parse("https://linear.app/oauth/authorize")?;
            let scope = if params["enableWriting"] == true {
                url.query_pairs_mut().append_pair("prompt", "consent");
                "read,issues:create,comments:create"
            } else {
                "read"
            };
            url.query_pairs_mut().extend_pairs([
                ("response_type", "code"),
                ("scope", scope),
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
            let can_write = tokens.can_write();
            save(&Connection {
                client_id: consent.client_id,
                expires_at: chrono::Utc::now().timestamp() + tokens.expires_in,
                tokens,
                identity: identity.clone(),
            })?;
            return Ok(json!({"connection":identity,"canWrite":can_write}));
        }
        "linear.disconnect" => {
            *PENDING.lock().await = None;
            let mut revoked = true;
            if let Some(connection) = load()? {
                revoked = client()?
                    .post("https://api.linear.app/oauth/revoke")
                    .form(&[
                        ("token", connection.tokens.refresh_token.as_str()),
                        ("token_type_hint", "refresh_token"),
                    ])
                    .send()
                    .await
                    .is_ok_and(|response| response.status().is_success());
            }
            match delete_generic_password(&service(), ACCOUNT) {
                Ok(()) => {}
                Err(e) if e.code() == -25300 => {}
                Err(e) => return Err(e.into()),
            }
            return Ok(json!({"revoked":revoked}));
        }
        _ => {}
    }
    let mutation = queries::mutation(method, &params["variables"])?;
    let (query, variables, writing) = match mutation {
        Some((query, variables)) => (query.to_owned(), variables, true),
        None => (
            queries::operation(method, params)?,
            params["variables"].clone(),
            false,
        ),
    };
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
        .await;
        let tokens = match tokens {
            Ok(tokens) => tokens,
            Err(e)
                if e.downcast_ref::<reqwest::Error>()
                    .and_then(reqwest::Error::status)
                    .is_some_and(|status| matches!(status.as_u16(), 400 | 401 | 403)) =>
            {
                return Ok(json!({"failure":"reconnect"}));
            }
            Err(e)
                if e.downcast_ref::<reqwest::Error>()
                    .is_some_and(|e| e.is_connect() || e.is_timeout()) =>
            {
                return Ok(json!({"failure":"offline"}));
            }
            Err(e) => return Err(e),
        };
        connection.expires_at = chrono::Utc::now().timestamp() + tokens.expires_in;
        connection.tokens = tokens;
        save(&connection)?;
    }
    ensure!(
        !writing || connection.tokens.can_write(),
        "Enable Linear writing in Settings."
    );
    let result = graphql(&connection.tokens.access_token, &query, &variables).await;
    match result {
        Ok(data) => Ok(json!({"data":data})),
        Err(e)
            if !writing
                && e.downcast_ref::<reqwest::Error>()
                    .is_some_and(|e| e.is_connect() || e.is_timeout()) =>
        {
            Ok(json!({"failure":"offline"}))
        }
        Err(e) if e.to_string() == "Linear authorization expired. Reconnect in Settings." => {
            Ok(json!({"failure":"reconnect"}))
        }
        Err(e) if e.to_string() == "Linear resource unavailable." => {
            Ok(json!({"failure":"unavailable"}))
        }
        Err(e) if writing && e.downcast_ref::<reqwest::Error>().is_some() => {
            bail!(
                "Linear did not confirm the write. Check the issue in Linear before trying again."
            )
        }
        Err(e) => Err(e),
    }
}
