# Connected apps and messaging on Mac

[Back to README](../README.md)

Desktop chat automatically uses the tools from enabled integrations. Existing
opt-outs in **Context → Tool Definitions** stay in effect until you re-enable
the group there. Each service still enforces its granted permissions.

Use **Settings → Connected Apps** to enable Apple Calendar, Contacts, Reminders,
Mail, or Messages. Fritz can find contact names and email addresses,
read incomplete reminders, and search the last 30 days of the Mail inbox by
sender or subject. Fritz asks before creating a reminder or opening a draft
in Mail or Messages.
Mail search requires macOS Automation permission. The selected model sees
results used in the current chat. WhatsApp and Telegram remote turns use the
default API-based model for standalone messages.

If access is denied, check the message beside the switch. Hover over a
shortened message for the full instructions. For Contacts, Reminders, and Calendars, open
**System Settings → Privacy & Security**, choose the app, and allow Fritz.
Return to Connected Apps and turn on the switch if it is still off.

For speech, sound effects, translation and language detection, see
[Remote Models](providers.md#speech-and-language-tools).

## Cloudflare

Use **Settings → Connected Apps → Cloudflare** on Mac to publish a static
website from desktop chat. Sites are public at
`https://<site>.<subdomain>.workers.dev`. Cloudflare recommends
[workers.dev](https://developers.cloudflare.com/workers/configuration/routing/workers-dev/)
for personal and hobby projects. Your Cloudflare plan and limits apply.

1. Open [Workers & Pages](https://dash.cloudflare.com/) in the intended account.
   Set up a workers.dev subdomain and copy your account ID.
2. [Create an API token](https://developers.cloudflare.com/fundamentals/api/get-started/create-token/)
   scoped to that account with **Workers → Admin** (formerly Workers Scripts Write).
   This permission can create, modify and delete Workers across that account. Use a dedicated
   account if you want to isolate published sites.
3. Enter the account ID and API token in Fritz and choose **Connect Cloudflare**.
   Fritz checks the subdomain and saves the connection in macOS Keychain.
   Keep the token out of chat.
4. With a tool-capable model, try “Make a one-page invitation and publish it
   live as garden-party” or “Publish the built site in dist as garden-party.”
   Review the destination and HTML or file list, then choose **Publish Site**.
   The model receives the public URL on success. Changes can take time to reach
   visitors.

For a folder deployment, attach the project folder and identify its public
output directory. Use `.` only if the entire folder is public. Fritz takes a
snapshot before review. Include an `index.html` at the root and only public web
assets (up to 200 files and 16 MiB total). Hidden files are skipped. Links,
source projects with package manifests, and unsupported files are rejected.
Check the contents for private data and credentials before approval. Fritz
doesn't run a build, deploy server code, or configure custom domains.

Reusing a name replaces the **whole site** after another approval. Fritz can
update only Workers created with the current connection. Pick another name
if a Worker already exists. After an interrupted deployment, check Workers
& Pages before trying again. A Worker may have been created even if publishing
didn't finish.

Turn off **Publish Sites** to pause access and keep saved site IDs.
**Disconnect Cloudflare** removes the token and site IDs from Fritz. Existing
sites stay online. Manage or remove them in Cloudflare, and revoke the token
there if it's no longer needed.

## Apple Messages

In **Settings → Connected Apps**, choose **Messages History** for reading
or **Messages Drafts** for composing. You can enable either one or both.

### Read and search

Open Messages on your Mac first. Turn on **Messages History** and allow
Fritz to access the Messages folder if macOS prompts you. If access is
blocked, check **System Settings → Privacy & Security** and reopen Fritz
before trying again. Prefer access to just the Messages folder when offered.
On systems that require Full Disk Access, [review the broader access this
grants](https://support.apple.com/en-us/149699) before enabling it for Fritz.

In desktop chat, try “Search Messages for ‘train tickets’” or “Read the latest
texts in that conversation.” Fritz searches the history on this Mac by text,
sender phone number or email address, and chat title. It reads up to eight
texts at a time, newest first, and can continue to older ones. Long texts
appear as excerpts. Attachments and reactions are excluded. Fritz reports
when it cannot decode a message body.

While enabled, the selected model can request history without a separate
prompt for each search. It receives matching text, chat names, sender details
and timestamps. If you use a remote model, its provider receives this information.
Fritz opens the local Messages database read-only for each request. It
doesn't build an index or mark messages as read. Turning off **Messages
History** stops new results from reaching the model. It leaves existing
chat replies and macOS permissions in place.

### Draft a message

Turn on **Messages Drafts**. In a desktop chat, try
“Draft a message to +12025550123 saying I’ll be ten minutes late.” Use one
phone number or email address. Review the recipient and text in Fritz, then
choose **Open in Messages**. Check the draft in the Messages composer and
send it there when you’re ready.

Fritz never sends drafts automatically. Turning off **Messages Drafts** blocks
pending proposals in Fritz and leaves drafts already opened in Messages alone.

## Google

Connect one Google account in **Settings → Connected Apps → Google**.
Choose Gmail, Google Drive, or both. Both start off. Desktop chat needs a
model with tool support. The selected model, including a remote provider,
receives the results it uses. Fritz requests read-only access to the selected
mailbox or Drive. It cannot send Gmail or edit Google files.

1. In your own [Google Cloud project](https://console.cloud.google.com/),
   enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com)
   for mail. For files, enable the [Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com)
   and the [Sheets API](https://console.cloud.google.com/apis/library/sheets.googleapis.com).
   Fritz reads Docs and Slides through Drive.
2. Configure the [Google Auth Platform](https://console.cloud.google.com/auth/overview)
   audience and consent screen. For an external project in testing, add your
   account as a test user. Under **Data Access**, add the read-only scopes
   `gmail.readonly` and/or `drive.readonly` for the apps you plan to use.
3. In [Clients](https://console.cloud.google.com/auth/clients), create a
   [Desktop app OAuth client](https://developers.google.com/identity/protocols/oauth2/native-app)
   for Fritz. Select [Use this client for an AI-powered agent](https://developers.google.com/workspace/guides/create-credentials#desktop-app)
   if offered. Download the JSON file and keep it private.
4. In Fritz, select the apps and choose **Connect Google…** below the
   Google group. Select the JSON file. Sign in through your browser and approve the selected permissions.
   Return to Fritz and check the account shown in Settings.

Try “Find my latest flight confirmation in Gmail” or “Find the trip budget in
Drive and read the total from the Expenses tab.” Gmail search returns up to
five matches. Fritz can read inline plain text or show an excerpt for messages
without a plain-text body. Attachments are excluded. Drive search returns up
to ten files. Fritz can read text from Google Docs and Slides, list spreadsheet
tabs and read a range such as `Expenses!A1:D20`. Text reads include up to
10,000 Unicode scalars. Large items or ranges can exceed the response limit.

Fritz stores the connection in macOS Keychain. Turn off a switch to pause
access in Fritz. **Disconnect Google** removes the local connection. Reconnect
to change accounts, grant another permission or renew expired access. To
revoke the grant at Google, remove the client from your
[Google Account connections](https://myaccount.google.com/connections).
Disconnecting leaves results already saved in chats intact.

## Calendar

In **Settings → Connected Apps → Apple**, turn on **Calendar** and use
**Choose Calendars** to select the calendars Fritz can read when you ask
about your schedule in a desktop chat. No calendars are selected initially.
Use **Allowed Calendars** to change your choices. Replies can link to the
events they use. Turning off Calendar clears your choices and disables those links.
You can also revoke macOS permission in **System Settings → Privacy & Security
→ Calendars**. macOS requires full events permission for Calendar reads.
Fritz uses EventKit for read access only.

## WhatsApp

Open **Settings → Communications → WhatsApp**, choose **Connect WhatsApp**, and scan the QR code
from **WhatsApp → Settings → Linked Devices → Link a Device** on your phone.
Under **Group access**, search for groups and set **Read** and **Write**
independently for each one. New groups start with both off. Fritz stores the
permissions and linked-device credentials in macOS Keychain.

- **Read** lets you ask about new group texts in desktop chat. The selected
  model can see up to 20 recent excerpts per group (512 characters each).
  Fritz starts collecting while connected after you grant access. It does
  not import older history. Pausing WhatsApp, turning off Read or quitting
  clears the relevant in-memory buffer. This does not erase earlier chat replies.
- **Write** lets you send messages to the group. Choose a writable group under
  **Send Test Notification** to verify delivery.

If you previously selected one notification group, it keeps Write access.
Enable Read explicitly to use that group for reading or remote commands.

**Remote control** applies only to groups with both permissions. Send
`/fritz <message>` from the linked account while Fritz is open. Each message
starts a separate chat with the
default API-based model configured in Fritz. The selected model receives the
message and its reply is visible to the group. Chat history, personal memory,
and app tools are unavailable over WhatsApp. Send `/fritz cancel` to stop
pending work, or turn off **Remote control** to revoke command access.

## Telegram

Create a dedicated Telegram bot with BotFather. In **Settings → Communications → Telegram**,
enter the bot token, then send the displayed pairing command in a private chat
with the bot. Fritz stores the connection in Keychain. Use **Send
Test Notification** to check delivery. Enable **Remote control** to use
`/fritz <message>` from that chat while Fritz is open. Use a dedicated bot
without a webhook or another app polling its updates.

## Slack

Fritz sends approved messages to one Slack channel. It does not read Slack
history or accept remote commands.

1. Create a [Slack app](https://api.slack.com/apps) for your workspace. Under
   **OAuth & Permissions**, add the [`chat:write` bot scope](https://docs.slack.dev/reference/methods/chat.postMessage/)
   and [`channels:read` for a public channel or `groups:read` for a private channel](https://docs.slack.dev/reference/methods/conversations.info/).
2. Install the app in the workspace and invite the bot to the channel. Copy
   the channel ID from the channel details in Slack.
3. In **Settings → Communications → Slack**, enter the bot token and channel ID.
   Choose **Connect Slack**. Fritz verifies the workspace and channel membership
   before saving the connection in Keychain.
4. Check the displayed workspace, channel name and ID. **Send Test Notification**
   posts a real message to that channel. **Disconnect Slack** removes the
   local connection. To change destinations, disconnect and reconnect.

## Send a message from chat

In desktop chat, name the writable WhatsApp group, linked Telegram chat
or configured Slack channel. Review the destination and message before sending. Each send goes to
one destination. For similar group names, check the WhatsApp group ID. Integrated sends do not require remote control.

See [integration services](integrations.md) for the underlying APIs.
