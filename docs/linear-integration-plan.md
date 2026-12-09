# Linear in Fritz

Proposed first release for Fritz on Mac. A person connects one Linear workspace, sees their Linear Inbox alongside Fritz requests, and can follow a mention through its issue, project, and team without leaving Fritz. They can also browse all three directly. Access is read-only. Connecting Linear grants the native views access. Sending Linear content to a chat model would require a separate user choice in a later release.

## 1. Prove the connection and Inbox contract

Add Connect Linear under Settings → Integrations. Use user-delegated OAuth with the read scope, the system browser, authorization code with PKCE, and a verified state value. Prototype the registered native callback, token refresh, and revocation with a dedicated test workspace before building the views. Keep tokens in Fritz’s Keychain namespace. Identify a connection by Linear organization and viewer IDs so reconnecting as someone else cannot reuse their cache. [Linear OAuth](https://linear.app/developers/oauth-2-0-authentication)

### How Linear identifies a group

Linear groups notifications on its server. The signed-in user's `inboxNotifications` query returns one visible notification per group and excludes archived and snoozed groups. Each row carries the UUID of the individual notification Linear selected. Linear can resolve group-wide actions from a member notification’s UUID. The query contract specifies neither which member represents the group nor whether the representative changes when another event arrives. [Grouped query](https://github.com/linear/linear/blob/c63e12e087dbdb34deb75bda112d2afbea0e94fe/packages/sdk/src/schema.graphql#L34039-L34054) · [Group update contract](https://github.com/linear/linear/blob/c63e12e087dbdb34deb75bda112d2afbea0e94fe/packages/sdk/src/schema.graphql#L20535-L20547)

On December 9, 2026, public GraphQL introspection showed no group or stack identifier on `Notification` or any of its 15 concrete types, including deprecated fields. An older SDK exposed an alpha `groupingKey` for notifications that Linear grouped together. The current public schema omits it. Fritz can identify a returned member across polls, but cannot establish that two different representatives belong to the same group from their IDs. [Current notification fields](https://github.com/linear/linear/blob/c63e12e087dbdb34deb75bda112d2afbea0e94fe/packages/sdk/src/schema.graphql#L23520-L23585) · [Historical SDK schema](https://github.com/linear/linear/blob/%40linear%2Fsdk%4024.0.0/packages/sdk/src/schema.graphql)

**REL-5 browser test, December 9, 2026.** The Inbox displayed one REL-5 row at both checkpoints. Its link moved to the second comment. Opening the row after the reply marked both underlying notifications read in one request.

| Checkpoint | Visible row destination | Notification UUIDs updated on open |
| --- | --- | --- |
| First comment | `#comment-53666a30` | `c7c1e8d9-da51-4232-b625-00c69616251f` |
| Second event, displayed as a reply | `#comment-cbf21d0b` | Original UUID plus `4653420b-46a7-4e6a-b638-50ba33a36302` |

The first opening triggered `NotificationUpdate`. The tester restored unread state afterward. At the second checkpoint the refreshed row showed the reply as read. The tester marked it unread and opened it again. Linear sent `NotificationUpdates` with the same `readAt` timestamp for both UUIDs and the row returned to read state. For Fritz, count the visible group once even when multiple member notifications change. The batch identifies the members touched by the web client.

**Authenticated public API result.** After the second event, the query confirmed workspace `relme` and paged through `inboxNotifications(first: 50, after: $after, unreadOnly: false)` to the end. Filtering for `IssueNotification.issue.identifier == "REL-5"` produced `notification_ids: []`. Neither recorded UUID appeared as a matching REL-5 row. The query checked the workspace but did not record the viewer identity or IDs of nodes outside that filter. This run therefore leaves the public API’s choice of representative unresolved. A repeat should verify the recipient’s viewer ID and compare every returned node ID directly with the two known UUIDs.

## 2. Deliver Linear notifications into the existing Inbox

Keep Linear networking, OAuth and refresh in Rust’s integration layer. Expose typed reads over the bundled agent’s private pipes. The app owns scheduling, the SQLite display cache and native navigation. Store the connection identity, representative notification UUID, source timestamps, read state, summary, and typed destination. Keep Fritz snooze and dismissal in separate local fields. Add a source-aware row to the existing Inbox list. Existing captures, approvals, and condition checks retain their own actions and persisted state. [Inbox store](../app/Sources/Fritz/Stores/InboxStore.swift) · [Inbox view](../app/Sources/Fritz/Views/InboxView.swift)

- On connect, fetch the first page immediately and page through the visible feed. Refresh on launch, wake, manual refresh, and periodically while Fritz runs. Start with a two-minute interval, then tune against measured API cost. Catch up when Fritz next opens. Linear’s app-user notification webhook serves activity involving an app actor. Polling the user feed supports this workflow without a public receiver. [Linear webhook guidance](https://linear.app/developers/agent-best-practices)
- Stage pages by organization, viewer, and representative notification UUID. Publish the completed snapshot atomically so a replacement representative and its predecessor never count twice merely because the refresh is in progress. Derive the visible rows and badge from that snapshot. Use issue and project IDs only for navigation. Preserve the last successful snapshot across interruption or partial GraphQL errors. Serialize refresh per connection, honor rate-limit resets, and reject late responses after disconnect. Show last successful sync, offline state, and a reconnect action when authorization expires.
- An unread visible group appears in Open and contributes once to the badge. Read groups appear in History. Opening a row shows the source, actor when available, time, summary, and destination. Offer “Mark as read in Fritz” and local snooze. Key local triage to the observed representative UUID. If a later poll returns the same UUID, retain local read and snooze choices even if its updatedAt changes. If a different UUID appears, apply its own read state and local choices. A prior representative’s local dismissal cannot suppress a newly observed member. Additional activity under an unchanged representative may remain locally dismissed until Linear exposes a distinguishable change. A remotely snoozed or archived group leaves the active feed after reconciliation. A returning group follows its current Linear state. [Linear Inbox](https://linear.app/docs/inbox)
- Add a Linear source filter independent of Fritz’s project filter. Unknown notification types still get a readable row and a Linear link when supplied. Source text is display content. Importing it never starts a chat, requests approval, or executes a command.

## 3. Make issues, projects, and teams browsable

Add a Linear destination under the connected workspace with Issues, Projects, and Teams. An Inbox row opens the same native detail view as a browse result. Back restores the originating list, filters, and selection. Each detail offers Open in Linear when a canonical URL is available.

| View | First release |
| --- | --- |
| Issues | Search by identifier or title and filter by team, project, status, or assignee. Show description, status, priority, assignee, team, optional project, and paginated comments. A comment mention opens the referenced comment when available. |
| Projects | Browse and search accessible projects. Show summary, status, lead, dates, participating teams, and paginated issues. A cross-team project has one detail view reachable from each team. |
| Teams | Browse accessible teams by name or key. Show the team’s projects and issues, with links into their details. An issue without a project remains reachable from its team. |

Fetch lists in pages and fetch details on selection. Keep Linear IDs distinct from Fritz project and thread IDs. Cache only fetched content, bound retention, and show retrieval time offline. When Linear reports a resource is inaccessible, remove cached details and linked previews. Disconnect cancels pending work and removes tokens, imported rows, and cached content for that connection. [Linear GraphQL API](https://linear.app/developers/graphql)

## 4. Release gates

1. **Contract and access.** In the test workspace, verify native OAuth without a bundled secret, refresh after expiry, and visibility from two users with different private-team access. Capture the grouped and individual query results for one test recipient before and after a second event that the Linear UI places in the same group. Record member UUIDs, representative UUID, timestamps, and read state at both points. Repeat with mixed event types on the same issue. This characterizes observed representative selection for those cases. It cannot establish a durable API guarantee. Record supported notification types and canonical link behavior.
2. **Inbox delivery.** Compare Fritz with Linear after a mention, a second mention in the same group, a project update, remote read, snooze, and archive. Verify badge counts, local triage across restart, multi-page catch-up, and recovery from a failed page and rate limiting. Existing approval and condition rows must still route correctly.
3. **Browsing.** From a mention, open its comment, issue, project, and team, then return to the same Inbox selection. Repeat from direct search with a projectless issue and a cross-team project. Exercise keyboard navigation, denied access, empty results, and offline cached details.
4. **Lifecycle.** Disconnect during refresh and reconnect as another user. Check that previous data disappears, delayed responses cannot restore it, and no model turn or Linear write occurs. Run the repository checks and exercise these workflows in the staged Mac app before release.

Ship the Inbox phase once it passes its gates and can open the original item in Linear. Ship native browsing next, reusing the same connection and destinations. Two-way triage, issue editing, chat tools, iOS support, and delivery while Fritz is quit are separate product decisions.
