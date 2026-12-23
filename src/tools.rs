use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Write},
    path::{Component, Path, PathBuf},
    process::Stdio,
    sync::Arc,
    time::Duration,
};
use tokio::io::{AsyncRead, AsyncReadExt};

const FILE_LIMIT: usize = 512 * 1024;
pub const OUTPUT_LIMIT: usize = 32 * 1024;

/// Capabilities for a turn with an attached folder.
#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, clap::ValueEnum)]
#[serde(rename_all = "camelCase")]
pub enum FolderAccess {
    Disabled,
    #[default]
    ReadOnly,
    ReadWrite,
    Commands,
}

impl FolderAccess {
    pub(crate) fn allows(self, tool: &str) -> Option<bool> {
        Some(match tool {
            "list_files" | "read_file" => !matches!(self, Self::Disabled),
            "create_file" | "edit_file" => matches!(self, Self::ReadWrite | Self::Commands),
            #[cfg(target_os = "macos")]
            "trash_file" => matches!(self, Self::ReadWrite | Self::Commands),
            "run_command" => matches!(self, Self::Commands),
            _ => return None,
        })
    }
}

pub fn bounded(text: &str, limit: usize) -> String {
    if text.len() <= limit {
        return text.to_owned();
    }
    let mut end = limit;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}\n[output truncated]", &text[..end])
}

pub fn definitions() -> Vec<Value> {
    let string = json!({"type":"string"});
    let path = json!({"type":"string","description":"Path relative to the attached folder. Use '.' for the folder root, or e.g. 'src/main.rs' for a file. Absolute paths, '..', and '.git' are not allowed."});
    let number = json!({"type":"integer","minimum":1});
    [
        ("list_files", "List one directory, sorted by name. Use path '.' to list the attached folder. Use offset to page through large directories. Symlinks are labeled; .git is excluded.", json!({"path":path,"offset":{"type":"integer","minimum":0}}), json!(["path"])),
        ("read_file", "Read literal UTF-8 text before editing. start_line is one-based. max_lines defaults to 200 (maximum 1000). Line endings are preserved.", json!({"path":path,"start_line":number,"max_lines":number}), json!(["path"])),
        ("create_file", "Create a new UTF-8 file without overwriting an existing file. The parent directory must exist. Maximum 512 KiB.", json!({"path":path,"content":string}), json!(["path","content"])),
        ("edit_file", "Replace one exact, unique occurrence of old_text in an existing UTF-8 file. Read first. Use literal text, including any line endings.", json!({"path":path,"old_text":string,"new_text":string}), json!(["path","old_text","new_text"])),
        #[cfg(target_os = "macos")]
        ("trash_file", "Move one regular file to the macOS Trash when the user asks to remove it. Use a relative file path. Directories and symbolic links are rejected.", json!({"path":path}), json!(["path"])),
        ("run_command", "Run a noninteractive /bin/bash command in the folder, with optional relative working directory. Commands run with the user's permissions, not in an OS sandbox. Use only for the user's task; do not access unrelated files or secrets. Timeout defaults to 30 seconds, maximum 120. Output is capped; background processes are terminated when the command finishes. No interactive stdin.", json!({"command":string,"working_directory":path,"timeout_seconds":{"type":"integer","minimum":1,"maximum":120}}), json!(["command"])),
    ].into_iter().map(|(name, description, properties, required)| json!({"name":name,"description":description,"parameters":{"type":"object","properties":properties,"required":required,"additionalProperties":false}})).collect()
}

pub fn catalog() -> Value {
    let entries = |definitions: Vec<Value>| {
        definitions
            .into_iter()
            .map(|definition| json!({"name": definition["name"], "description": definition["description"]}))
            .collect::<Vec<_>>()
    };
    json!({
        "decision": entries(vec![json!({
            "name": crate::decision_client::TOOL_NAME,
            "description": crate::decision_client::TOOL_DESCRIPTION,
        })]),
        "browser": entries(crate::harness::browser_tool_definitions()),
        "integrations": crate::harness::desktop_tool_catalog(),
    })
}

pub(crate) struct FolderInstructions {
    pub filename: &'static str,
    pub text: String,
}

