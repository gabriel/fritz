# Keep local chat models resident

## User request

> when changing chats, the model seems to unload... the local model loading should be independent of all chats and projects.. if it is running then keep it running until another model is started... model runtime management is a separate thing outside chat and projects

## Delegated prompt (GPT-6 Luna)

> Monitor the ready PR for branch `codex/gabriel/resident-local-chat-model` in `rel-me/fritz` until CI finishes for its current head. Use the worktree at `/Users/gabe/.codex/worktrees/df3e/Fritz`. Inspect check logs on failure, fix failures caused by this change, run the relevant verification, commit and push the fix, and continue monitoring the new head. Coordinate with me before editing if local verification is still running. Do not merge. Report the final head, check outcomes, and any blockers or fixes.
