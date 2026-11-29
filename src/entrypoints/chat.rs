use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use fritz::local::inference::Engine;
use fritz::{harness, harness_client, local};
use serde_json::json;
use std::io::Write;
use std::sync::Arc;
use tokio::io::{AsyncReadExt, BufReader};

#[derive(Parser)]
#[command(
    version,
    about = "Fritz chat harness. Private NDJSON input/output; no HTTP listener."
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}
#[derive(Subcommand)]
enum Command {
    /// Read one run configuration from stdin, then stream events. Keep stdin open;
    /// closing it cancels the run. For interactive use, prefer fritz chat --project.
    Chat,
    /// Keep one local model loaded and accept sequential, independent turns over stdin.
    LocalSession,
}
fn emit(event: serde_json::Value) {
    let mut out = std::io::stdout().lock();
    if serde_json::to_writer(&mut out, &event).is_ok() {
        let _ = out.write_all(b"\n");
        let _ = out.flush();
    }
}
async fn run() -> Result<()> {
    let cli = Cli::parse();
    // Read the private pipe through readiness, not Tokio's blocking stdin adapter.
    let mut input = BufReader::new(harness_client::PrivateStdin::new()?);
    let line = harness_client::read_line(&mut input, 3_000_000)
        .await?
        .context("Missing harness request.")?;
    let mut interrupt = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    let mut sigint = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::interrupt())?;
    if matches!(cli.command, Command::LocalSession) {
        tokio::select! {
            result = run_local_session(&line, &mut input) => return result,
            _ = interrupt.recv() => return Ok(()),
            _ = sigint.recv() => return Ok(()),
        }
    }
    let request: harness::ContextInput =
        serde_json::from_str(&line).context("Invalid harness request.")?;
    let mut byte = [0u8; 1];
    let terminal = tokio::select! {
        result=harness::run_with_context(request,emit)=>harness_client::terminal(result),
        _=input.read(&mut byte)=>json!({"type":"cancelled"}),
        _=interrupt.recv()=>json!({"type":"cancelled"}),
        _=sigint.recv()=>json!({"type":"cancelled"}),
    };
    emit(terminal);
    Ok(())
}
async fn run_local_session(
    line: &str,
    input: &mut BufReader<harness_client::PrivateStdin>,
) -> Result<()> {
    let start: harness_client::LocalStart = serde_json::from_str(line)?;
    let mut byte = [0];
    let (engine, tokens, kv_cache_bytes) = tokio::select! {
        result = Engine::prepare_chat(&start.model, start.context, start.quantize_kv_cache, |fraction| {
            emit(json!({"type":"model_loading","progress":fraction}));
        }) => result?,
        _ = input.read(&mut byte) => return Ok(()),
    };
    let engine = Arc::new(engine);
    emit(
        json!({"type":"activity","message":format!("Local context · {tokens} tokens"),
        "contextTokens":tokens,"kvCacheBytes":kv_cache_bytes}),
    );
    while let Some(line) = harness_client::read_line(input, 3_000_000).await? {
        if line == "\n" {
            // A turn can finish before its cancellation byte arrives.
            continue;
        }
        let mut request: harness::ContextInput = serde_json::from_str(&line)?;
        if request.input.request.model != start.model {
            emit(harness_client::terminal(Err(anyhow::anyhow!(
                "Start the selected local model before sending."
            ))));
            continue;
        }
        let mut context = request.options.context.unwrap_or_default();
        context.context_tokens = start.context.context_tokens;
        request.options.context = Some(context);
        let terminal = tokio::select! {
            result = harness::run_prepared(request, Some(engine.clone()), emit) => harness_client::terminal(result),
            control = input.read(&mut byte) => {
                if control? == 0 { return Ok(()); }
                anyhow::ensure!(byte == [b'\n'], "Invalid local turn cancellation byte.");
                json!({"type":"cancelled"})
            }
        };
        emit(terminal);
    }
    Ok(())
}

pub async fn run_main() {
    let result = run().await;
    local::shutdown().await;
    if let Err(error) = result {
        emit(harness_client::terminal(Err(error)));
        std::process::exit(1);
    }
}
