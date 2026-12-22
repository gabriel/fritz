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

Turn on **Settings → Connected Apps → Messages**. In a desktop chat, try
“Draft a message to +12025550123 saying I’ll be ten minutes late.” Use one
phone number or email address. Review the recipient and text in Fritz, then
choose **Open in Messages**. Check the draft in the Messages composer and
send it there when you’re ready.

Fritz does not read your Messages history or send messages automatically.
Turning off Messages cancels access for pending proposals in Fritz. It leaves
drafts already opened in Messages alone.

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
