# Linear in Fritz

Proposed first release for Fritz on Mac. A person connects one Linear workspace, sees their Linear Inbox alongside Fritz requests, and can follow a mention through its issue, project, and team without leaving Fritz. They can also browse all three directly. Access is read-only. Connecting Linear grants the native views access. Sending Linear content to a chat model would require a separate user choice in a later release.

## 1. Prove the connection and Inbox contract

Add Connect Linear under Settings → Integrations. Use user-delegated OAuth with the read scope, the system browser, authorization code with PKCE, and a verified state value. Prototype the registered native callback, token refresh, and revocation with a dedicated test workspace before building the views. Keep tokens in Fritz’s Keychain namespace. Identify a connection by Linear organization and viewer IDs so reconnecting as someone else cannot reuse their cache. [Linear OAuth](https://linear.app/developers/oauth-2-0-authentication)

Use the GraphQL `inboxNotifications` connection. It returns the authenticated person’s visible Inbox, one representative notification per group, and excludes archived and snoozed groups. The separate `notifications` query returns individual events. Compare two mentions on one issue, a project update, read/unread changes, snooze, and archive against the same user’s Linear Inbox. Establish which group identifier stays stable when a newer event becomes the representative. If the API exposes only a changing representative ID, reconcile the visible snapshot as a set and scope local triage to the observed notification version. Never merge unrelated groups by issue ID. [Linear SDK schema](https://github.com/linear/linear/blob/master/packages/sdk/src/schema.graphql) · [Linear Inbox](https://linear.app/docs/inbox)

## 2. Deliver Linear notifications into the existing Inbox

Keep Linear networking, OAuth and refresh in Rust’s integration layer. Expose typed reads over the bundled agent’s private pipes. The app owns scheduling, the SQLite display cache and native navigation. Store the connection identity, source ID, latest activity version, source timestamps, read state, summary, and typed destination. Keep Fritz snooze and dismissal in separate local fields. Add a source-aware row to the existing Inbox list. Existing captures, approvals, and condition checks retain their own actions and persisted state. [Inbox store](../app/Sources/Fritz/Stores/InboxStore.swift) · [Inbox view](../app/Sources/Fritz/Views/InboxView.swift)

- On connect, fetch the first page immediately and page through the visible feed. Refresh on launch, wake, manual refresh, and periodically while Fritz runs. Start with a two-minute interval, then tune against measured API cost. Catch up when Fritz next opens. Linear’s app-user notification webhook serves activity involving an app actor. Polling the user feed supports this workflow without a public receiver. [Linear webhook guidance](https://linear.app/developers/agent-best-practices)
- Upsert each page idempotently. Commit a completed snapshot before removing rows missing from the feed. Preserve the last successful snapshot across interruption or partial GraphQL errors. Serialize refresh per connection, honor rate-limit resets, and reject late responses after disconnect. Show last successful sync, offline state, and a reconnect action when authorization expires.
- An unread visible group appears in Open and contributes once to the badge. Read groups appear in History. Opening a row shows the source, actor when available, time, summary, and destination. Offer “Mark as read in Fritz” and local snooze. A repeated poll preserves local triage for that activity version. New unread activity in the group can reopen it. A remotely snoozed or archived group leaves the active feed after reconciliation. A returning group follows its current Linear state. [Linear Inbox](https://linear.app/docs/inbox)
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

1. **Contract and access.** In the test workspace, verify native OAuth without a bundled secret, refresh after expiry, grouped notification identity, and visibility from two users with different private-team access. Record supported notification types and the canonical link behavior.
2. **Inbox delivery.** Compare Fritz with Linear after a mention, a second mention in the same group, a project update, remote read, snooze, and archive. Verify badge counts, local triage across restart, multi-page catch-up, and recovery from a failed page and rate limiting. Existing approval and condition rows must still route correctly.
3. **Browsing.** From a mention, open its comment, issue, project, and team, then return to the same Inbox selection. Repeat from direct search with a projectless issue and a cross-team project. Exercise keyboard navigation, denied access, empty results, and offline cached details.
4. **Lifecycle.** Disconnect during refresh and reconnect as another user. Check that previous data disappears, delayed responses cannot restore it, and no model turn or Linear write occurs. Run the repository checks and exercise these workflows in the staged Mac app before release.

Ship the Inbox phase once it passes its gates and can open the original item in Linear. Ship native browsing next, reusing the same connection and destinations. Two-way triage, issue editing, chat tools, iOS support, and delivery while Fritz is quit are separate product decisions.
