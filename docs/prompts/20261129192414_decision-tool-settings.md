# Decision tool and model settings

## User request

> we shouldn't have decision models as part of the chat input selection... they should be available as decision maker via tool calls... make this change. Decision models can be added via local or remote lists, but not chosen in the chat input (remove the filter there). Have the decision tool choose the model to use based on what is installed. Add a Decision section in Settings which allows a model to be chosen specifically (with Automatic as default). If no decision models are installed, tell user how to install them (either remote or local).

## Delegated prompt

> Monitor the ready Fritz PR for branch codex/decision-tool-settings in /Users/gabe/.codex/worktrees/5ce7/Fritz through completion. Use GitHub CLI to resolve the PR, verify checks for the current head, and report the PR number, head SHA, and check results. If checks fail, diagnose and fix failures caused by the change, commit and push those fixes on the same branch, and monitor the new head. Append any delegated follow-up prompts for this change to docs/prompts/20261129192414_decision-tool-settings.md. Report unrelated blockers. Do not merge.

## Follow-up request

> Allow local decision models to be started alongside non-decision local models (but only 1 decision model at a time should be started). Have the tools to use decision model turned on when a decision model is installed or configured but otherwise it is disabled by default until then

## Delegated follow-up prompt

> Reverify PR #215 on branch codex/decision-tool-settings after the local decision residency and tool availability changes. Monitor the current head through completion. If checks fail because of this change, diagnose, fix, commit, and push on the same branch and monitor the new head. Report the head SHA, check results, and any unrelated blockers. Do not merge.

## Delegated verification after the Local Models sheet fix

> Monitor PR #215 on branch codex/decision-tool-settings through completion for the updated head that adds Start and Stop to the Local Models setup sheet. Fix any failures caused by the change, commit and push on the same branch, and monitor the new head. Report the head SHA, check results, and any unrelated blockers. Do not merge.
