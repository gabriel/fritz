//! Detect Language v3. Only language codes and optional scores leave this client.
use fritz_integration_core::{
    Auth, Body, Client, Detection, LanguageDetection, Result, Transport, check_text,
};
use serde::Deserialize;

pub struct DetectLanguage;

#[derive(Deserialize)]
struct Row {
    language: String,
    score: Option<serde_json::Number>,
}

impl LanguageDetection for DetectLanguage {
    async fn detect(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
    ) -> Result<Vec<Detection>> {
        check_text(text, 200)?;
        let form = url::form_urlencoded::Serializer::new(String::new())
            .append_pair("q", text)
            .finish();
        let rows: Vec<Row> = client
            .json(
                "https://ws.detectlanguage.com/v3/detect",
                Auth::Bearer,
                Body::Form(form),
            )
            .await?;
        rows.into_iter()
            .take(5)
            .map(|row| {
                client.check_output(&row.language, 64)?;
                let score = row.score.map(|v| v.to_string());
                if let Some(value) = &score {
                    client.check_output(value, 64)?;
                }
                Ok(Detection {
                    language: row.language,
                    score,
                })
            })
            .collect()
    }
}
