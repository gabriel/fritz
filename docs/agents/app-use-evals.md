# App Use Evals

Lantern is a fictional offline trail journal. Its [private repository](https://github.com/gabriel/lantern-fritz-demo)
and [release tracker REL-10](https://linear.app/relme/issue/REL-10/lantern-demo-track-the-offline-trail-journal-release)
give a PM and a developer the same work to follow through Fritz Inbox. The tracker
is a Linear issue. The demo uses one account for both roles.

## Run the scripts

From a [prepared macOS checkout](runtime-verification.md), start with either task below.

| Command | What it does | Expected result on December 12, 2026 |
| --- | --- | --- |
| `mise eval-app-use` | Runs the [Inbox and integration tests](../../app/Tests/FritzTests/WorkspaceTests.swift) in temporary workspaces with local fixtures. No credentials or service writes. | Eight tests pass. |
| `mise eval-lantern` | Runs [two live read-only scripts](../../app/Tests/FritzTests/LanternAppUseEvals.swift) through the Fritz GitHub client, Linear store and staged agent. | The PM finds the release decisions. The developer finds the assignments, passing checks, linked tickets and review feedback. |

For the live run, use the demo owner's GitHub token file at `~/.github` and the
existing **rel-me** Linear sign-in. Stage the release with
`CONFIGURATION=release mise build` using a `FRITZ_CODE_SIGN_IDENTITY` that can
access that sign-in. The task uses `dist/Fritz.app/Contents/Resources/fritz`
with a temporary data directory. It reads the first Linear Inbox page and the
demo records. The runner does not launch the installed app, change its selection,
post messages or change triage. Ordinary test runs skip these two live checks.

The live assertions describe a point in time. If someone merges a PR, changes
an assignment, resolves the review or pushes a commit, check the new state
before updating the expectations. Do not reopen completed work to make a test pass.

## Drive the native Inbox

Run `mise eval-inbox-ui` on a signed-in Mac with Accessibility access for
the terminal. Use the signed release and demo accounts above. The staged
app must already have access to GitHub as **gabriel** and to **rel-me** with
Linear writing enabled. The script expects English controls. Leave the
staged windows alone while it runs.

The [runner](../../tests/lantern_inbox.py) starts a loopback mock chat provider
and checks the private demo before and after the run. The [UI test](../../app/Tests/FritzTests/LanternInboxUI.swift)
opens the checkout's staged Fritz twice using one temporary workspace scoped
to Lantern. It targets each child process through macOS Accessibility. All
remote writes go through native controls. The GitHub token file and a
separate staged Linear agent are used for independent reads. The model's
proposal is scripted. The approval, service write and tool result are real.

| ID | Native path | What the test verifies |
| --- | --- | --- |
| UI-01 | Inbox → #4 → Snooze → For One Hour → quit and reopen → Snoozed → Unsnooze | The assignment survives restart and returns to Open. Mark as Read moves it to History while #2 stays open. |
| UI-02 | View Pull Request → View REL-8 in Linear → Done → View REL-11 in Linear | #4 shows passing checks, assignment and disabled self-review. Both sheets show the correct issue. |
| UI-03 | REL-11 → Edit Issue → change title → Cancel → Add Comment | The original title remains. The Linear draft enables Post Comment. |
| UI-04 | PR #4 → Comment or review | The GitHub draft enables Post Comment. A successful post must show a receipt and appear exactly once on the PR. |
| UI-05 | Inbox → New Request → Start Request → Inbox → Review Linear change | Check the team, title and requirements. Decline must reach the model without creating a ticket. Approval must return the matching issue identifier. |
| UI-06 | GitHub History → New Request → Save for Later | A PM follow-up opens under All Sources. Switching back to GitHub hides the local capture and keeps #2 visible. |
| UI-07 | Restart → Fritz → Decline → History | The saved request survives restart, shows an enabled Start in Chat button, then moves to Fritz History when declined. GitHub History stays empty. |
| UI-08 | #4 → draft feedback → #2 → View REL-7 in Linear → draft a different question → #4 | Check the duration ticket and confirm each PR keeps its own unsent text. |
| UI-09 | Search for an absent term → Clear search → paste `  rel-11  ` | Empty results recover, the second draft remains and only #4 matches the padded issue key. |
| UI-10 | All Open → Review Requested → Assigned | Neither self-authored PR needs the author's review. Both assignments return with the packing draft intact. Replacing it with spaces disables posting. |

The default run discards both comment drafts and declines the proposal.
**`mise eval-inbox-ui -- --write` publishes missing demo activity.** It checks
for each exact comment and filters the REL team by exact title before
approving the feature. A rerun skips existing writes and checks the counts.
Run one instance at a time. If someone edits these records, inspect the demo
before using write mode again. A partial run can leave completed posts in place.

On December 12 the native run posted the [REL-11 comment](https://linear.app/relme/issue/REL-11/lantern-demo-bug-pasted-gear-loses-its-checkboxes#comment-96fcb333)
and [PR #4 comment](https://github.com/gabriel/lantern-fritz-demo/pull/4#issuecomment-7660328801)
and created [REL-13](https://linear.app/relme/issue/REL-13/lantern-demo-feature-preview-packing-lists-before-export)
for the preview feature. No pull request was merged or approved by this test.

## Try the two roles in Fritz

**PM release review** (read only)

1. Open Linear → Issues. Find Lantern and open REL-10. Follow the three linked issues. Check the duration, packing and accessibility decisions against the table below.
2. Open REL-8 and follow the related pull request. Confirm that #4 names both REL-8 and REL-11. Follow REL-11 to the acceptance criteria and the comment naming the tested commit.
3. Compare the open PR list with the release discussion. Report two changes in review and one merged. A Linear Backlog state alone cannot establish whether code shipped.

**Developer handoff** (read only until you choose an action)

1. Open GitHub from Inbox. Filter to the Lantern repository and assigned PRs. Compare #2 and #4. Both should show successful checks.
2. Open #4 and use **View REL-8 in Linear** and **View REL-11 in Linear** in turn. Check that the feature and regression each point back to #4.
3. Inspect the review on `packing.py`. In a project checked out at the PR head, choose **Prepare Repair in Chat**. Verify the draft contains the PR link and unresolved review. Leave it unsent. A different origin or head must block preparation.
4. To practice local triage, snooze an assignment, reopen Fritz, then unsnooze it. Mark it read and refresh. Check the badge after each step. These actions affect your local Inbox.

| Work | Linear | GitHub | Acceptance example |
| --- | --- | --- | --- |
| Overnight walk | REL-7 | [#1](https://github.com/gabriel/lantern-fritz-demo/issues/1) → [#2](https://github.com/gabriel/lantern-fritz-demo/pull/2) | 23:55 to 00:10 takes 15 minutes. Equal times take zero. |
| Packing export | REL-8 | [#3](https://github.com/gabriel/lantern-fritz-demo/issues/3) → [#4](https://github.com/gabriel/lantern-fritz-demo/pull/4) | Skip whitespace, preserve order and keep two maps. |
| Spoken grade | REL-9 | [#5](https://github.com/gabriel/lantern-fritz-demo/issues/5) → [#6](https://github.com/gabriel/lantern-fritz-demo/pull/6) | An unknown grade reads “Unrated”. The merge closed #5. |
| Multiline paste | REL-11 | [#7](https://github.com/gabriel/lantern-fritz-demo/issues/7) → [#4](https://github.com/gabriel/lantern-fritz-demo/pull/4) | Paste two maps and a torch with blank lines. LF and CRLF produce three unchecked boxes. |

## Exercise log

**Offline** means the local script exercises app logic with synthetic data.
**Live** identifies service activity or a read through the live script.
**Earlier** records work from the original Lantern walkthrough. Rows describing
writes are a record of completed actions. The default commands leave remote data unchanged.

| ID | Activity and pass condition | Evidence |
| --- | --- | --- |
| PM-01 | Create the three issues, edit their descriptions, link the tracker and add a question and decision to each. Read the decisions back. | Earlier live writes, live PM script |
| PM-02 | Browse teams and projects, search for Lantern and filter issues. Verify the results belong to the intended team before editing. | Earlier browse, live title filter |
| PM-03 | Preview create, edit and comment in Chat. Check the team, issue and content. Decline a comment, approve the intended changes, then disconnect during approval. Only approved writes for the original connection reach the agent. | Offline |
| PM-04 | File the multiline bug, add acceptance criteria, assign and label #7, link it to #4 and record the tested revision in Linear. | Live, REL-11 and [handoff](https://github.com/gabriel/lantern-fritz-demo/pull/4#issuecomment-7659833339) |
| PM-05 | Reconcile duplicate intake. Search missed the newly created issue on retry. Follow the saved identifier directly and verify the canonical pair. | Live. [#8](https://github.com/gabriel/lantern-fritz-demo/issues/8) closed as duplicate. REL-12 marked in title and description, still in Backlog. |
| DEV-01 | Create branches and PRs, assign, unassign, reassign, comment and filter by author, assignment and failing checks. Verify only selected repositories supply alerts. | Earlier live and native UI, offline reassignment |
| DEV-02 | Trigger an empty checkbox failure, leave inline feedback and prepare a repair draft against the matching checkout. Block a mismatched checkout. Fix whitespace and verify the failure moves to History. | Earlier live and native UI, offline checkout test |
| DEV-03 | Reproduce the multiline failure on `027991c`, then verify all five packing examples on `ad46824`. Post one handoff and follow both Linear references. | Live, #4 |
| DEV-04 | Merge the green accessibility PR at its displayed head. Confirm #5 closes and #6 leaves the open list. | Earlier live merge, live open-list check |
| DEV-05 | Request changes, approve the displayed commit and rerun only failed jobs. Confirm the review payload and rerun endpoint. | Earlier simulated GitHub responses only |
| IN-01 | Interleave Fritz, GitHub and Linear by time. Select rows with matching raw IDs independently. Check source filters, read state, badge, snooze and restart. | Earlier native UI and offline |
| IN-02 | Route a mention to its comment, mark it read, replace it with a new reply and clear a completed review. Count only outstanding items. | Earlier simulated incoming events, offline routing |
| IN-03 | Interrupt Linear pagination, restart, finish a sync and switch accounts. Keep the last complete snapshot until replacement and clear it on account change. | Offline |
| IN-04 | Rename a PR or repository while an alert is read or snoozed. Preserve its identity and triage and refresh the title and URL. | Offline |
| IN-05 | Open a linked issue, decline a Chat comment and reopen offline. Preserve the full description. After access is denied by key, drop REL-8 and its badge while retaining REL-80. | Offline |
| IN-06 | Follow title keys from a PR and a matching open PR from Linear. Ignore repeated keys and partial matches. Check Markdown links in issue details. | Earlier native UI, offline parser and live links |
| IN-07 | Refresh a locally read Linear group. Edits to the same comment stay read. A new reply on the same group ID stays snoozed until resumed, then counts as unread. A stale selection cannot read the new reply. | Offline grouped notification fixture |

The demo uses local assertions published as **Lantern / examples** commit
statuses. The original token lacked workflow-edit access. A second person's
review, a real Actions rerun and an incoming mention from another account
remain unverified live. The signed-in user's own comments did not generate
incoming mentions. Fritz's Linear write scope covers issue creation, title and
description edits, and comments. It does not move issues between workflow states.
