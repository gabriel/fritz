use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use fritz::local::inference::Engine;
use fritz::{harness, harness_client, local};
use serde_json::{Value, json};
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
    /// Load an explicitly started local chat and accept sequential turns over stdin.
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
    let relay = Arc::new(harness::ToolRelay::default());
    let host_tools = !request.options.browser_tabs.is_empty();
    let terminal = tokio::select! {
        result=harness::run_live_chat(request,None,relay.clone(),emit)=>harness_client::terminal(result),
        control=read_control(&mut input, host_tools, &relay)=>match control {
            Ok(()) => json!({"type":"cancelled"}),
            Err(error) => harness_client::terminal(Err(error)),
        },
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
        let mut request: harness::ContextInput = serde_json::from_str(&line)?;
        anyhow::ensure!(
            request
                .input
                .request
                .connection_id
                .eq_ignore_ascii_case(&start.connection_id)
                && request.input.request.model == start.model,
            "Start the selected local model before sending."
        );
        let mut context = request.options.context.unwrap_or_default();
        context.context_tokens = start.context.context_tokens;
        request.options.context = Some(context);
        let relay = Arc::new(harness::ToolRelay::default());
        let host_tools = !request.options.browser_tabs.is_empty();
        let outcome = tokio::select! {
            result = harness::run_live_chat(request, Some(engine.clone()), relay.clone(), emit) => result,
            control = read_control(input, host_tools, &relay) => return control,
        };
        emit(harness_client::terminal(outcome));
    }
    Ok(())
}

async fn read_control(
    input: &mut BufReader<harness_client::PrivateStdin>,
    host_tools: bool,
    relay: &harness::ToolRelay,
) -> Result<()> {
    if !host_tools {
        let _ = input.read(&mut [0]).await?;
        return Ok(());
    }
    while let Some(line) = harness_client::read_line(input, 131_072).await? {
        let mut reply: Value = serde_json::from_str(&line)?;
        let result = reply["result"].take();
        let id = reply["toolCallId"]
            .as_str()
            .context("Missing host tool call ID.")?;
        anyhow::ensure!(
            reply["type"] == "host_tool_result" && result.is_object() && relay.reply(id, result),
            "Invalid or unsolicited host tool reply."
        );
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
