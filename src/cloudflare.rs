//! Private macOS host operations. Only the host sees the credential and site snapshot.
use anyhow::{Result, anyhow, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use fritz_cloudflare::{Asset, Http, Site, Workers};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::BTreeMap;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Account<'a> {
    account: &'a str,
    token: &'a str,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Create<'a> {
    account: &'a str,
    token: &'a str,
    name: &'a str,
    subdomain: &'a str,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct File<'a> {
    data: &'a str,
    #[serde(rename = "type")]
    mime: &'a str,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Deploy<'a> {
    account: &'a str,
    token: &'a str,
    name: &'a str,
    subdomain: &'a str,
    worker: &'a str,
    #[serde(borrow)]
    files: BTreeMap<&'a str, File<'a>>,
}

fn parse<'a, T: Deserialize<'a>>(params: &'a Value) -> Result<T> {
    T::deserialize(params).map_err(|_| anyhow!("Invalid Cloudflare request."))
}

pub async fn request(method: &str, params: &Value) -> Result<Value> {
    let http = Http::new()?;
    let (seconds, timeout) = match method {
        "cloudflare.subdomain" => {
            let a: Account = parse(params)?;
            let subdomain = Workers::new(&http, a.account, a.token)?.subdomain().await?;
            return Ok(json!({"subdomain":subdomain}));
        }
        "cloudflare.create" => (
            50,
            "Worker creation unconfirmed. Check Cloudflare Workers before trying again.",
        ),
        "cloudflare.deploy" => (
            110,
            "Deployment unconfirmed. Check Cloudflare Workers before trying again. Do not retry automatically.",
        ),
        _ => return Err(anyhow!("Unknown Cloudflare operation.")),
    };
    // Bound both phases within the desktop tool relay's 180-second budget.
    tokio::time::timeout(std::time::Duration::from_secs(seconds), async {
        if method == "cloudflare.create" {
            let c: Create = parse(params)?;
            let worker = Workers::new(&http, c.account, c.token)?
                .create(c.name, c.subdomain)
                .await?;
            return Ok(json!({"worker":worker}));
        }
        let d: Deploy = parse(params)?;
        ensure!(d.files.len() <= 200, "Too many site files.");
        let mut files = Site::new();
        let mut remaining: usize = 16 << 20;
        for (path, file) in d.files {
            let data = STANDARD
                .decode(file.data)
                .map_err(|_| anyhow!("Invalid site asset."))?;
            remaining = remaining
                .checked_sub(data.len())
                .ok_or_else(|| anyhow!("Site exceeds 16 MiB."))?;
            files.insert(
                path.to_owned(),
                Asset {
                    data,
                    content_type: file.mime.to_owned(),
                },
            );
        }
        Workers::new(&http, d.account, d.token)?
            .deploy(d.name, d.subdomain, d.worker, &files)
            .await?;
        Ok(json!({"deployed":true}))
    })
    .await
    .map_err(|_| anyhow!("{timeout}"))?
}
