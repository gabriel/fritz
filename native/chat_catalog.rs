//! Build-time allowlist for hosts which ship only in-process text chat.
//! Never pass the complete provider catalog (or arbitrary new fields) to a host.
use serde_json::{Value, json};
use std::{collections::HashSet, env, fs, path::PathBuf};

pub fn generate() {
    let catalog = "../Sources/Fritz/ModelCatalog.json";
    println!("cargo:rerun-if-changed={catalog}");
    let source: Value = serde_json::from_slice(&fs::read(catalog).unwrap()).unwrap();
    let mut ids = HashSet::new();
    let mut pins = Vec::new();
    for model in source["local_chat"]["models"].as_array().unwrap() {
        if model["category"] != "llm"
            || !model["ollama_tag"].is_null()
            || model["status"] == "unavailable"
            || model["runtime_verified"] == false
        {
            continue;
        }
        let id = model["id"].as_str().unwrap();
        let file = model["file"].as_str().unwrap();
        assert!(!id.is_empty() && !id.contains('/') && ids.insert(id));
        assert!(file.ends_with(".gguf") && !file.contains('/'));
        for (key, length) in [("revision", 40), ("sha256", 64)] {
            let value = model[key].as_str().unwrap();
            assert!(value.len() == length && value.bytes().all(|c| c.is_ascii_hexdigit()));
        }
        let mut pin = json!({"context": model["limit"]["context"]});
        for key in [
            "id",
            "name",
            "family",
            "file",
            "memory_gb",
            "size",
            "architecture",
            "disable_thinking",
            "sha256",
            "repository",
            "revision",
            "source_file",
            "description",
            "release_date",
            "kv_cache_estimate",
            "disk_backed_weight_bytes",
            "abliterated",
            "archived",
            "capabilities",
            "capability_tests",
            "runtime_verified",
            "hardware_verifications",
            "quantized_kv_cache_recommended_through_gb",
            "reasoning_options",
        ] {
            if let Some(value) = model.get(key) {
                pin[key] = value.clone();
            }
        }
        pins.push(pin);
    }
    assert!(!pins.is_empty(), "No local GGUF chat models");
    let path = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("chat-models.json");
    fs::write(path, serde_json::to_vec(&pins).unwrap()).unwrap();
}
