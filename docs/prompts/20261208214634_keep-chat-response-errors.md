# Keep chat response errors with the transcript

> Merge #282, then keep testing the core chat features with another small local model. Fix any bugs you can reproduce.

Merged PR #282 and tested Qwen3.5 0.8B Q4_K_M in a separate app profile. A long response reached the local output limit. In the foreground, Fritz explained why it stopped. After switching away and back, the partial reply remained and the reason disappeared. The reason was also missing when the response reached the limit while another chat was selected.

Inactive chats release their stores, so an error held only in the live store was lost. Save the failure with the assistant entry and display it alongside the partial response. The regression test confirmed the failure reason was absent from the restored transcript before the fix.

Reopening a chat with a partial reply also reset its context count to zero. The latest assistant entry had no measurement, so restoration ignored the preceding completed reply's measurement. Restore the most recent available value. The regression reproduced the missing count and checks it alongside the saved failure and the separate user-stop status.

In the signed optimized build, the same local model reached its limit in a background chat. Fritz saved all 9,221 bytes of partial text and displayed the failure reason and the previous context count of 1,015 tokens when the chat was reselected and after relaunch. The selected chat and a separate unsent draft also survived relaunch. The native inference check, `mise test`, and `mise check` passed.

> Monitor the ready PR for the response failure fix through all CI checks. Diagnose and repair failures caused by this change, commit and push a repair, and monitor the replacement head. For runner issues retry only this PR when appropriate and report the exact blocker. Do not merge.
