# Folder access and limits

[Back to README](../README.md)

```mermaid
flowchart LR
    CLI[fritz chat] --> Harness[fritz-harness chat]
    Harness <-->|streamed actions and results| Provider[Model provider]
    Harness --> Tools[Attached folder]
```

[Project chats](chat.md#projects)
open with the project’s optional read-only folder. In **Context → Filesystem**, choose
a folder to allow listing and reading while the chat is open. Its path,
[folder instructions](#folder-instructions) and requested content can reach the selected model, including a
remote provider. Turn off **Filesystem** in **Context** or switch chats to
end temporary access. To detach a saved folder across visits, select
**Project Settings → Directory → No Directory** and save. Earlier results
can remain in conversation history.

For a single CLI request, attach a folder with `--folder` and choose the allowed actions with `--folder-access`.

| Folder access | Allowed actions |
| --- | --- |
| `disabled` | No folder tools or automatic reading of folder instructions |
| `read-only` (default) | List directories and read files |
| `read-write` | Also create and edit files, and move regular files to Trash on macOS |
| `commands` | Also run shell commands |

Folder actions accept relative paths and reject parent traversal, `.git`, and symlinks
that resolve outside the selected folder. Changes require a unique `old_text` match and
replace files atomically, preserving permissions; new-file creation never overwrites.

## Folder instructions

For each preview and chat request, Fritz reads the first nonblank file at the
attached folder’s root in this order.

1. `AGENTS.override.md`
2. `AGENTS.md`
3. `CLAUDE.md`
4. `GEMINI.md`

Fritz adds the selected file to the system prompt alongside your chat instructions.
Only the first 32 KiB of text are included, with a marker if truncated. Files must
be UTF-8 and at most 512 KiB. If Fritz cannot read a file, it reports an error.
It does not search parent folders, expand imports or scan the folder tree.
The default prompt asks the model to check nested instructions before making
changes, giving closer guidance priority within its directory. Folder guidance
cannot grant access or override your request or the tool rules.

## File and process limits

On macOS, `trash_file` calls Foundation directly to move one regular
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
