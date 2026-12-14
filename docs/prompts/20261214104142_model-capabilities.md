# Model capabilities

## User requests

what other properties are good to know about a model... whether it reasons or does tool calls? If we run a model that doesn't do tool calls then how do we support behavior like that?

Do it. Add the capabilities and filters to both the app and website catalog. Implement automated capability tests and emulated tool calling for models that don't support it natively.

Include in the catalog as well.

## Delegated prompt

Monitor the PR for codex/gabriel/model-capabilities with gh through completion. Fix any failing checks, commit and push fixes, then monitor again. Report results. Do not merge or deploy.

## Follow-up

Merge both PRs and deploy to the site.

## Delegated prompt

Monitor PR #318 on codex/gabriel/model-capabilities after updating its base to main with gh through completion. Fix failing checks, commit and push any necessary fixes and monitor again. Report the final head and checks. Do not merge or deploy.
