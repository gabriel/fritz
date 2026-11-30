# Chat attachments

## User request

> Add ability to add attachments like photos and pdfs or text files or whatever is in the project dir

## Delegated prompt

> Monitor the ready pull request for branch codex/chat-attachments in rel-me/fritz through completed CI on its latest head. The PR adds Mac chat attachments, local PDF text extraction and OCR, photo inputs for image-capable providers, and persistent draft and transcript attachments. Use the checkout at /Users/gabe/.codex/worktrees/5ff0/Fritz. Diagnose failures and fix any caused by this change with a focused commit and push, preserving unrelated work. Before editing, coordinate with me if local verification is running. Keep monitoring after a new push until the latest head passes. Report the PR number, head SHA, checks, and any external blockers. Do not merge the PR or change runner configuration.

> Staged UI verification found a draft-eviction race on switching chats during attachment import. I've applied the correction locally and started build/test/check. I will push the follow-up shortly. Continue watching the PR and include the replacement head in your result.

> PR #230 was green before the native picker update. Monitor its new latest head again. The attachment picker is now a modeless AppKit window and cancels if its composer goes away. Fix any regressions caused by the change and monitor through success on the latest head. Keep the PR open and report the final check results.