pub struct Workspace {
    root: PathBuf,
}
impl Workspace {
    /// Register Fritz's folder actions with Rig. Execution and filesystem policy
    /// stay here; Rig handles argument decoding and canonical tool outcomes.
    pub fn register(self: Arc<Self>, access: FolderAccess) -> fritz_harness::tools::ToolSet {
        use fritz_harness::tools::{DynamicTool, ToolExecutionError, ToolOutput, ToolSet};
        let mut registry = ToolSet::default();
        for definition in definitions() {
            let workspace = self.clone();
            let name = definition["name"].as_str().unwrap().to_owned();
            if access.allows(&name) != Some(true) {
                continue;
            }
            registry.add_dynamic_tool(DynamicTool::new(
                fritz_harness::message::ToolName::new(&name)
                    .expect("Fritz tool names are nonempty"),
                definition["description"].as_str().unwrap(),
                definition["parameters"].clone(),
                move |args| {
                    let workspace = workspace.clone();
                    let name = name.clone();
                    Box::pin(async move {
                        let value = workspace.execute(&name, args).await.map_err(|error| {
                            ToolExecutionError::other(error.to_string()).with_model_output(
                                ToolOutput::json(json!({"error":error.to_string()})),
                            )
                        })?;
                        let failed = name == "run_command"
                            && (value["timed_out"] == true
                                || value["exit_code"].as_i64() != Some(0));
                        if failed {
                            Err(ToolExecutionError::other(
                                "The command did not complete successfully.",
                            )
                            .with_model_output(ToolOutput::json(value)))
                        } else {
                            Ok(ToolOutput::json(value))
                        }
                    })
                },
            ));
        }
        registry
    }

    pub fn new(path: &str) -> Result<Self> {
        if !Path::new(path).is_absolute() {
            bail!("Folder path must be absolute.");
        }
        let root = fs::canonicalize(path).context("The folder is unavailable.")?;
        if !root.is_dir() {
            bail!("Choose an existing directory.");
        }
        Ok(Self { root })
    }
    pub fn root(&self) -> &Path {
        &self.root
    }

    fn resolve(&self, path: &str, create: bool) -> Result<PathBuf> {
        let relative = Path::new(path);
        if relative.is_absolute()
            || relative.components().any(|c| {
                matches!(c, Component::ParentDir) || c.as_os_str().eq_ignore_ascii_case(".git")
            })
        {
            bail!(
                "{}",
                "Use a relative folder path without '..' or '.git'. Use '.' for the attached folder root (for example, list_files with {\"path\":\".\"})."
            );
        }
        let joined = self.root.join(relative);
        let resolved = if create {
            let parent = joined
                .parent()
                .context("Missing parent directory.")?
                .canonicalize()?;
            parent.join(joined.file_name().context("Missing filename.")?)
        } else {
            joined.canonicalize()?
        };
        if !resolved.starts_with(&self.root)
            || resolved
                .strip_prefix(&self.root)?
                .components()
                .any(|c| c.as_os_str().eq_ignore_ascii_case(".git"))
        {
            bail!("The path points outside the folder or into .git.");
        }
        Ok(resolved)
    }
    fn read(&self, path: &Path) -> Result<String> {
        use std::os::unix::fs::OpenOptionsExt;
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
            .open(path)?;
        if !file.metadata()?.is_file() {
            bail!("Choose a regular file.");
        }
        let mut bytes = Vec::new();
        file.take((FILE_LIMIT + 1) as u64).read_to_end(&mut bytes)?;
        if bytes.len() > FILE_LIMIT {
            bail!("File exceeds the 512 KiB limit; use a targeted command.");
        }
        String::from_utf8(bytes).context("This file is not UTF-8 text.")
    }
    pub fn instructions(&self) -> Result<Option<String>> {
        Ok(self.instruction_file()?.map(|file| file.text))
    }

