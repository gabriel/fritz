//! Exercise Fritz's real harness, shared GGUF policy and Metal code with an
//! isolated one-layer model. No installation or provider credentials.
use super::*;
use crate::local::models::{ModelStore, manifest};

struct NoTools;
impl Host for NoTools {
    fn tools(&self) -> Result<Vec<ToolDefinition>> {
        Ok(vec![])
    }
    async fn execute(&self, _: &Call) -> Result<ToolResult> {
        panic!("unexpected tool call")
    }
}

fn string(out: &mut Vec<u8>, value: &str) {
    out.extend((value.len() as u64).to_le_bytes());
    out.extend(value.as_bytes());
}

// A byte vocabulary makes the overflow deterministic. The assistant cue A
// selects OK, which selects EOS. All attention and FFN matrices are zero.
fn fixture() -> Vec<u8> {
    let mut out = b"GGUF".to_vec();
    out.extend(3u32.to_le_bytes());
    out.extend(12u64.to_le_bytes());
    out.extend(11u64.to_le_bytes());
    let template = r#"{% for m in messages %}{{ m.role + ': ' }}{% if m.role == 'assistant' %}A{% endif %}{{ m.content + '\n' }}{% endfor %}{% if add_generation_prompt %}{{ 'assistant: A' }}{% endif %}"#;
    for (name, value) in [
        ("general.architecture", "llama"),
        ("tokenizer.ggml.model", "llama"),
        ("tokenizer.chat_template", template),
    ] {
        string(&mut out, name);
        out.extend(8u32.to_le_bytes());
        string(&mut out, value);
    }
    for (name, value) in [
        ("context_length", 131_072u32),
        ("embedding_length", 64),
        ("block_count", 1),
        ("attention.head_count", 1),
        ("feed_forward_length", 128),
    ] {
        string(&mut out, &format!("llama.{name}"));
        out.extend(4u32.to_le_bytes());
        out.extend(value.to_le_bytes());
    }
    string(&mut out, "llama.attention.layer_norm_rms_epsilon");
    out.extend(6u32.to_le_bytes());
    out.extend(0.00001f32.to_le_bytes());
    const VOCAB: usize = 5 + 256;
    for (name, kind) in [("tokens", 8u32), ("token_type", 5u32)] {
        string(&mut out, &format!("tokenizer.ggml.{name}"));
        out.extend(9u32.to_le_bytes());
        out.extend(kind.to_le_bytes());
        out.extend((VOCAB as u64).to_le_bytes());
        if name == "tokens" {
            for word in ["<unk>", "<s>", "</s>", "OK", "A"] {
                string(&mut out, word);
            }
            for byte in 0..=255 {
                string(&mut out, &format!("<0x{byte:02X}>"));
            }
        } else {
            for value in [2u32, 3, 3, 1, 1]
                .into_iter()
                .chain(std::iter::repeat_n(6, 256))
            {
                out.extend(value.to_le_bytes());
            }
        }
    }
    let mut data = Vec::new();
    let mut tensor = |name: &str, dims: &[usize]| {
        string(&mut out, &format!("{name}.weight"));
        out.extend((dims.len() as u32).to_le_bytes());
        for &dim in dims {
            out.extend((dim as u64).to_le_bytes());
        }
        out.extend(0u32.to_le_bytes());
        out.extend((data.len() as u64).to_le_bytes());
        let mut v = vec![if dims.len() == 1 { 1f32 } else { 0f32 }; dims.iter().product()];
        if name == "token_embd" {
            for i in 0..VOCAB {
                v[64 * i + usize::from(i == 3)] = 1.0;
            }
        } else if name == "output" {
            v[64 * 3] = 1.0;
            v[64 * 2 + 1] = 1.0;
        }
        for x in v {
            data.extend(x.to_le_bytes());
        }
    };
    tensor("token_embd", &[64, VOCAB]);
    tensor("output", &[64, VOCAB]);
    for name in ["output_norm", "blk.0.attn_norm", "blk.0.ffn_norm"] {
        tensor(name, &[64]);
    }
    for name in ["attn_q", "attn_k", "attn_v", "attn_output"] {
        tensor(&format!("blk.0.{name}"), &[64, 64]);
    }
    for name in ["ffn_gate", "ffn_up"] {
        tensor(&format!("blk.0.{name}"), &[64, 128]);
    }
    tensor("blk.0.ffn_down", &[128, 64]);
    out.resize(out.len().next_multiple_of(32), 0);
    out.extend(data);
    out
}

