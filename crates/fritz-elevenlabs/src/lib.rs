//! ElevenLabs voice discovery, Multilingual v2 speech and sound effects.
use fritz_integration_core::{
    Auth, Body, Client, Error, Result, SoundEffects, TextToSpeech, Transport, check_text,
};
use serde::{Deserialize, Serialize};
use serde_json::json;

#[derive(Deserialize, Serialize)]
pub struct Voice {
    pub voice_id: String,
    pub name: String,
    #[serde(
        default,
        rename(deserialize = "category"),
        deserialize_with = "is_premade"
    )]
    pub is_premade: bool,
}

fn is_premade<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<bool, D::Error> {
    Ok(Option::<String>::deserialize(d)?.as_deref() == Some("premade"))
}

#[derive(Deserialize)]
struct Page {
    voices: Vec<Voice>,
}

fn auth() -> Auth {
    Auth::Header("xi-api-key")
}

fn check_id(id: &str) -> Result<()> {
    if id.is_empty()
        || id.len() > 128
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
    {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

pub async fn voices(client: &Client<'_, impl Transport>) -> Result<Vec<Voice>> {
    let page: Page = client
        .json(
            "https://api.elevenlabs.io/v2/voices?page_size=100",
            auth(),
            Body::Get,
        )
        .await?;
    if page.voices.is_empty() || page.voices.len() > 100 {
        return Err(Error::InvalidResponse);
    }
    for voice in &page.voices {
        check_id(&voice.voice_id).map_err(|_| Error::InvalidResponse)?;
        client.check_output(&voice.voice_id, 128)?;
        client.check_output(&voice.name, 1024)?;
    }
    Ok(page.voices)
}

pub struct Speech<'a> {
    pub voice_id: &'a str,
}

impl TextToSpeech for Speech<'_> {
    async fn speak(&self, client: &Client<'_, impl Transport>, text: &str) -> Result<Vec<u8>> {
        check_text(text, 2500)?;
        check_id(self.voice_id)?;
        let url = format!(
            "https://api.elevenlabs.io/v1/text-to-speech/{}?output_format=mp3_44100_128",
            self.voice_id
        );
        client
            .mp3(
                &url,
                auth(),
                json!({"text":text,"model_id":"eleven_multilingual_v2"}),
                &[],
            )
            .await
    }
}

pub struct Effects;

impl SoundEffects for Effects {
    async fn sound_effect(
        &self,
        client: &Client<'_, impl Transport>,
        prompt: &str,
    ) -> Result<Vec<u8>> {
        check_text(prompt, 450)?;
        client
            .mp3(
                "https://api.elevenlabs.io/v1/sound-generation?output_format=mp3_44100_128",
                auth(),
                json!({"text":prompt}),
                &[],
            )
            .await
    }
}
