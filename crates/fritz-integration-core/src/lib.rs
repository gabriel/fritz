//! Shared contracts and bounded HTTPS transport for speech and language clients.
//! The host supplies credentials and owns the lifetime of each request future.
use base64::{Engine, engine::general_purpose::STANDARD};
use reqwest::{Method, Request, Response, Url, header};
use serde::de::DeserializeOwned;
use serde_json::Value;
use std::{fmt, time::Duration};

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    InvalidKey,
    InvalidInput,
    Denied,
    RateLimited,
    Rejected,
    Network,
    TooLarge,
    InvalidResponse,
}

// Never propagate arbitrary server bodies, URLs or library diagnostics to a host.
impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::InvalidKey => "Enter a valid API key without spaces or line breaks.",
            Self::InvalidInput => "Check the text, language code or voice selection.",
            Self::Denied => "Access denied. Check the key, permissions and quota.",
            Self::RateLimited => "Request limit reached. Try again later.",
            Self::Rejected => "The service rejected the request. Check your input.",
            Self::Network => "Could not reach the service. Check your connection.",
            Self::TooLarge => "Response too large. Try a shorter request.",
            Self::InvalidResponse => "Unexpected response. Check the key, permissions and input.",
        })
    }
}
impl std::error::Error for Error {}

/// Implementations receive sensitive requests. Do not log, redirect or replay them.
pub trait Transport: Sync {
    fn send(&self, request: Request) -> impl Future<Output = Result<Response>> + Send;
}

#[derive(Clone)]
pub struct Http(reqwest::Client);

impl Http {
    pub fn new() -> Result<Self> {
        reqwest::Client::builder()
            .https_only(true)
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(25))
            .read_timeout(Duration::from_secs(25))
            .timeout(Duration::from_secs(50))
            .build()
            .map(Self)
            .map_err(|_| Error::Network)
    }
}

impl Transport for Http {
    async fn send(&self, request: Request) -> Result<Response> {
        self.0.execute(request).await.map_err(|_| Error::Network)
    }
}

pub enum Auth {
    Bearer,
    Scheme(&'static str),
    Header(&'static str),
}

pub enum Body {
    Get,
    Json(Value),
    Form(String),
}

pub struct Client<'a, T: Transport = Http> {
    transport: &'a T,
    key: &'a str,
}

impl<'a, T: Transport> Client<'a, T> {
    pub fn new(transport: &'a T, key: &'a str) -> Result<Self> {
        if key.is_empty() || key.len() > 8192 || !key.bytes().all(|c| c.is_ascii_graphic()) {
            return Err(Error::InvalidKey);
        }
        Ok(Self { transport, key })
    }

    pub fn check_output(&self, value: &str, limit: usize) -> Result<()> {
        if value.is_empty() || value.len() > limit || value.contains(self.key) {
            return Err(Error::InvalidResponse);
        }
        Ok(())
    }

    pub async fn json<R: DeserializeOwned>(
        &self,
        endpoint: &str,
        auth: Auth,
        body: Body,
    ) -> Result<R> {
        let bytes = self
            .fetch(endpoint, auth, body, &[], "application/json", 2 << 20)
            .await?;
        Self::decode(&bytes)
    }

    fn decode<R: DeserializeOwned>(bytes: &[u8]) -> Result<R> {
        let value: Value = serde_json::from_slice(bytes).map_err(|_| Error::InvalidResponse)?;
        if !value["error"].is_null()
            || value["success"] == false
            || value["ok"] == false
            || value["errors"].as_array().is_some_and(|v| !v.is_empty())
            || value["errors"].as_object().is_some_and(|v| !v.is_empty())
        {
            return Err(Error::InvalidResponse);
        }
        serde_json::from_value(value).map_err(|_| Error::InvalidResponse)
    }

    pub async fn mp3(
        &self,
        endpoint: &str,
        auth: Auth,
        body: Value,
        headers: &[(&'static str, &'static str)],
    ) -> Result<Vec<u8>> {
        let bytes = self
            .fetch(
                endpoint,
                auth,
                Body::Json(body),
                headers,
                "audio/mpeg",
                MAX_AUDIO,
            )
            .await?;
        validate_audio(bytes)
    }

    pub async fn encoded_mp3(&self, endpoint: &str, body: Value) -> Result<Vec<u8>> {
        #[derive(serde::Deserialize)]
        struct Audio {
            audio_data: String,
        }
        let bytes = self
            .fetch(
                endpoint,
                Auth::Bearer,
                Body::Json(body),
                &[],
                "application/json",
                22 << 20,
            )
            .await?;
        let audio: Audio = Self::decode(&bytes)?;
        validate_audio(
            STANDARD
                .decode(audio.audio_data)
                .map_err(|_| Error::InvalidResponse)?,
        )
    }