#[tokio::test]
async fn resident_chat_grows_before_compaction_and_keeps_its_effective_window() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let store = ModelStore::new(directory.path());
    let id = "hermes3-llama3.2-3b-q4_k_m";
    std::fs::write(directory.path().join(&manifest(id)?.file), fixture())?;
    let engine = Arc::new(Engine::for_chat(&store, id, None, false).await?);
    let connection = uuid::Uuid::new_v4();
    let mut messages = vec![];
    let mut previous = 0;
    for (prompt, window, expanding) in [
        ("Hello".to_owned(), 32_768, false),
        ("z".repeat(31_000), 65_536, true),
        ("Follow up".to_owned(), 65_536, false),
    ] {
        messages.push(json!({"role":"user","content":prompt}));
        let input: Input = serde_json::from_value(json!({
            "request":{"connectionId":connection,"model":id,"messages":messages},
            "connection":{"id":connection,"name":"Fixture","provider":"fritz","modelId":id}
        }))?;
        let events = Mutex::new(Vec::new());
        let answer = run_with_policy(
            input,
            Some(ContextSettings::default()),
            None,
            Some(engine.clone()),
            "Test",
            &NoTools,
            &|event| events.lock().unwrap().push(event),
        )
        .await?;
        assert_eq!(answer, "OK");
        let events = events.into_inner().unwrap();
        assert!(!events.iter().any(|e| e["type"] == "context_compacted"));
        let rendered: String = events
            .iter()
            .filter(|e| e["type"] == "delta")
            .filter_map(|e| e["text"].as_str())
            .collect();
        assert_eq!(rendered, "OK");
        let usage: Vec<_> = events
            .iter()
            .filter(|e| e["type"] == "usage")
            .map(|e| &e["usage"])
            .collect();
        assert_eq!(usage.len(), 1);
        let u = usage[0];
        assert!(u["local_timing"]["firstText"].is_number());
        let measured = events
            .iter()
            .find(|e| e["type"] == "context_usage" && e["estimated"] == false)
            .unwrap();
        assert_eq!(measured["contextTokens"], window);
        let allocation = events
            .iter()
            .rev()
            .find_map(|e| e.get("modelMemory"))
            .unwrap();
        assert_eq!(allocation["contextTokens"], window);
        assert_eq!(allocation["quantized"], false);

        // Growth may reload the weights if copying the resident state would
        // exceed the live budget. Either path must reuse the next turn's prefix.
        let reloaded = expanding
            && events
                .iter()
                .skip_while(|e| e.get("modelMemory").is_none())
                .any(|e| {
                    e["type"] == "model_loading" && e["progress"].as_f64().is_some_and(|p| p > 0.0)
                });
        if expanding {
            let transferred = allocation["fit"]["transferBytes"].as_u64().unwrap();
            assert_eq!(transferred == 0, reloaded, "{events:?}");
        }
        let expected = if reloaded { 0 } else { previous };
        assert_eq!(u["cached_input_tokens"], expected, "{events:?}");
        previous = u["input_tokens"].as_u64().unwrap() + u["output_tokens"].as_u64().unwrap();
        messages.push(json!({"role":"assistant","content":answer}));
    }
    // An independent API request still has its own hard cap even when the
    // resident chat has grown. It must not silently resize or replay.
    let (tx, _rx) = tokio::sync::mpsc::unbounded_channel();
    let error = crate::local::generate_with_context_limit(
        &engine,
        vec![("user".into(), "x".repeat(8192))],
        false,
        64,
        tx,
        Some(8192),
    )
    .await
    .unwrap_err();
    assert!(error.is::<crate::local::native::ContextOverflow>());
    assert_eq!(engine.model().await?.context_size, 65_536);
    Ok(())
}
