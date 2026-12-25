//! In-process GGUF inference and installation. Hosts provide model paths,
//! manifests and chat policy. No provider registry or harness is involved.

#[cfg(feature = "chat-catalog")]
pub mod catalog;
pub mod chat;
pub mod download;
pub mod hugging_face;
pub mod native;
pub mod storage;
pub mod thinking;

/// Keep literal chat-template delimiters in messages from introducing new roles.
pub fn literal_text(text: &str) -> String {
    text.replace("<|", "＜|")
}
