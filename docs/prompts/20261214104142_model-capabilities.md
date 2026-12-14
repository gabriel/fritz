# Model capabilities

## User requests

what other properties are good to know about a model... whether it reasons or does tool calls? If we run a model that doesn't do tool calls then how do we support behavior like that?

Do it. Add the capabilities and filters to both the app and website catalog. Implement automated capability tests and emulated tool calling for models that don't support it natively.

Include in the catalog as well.

## Delegated prompt

Monitor the PR for codex/gabriel/model-capabilities with gh through completion. Fix any failing checks, commit and push fixes, then monitor again. Report results. Do not merge or deploy.