    async fn fetch(
        &self,
        endpoint: &str,
        auth: Auth,
        body: Body,
        headers: &[(&'static str, &'static str)],
        accept: &'static str,
        limit: usize,
    ) -> Result<Vec<u8>> {
        let url = Url::parse(endpoint).map_err(|_| Error::InvalidInput)?;
        if url.scheme() != "https" || !url.username().is_empty() || url.password().is_some() {
            return Err(Error::InvalidInput);
        }
        let method = if matches!(body, Body::Get) {
            Method::GET
        } else {
            Method::POST
        };
        let mut request = Request::new(method, url);
        let (name, value) = match auth {
            Auth::Bearer => ("authorization", format!("Bearer {}", self.key)),
            Auth::Scheme(scheme) => ("authorization", format!("{scheme} {}", self.key)),
            Auth::Header(name) => (name, self.key.to_owned()),
        };
        let mut secret = header::HeaderValue::from_str(&value).map_err(|_| Error::InvalidKey)?;
        secret.set_sensitive(true);
        let fields = request.headers_mut();
        fields.insert(name, secret);
        fields.insert(header::ACCEPT, header::HeaderValue::from_static(accept));
        for &(name, value) in headers {
            fields.insert(name, header::HeaderValue::from_static(value));
        }
        match body {
            Body::Get => {}
            Body::Json(json) => {
                fields.insert(
                    header::CONTENT_TYPE,
                    header::HeaderValue::from_static("application/json"),
                );
                *request.body_mut() = Some(json.to_string().into());
            }
            Body::Form(form) => {
                fields.insert(
                    header::CONTENT_TYPE,
                    header::HeaderValue::from_static("application/x-www-form-urlencoded"),
                );
                *request.body_mut() = Some(form.into());
            }
        }
        let response = self.transport.send(request).await?;
        match response.status().as_u16() {
            200 => {}
            401 | 403 => return Err(Error::Denied),
            429 => return Err(Error::RateLimited),
            _ => return Err(Error::Rejected),
        }
        if accept == "audio/mpeg" {
            let mime = response
                .headers()
                .get(header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.split(';').next())
                .unwrap_or_default()
                .trim()
                .to_ascii_lowercase();
            if !matches!(
                mime.as_str(),
                "audio/mpeg" | "audio/mp3" | "application/octet-stream"
            ) {
                return Err(Error::InvalidResponse);
            }
        }
        read_body(response, limit).await
    }
}

/// Bound both declared and streamed response sizes before decoding.
pub async fn read_body(mut response: Response, limit: usize) -> Result<Vec<u8>> {
    if response
        .content_length()
        .is_some_and(|len| len > limit as u64)
    {
        return Err(Error::TooLarge);
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| Error::Network)? {
        if chunk.len() > limit - bytes.len() {
            return Err(Error::TooLarge);
        }
        bytes.extend_from_slice(&chunk);
    }
    if bytes.is_empty() {
        return Err(Error::InvalidResponse);
    }
    Ok(bytes)
}

pub fn check_text(text: &str, max: usize) -> Result<()> {
    if text.trim().is_empty() || text.chars().count() > max {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

pub fn check_translation(text: &str, target: &str) -> Result<()> {
    check_text(text, 1500)?;
    let (language, region) = target
        .split_once('-')
        .map_or((target, None), |(l, r)| (l, Some(r)));
    if !(2..=3).contains(&language.len())
        || !language.bytes().all(|b| b.is_ascii_alphabetic())
        || region.is_some_and(|r| {
            !(2..=4).contains(&r.len()) || !r.bytes().all(|b| b.is_ascii_alphabetic())
        })
    {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

pub trait Translation {
    fn translate(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
        target: &str,
    ) -> impl Future<Output = Result<String>> + Send;
}

const MAX_AUDIO: usize = 16 << 20;

fn validate_audio(bytes: Vec<u8>) -> Result<Vec<u8>> {
    if bytes.len() > MAX_AUDIO {
        return Err(Error::TooLarge);
    }
    if bytes.starts_with(b"ID3") || (bytes.len() > 2 && bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0)
    {
        Ok(bytes)
    } else {
        Err(Error::InvalidResponse)
    }
}

pub trait TextToSpeech {
    fn speak(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
    ) -> impl Future<Output = Result<Vec<u8>>> + Send;
}

pub trait SoundEffects {
    fn sound_effect(
        &self,
        client: &Client<'_, impl Transport>,
        prompt: &str,
    ) -> impl Future<Output = Result<Vec<u8>>> + Send;
}

#[derive(serde::Serialize, Debug, PartialEq)]
pub struct Detection {
    pub language: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub score: Option<String>,
}

pub trait LanguageDetection {
    fn detect(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
    ) -> impl Future<Output = Result<Vec<Detection>>> + Send;
}
