# Decision tool and model settings

## User request

> we shouldn't have decision models as part of the chat input selection... they should be available as decision maker via tool calls... make this change. Decision models can be added via local or remote lists, but not chosen in the chat input (remove the filter there). Have the decision tool choose the model to use based on what is installed. Add a Decision section in Settings which allows a model to be chosen specifically (with Automatic as default). If no decision models are installed, tell user how to install them (either remote or local).

## Delegated prompt

> Monitor the ready Fritz PR for branch codex/decision-tool-settings in /Users/gabe/.codex/worktrees/5ce7/Fritz through completion. Use GitHub CLI to resolve the PR, verify checks for the current head, and report the PR number, head SHA, and check results. If checks fail, diagnose and fix failures caused by the change, commit and push those fixes on the same branch, and monitor the new head. Append any delegated follow-up prompts for this change to docs/prompts/20261129192414_decision-tool-settings.md. Report unrelated blockers. Do not merge.
