# Clear the photo warning when the draft is ready

> Merge #287, then keep testing Fritz’s core chat features with another small local model. Fix any bugs you can reproduce.

Merged PR #287 and tested Stable LM 2 through the native Fritz runtime. Sending a draft with a synthetic photo produced the expected text-only warning and kept the draft. Removing the photo left a warning that still told the user to remove it.

Track the photo warning as a specific validation error and derive its visibility from the selected model and remaining attachments. The workspace regression reproduced the stale warning after both removing the final photo and selecting an image-capable model. It also checks that one remaining photo retains the warning and that the draft and text attachment survive.

In the fixed signed build, removing the photo cleared the warning immediately and left the draft and text file in the composer. Sending produced a reply with the file's keyword. Verified follow-up context, a multiline draft, relaunch, and Stop saving 2,327 bytes of a live reply. The model completed the following turn. The regression, native inference lifecycle, signed build, `mise test`, and `mise check` passed.

> Monitor the ready PR for clearing the resolved photo warning through all CI checks. Diagnose and repair failures caused by this change, commit and push a repair, and monitor the replacement head. For runner issues retry only this PR when appropriate and report the exact blocker. Do not merge.
