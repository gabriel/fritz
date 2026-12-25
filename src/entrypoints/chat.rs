use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand};
use fritz::local::inference::Engine;
use fritz::{harness, harness_client, local};
use serde_json::{Value, json};
use std::io::Write;
use std::path::PathBuf;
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
    /// closing it cancels the run. For interactive use, prefer fritz chat --folder.
    Chat,
    /// Keep one local model loaded and accept sequential, independent turns over stdin.
    LocalSession {
        #[arg(long)]
        api_socket: Option<PathBuf>,
    },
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
    if let Command::LocalSession { api_socket } = cli.command {
        tokio::select! {
            result = run_local_session(&line, &mut input, api_socket) => return result,
            _ = interrupt.recv() => return Ok(()),
            _ = sigint.recv() => return Ok(()),
        }
    }
    let request: harness::ContextInput =
        serde_json::from_str(&line).context("Invalid harness request.")?;
    let relay = Arc::new(harness::ToolRelay::default());
    let host_tools = request.options.uses_host_tools();
    let terminal = tokio::select! {
        result = harness::run_live_chat(request, None, relay.clone(), emit) => harness_client::terminal(result),
        control=read_control(&mut input, host_tools, &relay)=>match control {
            Ok(_) => json!({"type":"cancelled"}),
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
    api_socket: Option<PathBuf>,
) -> Result<()> {
    let start: harness_client::LocalStart = serde_json::from_str(line)?;
    let mut byte = [0];
    let (engine, memory) = tokio::select! {
        result = Engine::prepare_chat(&start.model, start.context, start.quantize_kv_cache, start.allow_memory_overcommit, |fraction| {
            emit(json!({"type":"model_loading","progress":fraction}));
        }) => result?,
        _ = input.read(&mut byte) => return Ok(()),
    };
    let tokens = memory.context_tokens;
    let engine = Arc::new(engine);
    let listener = api_socket.map(tokio::net::UnixListener::bind).transpose()?;
    emit(
        json!({"type":"activity","message":format!("Local context · {tokens} tokens"),
        "contextTokens":tokens,"modelMemory":memory}),
    );
    tokio::select! {
        result = local_turns(input, start, engine.clone()) => result,
        result = local::ollama::serve_worker_inference(listener, engine) => result,
    }
}

async fn local_turns(
    input: &mut BufReader<harness_client::PrivateStdin>,
    start: harness_client::LocalStart,
    engine: Arc<Engine>,
) -> Result<()> {
    while let Some(line) = harness_client::read_line(input, 3_000_000).await? {
        if line == "\n" {
            // A turn can finish before its cancellation line arrives.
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
        let relay = Arc::new(harness::ToolRelay::default());
        let host_tools = request.options.uses_host_tools();
        let terminal = tokio::select! {
            result = harness::run_live_chat(request, Some(engine.clone()), relay.clone(), emit) => harness_client::terminal(result),
            control = read_control(input, host_tools, &relay) => match control {
                Ok(LocalControl::Cancelled) => json!({"type":"cancelled"}),
                Ok(LocalControl::Closed) => return Ok(()),
                Err(error) => harness_client::terminal(Err(error)),
            },
        };
        emit(terminal);
    }
    Ok(())
}

enum LocalControl {
    Cancelled,
    Closed,
}

async fn read_control(
    input: &mut BufReader<harness_client::PrivateStdin>,
    host_tools: bool,
    relay: &harness::ToolRelay,
) -> Result<LocalControl> {
    if !host_tools {
        let mut byte = [0u8; 1];
        return if input.read(&mut byte).await? == 0 {
            Ok(LocalControl::Closed)
        } else {
            Ok(LocalControl::Cancelled)
        };
    }
    while let Some(line) = harness_client::read_line(input, 131_072).await? {
        if line == "\n" {
            return Ok(LocalControl::Cancelled);
        }
        ensure!(host_tools, "Unexpected local chat control message.");
        let mut reply: Value = serde_json::from_str(&line)?;
        let result = reply["result"].take();
        let id = reply["toolCallId"]
            .as_str()
            .context("Missing host tool call ID.")?;
        ensure!(
            reply["type"] == "host_tool_result" && result.is_object() && relay.reply(id, result),
            "Invalid or unsolicited host tool reply."
        );
    }
    Ok(LocalControl::Closed)
}

pub async fn run_main() {
    let result = run().await;
    local::shutdown().await;
    if let Err(error) = result {
        emit(harness_client::terminal(Err(error)));
        std::process::exit(1);
    }
}
