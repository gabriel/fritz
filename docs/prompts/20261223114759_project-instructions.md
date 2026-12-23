# Project instructions in chat context

## User request

> Read AGENTS.md (or whatever the file names are).. include that in the context/instructions in the same way that other harnesses do

## Delegated prompt

> Monitor the ready gabriel/fritz PR on codex/project-instructions through completion using automatic CI, including runner-ci. Follow AGENTS.md. Fix failures from this change, commit and push any fixes, and monitor each new head. Report the final SHA, checks, links and any blockers. Do not merge. This prompt is already logged.

## Follow-up request

> What about AGENTS.md files in subdirectories? Does it read those too?
> Only do `AGENTS.md` , skip the other ones.

## Delegated follow-up

> Monitor the updated head of gabriel/fritz PR #385 on codex/project-instructions. Verify automatic CI including runner-ci, fix failures from this change, commit and push any fixes, and monitor each new head through completion. Report final SHA, checks, links and blockers. Follow AGENTS.md. Do not merge. This prompt is already logged.

## Context UI question

> this gets included in the context UI too?

## Delegated verification

> Verify the final prompt-log update on gabriel/fritz PR #385. Monitor CI including runner-ci on the latest head, fix any failures from this PR, and report checks and blockers. Follow AGENTS.md. Do not merge. This prompt is already logged.

## Nested guidance request

> Show the nested AGENTS.md files in the context UI too as they get read, with their relative paths. Show them separately. Show an open action so editor can edit.

## Delegated verification

> Monitor PR #385 on codex/project-instructions after the nested AGENTS.md update. Follow AGENTS.md. Wait through the runner-ci queue for all checks, fix failures from this change, commit and push any fixes, and monitor each new head. Report the final SHA, checks, links and blockers. Do not merge. This prompt is already logged.
