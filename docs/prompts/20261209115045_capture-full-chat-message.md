# Capture the full chat message in Inbox

> Merge #288, then keep testing Fritz’s core chat features with another small local model. Fix any bugs you can reproduce.

Merged PR #288 and tested SmolLM in the signed macOS app and native harness. A 6,302-byte user message appeared in Chat with a 5,120-byte preview. Save to Inbox captured only the preview. Start in Chat created a 5,120-byte draft and dropped the final verification marker.

The chat capture action now reads the full saved body when the preview is truncated, preserves the existing link to the source, and reports a load or capture error if necessary. The workspace regression reproduced the truncated draft with the old behavior.

In the fixed signed app, Start in Chat created an unsent draft that matched all 6,302 bytes of the saved message, and Open in Chat still selected the source. SmolLM also completed a short follow-up after hitting its output limit and handled two independent chats sharing one resident model. The native inference lifecycle, focused regression, `mise test`, `mise check`, and signed build passed.

> Monitor the ready PR for capturing full chat messages in Inbox through all CI checks. Diagnose and repair failures caused by this change, commit and push a repair, and monitor the replacement head. For runner issues retry only this PR when appropriate and report the exact blocker. Do not merge.