    pub(crate) fn instruction_file(&self) -> Result<Option<FolderInstructions>> {
        // Select one source. Other harnesses' files often repeat or import AGENTS.md.
        for filename in ["AGENTS.override.md", "AGENTS.md", "CLAUDE.md", "GEMINI.md"] {
            match fs::symlink_metadata(self.root.join(filename)) {
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
                result => result.with_context(|| format!("Cannot inspect {filename}."))?,
            };
            let text = self
                .resolve(filename, false)
                .and_then(|path| self.read(&path))
                .map_err(|error| anyhow::anyhow!("Cannot read {filename}. {error}"))?;
            if !text.trim().is_empty() {
                return Ok(Some(FolderInstructions {
                    filename,
                    text: bounded(&text, OUTPUT_LIMIT),
                }));
            }
        }
        Ok(None)
    }

    pub async fn execute(&self, name: &str, args: Value) -> Result<Value> {
        match name {
            "list_files" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    path: String,
                    #[serde(default)]
                    offset: usize,
                }
                let a: Args = serde_json::from_value(args)?;
                let mut entries = vec![];
                for entry in fs::read_dir(self.resolve(&a.path, false)?)? {
                    let entry = entry?;
                    let name = entry.file_name().to_string_lossy().into_owned();
                    if name.eq_ignore_ascii_case(".git") {
                        continue;
                    }
                    let kind = entry.file_type()?;
                    entries.push(json!({"name":name,"kind":if kind.is_symlink() {"symlink"} else if kind.is_dir() {"directory"} else {"file"}}));
                    if entries.len() > 20_000 {
                        bail!("Directory exceeds 20,000 entries; choose a smaller directory.");
                    }
                }
                entries.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
                let total = entries.len();
                let end = a.offset.saturating_add(200).min(total);
                let page = entries.get(a.offset..end).unwrap_or(&[]);
                Ok(
                    json!({"entries":page,"total":total,"next_offset":if end < total {Some(end)} else {None}}),
                )
            }
            "read_file" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    path: String,
                    start_line: Option<usize>,
                    max_lines: Option<usize>,
                }
                let a: Args = serde_json::from_value(args)?;
                let start = a.start_line.unwrap_or(1);
                let count = a.max_lines.unwrap_or(200);
                if start == 0 || !(1..=1000).contains(&count) {
                    bail!("Use start_line >= 1 and max_lines between 1 and 1000.");
                }
                let content = self.read(&self.resolve(&a.path, false)?)?;
                // Keep the model's edit input literal, including CRLF and final newlines.
                let text: String = content
                    .split_inclusive('\n')
                    .skip(start - 1)
                    .take(count)
                    .collect();
                let end = text.floor_char_boundary(OUTPUT_LIMIT.min(text.len()));
                Ok(json!({
                    "text": &text[..end], "start_line": start,
                    "total_lines": content.lines().count(), "truncated": end < text.len()
                }))
            }
            "create_file" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    path: String,
                    content: String,
                }
                let a: Args = serde_json::from_value(args)?;
                if a.content.len() > FILE_LIMIT {
                    bail!("File exceeds the 512 KiB limit.");
                }
                let path = self.resolve(&a.path, true)?;
                let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
                file.write_all(a.content.as_bytes())?;
                file.as_file().sync_all()?;
                file.persist_noclobber(path)
                    .context("Could not create file; an existing file will not be overwritten.")?;
                Ok(json!({"created":a.path,"bytes":a.content.len()}))
            }
            "edit_file" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    path: String,
                    old_text: String,
                    new_text: String,
                }
                let a: Args = serde_json::from_value(args)?;
                if a.old_text.is_empty() {
                    bail!("old_text must not be empty.");
                }
                let path = self.resolve(&a.path, false)?;
                let before = self.read(&path)?;
                let first = before.find(&a.old_text);
                if first.is_none() || first != before.rfind(&a.old_text) {
                    bail!(
                        "old_text must match exactly once. Read the file again and include enough literal text for a unique match."
                    );
                }
                let after = before.replacen(&a.old_text, &a.new_text, 1);
                if after.len() > FILE_LIMIT {
                    bail!("Edited file exceeds the 512 KiB limit.");
                }
                let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
                file.as_file()
                    .set_permissions(fs::metadata(&path)?.permissions())?;
                file.write_all(after.as_bytes())?;
                file.as_file().sync_all()?;
                if self.read(&path)? != before {
                    bail!("File changed while editing. Read it again.");
                }
                file.persist(&path)?;
                Ok(
                    json!({"edited":a.path,"removed":bounded(&a.old_text,4096),"added":bounded(&a.new_text,4096)}),
                )
            }
            #[cfg(target_os = "macos")]
            "trash_file" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    path: String,
                }
                let a: Args = serde_json::from_value(args)?;
                // Resolve the parent, then inspect the named entry without following its link.
                if Path::new(&a.path).file_name().is_none() {
                    bail!("Choose a regular file to move to Trash.");
                }
                let path = self.resolve(&a.path, true)?;
                if !fs::symlink_metadata(&path)?.is_file() {
                    bail!("Choose a regular file to move to Trash.");
                }
                move_to_trash(&path)?;
                Ok(json!({"trashed":a.path}))
            }
            "run_command" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Args {
                    command: String,
                    working_directory: Option<String>,
                    timeout_seconds: Option<u64>,
                }
                let a: Args = serde_json::from_value(args)?;
                let seconds = a.timeout_seconds.unwrap_or(30);
                if !(1..=120).contains(&seconds)
                    || a.command.trim().is_empty()
                    || a.command.len() > 32_768
                {
                    bail!("Use a nonempty command (up to 32 KiB) and a timeout of 1–120 seconds.");
                }
                let cwd = self.resolve(a.working_directory.as_deref().unwrap_or("."), false)?;
                run_command(&cwd, &a.command, seconds).await
            }
            _ => bail!("Unknown tool: {name}"),
        }
    }
}

