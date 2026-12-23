//! Cloudflare Workers static assets. The host freezes and approves the files and
//! destination, then saves the newly created Worker ID before calling deploy.
use base64::{Engine, engine::general_purpose::STANDARD};
use fritz_integration_core::{Error as TransportError, read_body};
pub use fritz_integration_core::{Http, Transport};
use reqwest::{
    Method, Request, Url,
    header::{AUTHORIZATION, CONTENT_TYPE, HeaderValue},
};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("Check the Cloudflare account ID, token and site name.")]
    InvalidInput,
    #[error("Use a static site with index.html, up to 200 files and 16 MiB total.")]
    InvalidSite,
    #[error("Cloudflare did not confirm the request. Check Workers access and the site name.")]
    InvalidResponse,
    #[error("Set up a workers.dev subdomain in Cloudflare first.")]
    NoSubdomain,
    #[error(
        "Cloudflare’s public destination changed. Check the Worker and workers.dev settings before publishing."
    )]
    Changed,
    #[error(
        "Deployment unconfirmed. Check Cloudflare Workers before trying again. Do not retry automatically."
    )]
    Unconfirmed,
    #[error(transparent)]
    Transport(#[from] TransportError),
}

pub type Result<T> = std::result::Result<T, Error>;

pub struct Asset {
    pub data: Vec<u8>,
    pub content_type: String,
}

pub type Site = BTreeMap<String, Asset>;

#[derive(Deserialize)]
struct Worker {
    id: String,
    name: String,
    subdomain: Route,
}

#[derive(Deserialize)]
struct Route {
    enabled: bool,
    url: Option<String>,
}

fn label(s: &str) -> bool {
    (1..=63).contains(&s.len())
        && !s.starts_with('-')
        && !s.ends_with('-')
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

fn worker_id(s: &str) -> bool {
    (32..=36).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
}

fn valid_jwt(s: &str) -> bool {
    (1..=16_384).contains(&s.len())
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}

pub struct Workers<'a, T: Transport = Http> {
    http: &'a T,
    account: &'a str,
    token: &'a str,
}

