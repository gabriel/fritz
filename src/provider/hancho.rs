//! A running Hancho is a transient chat target. Its identity is stable across
//! launches, but it has no provider registry entry, URL or saved credential.
use super::{Connection, ProviderApi, ProviderKind};
use anyhow::{Context, Result, bail, ensure};
use http_body_util::{BodyExt, Full, Limited};
use hyper::{Request, StatusCode, body::Bytes, client::conn::http1};
use hyper_util::rt::TokioIo;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{io::ErrorKind, time::Duration};
use tokio::{io::AsyncReadExt, net::UnixStream, task::JoinSet, time::timeout};
use uuid::{Uuid, uuid};

const EDITIONS: [(Uuid, &str); 2] = [
    (
        uuid!("45b70386-9691-40f7-b88f-397b01ae34d1"),
        "dev.fritz.Hancho",
    ),
    (
        uuid!("63b71905-2015-40b2-b5bb-ba6fc390ab5b"),
        "dev.fritz.Hancho.debug",
    ),
];
const CONNECT_LIMIT: Duration = Duration::from_secs(3);

pub(crate) fn connection(id: &str, model: &str) -> Option<Connection> {
    let id = Uuid::parse_str(id).ok()?;
    EDITIONS
        .iter()
        .any(|entry| entry.0 == id)
        .then(|| Connection {
            id,
            name: "Hancho".into(),
            provider: ProviderKind::OpenaiCompatible,
            base_url: None,
            model_id: model.into(),
        })
}

pub(crate) fn is_private(connection: &Connection) -> bool {
    connection.provider == ProviderKind::OpenaiCompatible
        && connection.base_url.is_none()
        && EDITIONS.iter().any(|entry| entry.0 == connection.id)
}

// Registry validation still rejects URL-less OpenAI-compatible connections.
pub(crate) fn validate_chat_connection(connection: &Connection) -> Result<()> {
    if is_private(connection) {
        ensure!(
            !connection.model_id.trim().is_empty(),
            "Choose the running model in Hancho."
        );
        return Ok(());
    }
    connection.validate()
}

#[cfg(target_os = "macos")]
fn verify(socket: &UnixStream, identifier: &str) -> Result<()> {
    use core_foundation::{base::TCFType, data::CFData};
    use security_framework::os::macos::code_signing::{
        Flags, GuestAttributes, SecCode, SecRequirement,
    };
    use std::os::fd::AsRawFd;

    // Check the connected peer, never a PID or identity from a discovery file.
    ensure!(
        socket.peer_cred()?.uid() == unsafe { libc::geteuid() },
        "Different Hancho user."
    );
    let mut token = [0u8; 32];
    let mut len = token.len() as libc::socklen_t;
    // SAFETY: the connected fd stays live and the supplied length matches the buffer.
    let result = unsafe {
        libc::getsockopt(
            socket.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERTOKEN,
            token.as_mut_ptr().cast(),
            &mut len,
        )
    };
    ensure!(
        result == 0 && len as usize == token.len(),
        "Missing Hancho peer identity."
    );
    let data = CFData::from_buffer(&token);
    let mut attributes = GuestAttributes::new();
    attributes.set_audit_token(data.as_concrete_TypeRef());
    let code = SecCode::copy_guest_with_attribues(None, &attributes, Flags::NONE)?;
    let requirement: SecRequirement = format!(
        r#"anchor apple generic and certificate leaf[subject.OU] = "U2622K69A6" and identifier "{identifier}""#
    ).parse()?;
    code.check_validity(Flags::NONE, &requirement)?;
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn verify(_: &UnixStream, _: &str) -> Result<()> {
    bail!("Hancho requires macOS.")
}

async fn connect(identifier: &str) -> Result<Option<UnixStream>> {
    let path = std::env::temp_dir().join(format!("{identifier}.sock"));
    let mut socket = match UnixStream::connect(path).await {
        Ok(socket) => socket,
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::ConnectionRefused) => {
            return Ok(None);
        }
        Err(e) => return Err(e.into()),
    };
    ensure!(
        socket
            .read_u8()
            .await
            .context("Hancho did not accept this copy of Fritz.")?
            == 1,
        "Update Hancho and Fritz to use the running model."
    );
    verify(&socket, identifier).context("Couldn’t verify the running copy of Hancho.")?;
    Ok(Some(socket))
}

// Keep the driver owned by this request. Dropping the turn on cancellation
// closes the socket, allowing Hancho to drop the queued or active job.
async fn send(
    socket: UnixStream,
    request: Request<Full<Bytes>>,
    driver: &mut JoinSet<()>,
) -> Result<hyper::Response<hyper::body::Incoming>> {
    let (mut sender, connection) = http1::handshake(TokioIo::new(socket)).await?;
    driver.spawn(async move {
        let _ = connection.await;
    });
    Ok(sender.send_request(request).await?)
}

#[derive(Deserialize)]
struct Resident {
    id: String,
    context: u32,
    #[serde(rename = "supportsTools")]
    tools: bool,
}

