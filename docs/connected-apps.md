# Connected apps and messaging on Mac

[Back to README](../README.md)

Use **Settings → Connected Apps** to enable Apple Contacts, Apple Reminders,
Apple Mail, or Apple Messages. Fritz can find contact names and email addresses,
read incomplete reminders, and search the last 30 days of the Mail inbox by
sender or subject. Fritz asks before creating a reminder or opening a draft
in Mail or Messages.
Mail search requires macOS Automation permission. The selected model sees
results used in the current chat. WhatsApp and Telegram remote turns use the
default API-based model for standalone messages.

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

## Calendar

Use **Settings → Calendar** to select calendars that Fritz can read when
you ask about your schedule in a desktop chat. Replies can link to the events
they use. **Disconnect Calendar** disables
those links.
You can also revoke macOS permission in **System Settings → Privacy & Security
→ Calendars**. macOS requires full events permission for Calendar reads.
Fritz uses EventKit for read access only.

## WhatsApp

Open **Settings → WhatsApp**, choose **Connect WhatsApp**, and scan the QR code
from **WhatsApp → Settings → Linked Devices → Link a Device** on your phone.
Select a group and use **Send Test Notification** to verify delivery. Fritz stores
its linked-device credentials in macOS Keychain.

Enable **Remote control** to send `/fritz <message>` from the linked account in
that group while Fritz is open. Each message starts a separate chat with the
default API-based model configured in Fritz. The selected model receives the
message and its reply is visible to the group. Chat history, personal memory,
and app tools are unavailable over WhatsApp. Send `/fritz cancel` to stop
pending work, or turn off **Remote control** to revoke command access.

## Telegram

Create a dedicated Telegram bot with BotFather. In **Settings → Telegram**,
enter the bot token, then send the displayed pairing command in a private chat
with the bot. Fritz stores the connection in Keychain. Use **Send
Test Notification** to check delivery. Enable **Remote control** to use
`/fritz <message>` from that chat while Fritz is open. Use a dedicated bot
without a webhook or another app polling its updates.

## Send a message from chat

In desktop chat, ask Fritz to send a message to the WhatsApp group or
Telegram chat selected in Settings. Review the destination and message in
the chat before sending. Integrated sends do not require remote control.

See [integration services](integrations.md) for the underlying APIs.
