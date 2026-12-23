//! Fixed provider IDs for hosts that support the entire speech and language catalog.
pub use fritz_integration_core::{Client, Detection, Error, Http, Result, Transport};
use fritz_integration_core::{LanguageDetection, SoundEffects, TextToSpeech, Translation};
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Translator {
    DeeplFree,
    DeeplPro,
    GoogleTranslate,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Speaker {
    Deepgram,
    FishAudio,
    MistralVoxtral,
    Speechify,
    Cartesia,
}

/// Only the host can supply a key. No operation accepts arbitrary endpoints or headers.
#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case", deny_unknown_fields)]
pub enum Operation {
    Translate {
        service: Translator,
        text: String,
        target: String,
    },
    DetectLanguage {
        text: String,
    },
    Speech {
        service: Speaker,
        text: String,
    },
    ElevenlabsVoices {},
    ElevenlabsSpeech {
        text: String,
        voice: String,
    },
    ElevenlabsSoundEffect {
        text: String,
    },
}

pub enum Reply {
    Translation(String),
    Languages(Vec<Detection>),
    Audio(Vec<u8>),
    Voices(Vec<fritz_elevenlabs::Voice>),
}

impl Operation {
    pub async fn run(&self, client: &Client<'_, impl Transport>) -> Result<Reply> {
        use fritz_deepl::DeepL;
        Ok(match self {
            Self::Translate {
                service,
                text,
                target,
            } => Reply::Translation(match service {
                Translator::DeeplFree => DeepL::Free.translate(client, text, target).await?,
                Translator::DeeplPro => DeepL::Pro.translate(client, text, target).await?,
                Translator::GoogleTranslate => {
                    fritz_google_translate::GoogleTranslate
                        .translate(client, text, target)
                        .await?
                }
            }),
            Self::DetectLanguage { text } => Reply::Languages(
                fritz_detect_language::DetectLanguage
                    .detect(client, text)
                    .await?,
            ),
            Self::Speech { service, text } => Reply::Audio(match service {
                Speaker::Deepgram => fritz_deepgram::Deepgram.speak(client, text).await?,
                Speaker::FishAudio => fritz_fish_audio::FishAudio.speak(client, text).await?,
                Speaker::MistralVoxtral => fritz_mistral_audio::Voxtral.speak(client, text).await?,
                Speaker::Speechify => fritz_speechify::Speechify.speak(client, text).await?,
                Speaker::Cartesia => fritz_cartesia::Cartesia.speak(client, text).await?,
            }),
            Self::ElevenlabsVoices {} => Reply::Voices(fritz_elevenlabs::voices(client).await?),
            Self::ElevenlabsSpeech { text, voice } => Reply::Audio(
                fritz_elevenlabs::Speech { voice_id: voice }
                    .speak(client, text)
                    .await?,
            ),
            Self::ElevenlabsSoundEffect { text } => {
                Reply::Audio(fritz_elevenlabs::Effects.sound_effect(client, text).await?)
            }
        })
    }
}
