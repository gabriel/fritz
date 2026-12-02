# Folder access and limits

[Back to README](../README.md)

```mermaid
flowchart LR
    App[Fritz.app] -->|private NDJSON| Service[fritz --agent]
    CLI[fritz chat] --> Harness[fritz-harness chat]
    Service -->|one child per request| Harness
    Harness <-->|streamed actions and results| Provider[Model provider]
    Harness --> Tools[Attached folder]
```

In a chat with an attached folder, the **Project Access** menu in the composer
shows that chat's access level. A choice made there is saved with that chat.
To follow the app default again, choose **Use Settings Default**. Set the
default in **Settings → Permissions → Default Project Access**. Each request
uses the chat's access level when you send it.

| Project Access | Allowed actions |
| --- | --- |
| Off | No folder tools or automatic reading of the folder's `AGENTS.md` |
| Read Only (default) | List directories and read files |
| Read & Write | Also create and edit files, and move regular files to Trash on macOS |
| Read, Write & Run Commands | Also run shell commands |

For CLI requests, use `--project-access disabled|read-only|read-write|commands`
with `--project`. The CLI defaults to read-only access.

Folder actions accept relative paths and reject parent traversal, `.git`, and symlinks
that resolve outside the selected folder. Changes require a unique `old_text` match and
replace files atomically, preserving permissions; new-file creation never overwrites.
With folder access enabled, the harness reads the folder's root `AGENTS.md` when present and instructs the model to
check nested guidance before changes.

On macOS, `trash_file` calls Foundation directly to move one regular project
file to the system Trash. It works with shell access disabled.
It rejects directories and symbolic links. Look in Finder’s Trash to recover
the file. If the move fails, Fritz reports the error without retrying as a
permanent deletion.

**Local processes run with your macOS user permissions; the attached folder is a working
directory, not an OS sandbox.** Attach only folders you trust. Processes use `/bin/bash
--noprofile --norc`, a minimal environment, no interactive stdin, and a default
30-second timeout (maximum 120 seconds). Provider credentials are not passed to their
environments. Child process groups are stopped when they finish.
Fritz tells the model to use `trash_file` for file removal. A shell process can
still delete files permanently through its macOS permissions.

Each run allows 24 model turns by default (configurable up to 40), 64 actions, and 10
minutes total. File reads/writes are limited to 512 KiB; read results and each process
output stream are capped at 32 KiB. A limit, provider error, or Stop ends the run
without undoing changes already made. Review the expandable action activity before
continuing. There is no automatic rollback or background resume. Native action history,
including provider reasoning/signatures, is kept in memory within a run; persisted
follow-ups use the transcript and tool records.

The harness uses native tool protocols for OpenAI Responses, Anthropic Messages, Gemini,
Ollama, OpenRouter, and OpenAI-compatible services. A service/model that rejects tools
reports an error; there is no parsing of executable instructions from ordinary assistant
prose. See [harness protocol](protocol.md) for limits, process ownership, and
implementation details.
