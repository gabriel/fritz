# Using chat

[Back to README](../README.md)

Use **+ → New Project** to name a project and create its first thread. Fritz creates its
folder at `~/Documents/Fritz/{ProjectName}`, replacing spaces and invalid path
characters with hyphens. You can also choose an existing folder. The current app uses
“Project” for a folder group; this is a temporary part of its navigation. Use **New
Chat** from the + or File menu, or press ⌘N, for another conversation. Threads retain
separate transcripts, drafts, and model settings. Their titles come from the first
message; project and thread context menus also offer Rename.

Chat uses REL’s native conversation layout: a floating composer, compact live tool
activity, and a “Worked for…” summary above each completed answer. Expand the summary to
review all tool calls, then click a call to inspect its arguments and result.
When you stop a response, the transcript shows just “Stopped after…” with the elapsed
time. Fritz retains the saved partial text and tool records. Unexpected interruptions
still show the saved text and tool activity. If no duration was recorded, Fritz shows
“Response interrupted.” A tool
without a recorded result may have taken effect. Review the activity before
retrying. Chats open on their latest messages. Scroll up to load earlier pages,
or use **Load Older Messages**. **Jump** returns to the latest response.
Use **Read Full Message** to open the paged text of an unusually large message.

The **+** and **File** menus also offer **New Model** to add a connection and **New
Local Model** to open the download chooser in Settings.

## Model selection and keyboard shortcuts

The composer includes model search, provider filtering, recent selections, and
reasoning/speed options for recognized OpenAI models. Provider sections show up to five
recommended models, ordered by current model family and tier rather than alphabetically.
Selecting a provider shows its full catalog without a result limit; OpenAI chat choices
exclude known specialty and legacy completion models. This ordering is a display
heuristic, not a measured popularity or quality ranking.

Its text-only model selector shows friendly model names, the reasoning level, and any
nonstandard speed (Fast or Flex) beside the model name. New chats default to Medium
reasoning and Standard speed. None reasoning is offered only for models with confirmed
support.

Reasoning and speed choices come from the bundled `Sources/Fritz/ModelCatalog.json`
catalog shared by Swift and Rust. The catalog declares lifecycle status and supported
defaults per model. Deprecated models remain selectable but are omitted from
recommendations; retired models are unavailable for chat. Unknown model IDs remain
selectable without extra controls until their capabilities are reviewed and added.

Provider filters fill at most two rows across the available width, with OpenAI,
Anthropic, Google, Ollama, and OpenRouter first. An ellipsis opens Models for providers
that do not fit; the Models button also opens provider management. The selected model’s
provider appears first in the model sections; search still includes all configured
providers. Recent stays above the provider sections and shows up to five available
models, excluding the current selection. Completing setup for a downloaded Fritz chat
model adds it to Recent before you send a message. Fritz remembers the last eight
distinct selections and setups, and can fill remaining slots with previously set up
local models.

The message field receives focus when opening or switching threads, without a focus
border. Return sends; Shift-Return inserts a newline. Escape stops generation. ⌘N
creates a chat, ⇧⌘N opens New Project, and ⌘, opens Settings. The toolbar opens its
Models page directly. Project chat lists start expanded. Use a folder’s disclosure
arrow to show or hide its chats. Each folder keeps its own visibility across chat
switches and relaunches. Fritz also restores the selected thread. Large sidebars
page projects and each project’s chats independently.
Switching threads keeps an in-progress response attached to its original thread.

## Activity and usage

Hover over the info button beside **Copy** on a displayed response to see
total tokens, cached input tokens, and USD cost. Click the button to keep the popover
open. When all calls report cost, Fritz uses it. Otherwise, standard-tier calls use
prices in the shared model catalog, accounting for cache and context tiers. Missing
usage or pricing is shown as unavailable. Earlier summaries remain attached to their
responses after another request or a model change.

## Right panel

The toolbar toggles a blank native inspector on the right, with a resizable divider.
Conversations stay in the main chat area and are selected from the project sidebar.
There is no bottom panel.

Thread context menus offer **Archive Thread** and **Delete Thread**. **Settings → Archived Chats**
lists archived threads across projects, most recent activity first. Open an archived chat to
read it or choose **Restore** to return it to its project with its history and draft.
Deleting a thread asks for confirmation and permanently removes its messages and settings.

Right-click a project and choose **Delete Project…** to remove it and all its threads from Fritz. This also removes archived threads and drafts. The folder and its files stay on disk.

If a project folder is missing or inaccessible, you can still read, rename, archive, and delete its threads. Reconnect the folder to send messages or create a new chat. Right-click the project and choose **Recreate Folder** to restore the saved path or **Choose Another Folder…** to select an existing folder. Choosing another folder preserves conversations and uses the replacement folder for future actions. Folder availability is checked while the app is open and when it becomes active.

## Switching to the project database

The first launch using `projects.sqlite` starts with an empty project sidebar.
Earlier projects, threads, and drafts stay in the old database on disk. App
settings, provider connections, and model locations carry forward. Project
folders and their files stay where they are.
