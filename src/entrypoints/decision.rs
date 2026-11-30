use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(
    version,
    about = "Fritz decision harness. Private NDJSON input/output; no listener."
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Evaluate typed questions. Keep stdin open; closing it cancels the request.
    Evaluate,
    /// Keep one local ONNX engine resident. Versioned, serial private requests only.
    Resident {
        /// Load weights during admission and keep them until the app closes the session.
        #[arg(long, hide = true)]
        managed: bool,
    },
}

pub async fn run_main() {
    let cli = Cli::parse();
    let result = match cli.command {
        Command::Evaluate => fritz::decision::harness::run_stdio().await,
        Command::Resident { managed: true } => fritz::decision::harness::run_managed_stdio().await,
        Command::Resident { managed: false } => {
            fritz::decision::harness::run_resident_stdio().await
        }
    };
    if let Err(error) = result {
        println!(
            "{}",
            serde_json::json!({"type":"error","message":error.to_string()})
        );
        std::process::exit(1);
    }
}
