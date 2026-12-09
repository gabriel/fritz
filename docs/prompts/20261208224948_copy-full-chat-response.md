# Copy the full saved chat response

> Merge #285, then keep testing Fritz’s core chat features with another small local model. Fix any bugs you can reproduce.

Merged PR #285 and exercised Granite 3 MoE Q4_K_M through the signed macOS app and bundled native harness. The native lifecycle and resident prefix reuse checks passed. On a 7,319-byte reply, Copy Response pasted exactly 5,120 bytes, ending partway through a line even though the entire reply was saved. The clipboard regression using the existing 1 MiB transcript fixture independently reproduced the 5,120-byte copy.

Copy truncated responses from their complete saved body on demand. Preserve the active reply's visible text if a save is still catching up. Only report success once the copy has completed and ignore older reads if a newer clipboard action takes precedence.

The fixed signed build copied all 7,319 bytes, and the pasted draft matched the stored body byte for byte. The 1 MiB clipboard regression now passes. Also verified short-reply copy, multiline composition, follow-up context, saved drafts after relaunch, and a successful turn after stopping an active response. The signed optimized build, `mise test`, and `mise check` passed.

> Monitor the ready PR for copying full chat replies through all CI checks. Diagnose and repair failures caused by this change, commit and push a repair, and monitor the replacement head. For runner issues retry only this PR when appropriate and report the exact blocker. Do not merge.