impl<'a, T: Transport> Workers<'a, T> {
    pub fn new(http: &'a T, account: &'a str, token: &'a str) -> Result<Self> {
        if account.len() != 32
            || !account.bytes().all(|b| b.is_ascii_hexdigit())
            || !(1..=512).contains(&token.len())
            || !token
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b))
        {
            return Err(Error::InvalidInput);
        }
        Ok(Self {
            http,
            account,
            token,
        })
    }

    async fn send<R: DeserializeOwned>(
        &self,
        path: &str,
        body: Option<Vec<u8>>,
        upload: Option<&str>,
    ) -> Result<R> {
        #[derive(Deserialize)]
        struct Envelope<R> {
            success: bool,
            result: Option<R>,
        }
        let url = Url::parse(&format!(
            "https://api.cloudflare.com/client/v4/accounts/{}/workers/{path}",
            self.account
        ))
        .map_err(|_| Error::InvalidInput)?;
        let mut request = Request::new(
            if body.is_some() {
                Method::POST
            } else {
                Method::GET
            },
            url,
        );
        let mut auth = HeaderValue::from_str(&format!("Bearer {}", upload.unwrap_or(self.token)))
            .map_err(|_| Error::InvalidInput)?;
        auth.set_sensitive(true);
        request.headers_mut().insert(AUTHORIZATION, auth);
        if let Some(body) = body {
            let mime = if upload.is_some() {
                "multipart/form-data; boundary=fritz-assets"
            } else {
                "application/json"
            };
            request
                .headers_mut()
                .insert(CONTENT_TYPE, HeaderValue::from_static(mime));
            *request.body_mut() = Some(body.into());
        }
        let response = self.http.send(request).await?;
        match response.status().as_u16() {
            200 | 201 => {}
            202 if upload.is_some() => {}
            401 | 403 => return Err(TransportError::Denied.into()),
            429 => return Err(TransportError::RateLimited.into()),
            _ => return Err(Error::InvalidResponse),
        }
        let envelope: Envelope<R> = serde_json::from_slice(&read_body(response, 2 << 20).await?)
            .map_err(|_| Error::InvalidResponse)?;
        envelope
            .result
            .filter(|_| envelope.success)
            .ok_or(Error::InvalidResponse)
    }

    async fn post<R: DeserializeOwned>(&self, path: &str, body: Value) -> Result<R> {
        self.send(path, Some(body.to_string().into_bytes()), None)
            .await
    }

    pub async fn subdomain(&self) -> Result<String> {
        #[derive(Deserialize)]
        struct Domain {
            subdomain: Option<String>,
        }
        let domain: Domain = self.send("subdomain", None, None).await?;
        domain
            .subdomain
            .filter(|s| label(s) && s != self.token)
            .ok_or(Error::NoSubdomain)
    }

    /// Create a fresh Worker only. A name collision must not authorize a replacement.
    pub async fn create(&self, name: &str, subdomain: &str) -> Result<String> {
        if !label(name) || !label(subdomain) {
            return Err(Error::InvalidInput);
        }
        if self.subdomain().await? != subdomain {
            return Err(Error::Changed);
        }
        let worker:Worker=self.post("workers", json!({
            "name":name,"subdomain":{"enabled":true,"previews_enabled":false},
            "logpush":false,"observability":{"enabled":false},"tags":["fritz"],"tail_consumers":[]
        })).await?;
        worker.verify(name, subdomain)?;
        if worker.id == self.token {
            return Err(Error::InvalidResponse);
        }
        Ok(worker.id)
    }

    /// Recheck the pinned ID and public URL before sending any reviewed assets.
    pub async fn deploy(&self, name: &str, subdomain: &str, id: &str, files: &Site) -> Result<()> {
        #[derive(Deserialize)]
        struct Version {
            id: String,
        }
        if !label(name) || !label(subdomain) || !worker_id(id) {
            return Err(Error::InvalidInput);
        }
        let worker: Worker = self.send(&format!("workers/{id}"), None, None).await?;
        if worker.id != id {
            return Err(Error::Changed);
        }
        worker.verify(name, subdomain)?;
        let jwt = self.upload(name, files).await?;
        let version: Version = self
            .post(
                &format!("workers/{id}/versions?deploy=true"),
                json!({"compatibility_date":"2025-04-01","assets":{"jwt":jwt}}),
            )
            .await
            .map_err(|_| Error::Unconfirmed)?;
        if version.id.is_empty() {
            return Err(Error::Unconfirmed);
        }
        Ok(())
    }

    async fn upload(&self, name: &str, files: &Site) -> Result<String> {
        #[derive(Deserialize)]
        struct Session {
            jwt: String,
            buckets: Vec<Vec<String>>,
        }
        #[derive(Deserialize)]
        struct Receipt {
            jwt: Option<String>,
        }
        if files.len() > 200
            || files
                .get("/index.html")
                .is_none_or(|asset| asset.data.is_empty())
        {
            return Err(Error::InvalidSite);
        }
        let mut remaining: usize = 16 << 20;
        let mut manifest = BTreeMap::new();
        let mut pending = HashMap::new();
        for (path, asset) in files {
            remaining = remaining
                .checked_sub(asset.data.len())
                .ok_or(Error::InvalidSite)?;
            let mime = &asset.content_type;
            if !path.starts_with('/')
                || path.len() > 4096
                || path[1..].split('/').any(|p| {
                    p.is_empty()
                        || p.starts_with('.')
                        || !p
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"._~ -".contains(&b))
                })
                || mime.is_empty()
                || mime.len() > 128
                || !mime.bytes().all(|b| b.is_ascii_graphic() || b == b' ')
            {
                return Err(Error::InvalidSite);
            }
            // Preserve the app's existing asset identities across the migration.
            let digest = Sha256::new()
                .chain_update(mime.as_bytes())
                .chain_update([0])
                .chain_update(&asset.data)
                .finalize();
            let hash = format!(
                "{:032x}",
                u128::from_be_bytes(digest[..16].try_into().unwrap())
            );
            manifest.insert(path, json!({"hash":hash,"size":asset.data.len()}));
            pending.insert(hash, asset);
        }
        let session: Session = self
            .post(
                &format!("scripts/{name}/assets-upload-session"),
                json!({"manifest":manifest}),
            )
            .await?;
        if !valid_jwt(&session.jwt) {
            return Err(Error::InvalidResponse);
        }
        if session.buckets.is_empty() {
            return Ok(session.jwt);
        }
        let mut completion = None;
        for bucket in session.buckets {
            if bucket.is_empty() || completion.is_some() {
                return Err(Error::InvalidResponse);
            }
            // Standard base64 cannot contain the hyphen in the boundary.
            let mut body = String::new();
            for hash in bucket {
                let asset = pending.remove(&hash).ok_or(Error::InvalidResponse)?;
                body.push_str(&format!("--fritz-assets\r\nContent-Disposition: form-data; name=\"{hash}\"; filename=\"{hash}\"\r\nContent-Type: {}\r\n\r\n",asset.content_type));
                STANDARD.encode_string(&asset.data, &mut body);
                body.push_str("\r\n");
            }
            body.push_str("--fritz-assets--\r\n");
            let receipt: Receipt = self
                .send(
                    "assets/upload?base64=true",
                    Some(body.into_bytes()),
                    Some(&session.jwt),
                )
                .await?;
            completion = receipt.jwt;
        }
        completion
            .filter(|s| valid_jwt(s))
            .ok_or(Error::InvalidResponse)
    }
}

impl Worker {
    fn verify(&self, name: &str, subdomain: &str) -> Result<()> {
        if !worker_id(&self.id)
            || self.name != name
            || !self.subdomain.enabled
            || self.subdomain.url.as_deref()
                != Some(&format!("https://{name}.{subdomain}.workers.dev"))
        {
            return Err(Error::Changed);
        }
        Ok(())
    }
}