async fn listing(socket: UnixStream) -> Result<Option<Resident>> {
    #[derive(Deserialize)]
    struct Listing {
        model: Option<Resident>,
    }
    let mut driver = JoinSet::new();
    let request = Request::get("/v1/models")
        .header("host", "hancho")
        .body(Full::default())?;
    let response = send(socket, request, &mut driver).await?;
    ensure!(
        response.status().is_success(),
        "Hancho couldn’t list the running model."
    );
    let bytes = Limited::new(response.into_body(), 64 * 1024)
        .collect()
        .await
        .map_err(|_| anyhow::anyhow!("Invalid response from Hancho."))?
        .to_bytes();
    Ok(serde_json::from_slice::<Listing>(&bytes)?.model)
}

pub(crate) async fn discover() -> Result<Value> {
    timeout(CONNECT_LIMIT, async {
        for (id, identifier) in EDITIONS {
            if let Some(socket) = connect(identifier).await?
                && let Some(model) = listing(socket).await?
            {
                ensure!(
                    !model.id.trim().is_empty() && model.context > 0,
                    "Invalid running model in Hancho."
                );
                return Ok(
                    json!({"model":{"connectionId":id,"id":model.id,"supportsTools":model.tools,
                    "context":{"source":"provider","effectiveWindowTokens":model.context}}}),
                );
            }
        }
        Ok(json!({"model":null}))
    })
    .await
    .context("Hancho discovery timed out.")?
}

pub(super) async fn chat(
    connection: &Connection,
    body: &Value,
    emit: impl Fn(Value),
    observe: impl Fn(&Value) -> Result<()>,
) -> Result<()> {
    let (_, identifier) = EDITIONS
        .iter()
        .find(|entry| entry.0 == connection.id)
        .context("Unknown Hancho edition.")?;
    let socket = timeout(CONNECT_LIMIT, connect(identifier))
        .await
        .context("Hancho did not respond.")??
        .context("Load the selected model in Hancho or choose another model in Fritz.")?;
    stream(socket, body, emit, observe).await
}

async fn stream(
    socket: UnixStream,
    body: &Value,
    emit: impl Fn(Value),
    observe: impl Fn(&Value) -> Result<()>,
) -> Result<()> {
    let request = Request::post("/v1/chat/completions")
        .header("host", "hancho")
        .header("content-type", "application/json")
        .body(Full::new(serde_json::to_vec(body)?.into()))?;
    let mut driver = JoinSet::new();
    let response = send(socket, request, &mut driver).await?;
    match response.status() {
        StatusCode::NOT_FOUND => {
            bail!("The model changed in Hancho. Choose its running model in Fritz.")
        }
        StatusCode::SERVICE_UNAVAILABLE => {
            bail!("Hancho is busy or the model changed. Check Hancho before retrying.")
        }
        _ => {}
    }
    let response =
        fritz_provider::check_stream_status(response.map(reqwest::Body::wrap).into()).await?;
    fritz_provider::decode_stream(ProviderApi::Compatible, response, emit, observe).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::AsyncWriteExt;

    async fn respond(mut socket: UnixStream, path: &str, body: &str) {
        let mut request = Vec::new();
        while !request.ends_with(b"\r\n\r\n") {
            request.push(socket.read_u8().await.unwrap());
        }
        let headers = String::from_utf8(request).unwrap().to_lowercase();
        assert!(headers.starts_with(path));
        assert!(headers.contains("host: hancho"));
        assert!(!headers.contains("authorization:"));
        if let Some(size) = headers
            .lines()
            .find_map(|line| line.strip_prefix("content-length: "))
        {
            let mut data = vec![0; size.parse().unwrap()];
            socket.read_exact(&mut data).await.unwrap();
            assert_eq!(
                serde_json::from_slice::<Value>(&data).unwrap()["model"],
                "tiny"
            );
        }
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        );
        socket.write_all(response.as_bytes()).await.unwrap();
    }

    #[tokio::test]
    async fn transient_model_uses_the_verified_socket_for_discovery_and_streaming() {
        let (client, peer) = UnixStream::pair().unwrap();
        let (result, ()) = tokio::join!(
            listing(client),
            respond(
                peer,
                "get /v1/models ",
                r#"{"model":{"id":"tiny","context":4096,"supportsTools":true}}"#
            )
        );
        let model = result.unwrap().unwrap();
        assert_eq!(model.context, 4096);
        assert!(model.tools);
        let target = connection(&EDITIONS[0].0.to_string(), &model.id).unwrap();
        assert!(target.validate().is_err());
        validate_chat_connection(&target).unwrap();
        assert!(connection(&Uuid::new_v4().to_string(), &model.id).is_none());

        let (client, peer) = UnixStream::pair().unwrap();
        let payload = fritz_provider::chat_completions_payload(
            &model.id,
            "system",
            &[json!({"role":"user","content":"Hi"})],
        );
        let response =
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\ndata: [DONE]\n\n";
        let text = std::cell::RefCell::new(String::new());
        let (result, ()) = tokio::join!(
            stream(
                client,
                &payload,
                |event| text.borrow_mut().push_str(event["text"].as_str().unwrap()),
                |_| Ok(())
            ),
            respond(peer, "post /v1/chat/completions ", response)
        );
        result.unwrap();
        assert_eq!(text.into_inner(), "Hello");
    }

    #[tokio::test]
    async fn unknown_peer_cannot_impersonate_hancho() {
        let (client, _peer) = UnixStream::pair().unwrap();
        assert!(verify(&client, EDITIONS[0].1).is_err());
    }
}
