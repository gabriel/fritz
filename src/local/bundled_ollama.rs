//! The pinned Ollama helper is owned by the local chat or API process using it.
use anyhow::{Context, Result, bail, ensure};
use futures_util::StreamExt;
use reqwest::{Client, Response, StatusCode};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    net::SocketAddr,
    os::unix::fs::{FileExt, MetadataExt},
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::{
    fs::File,
    io::{AsyncReadExt, BufReader},
    process::{Child, Command},
};

pub(crate) struct Server {
    child: Child,
    base: String,
    client: Client,
}

impl Drop for Server {
    fn drop(&mut self) {
        // Ollama owns model runner descendants. Reap the isolated process group
        // if the Fritz request is cancelled or the owning harness disconnects.
        if let Some(pid) = self.child.id() {
            unsafe { libc::kill(-(pid as libc::pid_t), libc::SIGKILL) };
        }
    }
}

impl Server {
    pub(crate) async fn start(directory: &Path, quantize_kv_cache: bool) -> Result<Self> {
        let executable = executable()?;
        tokio::fs::create_dir_all(directory.join("home")).await?;
        let mut child = Command::new(&executable)
            .arg("serve")
            .env_clear()
            .env("HOME", directory.join("home"))
            .env("PATH", "/usr/bin:/bin")
            .env("OLLAMA_HOST", "127.0.0.1:0")
            .env("OLLAMA_MODELS", directory.join("models"))
            .env("OLLAMA_NO_CLOUD", "1")
            .env("OLLAMA_NOPRUNE", "1")
            .env("OLLAMA_MAX_LOADED_MODELS", "1")
            .env("OLLAMA_NUM_PARALLEL", "1")
            .env(
                "OLLAMA_KV_CACHE_TYPE",
                if quantize_kv_cache { "q8_0" } else { "f16" },
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .process_group(0)
            .kill_on_drop(true)
            .spawn()
            .context("Could not launch Fritz’s bundled Ollama server")?;
        let mut logs = BufReader::new(child.stderr.take().context("Missing Ollama startup pipe")?);
        // Pass the child into the owner before awaiting, so cancellation also
        // terminates any runners already started during hardware discovery.
        let mut server = Self {
            child,
            base: String::new(),
            client: Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .connect_timeout(Duration::from_secs(5))
                .build()?,
        };
        let address = tokio::time::timeout(Duration::from_secs(25), async {
            while let Some(line) = crate::harness_client::read_line(&mut logs, 65_536).await? {
                if let Some(address) = line
                    .split_once("Listening on ")
                    .and_then(|(_, text)| text.split_whitespace().next())
                {
                    let address: SocketAddr = address
                        .parse()
                        .context("Ollama reported an invalid listener address")?;
                    ensure!(
                        address.ip().is_loopback() && address.port() != 0,
                        "Ollama did not bind a loopback listener"
                    );
                    return Ok(address);
                }
            }
            bail!("The bundled Ollama server exited before startup. Rebuild or reinstall Fritz.")
        })
        .await
        .context("The bundled Ollama server did not start in time")??;
        tokio::spawn(async move {
            let _ = tokio::io::copy(&mut logs, &mut tokio::io::sink()).await;
        });
        server.base = format!("http://{address}");
        tokio::time::timeout(Duration::from_secs(40), async {
            loop {
                if server
                    .client
                    .get(server.url("/api/version"))
                    .timeout(Duration::from_secs(2))
                    .send()
                    .await
                    .is_ok_and(|r| r.status().is_success())
                {
                    break;
                }
                if server.child.try_wait()?.is_some() {
                    bail!("The bundled Ollama server exited during startup");
                }
                tokio::time::sleep(Duration::from_millis(40)).await;
            }
            Ok(())
        })
        .await
        .context("The bundled Ollama server did not become ready")??;
        Ok(server)
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base)
    }

    pub(super) async fn post(&self, path: &str, request: &Value) -> Result<Response> {
        let response = self
            .client
            .post(self.url(path))
            .json(request)
            .send()
            .await
            .context("The bundled Ollama server disconnected")?;
        checked(response).await
    }

