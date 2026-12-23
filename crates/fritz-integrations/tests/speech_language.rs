#![cfg(feature = "speech-language")]

use fritz_integrations::speech_language::{Client, Error, Operation, Reply, Result, Transport};
use reqwest::{Request, Response};
use serde_json::{Value, json};

struct Fixture<F>(F);

impl<F: Fn(Request) -> Response + Sync> Transport for Fixture<F> {
    async fn send(&self, request: Request) -> Result<Response> {
        assert_eq!(request.url().scheme(), "https");
        assert!(!request.url().as_str().contains("fixture-key"));
        assert!(!format!("{request:?}").contains("fixture-key"));
        Ok((self.0)(request))
    }
}

async fn run(params: Value, respond: impl Fn(Request) -> Response + Sync) -> Result<Reply> {
    let op: Operation = serde_json::from_value(params).unwrap();
    op.run(&Client::new(&Fixture(respond), "fixture-key")?)
        .await
}

fn reply(status: u16, mime: &str, content: impl Into<reqwest::Body>) -> Response {
    http::Response::builder()
        .status(status)
        .header("content-type", mime)
        .body(content.into())
        .unwrap()
        .into()
}

fn json_response(body: Value) -> Response {
    reply(200, "application/json", body.to_string())
}

fn posted(r: &Request) -> Value {
    assert_eq!(r.method(), "POST");
    assert_eq!(r.headers()["content-type"], "application/json");
    serde_json::from_slice(r.body().unwrap().as_bytes().unwrap()).unwrap()
}

#[tokio::test]
async fn translators_preserve_tier_target_and_text() {
    for (service, host) in [
        ("deepl_free", "api-free.deepl.com"),
        ("deepl_pro", "api.deepl.com"),
        ("google_translate", "translation.googleapis.com"),
    ] {
        let op =
            json!({"operation":"translate","service":service,"text":"Café & tea","target":"en-US"});
        let result = run(op, |r| {
            assert_eq!(r.url().host_str(), Some(host));
            if service == "google_translate" {
                assert_eq!(r.url().path(), "/language/translate/v2");
                assert_eq!(r.headers()["x-goog-api-key"], "fixture-key");
                assert_eq!(
                    posted(&r),
                    json!({"q":"Café & tea","target":"en-US","format":"text"})
                );
                json_response(json!({"data":{"translations":[{"translatedText":"Coffee & tea"}]}}))
            } else {
                assert_eq!(r.url().path(), "/v2/translate");
                assert_eq!(r.headers()["authorization"], "DeepL-Auth-Key fixture-key");
                assert_eq!(
                    posted(&r),
                    json!({"text":["Café & tea"],"target_lang":"EN-US"})
                );
                json_response(json!({"translations":[{"text":"Coffee & tea"}]}))
            }
        })
        .await
        .unwrap();
        assert!(matches!(result, Reply::Translation(t) if t == "Coffee & tea"));
    }
}

#[tokio::test]
async fn detection_encodes_form_and_returns_only_bounded_public_fields() {
    let result = run(
        json!({"operation":"detect_language","text":"C++ & café"}),
        |r| {
            assert_eq!(r.url().as_str(), "https://ws.detectlanguage.com/v3/detect");
            assert_eq!(r.headers()["authorization"], "Bearer fixture-key");
            assert_eq!(
                r.headers()["content-type"],
                "application/x-www-form-urlencoded"
            );
            assert_eq!(
                r.body().unwrap().as_bytes().unwrap(),
                b"q=C%2B%2B+%26+caf%C3%A9"
            );
            json_response(json!(vec![
                json!({"language":"fr","score":0.95,"private":"ignored"});
                6
            ]))
        },
    )
    .await
    .unwrap();
    let Reply::Languages(rows) = result else {
        panic!("missing detections")
    };
    assert_eq!(rows.len(), 5);
    assert_eq!(json!(rows[0]), json!({"language":"fr","score":"0.95"}));
}

#[tokio::test]
async fn speech_services_route_their_specific_models_and_decode_audio() {
    for (service, url) in [
        (
            "deepgram",
            "https://api.deepgram.com/v1/speak?model=aura-2-thalia-en&encoding=mp3",
        ),
        ("fish_audio", "https://api.fish.audio/v1/tts"),
        ("cartesia", "https://api.cartesia.ai/tts/bytes"),
        ("mistral_voxtral", "https://api.mistral.ai/v1/audio/speech"),
        ("speechify", "https://api.speechify.ai/v1/audio/speech"),
    ] {
        let op = json!({"operation":"speech","service":service,"text":"Hello"});
        let result = run(op, |r| {
            assert_eq!(r.url().as_str(), url);
            let body = posted(&r);
            assert_eq!(
                r.headers()["authorization"],
                if service == "deepgram" {
                    "Token fixture-key"
                } else {
                    "Bearer fixture-key"
                }
            );
            match service {
                "deepgram" => assert_eq!(body, json!({"text":"Hello"})),
                "fish_audio" => {
                    assert_eq!(r.headers()["model"], "s3-pro");
                    assert_eq!(body, json!({"text":"Hello","format":"mp3"}));
                }
                "cartesia" => {
                    assert_eq!(r.headers()["cartesia-version"], "2026-08-14");
                    assert_eq!(body["model_id"], "sonic-3.6");
                    assert_eq!(body["transcript"], "Hello");
                    assert_eq!(body["output_format"]["container"], "mp3");
                }
                "mistral_voxtral" | "speechify" => {
                    assert_eq!(r.headers()["accept"], "application/json");
                    assert_eq!(body["input"], "Hello");
                    if service == "mistral_voxtral" {
                        assert_eq!(body["voice_id"], "gb_jane_neutral");
                        assert_eq!(body["response_format"], "mp3");
                    } else {
                        assert_eq!(body["voice_id"], "geffen_32");
                        assert_eq!(body["audio_format"], "mp3");
                    }
                    return json_response(json!({"audio_data":"SUQzdm9pY2U="}));
                }
                _ => unreachable!(),
            }
            assert_eq!(r.headers()["accept"], "audio/mpeg");
            reply(200, "audio/mpeg", "ID3voice")
        })
        .await
        .unwrap();
        assert!(matches!(result, Reply::Audio(data) if data == b"ID3voice"));
    }
}

