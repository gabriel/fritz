//! URL construction for public, revision-pinned GGUF files.
use anyhow::{Context, Result};
use reqwest::Url;

pub const HUB: &str = "https://huggingface.co";

pub struct Repository {
    owner: String,
    name: String,
}

impl Repository {
    pub fn parse(input: &str) -> Result<Self> {
        let input = input.trim().trim_end_matches('/');
        let path = if let Some(path) = input.strip_prefix("https://huggingface.co/") {
            path.split(['?', '#'])
                .next()
                .unwrap_or_default()
                .trim_end_matches('/')
        } else {
            input
        };
        let (owner, name) = path
            .split_once('/')
            .filter(|(owner, name)| valid_slug(owner) && valid_slug(name))
            .context("Enter a Hugging Face model repository URL or an owner/model ID.")?;
        Ok(Self {
            owner: owner.into(),
            name: name.into(),
        })
    }

    pub fn id(&self) -> String {
        format!("{}/{}", self.owner, self.name)
    }

    pub fn url(&self) -> Url {
        Url::parse(&format!("{HUB}/{}", self.id())).expect("validated Hub repository")
    }

    pub fn download_url(&self, revision: &str, file: &str) -> Url {
        let mut url = self.url();
        url.path_segments_mut()
            .expect("Hub URL has path segments")
            .extend(["resolve", revision])
            .extend(file.split('/'));
        url
    }
}

fn valid_slug(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 96
        && !matches!(value, "." | "..")
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"-_.".contains(&byte))
}
