//! Deepgram text-to-speech client returning validated MP3 bytes.
use fritz_integration_core::{Auth, Client, Result, TextToSpeech, Transport, check_text};
use serde_json::json;

pub struct Deepgram;

impl TextToSpeech for Deepgram {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 1500)?;
        let body = json!({"text":text});
        client
            .mp3(
                "https://api.deepgram.com/v1/speak?model=aura-2-thalia-en&encoding=mp3",
                Auth::Scheme("Token"),
                body,
                &[],
            )
            .await
    }
}