    pub(crate) async fn register_gguf(&self, id: &str, path: &Path) -> Result<String> {
        let paths = gguf_files(path)?;
        let mut identity = Sha256::new();
        identity.update(id.as_bytes());
        let mut sources = Vec::new();
        for path in paths {
            let file = crate::model_storage::use_file(&path)?;
            validate_gguf(&file)?;
            let metadata = file
                .metadata()
                .context("Could not read the chat model file")?;
            identity.update(format!(
                ":{}:{}:{}:{}:{}",
                metadata.dev(),
                metadata.ino(),
                metadata.len(),
                metadata.mtime(),
                metadata.mtime_nsec()
            ));
            sources.push((path, metadata.len(), file));
        }
        let model = format!("fritz-import-{}", hex::encode(identity.finalize()));
        let show = self
            .client
            .post(self.url("/api/show"))
            .json(&json!({"model":model}))
            .send()
            .await?;
        if show.status().is_success() {
            return Ok(model);
        }
        if show.status() != StatusCode::NOT_FOUND {
            checked(show).await?;
        }
        let mut files = serde_json::Map::new();
        for (path, size, _guard) in &sources {
            let filename = path
                .file_name()
                .and_then(|name| name.to_str())
                .context("The GGUF has no usable filename")?;
            files.insert(
                filename.to_owned(),
                json!(self.upload_gguf(path, *size).await?),
            );
        }
        let result: Value = self
            .post(
                "/api/create",
                &json!({
                    "model":model, "files":files, "stream":false
                }),
            )
            .await?
            .json()
            .await?;
        ensure!(
            result["status"] == "success",
            "Ollama did not register the GGUF"
        );
        Ok(model)
    }

    async fn upload_gguf(&self, path: &Path, size: u64) -> Result<String> {
        let mut file = File::open(path).await?;
        let mut hash = Sha256::new();
        let mut bytes = vec![0u8; 1024 * 1024];
        loop {
            let count = file.read(&mut bytes).await?;
            if count == 0 {
                break;
            }
            hash.update(&bytes[..count]);
        }
        let digest = format!("sha256:{}", hex::encode(hash.finalize()));
        let blob = self.url(&format!("/api/blobs/{digest}"));
        let existing = self.client.head(&blob).send().await?;
        if existing.status() == StatusCode::NOT_FOUND {
            let file = File::open(path).await?;
            let chunks = futures_util::stream::try_unfold(file, |mut file| async {
                let mut buffer = vec![0u8; 1024 * 1024];
                let count = file.read(&mut buffer).await?;
                buffer.truncate(count);
                Ok::<_, std::io::Error>((count != 0).then_some((buffer, file)))
            });
            let uploaded = self
                .client
                .post(blob)
                .header(reqwest::header::CONTENT_LENGTH, size)
                .body(reqwest::Body::wrap_stream(chunks))
                .send()
                .await?;
            checked(uploaded)
                .await
                .context("Could not copy the installed GGUF into Ollama storage")?;
        } else {
            checked(existing).await?;
        }
        Ok(digest)
    }

    pub(super) async fn stop(mut self) {
        if let Some(pid) = self.child.id() {
            unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM) };
            let _ = tokio::time::timeout(Duration::from_secs(5), self.child.wait()).await;
        }
    }

    pub(super) async fn allocation(&self, model: &str) -> Result<(Option<usize>, Option<usize>)> {
        let models: Value = checked(self.client.get(self.url("/api/ps")).send().await?)
            .await?
            .json()
            .await?;
        let entry = models["models"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|entry| entry["name"] == model || entry["name"] == format!("{model}:latest"));
        let number = |key| {
            entry
                .and_then(|entry| entry.get(key))
                .and_then(Value::as_u64)
                .and_then(|value| usize::try_from(value).ok())
                .filter(|value| *value > 0)
        };
        Ok((number("context_length"), number("size")))
    }
}

#[derive(Deserialize)]
pub(crate) struct Installed {
    name: String,
    pub(crate) digest: String,
    pub(crate) size: u64,
}

