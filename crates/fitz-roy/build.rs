//! Select the GGUF pins at build time so the app ships no provider or decision catalog.
use serde_json::{Value, json};
use std::{env, fs, path::PathBuf};

fn main() {
    const CATALOG: &str = "../../Sources/Fritz/ModelCatalog.json";
    println!("cargo:rerun-if-changed={CATALOG}");
    let catalog: Value = serde_json::from_slice(&fs::read(CATALOG).unwrap()).unwrap();
    let mut pins = Vec::new();
    for model in catalog["local_chat"]["models"].as_array().unwrap() {
        if model["category"] != "llm"
            || !model["ollama_tag"].is_null()
            || model["status"] == "unavailable"
            || model["runtime_verified"] == false
        {
            continue;
        }
        let file = model["file"].as_str().unwrap();
        assert!(file.ends_with(".gguf") && !file.contains('/'));
        assert_eq!(model["revision"].as_str().unwrap().len(), 40);
        pins.push(json!({
            "id": model["id"], "name": model["name"], "file": file,
            "memoryGB": model["memory_gb"], "size": model["size"],
            "architecture": model["architecture"], "context": model["limit"]["context"],
            "disable_thinking": model["disable_thinking"], "sha256": model["sha256"],
            "repository": model["repository"], "revision": model["revision"],
            "source_file": model["source_file"]
        }));
    }
    assert!(!pins.is_empty());
    let path = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("models.json");
    fs::write(path, serde_json::to_vec(&pins).unwrap()).unwrap();
}
