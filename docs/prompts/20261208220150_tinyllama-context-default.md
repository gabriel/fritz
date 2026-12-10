# Fit the default local reply budget to TinyLlama

> Merge #284, then keep testing Fritz’s core chat features with another small local model. Fix any bugs you can reproduce.

Merged PR #284 and installed the pinned TinyLlama 1.1B Q4_0 build for native Fritz chat. With a fresh thread and a short prompt, the bundled agent returned a context-limit error before emitting text when the caller omitted the context object. The same prompt worked with Automatic settings and an explicit 256-token reserve. The default 2,048-token reply allowance equaled TinyLlama’s entire loaded window.

Use the loaded window to derive the native reply allowance only when the caller omitted an explicit limit. The existing real-model native inference check reproduced the failure.

After the fix, the bundled CLI and agent streamed the same short reply with omitted context, Automatic, and a 256-token reserve. The native inference lifecycle check, `mise test`, `mise check`, and the signed optimized build passed. In the app, verified the 2,048-token context, a Markdown follow-up, an oversized prompt followed by a successful shorter prompt in the same thread, model switching, and relaunch. Cancelling model startup preserved the draft and sending again created one turn. Stopping a running answer saved a 1,830-byte partial reply and the next message completed.

> Monitor the ready PR for the TinyLlama default reply budget fix through all CI checks. Diagnose and repair failures caused by this change, commit and push a repair, and monitor the replacement head. For runner issues retry only this PR when appropriate and report the exact blocker. Do not merge.
