//! Voxtral text-to-speech client returning validated MP3 bytes.
use fritz_integration_core::{Client, Result, TextToSpeech, Transport, check_text};
use serde_json::json;

pub struct Voxtral;

impl TextToSpeech for Voxtral {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 1500)?;
        let body = json!({"model":"voxtral-mini-tts-3-0","input":text,"voice_id":"gb_jane_neutral","response_format":"mp3"});
        client
            .encoded_mp3("https://api.mistral.ai/v1/audio/speech", body)
            .await
    }
}