#[tokio::test]
async fn elevenlabs_validates_voice_paths_and_distinguishes_effects() {
    let voices = json!({"operation":"elevenlabs_voices"});
    let result = run(voices.clone(), |r| {
        assert_eq!(r.method(), "GET");
        assert_eq!(
            r.url().as_str(),
            "https://api.elevenlabs.io/v2/voices?page_size=100"
        );
        assert_eq!(r.headers()["xi-api-key"], "fixture-key");
        json_response(
            json!({"voices":[{"voice_id":"speaker-1","name":"Robin","category":"premade"}]}),
        )
    })
    .await
    .unwrap();
    let Reply::Voices(rows) = result else {
        panic!("missing voices")
    };
    assert_eq!(rows[0].voice_id, "speaker-1");
    assert_eq!(json!(rows[0])["is_premade"], true);
    let invalid = run(voices, |_| {
        json_response(json!({"voices":[{"voice_id":"../other","name":"Bad"}]}))
    })
    .await;
    assert!(matches!(invalid, Err(Error::InvalidResponse)));
    for (params, path, body) in [
        (
            json!({"operation":"elevenlabs_speech","voice":"speaker-1","text":"Hi"}),
            "/v1/text-to-speech/speaker-1",
            json!({"text":"Hi","model_id":"eleven_multilingual_v2"}),
        ),
        (
            json!({"operation":"elevenlabs_sound_effect","text":"Rain"}),
            "/v1/sound-generation",
            json!({"text":"Rain"}),
        ),
    ] {
        let result = run(params, |r| {
            assert_eq!(r.url().host_str(), Some("api.elevenlabs.io"));
            assert_eq!(r.url().path(), path);
            assert_eq!(r.url().query(), Some("output_format=mp3_44100_128"));
            assert_eq!(r.headers()["xi-api-key"], "fixture-key");
            assert_eq!(posted(&r), body);
            reply(200, "audio/mpeg", "ID3audio")
        })
        .await
        .unwrap();
        assert!(matches!(result, Reply::Audio(data) if data == b"ID3audio"));
    }
}

#[tokio::test]
async fn invalid_inputs_are_rejected_before_submission() {
    for params in [
        json!({"operation":"translate","service":"deepl_free","text":"Hi","target":"de/other"}),
        json!({"operation":"detect_language","text":"日".repeat(201)}),
        json!({"operation":"elevenlabs_speech","text":"hello","voice":"x?path"}),
        json!({"operation":"elevenlabs_sound_effect","text":"a".repeat(451)}),
        json!({"operation":"speech","service":"deepgram","text":"  "}),
    ] {
        let result = run(params, |_| panic!("attempted network access")).await;
        assert!(matches!(result, Err(Error::InvalidInput)));
    }
}

#[tokio::test]
async fn unsafe_responses_never_reach_the_host() {
    let op = json!({"operation":"translate","service":"deepl_free","text":"Hello","target":"DE"});
    for (status, expected) in [
        (302, Error::Rejected),
        (403, Error::Denied),
        (429, Error::RateLimited),
        (200, Error::InvalidResponse),
    ] {
        let result = run(op.clone(), |_| {
            reply(
                status,
                "application/json",
                r#"{"translations":[{"text":"auth fixture-key"}]}"#,
            )
        })
        .await;
        assert!(
            matches!(result, Err(err) if err == expected && !err.to_string().contains("fixture-key"))
        );
    }
    let result = run(op, |_| {
        reply(200, "application/json", vec![b' '; (2 << 20) + 1])
    })
    .await;
    assert!(matches!(result, Err(Error::TooLarge)));
    let result = run(
        json!({"operation":"speech","service":"mistral_voxtral","text":"Hi"}),
        |_| json_response(json!({"audio_data":"PGh0bWw+"})),
    )
    .await;
    assert!(matches!(result, Err(Error::InvalidResponse)));
    let result = run(
        json!({"operation":"speech","service":"deepgram","text":"Hi"}),
        |_| reply(200, "text/html", "ID3error"),
    )
    .await;
    assert!(matches!(result, Err(Error::InvalidResponse)));
}
