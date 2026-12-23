use fritz_cloudflare::{Asset, Error, Site, Transport, Workers};
use reqwest::{Request, Response};
use serde_json::{Value, json};
use std::sync::Mutex;

const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
const ID: &str = "abcdef0123456789abcdef0123456789";

struct Fixture<F>(Mutex<F>);
impl<F: FnMut(&str, &[u8]) -> (u16, Value) + Send> Transport for Fixture<F> {
    async fn send(&self, r: Request) -> fritz_integration_core::Result<Response> {
        let path = r
            .url()
            .as_str()
            .strip_prefix(&format!(
                "https://api.cloudflare.com/client/v4/accounts/{ACCOUNT}/workers/"
            ))
            .unwrap();
        assert!(r.headers()["authorization"].is_sensitive());
        let upload = path == "assets/upload?base64=true";
        assert_eq!(
            r.headers()["authorization"],
            if upload {
                "Bearer upload"
            } else {
                "Bearer fixture-token"
            }
        );
        assert_eq!(r.method(), if r.body().is_some() { "POST" } else { "GET" });
        if upload {
            assert_eq!(
                r.headers()["content-type"],
                "multipart/form-data; boundary=fritz-assets"
            );
        }
        let (status, result) = (self.0.lock().unwrap())(
            path,
            r.body().map(|b| b.as_bytes().unwrap()).unwrap_or_default(),
        );
        Ok(http::Response::builder()
            .status(status)
            .body(reqwest::Body::from(
                json!({"success":true,"result":result}).to_string(),
            ))
            .unwrap()
            .into())
    }
}

fn worker() -> Value {
    json!({"id":ID,"name":"hello","subdomain":{"enabled":true,"url":"https://hello.example.workers.dev"}})
}

fn files() -> Site {
    [
        ("/index.html", "text/html", "Hello"),
        ("/main.css", "text/css", "body{}"),
    ]
    .into_iter()
    .map(|(p, mime, bytes)| {
        (
            p.into(),
            Asset {
                content_type: mime.into(),
                data: bytes.as_bytes().to_vec(),
            },
        )
    })
    .collect()
}

#[tokio::test]
async fn creation_then_deployment_requires_the_final_upload_receipt() {
    let mut step = 0;
    let fixture = Fixture(Mutex::new(move |path: &str, body: &[u8]| {
        step += 1;
        let posted = || serde_json::from_slice::<Value>(body).unwrap();
        match step {
            1 => {
                assert_eq!(path, "subdomain");
                (200, json!({"subdomain":"example"}))
            }
            2 => {
                assert_eq!(path, "workers");
                assert_eq!(posted()["name"], "hello");
                assert_eq!(posted()["subdomain"]["enabled"], true);
                (201, worker())
            }
            3 => {
                assert_eq!(path, format!("workers/{ID}"));
                (200, worker())
            }
            4 => {
                assert_eq!(path, "scripts/hello/assets-upload-session");
                let manifest = &posted()["manifest"];
                assert_eq!(manifest["/index.html"]["size"], 5);
                assert_eq!(manifest["/main.css"]["size"], 6);
                let html = manifest["/index.html"]["hash"].as_str().unwrap();
                assert_eq!(html.len(), 32);
                (
                    200,
                    json!({"jwt":"upload","buckets":[[html],[manifest["/main.css"]["hash"]]]}),
                )
            }
            5 | 6 => {
                assert_eq!(path, "assets/upload?base64=true");
                let part = std::str::from_utf8(body).unwrap();
                assert!(part.ends_with("--fritz-assets--\r\n"));
                if step == 5 {
                    assert!(part.contains("Content-Type: text/html\r\n\r\nSGVsbG8=\r\n"));
                    (202, json!({}))
                } else {
                    assert!(part.contains("Content-Type: text/css\r\n\r\nYm9keXt9\r\n"));
                    (201, json!({"jwt":"complete"}))
                }
            }
            7 => {
                assert_eq!(path, format!("workers/{ID}/versions?deploy=true"));
                assert_eq!(posted()["assets"]["jwt"], "complete");
                (201, json!({"id":"version"}))
            }
            _ => panic!("unexpected network request"),
        }
    }));
    let api = Workers::new(&fixture, ACCOUNT, "fixture-token").unwrap();
    let id = api.create("hello", "example").await.unwrap();
    assert_eq!(id, ID);
    api.deploy("hello", "example", &id, &files()).await.unwrap();
}

#[tokio::test]
async fn mismatched_worker_or_unknown_asset_blocks_deployment() {
    for mismatch in [true, false] {
        let fixture = Fixture(Mutex::new(move |path: &str, _: &[u8]| {
            if path == format!("workers/{ID}") {
                let mut w = worker();
                if mismatch {
                    w["subdomain"]["url"] = json!("https://hello.other.workers.dev")
                }
                return (200, w);
            }
            assert!(!mismatch);
            assert_eq!(path, "scripts/hello/assets-upload-session");
            (200, json!({"jwt":"private","buckets":[["unknown"]]}))
        }));
        let api = Workers::new(&fixture, ACCOUNT, "fixture-token").unwrap();
        let error = api
            .deploy("hello", "example", ID, &files())
            .await
            .unwrap_err();
        assert!(matches!(
            (mismatch, error),
            (true, Error::Changed) | (false, Error::InvalidResponse)
        ));
    }
}

#[tokio::test]
async fn cached_assets_skip_upload_and_ambiguous_deploy_is_not_retried() {
    let mut attempts = 0;
    let fixture = Fixture(Mutex::new(move |path: &str, body: &[u8]| {
        if path == format!("workers/{ID}") {
            return (200, worker());
        }
        if path == "scripts/hello/assets-upload-session" {
            return (200, json!({"jwt":"cached","buckets":[]}));
        }
        assert_eq!(path, format!("workers/{ID}/versions?deploy=true"));
        assert_eq!(
            serde_json::from_slice::<Value>(body).unwrap()["assets"]["jwt"],
            "cached"
        );
        attempts += 1;
        assert_eq!(attempts, 1);
        (503, json!({"private":"fixture-token"}))
    }));
    let api = Workers::new(&fixture, ACCOUNT, "fixture-token").unwrap();
    assert!(matches!(
        api.deploy("hello", "example", ID, &files()).await,
        Err(Error::Unconfirmed)
    ));
}
