# Using chat

[Back to README](../README.md)

Fritz opens one conversation and restores its transcript, model settings and draft.
The brain button opens saved memories. Use `/remember I prefer metric units` to review
a new entry, `/memories` to list entries, and `/forget metric` to review a deletion.
Ask Fritz about remembered facts in ordinary messages. Saved memories are supplied
to the selected model independently of history compaction.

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

Return sends, Shift-Return inserts a newline, and Escape stops generation.
Use ⌘1 for chat, ⌘2 for the browser and ⌘, for Settings. Open Local Models and
Remote Models from the toolbar or Models menu.

## Activity and usage

Hover over the info button beside **Copy** on a displayed response to see
total tokens, cached input tokens, and USD cost. Click the button to keep the popover
open. When all calls report cost, Fritz uses it. Otherwise, standard-tier calls use
prices in the shared model catalog, accounting for cache and context tiers. Missing
usage or pricing is shown as unavailable. Earlier summaries remain attached to their
responses after another request or a model change.

## Context and browsing

Open **Chat Context** beside the attachment button in the composer to inspect the current instructions, memories, selected model’s
saved summary, recent conversation and draft. This preview precedes any new compaction
or provider formatting. Switching models can change which summary applies.

Click a web preview to open the live page in a window. Closing the window keeps
the browser tab or research turn running. Closing a tab ends access to that tab.
