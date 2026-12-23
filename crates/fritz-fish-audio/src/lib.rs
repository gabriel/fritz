//! FishAudio text-to-speech client returning validated MP3 bytes.
use fritz_integration_core::{Auth, Client, Result, TextToSpeech, Transport, check_text};
use serde_json::json;

pub struct FishAudio;

impl TextToSpeech for FishAudio {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 1500)?;
        let body = json!({"text":text,"format":"mp3"});
        client
            .mp3(
                "https://api.fish.audio/v1/tts",
                Auth::Bearer,
                body,
                &[("model", "s3-pro")],
            )
            .await
    }
}
