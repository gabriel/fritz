//! Cartesia text-to-speech client returning validated MP3 bytes.
use fritz_integration_core::{Auth, Client, Result, TextToSpeech, Transport, check_text};
use serde_json::json;

pub struct Cartesia;

impl TextToSpeech for Cartesia {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 1500)?;
        let body = json!({
            "model_id": "sonic-3.6",
            "transcript": text,
            "voice": "db6b0ed5-d5d3-463d-ae85-518a07d3c2b4",
            "output_format": {"container": "mp3", "sample_rate": 44100, "bit_rate": 128000}
        });
        client
            .mp3(
                "https://api.cartesia.ai/tts/bytes",
                Auth::Bearer,
                body,
                &[("cartesia-version", "2026-08-14")],
            )
            .await
    }
}
