# Shared macOS releases and debug permissions

## User requests

> is the build process sharable with other projects? e.g. "make beta"

> let's extract this into a separate macos-release repo and use it in both hancho and fritz.
>
> Also often debug builds need access to keychain or volumes or other permissions that I don't want to have to ok every build... but also not completely share with real installed versions of the app either. Investigate and figure out the best way to deal with this situation and them implement it.

## Delegated prompt (GPT-6 Luna)

Monitor the open PR for gabriel/fritz on codex/shared-macos-release through completion. Check that CI covers the latest head. Diagnose and fix failures caused by this change in this checkout, commit and push any fixes, then monitor again. Follow the repository instructions. Do not merge, publish apps or use real credentials. Report the final commit and check results.
