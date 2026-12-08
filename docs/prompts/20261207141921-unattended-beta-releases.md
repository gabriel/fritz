# Run Fritz beta releases unattended

## User request

`make beta` failed after choosing Fritz 0.1.26-beta.8 (53) because Apple's notarization preflight reported that the default keychain was locked.

> I dont want to have to unlock keychain

> Set up a dedicated release environment so `make beta` can run unattended without me unlocking my login keychain. Keep using the existing Fritz signing keys.

When asked where the existing Sparkle signing key or secure backup could be found:

> its probably in the keychain right

## Delegated prompt

Monitor this change's GitHub PR checks through completion. Inspect failures and fix any introduced by the patch, preserving unrelated work. Coordinate edits with the parent. Commit and push necessary fixes, then monitor the new HEAD through another successful run. Do not merge or handle release credentials. Report the check results and exact blockers.
