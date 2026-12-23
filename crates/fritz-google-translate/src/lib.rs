//! Google Cloud Translation Basic (v2) for plain text.
use fritz_integration_core::{
    Auth, Body, Client, Error, Result, Translation, Transport, check_translation,
};
use serde::Deserialize;
use serde_json::json;

pub struct GoogleTranslate;

#[derive(Deserialize)]
struct Response {
    data: Data,
}
#[derive(Deserialize)]
struct Data {
    translations: Vec<Item>,
}
#[derive(Deserialize)]
struct Item {
    #[serde(rename = "translatedText")]
    text: String,
}

impl Translation for GoogleTranslate {
    async fn translate(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
        target: &str,
    ) -> Result<String> {
        check_translation(text, target)?;
        let body = Body::Json(json!({"q":text, "target":target, "format":"text"}));
        let result: Response = client
            .json(
                "https://translation.googleapis.com/language/translate/v2",
                Auth::Header("x-goog-api-key"),
                body,
            )
            .await?;
        let item = result
            .data
            .translations
            .into_iter()
            .next()
            .ok_or(Error::InvalidResponse)?;
        client.check_output(&item.text, 16384)?;
        Ok(item.text)
    }
}
