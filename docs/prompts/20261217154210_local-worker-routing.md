# Local worker routing

## User request

> Let's add support for local Decision Models for automatic worker routing.. let's use OpenAI decisions and gpt 6.2 sol as our default good models to use for our baseline.

## Follow-up

> Use them for the live comparison and keep worker choices explicit

> Also FYI, we can use the same API key for OpenAI and OpenAI Decisions. We should probably merge those into OpenAI provider.

## Delegated prompt

Monitor the local worker routing and shared OpenAI PR on the current branch through completion. Use Mac mini PR CI. Diagnose and fix failures, commit and push fixes, and monitor every new head. Follow AGENTS.md, preserve unrelated changes, and report checks, final head and any blockers. Do not merge or run live evaluations.

I am pushing a small provider editor fix for shared setup and legacy presets. Please monitor the latest head and handle any CI failures there.
