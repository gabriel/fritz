# Connected apps and messaging on Mac

[Back to README](../README.md)

Use **Settings → Connected Apps** to enable Apple Calendar, Contacts, Reminders,
Mail, or Messages. Fritz can find contact names and email addresses,
read incomplete reminders, and search the last 30 days of the Mail inbox by
sender or subject. Fritz asks before creating a reminder or opening a draft
in Mail or Messages.
Mail search requires macOS Automation permission. The selected model sees
results used in the current chat. WhatsApp and Telegram remote turns use the
default API-based model for standalone messages.

If access is denied, check the message beside the switch. Select the info
icon for the full instructions. For Contacts, Reminders, and Calendars, open
**System Settings → Privacy & Security**, choose the app, and allow Fritz.
Return to Connected Apps and turn on the switch if it is still off.

## APIs

On Mac, choose **APIs → Search APIs…** or open **Settings → APIs**.
Search by name, category or task, such as “speech”, “books” or “time zones”.
Choose a service from a category in the APIs menu to filter the directory.
Clear the search to return to all services. Existing connected apps, messaging
channels and remote model providers use their usual setup and permissions.

### ElevenLabs

1. Open **APIs → Voice & Audio → ElevenLabs…**. Enter an
   [ElevenLabs API key](https://elevenlabs.io/docs/api-reference/authentication)
   with access to list voices and generate speech or sound effects. Choose
   **Connect**. Fritz stores the key and your voice selection in macOS Keychain.
2. Choose a voice. **Refresh Voices** loads the first page of voices from
   ElevenLabs, requesting up to 100. After relaunch, Fritz shows your saved
   voice until you refresh.
3. In desktop chat with a tool-capable model, try “Use ElevenLabs to say
   ‘Welcome to the show’” or “Generate a sound effect of rain on a tin roof.”
   Review the text and choose **Generate MP3**. ElevenLabs receives the
   approved text and generation uses account credits. Fritz saves each MP3 in
   **Downloads** and reports the filename to the chat model.

Speech uses [Multilingual v2](https://elevenlabs.io/docs/api-reference/text-to-speech/convert)
with up to 2,500 characters. [Sound effects](https://elevenlabs.io/docs/api-reference/text-to-sound-effects/convert)
accept a description up to 450 characters. Turn off ElevenLabs to pause access
or choose **Disconnect ElevenLabs** to remove the local key. Cancelling after
submission may still use credits. Existing downloads remain on disk.

### Service keys and access tokens

Select **Service Keys** in **Settings → APIs** to find chat integrations that
accept credentials. **Saved Service Keys** includes paused connections.
Model connections remain under **All APIs** and **Remote Models**.

1. Choose **Add Key…** for a service. **API Documentation** opens that
   provider’s guide. Use a restricted key or a read-only token for the operation
   you need. Enter just the credential, without an authorization prefix.
2. Choose **Save and Enable**. Fritz saves the credential in the current
   profile’s Keychain namespace. The first approved call checks access.
   Provider plans, quotas and token expiration apply. Replace expired tokens
   manually under **Manage…**.
3. In desktop chat with a tool-capable model, name the service and the task.
   Try “Use Tomorrow.io for the current weather in Osaka”, “Find the launch
   checklist in Notion”, or “Translate ‘Welcome home’ into German with DeepL”.
   Review the recipient and exact text before approving. Each request can
   incur charges. Your selected chat model receives matching records or the
   translation. For audio it receives the filename in Downloads.
4. Turn off a service to pause it. **Manage… → Remove Key…** deletes its local
   credential. Pausing, replacing or removing a key cancels that service’s
   active requests. A submitted request may already have used credits.
   Start a new turn after changing access. Revoke tokens with the service
   itself when needed. Previous chats and downloads are unchanged.

| Category | Supported operations |
| --- | --- |
| Voice & Audio | MP3 speech with Deepgram, Fish Audio, Mistral Voxtral, Speechify or Cartesia using the preset shown in Settings. [ElevenLabs](#elevenlabs) also offers voice selection and sound effects. |
| Languages | Translate with DeepL Free, DeepL Pro or Google Cloud Translation. Identify a language with Detect Language. |
| Web Search | Search with Brave Search, Tavily, Exa, Perplexity Search, Firecrawl, Parallel, Valyu, Linkup, You.com or Serper. |
| News | Find articles with NewsAPI, GNews, Currents or NewsData.io. |
| Workspace | Find Notion page titles, Slack messages, Linear issues by title, Dropbox and Box files by name, HubSpot contacts or Todoist tasks by filter. |
| Places | Google Places text search, Yelp businesses by location, Foursquare places near a city, US National Park Service parks and PredictHQ events. |
| Weather | Current Tomorrow.io conditions by location in metric units. |
| Food & Nutrition | Spoonacular recipes, USDA FoodData Central foods and API Ninjas nutrition by portion. |
| Markets | Find symbols with Finnhub, Twelve Data or Massive and crypto assets with CoinGecko’s Demo API. |
| Sports | NBA players with BALLDONTLIE and football teams with API-Football. |
| Shopping | Find US listings with an eBay application token. |
| Books & Reference | Find books by title or author with Google Books. |
| Science & Research | Find papers with Semantic Scholar or CORE. |
| Arts & Entertainment | Pexels photo links, TMDB titles and people, YouTube and Vimeo videos, Listen Notes podcasts and Spotify tracks in the US catalog. |
| Developer Tools | Search GitLab.com projects or Hugging Face models. |

For Slack use a user token with message search access. Linear takes a personal
API key, GitLab a private token, and TMDB a read access token. Dropbox, Box,
Spotify, Vimeo and eBay require access tokens. For Notion, share the pages
you want to search with your integration. Fritz only requests matching
records. It does not open file contents, send messages or edit workspace
records through these keys.

These lookups take up to 200 characters and return selected fields from up to
five matches. The new speech and translation services accept up to 1,500
characters. Choose the DeepL entry matching your API plan. Each Google API
needs its own setup here, independent of Google Workspace sign-in.

### Public searches

Turn on individual searches in **Settings → APIs**. All start off and need
no API key. For example, enable Open Library and ask “Search Open Library
for books by Ursula K. Le Guin.” Review the service and query before sending.
The service receives the approved query and your selected chat model receives
up to five results. Use public search terms only.

| Category | Available searches |
| --- | --- |
| Books & Reference | Wikipedia articles, Wikidata entities, Open Library books, Library of Congress collections |
| Science & Research | Crossref publications, Europe PMC literature, GBIF species |
| Places | Open-Meteo city coordinates and time zones |
| Arts & Entertainment | Art Institute of Chicago artworks, iTunes media, TVmaze series, MusicBrainz artists |
| Developer Tools | GitHub public repositories, npm packages, Stack Overflow questions, Hacker News stories via Algolia |

These chat tools follow the **Connected Apps and Channels** switch in Chat
Context. They are unavailable to workers and inbound messaging channels.
Changing search permissions cancels active API searches. Start a new turn
to use the updated selection.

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

In **Settings → Connected Apps → Apple**, turn on **Calendar** and use
**Choose Calendars** to select the calendars Fritz can read when you ask
about your schedule in a desktop chat. No calendars are selected initially.
Use **Allowed Calendars** to change your choices. Replies can link to the
events they use. Turning off Calendar clears your choices and disables those links.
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
