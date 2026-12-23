//! DeepL text translation. The caller explicitly selects the account tier.
use fritz_integration_core::{
    Auth, Body, Client, Error, Result, Translation, Transport, check_translation,
};
use serde::Deserialize;
use serde_json::json;

pub enum DeepL {
    Free,
    Pro,
}

#[derive(Deserialize)]
struct Response {
    translations: Vec<Item>,
}
#[derive(Deserialize)]
struct Item {
    text: String,
}

impl Translation for DeepL {
    async fn translate(
        &self,
        client: &Client<'_, impl Transport>,
        text: &str,
        target: &str,
    ) -> Result<String> {
        check_translation(text, target)?;
        let endpoint = match self {
            Self::Free => "https://api-free.deepl.com/v2/translate",
            Self::Pro => "https://api.deepl.com/v2/translate",
        };
        let body = Body::Json(json!({"text":[text], "target_lang": target.to_ascii_uppercase()}));
        let result: Response = client
            .json(endpoint, Auth::Scheme("DeepL-Auth-Key"), body)
            .await?;
        let item = result
            .translations
            .into_iter()
            .next()
            .ok_or(Error::InvalidResponse)?;
        client.check_output(&item.text, 16384)?;
        Ok(item.text)
    }
}
