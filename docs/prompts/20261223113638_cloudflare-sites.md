# Cloudflare site deployment

## User request

> Add Cloudflare integration, use it for deploying sites live if a user needs that.

## Delegated PR monitoring prompt

> Monitor the ready PR for codex/cloudflare-sites through completion on its latest head. Follow AGENTS.md, use the Mac mini PR CI for tests, investigate and fix failures on this branch, commit and push any fixes, and monitor the new head again. Report the checks and any blockers. Do not merge or deploy a site.

## PR monitoring follow-ups

> For the folder rejection, Foundation resolvingSymlinksInPath can normalize /private/var back to /var on macOS. Use POSIX realpath on only the trusted attached root, keep O_NOFOLLOW_ANY for the entire relative path, and make failure messages distinguish root, entry, and regular-file checks. Please append this follow-up to docs/prompts/20261223113638_cloudflare-sites.md in the fix commit.

> I'll take over the root fix, restore the .env assertion (hidden files must be skipped), log both prompts, commit and push. Please monitor the next head once I push, with no edits while I work.
