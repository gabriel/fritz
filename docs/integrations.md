# Integration services

These are reusable libraries. Importing them does not enable an integration or
create a listener in Fritz's desktop app. Hosts choose which settings pages and
services to expose, provide their own command policy, and retain their runtime
and credential identity. See [library APIs](libraries.md#shared-integrations).

Fritz for Mac and REL both render the WhatsApp settings page from
`FritzUI.WhatsAppSettingsView`. Each app supplies its own transport and command
policy. Fritz for Mac calls the shared service over the bundled agent's private
pipes and submits each chat message to its FritzClaw-backed harness. The
Keychain service uses the Fritz build's credential namespace with a `.whatsapp`
suffix.

## Speech and language providers

The Mac app calls the [Rust provider clients](libraries.md#speech-and-language-clients)
through [private agent requests](protocol.md#speech-and-language-requests).
Remote Models owns key setup and the selected ElevenLabs voice. The desktop
host checks grants, requests approval, reads Keychain credentials, and saves
completed audio to Downloads. Each provider crate handles its own API calls
and returns only the fields needed by the host.

## Messaging channels and desktop tools

The Mac host uses a common channel interface for WhatsApp, Telegram and Slack.
Slack supports outbound messages to one channel. The Mac saves the bot token,
workspace name, channel identity and connection revision in its own `.slack`
Keychain record. Before sending, it checks membership, channel name and
external sharing status against the approved destination.

Telegram polls the Bot API for `/fritz` commands from the configured private chat. Polling
begins when Remote control is enabled, ignores older messages, and handles one
inbound reply at a time. Telegram settings and the bot token are stored in
the Fritz Telegram Keychain record.

WhatsApp and Telegram send inbound questions through the same restricted FritzClaw
turn. Desktop chats can instead request outbound sends through host tools.
The app shows the exact destination and text and checks the destination again
before committing delivery. The same approval flow handles reminders and
drafts in Apple Mail and Apple Messages. Messages uses the native macOS
composer, where the user controls sending. Calendar, Contacts, Reminders,
Mail, and Messages expose separate tools through the app's host relay.

Messages History has a separate opt-in. The Mac host reads the local
`~/Library/Messages/chat.db` using read-only SQLite connections and active
chat links. It reads plain text or the leading string from the
[typedstream attributed body](https://github.com/Avtraang/imessage-chatdb/blob/main/docs/TYPEDSTREAM.md).
It never unarchives objects. These database and archive formats are private
to Apple and may change. Unsupported schemas fail at setup or lookup, and
unreadable encoded bodies are counted in search results.

[Google access](connected-apps.md#google) uses the same desktop relay.
The Mac app handles browser consent with PKCE and a temporary loopback
callback, keeps the desktop client and refresh token in the profile’s
`.google` Keychain service and holds access tokens in memory. Changing
permissions cancels active Google requests and invalidates the turn’s grant.

## Local control contract

The shared client uses these relative paths under a host's versioned API. The
host authenticates all requests and wraps successes/errors in its own RPC
protocol. The Rust service accepts the corresponding `/v1/` path and returns the
success JSON value or an error preserving input, service, I/O and JSON failures.

| Operation | Method and path | Request / success payload |
| --- | --- | --- |
| WhatsApp status | `GET whatsapp` | `{connection: ...}` |
| Connect | `POST whatsapp/connect` | `{}` / `{connection: ...}` |
| Pause or resume | `POST whatsapp/enabled` | `{enabled: boolean}` / `{connection: ...}` |
| Remove account | `DELETE whatsapp/connection` | `{connection: ...}` |
| Refresh groups | `GET whatsapp/groups` | `{groups: [{id, name}]}` |
| Set group access | `POST whatsapp/groups/access` | `{id, read, write, expectedEpoch}` / `{connection: ...}` |
| Read recent text | `POST whatsapp/groups/messages` | `{id, expectedEpoch}` / `{messages: [{timestamp, from_me, text}]}` |
| Remote commands | `POST whatsapp/remote/enabled` | `{enabled: boolean}` / `{connection: ...}` |
| Claim command | `POST whatsapp/remote/claim` | `{}` / `{command: {id, text} or null, epoch}` |
| Reply | `POST whatsapp/remote/reply` | `{id, epoch, text}` |
| Send notification | `POST whatsapp/send` | `{text, expectedDestinationId?, expectedEpoch?}` |
| Remote access status | `GET remote-access` | `{enabled, origin?, devices: [{id, name}]}` |
| Enable HTTPS | `POST remote-access/enable` | `{bind, origin, certificate, private_key}` |
| Disable HTTPS | `POST remote-access/disable` | `{}` |
| Generate pairing code | `POST remote-access/pair` | `{}` / `{code, expires_in}` |
| Revoke device | `POST remote-access/revoke` | `{id}` |

Certificate and private-key values are local PEM file paths. They are read by the
host agent, never accepted from a paired browser. The origin must be canonical
HTTPS, with no path, credentials, query or fragment, and match the listener port.
The host chooses routing; the library does not configure VPNs or expose ports.

The WhatsApp connection returns `group_access` records with `id`, `name`, `read`
and `write`. Use its `remote_epoch` as `expectedEpoch`. Grants require a group
listed by the connected account. Both flags off removes an entry, even while
paused. The original destination migrates as write-only. The message buffer
is per readable group, in memory only, capped at 20 texts of 512 characters
each with Unix timestamps in seconds. Sends target one writable group by ID.
Omitting the ID works only with exactly one writable group.

WhatsApp remote commands are accepted only from the linked account in groups
with both permissions while remote control is enabled. Replies return to the
originating group. History, future messages, stale commands,
duplicates and other members are rejected. Changing authorization invalidates
the inbox epoch. Claims are consumed before execution; uncertain sends are not
retried. Removing the connection deletes the integration's Keychain records.

The HTTPS dashboard uses host-provided assets. Mutations require the exact origin
and host-specific request header. Cookies are Secure, HttpOnly, SameSite=Strict
and use the `__Host-` prefix. Pairing attempts, devices, simultaneous connections,
request bytes, jobs and active executions have finite limits. Jobs and results
are scoped to the paired device. The host must validate an explicit command
allowlist and provide only the assets and reads it intends to expose.

## Service and MCP settings

`ServiceSettingsView` displays host-supplied process status, connection details,
recovery reports and a canonical RPC documentation link. The host supplies its
license action. It does not start or supervise a process.

`MCPSettingsView` exports client configuration and runs a connection check through
`MCPConnection`. Every MCP client launches its own adapter. The host continues to
own the MCP executable, tool catalog and canonical protocol documentation; this
library does not add a second MCP server or infer application-specific tools.
