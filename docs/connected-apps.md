# Connected apps and messaging on Mac

[Back to README](../README.md)

Use **Settings → Connected Apps** to enable Apple Contacts, Apple Reminders,
or Apple Mail. Fritz can find contact names and email addresses, read incomplete
reminders, and search the last 30 days of the Mail inbox by sender or subject.
Fritz asks before creating a reminder or opening an unsent draft in Mail.
Mail search requires macOS Automation permission. The selected model sees
results used in the current chat. WhatsApp and Telegram remote turns use the
default API-based model for standalone messages.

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
4. In Fritz, select the apps, choose **Connect Google…**, then select the
   JSON file. Sign in through your browser and approve the selected permissions.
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

Create a dedicated Telegram bot with BotFather. In **Settings → Telegram**,
enter the bot token, then send the displayed pairing command in a private chat
with the bot. Fritz stores the connection in Keychain. Use **Send
Test Notification** to check delivery. Enable **Remote control** to use
`/fritz <message>` from that chat while Fritz is open. Use a dedicated bot
without a webhook or another app polling its updates.

## Send a message from chat

In desktop chat, name the writable WhatsApp group or the linked Telegram
chat. Review the destination and message before sending. Each send goes to
one destination. For similar group names, check the WhatsApp group ID. Integrated sends do not require remote control.

See [integration services](integrations.md) for the underlying APIs.
