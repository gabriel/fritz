# Providers and model selection

[Back to README](../README.md)

Choose **Models → Remote Models…** or click the memory percentage at the top right and choose **Remote Models**.
**File → New Remote Model** also opens this window. Use it for API services,
including Ollama on this Mac. For downloads managed by Fritz, open
[Local Models](local-models.md).

## Connect a chat provider

1. Select a provider and choose **Set Up Provider**. To use a custom endpoint
   or model ID, choose **New Remote Model…**.
2. Enter the API key if required. Fritz saves credentials in macOS Keychain.
   When the service supports discovery, Fritz loads its models automatically.
   You can retry discovery in the editor.
3. In chat, click **Choose Model…** and select the model. You can also start
   here and complete provider setup when prompted. Cancelling keeps your draft.

The [remote catalog](https://getfritz.app/catalog#remote) lists model capabilities,
context limits and pricing. Your provider determines which models your account
can use. The Remote Models window shows a summary for each provider with recent
selections first. Click a column header to sort providers and click again to
reverse the order. **Latest Model Release** shows the newest catalog release
date among the models in the summary. Providers without a known date appear
last in either direction. Control-click a provider and choose **Show Models…**
to search by name or ID and see available context limits, capabilities and
release dates.

Above the table, select **LLMs** or **Decision Models** to filter by type.
Click the selected model type again to show all providers. Select any combination
of capability buttons to require all of them on the same model. Click a selected
capability to remove it or **Clear** to reset the filters without changing the search.

[Decision models](decision-models.md)
provide separate judgments. Choose one in **Settings → Tools** or leave
the selection on **Automatic**.

## Use the model running in Hancho

1. Keep Hancho open. In **Hancho → Settings → Local API**, turn on
   **Enable on this Mac** and choose **Load Model…**. If a model is already
   running, leave it loaded. Choose **Create Key…** and copy a key for Fritz.
2. In Fritz, click the model name in the composer. If Orchestration is on,
   open **Plan Model**. Choose **Connect to Hancho…**, paste the key and
   click **Connect and Use Model**. Change the port only if you changed it
   in Hancho. Fritz saves the key in Keychain.
3. To change models, load one in Hancho and reopen the Fritz picker. The
   running model appears near the top. Search for **Hancho** to find it.
   Select it to switch the chat. If Hancho unloads the selected model,
   load it again or choose a different model.

Hancho handles generation on this Mac. Fritz keeps its own chat history and
doesn't download or start another copy. The Local API accepts text, including
text attachments. **Text only** means the loaded model cannot use tools,
including folder actions and workers. With tool calling available, your
usual Fritz tool permissions apply.

Manage the connection in **Remote Models**. The picker recognizes the
OpenAI-compatible connection named **Hancho** using the Local API address
(`http://127.0.0.1:11437/v1` by default). Keep that name for automatic
refresh. If you already added that endpoint manually, name it **Hancho**.
For a revoked key or changed port, open the picker and choose **Reconnect…**.

## Speech and language tools

Choose **Models → Remote Models…** and search for a provider or select
**Text to Speech**, **Translation** or **Language Detection** above the table.
Clear any LLM or Decision Models filter first. These providers add tools to
desktop chat. Keep a tool-capable chat model selected for the conversation.

| Tool | Providers |
| --- | --- |
| Text to speech | ElevenLabs, Deepgram, Fish Audio, Mistral Voxtral, Speechify, Cartesia |
| Sound effects | ElevenLabs |
| Translation | DeepL Free, DeepL Pro, Google Cloud Translation |
| Language detection | Detect Language |

Double-click a provider or select it and choose **Set Up Provider**. Enter
the API key and choose **Save and Enable**. Fritz stores the key in Keychain.
[ElevenLabs](#elevenlabs) loads voices during setup. Other providers check
the key on the first approved request. Reopen setup to pause **Enable in Chat**,
replace a key or remove it. For ElevenLabs, remove the key before adding a new one.

Try “Translate ‘Welcome home’ into German with DeepL” or “Use Deepgram to
say ‘Welcome home’.” Review the text and provider before approving a request.
The provider receives the approved text and may charge for the request.
The chat model receives the translated text, language results or the name
of the MP3 saved to Downloads. Speech and translation accept up to 1,500
characters per call, with separate limits for ElevenLabs. Detect Language
accepts up to 200 characters.

### ElevenLabs

1. Open **Models → Remote Models…** and double-click **ElevenLabs**. Enter an
   [ElevenLabs API key](https://elevenlabs.io/docs/api-reference/authentication)
   with access to list voices and generate speech or sound effects. Choose
   **Save and Enable**. Fritz stores the key and your voice selection in macOS Keychain.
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
accept a description up to 450 characters. Turn off **Enable in Chat** to pause access
or choose **Remove Key…** to remove the local key. Cancelling after
submission may still use credits. Existing downloads remain on disk.

## Endpoints and model IDs

Click the **Advanced** section header to show or hide optional Gateway URLs, connection
naming, and default/manual model choices. Gateway URL shows the provider’s default
endpoint as its placeholder; leave it blank to use that default. OpenAI-compatible
connections require a Gateway URL in the main section. Hosted presets supply their own
default URLs. TypeSafe also exposes its optional Gateway URL under Advanced.

Fritz supports OpenAI (Responses), OpenRouter, Anthropic, Google (Gemini),
Ollama, and OpenAI-compatible services. Fireworks, Amazon Bedrock Mantle,
Amazon Bedrock, and Baseten have endpoint presets. The generic endpoint
expects the OpenAI Chat Completions protocol. Ollama uses its native API. A manual
model ID supports services without a catalog endpoint.

To use Amazon Ergo directly with AWS, choose **Amazon Bedrock**, enter a
Bedrock API key, and set the inference profile to `global.amazon.ergo-1.0` or
`us.amazon.ergo-1.0` for US routing. The preset uses US East (N. Virginia) by
default. Change **Gateway URL** under Advanced to use another supported Region.
Amazon Bedrock uses the saved profile because its Chat Completions endpoint
doesn't offer model discovery. See the [AWS model card](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-amazon-ergo-1-0.html).

In **Remote Models**, right-click the OpenRouter or Amazon Bedrock row to open
the Ergo weights on Hugging Face. The published weights are Safetensors. Fritz's
local Hugging Face importer requires a compatible GGUF release.

## Import and export

In **Remote Models**, Control-click a saved provider and choose **Export Provider…**.
You can also choose **Export Saved Provider…** while editing it. Both use the last
saved settings. Choose a format, review the preview, then click **Copy**.

- **cURL** (default) generates a GET request for the provider’s model list. It
  reads options from stdin and preserves the connection settings in comments
  for Fritz import. Required keys use `YOUR_API_KEY` when omitted.
- **JSON** contains `name`, `provider`, `baseUrl` and `modelId` in one object.
- **Plain Text** uses the same fields, one `key=value` per line, with JSON-quoted
  values so newlines and quotes are preserved.

**Include API Key** is off by default. Turning it on reveals the saved key in
the preview and includes it in copied text (as `apiKey` in JSON and plain text).
Keep that text private.

Choose **Import…** in the toolbar and paste any of the three formats. Fritz
shows the detected format before you click **Import**. JSON accepts one provider
object. Plain text accepts one provider with quoted or unquoted values. Use
the provider ID from an export and include `baseUrl` for custom endpoints.
For example, you can import a local Ollama service with these two lines.

```text
provider=ollama
baseUrl=http://localhost:11434
```

Fritz also accepts cURL GET checks to a `models`, `api/tags`, or `health` endpoint
with standard API key headers. It parses cURL without executing shell commands.

**Overwrite existing** is checked by default and updates a single
matching service while preserving its identity and saved key when the endpoint
is unchanged. Uncheck it to leave matching services alone. Ambiguous matches
require removing duplicates first. Imports without required keys show
**Needs Setup** until a key is added.

## Chat model picker

Start with **Local** or **Remote**, or search across providers. The picker
includes models you have yet to configure. Choose a ready model to switch
immediately or select another to see its setup requirements. See
[chat controls and shortcuts](chat.md#model-selection-and-keyboard-shortcuts).

## Model metadata

Supplemental model capabilities, metadata, and prices come from
[catalog-v2.sqlite](https://github.com/gabriel/model-catalog/blob/main/Sources/ModelCatalog/catalog-v2.sqlite). The app seeds from the bundled file and checks the
getfritz.app catalog on every Models load with HTTP conditional requests. Provider APIs
continue to determine which models your account can access. Models.dev is used only by
the repository's import script, never by the app.

See [chat controls](chat.md#model-selection-and-keyboard-shortcuts), [local
models](local-models.md), and [decision models](decision-models.md).