#[cfg(target_os = "macos")]
fn move_to_trash(path: &Path) -> Result<()> {
    use objc2::rc::autoreleasepool;
    use objc2_foundation::{NSFileManager, NSURL};

    autoreleasepool(|_| {
        let url = NSURL::from_file_path(path).context("Could not open the file path for Trash.")?;
        NSFileManager::new()
            .trashItemAtURL_resultingItemURL_error(&url, None)
            .map_err(|error| {
                let detail = error.localizedDescription().to_string();
                anyhow::anyhow!(
                    "Could not move the file to Trash. {}",
                    bounded(&detail, 1024)
                )
            })
    })
}

// Each command owns a new process group. Dropping the future (Stop, EOF, deadline)
// kills that group, including ordinary child processes holding output pipes open.
struct ProcessGroup(u32);
impl Drop for ProcessGroup {
    fn drop(&mut self) {
        // SAFETY: this is the positive PID returned by our own spawn with process_group(0).
        unsafe {
            libc::kill(-(self.0 as i32), libc::SIGKILL);
        }
    }
}
async fn capture(mut stream: impl AsyncRead + Unpin) -> Result<(String, bool)> {
    let mut kept = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut truncated = false;
    loop {
        let n = stream.read(&mut chunk).await?;
        if n == 0 {
            break;
        }
        let remaining = OUTPUT_LIMIT - kept.len();
        kept.extend_from_slice(&chunk[..n.min(remaining)]);
        truncated |= n > remaining;
    }
    Ok((String::from_utf8_lossy(&kept).into_owned(), truncated))
}
async fn run_command(cwd: &Path, command: &str, seconds: u64) -> Result<Value> {
    let mut process = tokio::process::Command::new("/bin/bash");
    process
        .arg("--noprofile")
        .arg("--norc")
        .arg("-c")
        .arg(command)
        .current_dir(cwd)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .env_clear()
        .env(
            "PATH",
            "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        )
        .env("PWD", cwd)
        .process_group(0)
        .kill_on_drop(true);
    // Do not inherit API keys or arbitrary application environment into commands.
    for name in [
        "HOME",
        "USER",
        "LOGNAME",
        "TMPDIR",
        "LANG",
        "DEVELOPER_DIR",
        "SDKROOT",
    ] {
        if let Some(value) = std::env::var_os(name) {
            process.env(name, value);
        }
    }
    let mut child = process.spawn().context("Could not start the command.")?;
    let group = ProcessGroup(child.id().context("Missing command process ID.")?);
    let stdout = child.stdout.take().unwrap();
    let stderr = child.stderr.take().unwrap();
    let wait = async {
        let result = tokio::time::timeout(Duration::from_secs(seconds), child.wait()).await;
        drop(group); // Also stop background descendants on a normal exit or timeout.
        match result {
            Ok(status) => Ok((Some(status?), false)),
            Err(_) => {
                let _ = child.wait().await;
                Ok::<_, anyhow::Error>((None, true))
            }
        }
    };
    let ((status, timed_out), (stdout, out_cut), (stderr, err_cut)) =
        tokio::try_join!(wait, capture(stdout), capture(stderr))?;
    Ok(
        json!({"exit_code":status.and_then(|s| s.code()),"timed_out":timed_out,"stdout":stdout,"stderr":stderr,"truncated":out_cut||err_cut}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn scoped_edits_and_conflicts() {
        let root = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::os::unix::fs::symlink(outside.path(), root.path().join("escape")).unwrap();
        let w = Workspace::new(root.path().to_str().unwrap()).unwrap();
        for path in ["../no", "/tmp/no", "escape/no", ".git/config"] {
            assert!(
                w.execute("create_file", json!({"path":path,"content":"no"}))
                    .await
                    .is_err()
            );
        }
        w.execute(
            "create_file",
            json!({"path":"a.txt","content":"one\none\n"}),
        )
        .await
        .unwrap();
        assert!(
            w.execute("create_file", json!({"path":"a.txt","content":"overwrite"}))
                .await
                .is_err()
        );
        assert!(
            w.execute(
                "edit_file",
                json!({"path":"a.txt","old_text":"one","new_text":"two"})
            )
            .await
            .is_err()
        );
        w.execute(
            "edit_file",
            json!({"path":"a.txt","old_text":"one\none","new_text":"two"}),
        )
        .await
        .unwrap();
        assert_eq!(
            fs::read_to_string(root.path().join("a.txt")).unwrap(),
            "two\n"
        );
    }
    #[tokio::test]
    async fn selected_lines_round_trip_through_an_exact_edit() {
        let root = tempfile::tempdir().unwrap();
        let file = root.path().join("orders.txt");
        fs::write(&file, "aaa\r\n2: Zoë pending\r\nB pending\r\nC packed").unwrap();
        let workspace = Workspace::new(root.path().to_str().unwrap()).unwrap();
        let page = workspace
            .execute(
                "read_file",
                json!({"path":"orders.txt","start_line":2,"max_lines":2}),
            )
            .await
            .unwrap();
        assert_eq!(page["text"], "2: Zoë pending\r\nB pending\r\n");
        assert_eq!(page["start_line"], 2);
        assert_eq!(page["total_lines"], 4);
        workspace
            .execute(
                "edit_file",
                json!({"path":"orders.txt","old_text":page["text"],"new_text":"B packed\r\n"}),
            )
            .await
            .unwrap();
        assert_eq!(
            fs::read_to_string(file).unwrap(),
            "aaa\r\nB packed\r\nC packed"
        );
    }

    #[tokio::test]
    async fn overlapping_edit_matches_are_ambiguous() {
        let root = tempfile::tempdir().unwrap();
        let file = root.path().join("note.txt");
        fs::write(&file, "aaa").unwrap();
        let workspace = Workspace::new(root.path().to_str().unwrap()).unwrap();
        assert!(
            workspace
                .execute(
                    "edit_file",
                    json!({"path":"note.txt","old_text":"aa","new_text":"b"})
                )
                .await
                .is_err()
        );
        assert_eq!(fs::read_to_string(file).unwrap(), "aaa");
    }

    #[tokio::test]
    async fn command_status_output_and_timeout() {
        let root = tempfile::tempdir().unwrap();
        let value = run_command(root.path(), "printf hello; printf problem >&2; exit 7", 5)
            .await
            .unwrap();
        assert_eq!(value["exit_code"], 7);
        assert_eq!(value["stdout"], "hello");
        assert_eq!(value["stderr"], "problem");
        let value = run_command(root.path(), "sleep 30 & wait", 1)
            .await
            .unwrap();
        assert_eq!(value["timed_out"], true);
        let value = run_command(root.path(), "yes x | head -c 100000", 5)
            .await
            .unwrap();
        assert_eq!(value["truncated"], true);
        assert!(value["stdout"].as_str().unwrap().len() <= OUTPUT_LIMIT);
    }
}
