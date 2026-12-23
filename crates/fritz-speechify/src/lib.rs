//! Speechify text-to-speech client returning validated MP3 bytes.
use fritz_integration_core::{Client, Result, TextToSpeech, Transport, check_text};
use serde_json::json;

pub struct Speechify;

impl TextToSpeech for Speechify {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 1500)?;
        let body =
            json!({"model":"simba-3.5","input":text,"voice_id":"geffen_32","audio_format":"mp3"});
        client
            .encoded_mp3("https://api.speechify.ai/v1/audio/speech", body)
            .await
    }
}
