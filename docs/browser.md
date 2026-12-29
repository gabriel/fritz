# Web search and browsing on Mac

[Back to README](../README.md)

## Search from chat

Ask a tool-capable chat model to “help me find new indie music on the web” or
to look up museum hours. Fritz searches DuckDuckGo by default. Choose DuckDuckGo or Google
in **Settings → General → Web Search → Search Engine**. Each new chat turn uses
the selected engine in a temporary embedded WebKit session, even with the
browser panel hidden. The selected engine receives the search terms. The selected model receives result titles and the
text and URLs of pages it reads. The session lasts one turn and uses its own
website data. Pages that require sign-in, interactive verification, or scripts
may be unreadable. To work with an already-open page, mention its tab.

A picture-in-picture preview appears above the composer during web research.
Click it to see the page in a separate window. Closing the window leaves the search running.
The temporary view ends with the turn.

## Browse in Fritz

Click the Browser button in the toolbar or press ⌘2 to show or hide the
browser on the right. The window grows and shrinks on its right edge so
your chat stays in place. In full screen or when the display edge limits
expansion, the panel overlaps the chat as needed. Click the chat preview
to reveal its live tab. Hide the preview with ×.
Enter an HTTP or HTTPS address, use tabs to keep pages open, and
navigate with Back, Forward, Reload, and Stop. The tab strip supports drag
reordering and a More tabs menu when space is limited. Right-click a tab for
close actions. Closing the last tab leaves a centered New Tab button
for opening another tab. Use Control-Tab and Control-Shift-Tab to cycle tabs, ⌘T for a new tab, ⇧⌘W to
close a tab, ⌘L to focus the address field, and ⌘R to reload. Tabs stay open when
you hide the panel or close the window. After restarting Fritz,
show the browser panel to recover the previous tabs in order with the previous
tab selected. Each page loads when you first select it. Website data persists
within the app's browser profile.

## Share a tab with chat

Type `@` in the chat composer and select an open Fritz tab by title
or URL. Each selected tab appears as a capsule in the draft. Sending the message
gives a tool-capable model access to up to four referenced tabs for the current response. Fritz can inspect visible text and controls,
click a control, or fill a text field in the live page in either browser build.
For example, ask a question such as “Which delivery options are selected?”
The agent can read main-document text, control labels, and accessibility states
through the browser’s accessibility tree without executing a script on the page.
For the WebKit edition, allow the Fritz app you use in **System Settings → Privacy & Security → Accessibility**.

For an action, Fritz inspects the main document separately. It uses nearby
row labels, fieldset legends and dialogs to distinguish controls with the same
name. On long pages it can inspect omitted controls and scroll a particular
control into view before acting. Fritz checks that the control still belongs
to the same record, stays in place and can receive input. If the page has
changed or something covers the control, Fritz stops so it can inspect again.

Fritz can check whether a field kept the text or a checkbox changed. A site
can ignore a programmatic click, so check the page for a receipt before
assuming a submission succeeded. Handle passwords, verification codes and
payment details yourself. Fritz withholds controls it recognizes as sensitive.

Closing a tab ends access. If it moves to a different site, mention it again.
The model receives the reference and any content it reads through a tool call,
including when you use a remote model.

## Import cookies and passwords

Use **Browser → Import Cookies and Passwords…** to merge data from a local
Chrome, Chromium, Brave, or Edge profile into this Fritz build. Choose cookies,
saved passwords, or both. Import reads the source databases without changing
them. macOS may request permission to read the source browser’s Safe Storage
Keychain item. Matching cookies and website accounts are replaced. Expired and
partitioned cookies, blocked logins, and unsupported login types are skipped
and counted. Unsupported database/encryption formats fail explicitly. An
interrupted import reports how many records were written. Retrying is safe.

Imported website passwords live in Fritz’s own Keychain service, separately
from provider credentials and browser cookie encryption. Choose **Browser →
Fill Password…** on a matching website, then choose an account. Filling targets
a visible password field in the main document, checks the exact scheme, host,
and port, and never submits the form. It does not fill cross-origin frames or
forms. If several password fields are visible, select the intended field first.
Website credentials and cookies stay in the browser. Each Debug or ad-hoc
rebuild has its own website-password Keychain service. Signed Release builds
keep a stable service across updates. Source browser access is requested only
after choosing Import, with no background import or shared source storage.