pub(crate) fn validate_gguf(file: &std::fs::File) -> Result<()> {
    let mut magic = [0u8; 4];
    file.read_exact_at(&mut magic, 0)
        .context("Could not load the installed GGUF: the file header is incomplete")?;
    ensure!(
        magic == *b"GGUF",
        "Could not load the installed GGUF: invalid file header"
    );
    Ok(())
}

pub(crate) fn gguf_files(path: &Path) -> Result<Vec<PathBuf>> {
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .context("Choose a file with a Unicode name")?;
    let Some((stem, extension)) = name.rsplit_once('.') else {
        bail!("Choose a GGUF file.");
    };
    ensure!(
        extension.eq_ignore_ascii_case("gguf"),
        "Choose a GGUF file."
    );
    let parts = stem.rsplit_once("-of-").and_then(|(prefix, total)| {
        let (base, index) = prefix.rsplit_once('-')?;
        (index.len() == 5 && total.len() == 5).then_some((base, index, total))
    });
    let Some((base, index, total)) = parts else {
        return Ok(vec![path.to_owned()]);
    };
    let index: usize = index.parse().context("Invalid GGUF shard number")?;
    let count: usize = total.parse().context("Invalid GGUF shard count")?;
    ensure!(
        index > 0 && index <= count && count <= 1024,
        "Invalid GGUF shard count"
    );
    (1..=count)
        .map(|part| {
            let filename = format!("{base}-{part:05}-of-{total}.{extension}");
            let file = path.with_file_name(&filename);
            ensure!(
                file.is_file(),
                "Missing GGUF shard {filename}. Keep all shards in the same folder."
            );
            Ok(file)
        })
        .collect()
}

impl Server {
    pub(crate) async fn show(&self, model: &str) -> Result<Value> {
        Ok(self
            .post("/api/show", &json!({"model":model}))
            .await?
            .json()
            .await?)
    }

    pub(crate) async fn pull(
        &self,
        name: &str,
        emit: &(impl Fn(Value) + Sync),
    ) -> Result<Installed> {
        let mut bytes = self
            .post("/api/pull", &json!({"model":name,"stream":true}))
            .await?
            .bytes_stream();
        let mut line = Vec::new();
        let mut completed = false;
        while let Some(chunk) = bytes.next().await {
            for piece in chunk?.split_inclusive(|byte| *byte == b'\n') {
                line.extend_from_slice(piece);
                ensure!(
                    line.len() <= 65_536,
                    "Ollama returned an oversized download event"
                );
                if !piece.ends_with(b"\n") {
                    continue;
                }
                let event: Value = serde_json::from_slice(&line)?;
                line.clear();
                if let Some(error) = event["error"].as_str() {
                    bail!("Could not download {name}: {error}");
                }
                completed |= event["status"] == "success";
                if let (Some(total), Some(downloaded)) =
                    (event["total"].as_u64(), event["completed"].as_u64())
                {
                    emit(
                        json!({"type":"progress","status":"downloading","total":total,"downloaded":downloaded}),
                    );
                }
            }
        }
        ensure!(completed, "Ollama did not finish downloading {name}");
        let list: Value = checked(self.client.get(self.url("/api/tags")).send().await?)
            .await?
            .json()
            .await?;
        let models: Vec<Installed> = serde_json::from_value(list["models"].clone())?;
        models
            .into_iter()
            .find(|model| model.name == name)
            .context("The downloaded Ollama tag is missing")
    }
}

async fn checked(response: Response) -> Result<Response> {
    if response.status().is_success() {
        return Ok(response);
    }
    let status = response.status();
    let body: Value = response.json().await.unwrap_or_default();
    bail!(
        "Ollama ({status}): {}",
        body["error"]
            .as_str()
            .unwrap_or("The local request failed.")
    );
}

fn executable() -> Result<PathBuf> {
    let current = std::env::current_exe()?;
    let resources = current
        .parent()
        .context("Missing Fritz executable directory")?;
    let helper = resources.join("Ollama/ollama");
    ensure!(
        helper.is_file(),
        "Bundled Ollama is missing. Run the Fritz app build and use its bundled CLI."
    );
    Ok(helper)
}
