# Providers and model selection

[Back to README](../README.md)

Choose **Models → Remote Models…** or click the cloud icon in the toolbar.
**File → New Remote Model** also opens this window. Use it for API services,
including Ollama on this Mac. For downloads managed by Fritz, open
[Local Models](local-models.md).

## Connect a provider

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

Above the table, toggle **Show Ollama** or select **LLMs** or **Decision Models**.
Click the selected model type again to show both types. Select any combination
of capability buttons to require all of them on the same model. Click a selected
capability to remove it or **Clear** to reset the filters without changing the search.

[Decision models](decision-models.md)
provide separate judgments. Choose one in **Settings → Decision** or leave
the selection on **Automatic**.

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

Use the **Import and Export** menu beside **+** to import or export providers as cURL.
Command-click to select multiple providers. Import accepts cURL exports and GET checks
to `models`, `api/tags`, or `health` endpoints with standard API key headers; it parses
text without executing shell commands. JSON configurations are not supported.
**Overwrite existing** is checked by default and updates a single matching service while
preserving its identity and saved key when the endpoint is unchanged. Uncheck it to
leave matching services alone. Ambiguous matches require removing duplicates first.
Imports without required keys show **Needs Setup** until a key is added.

Export offers **Without Keys** or **Including API Keys** and generates a GET request to
the provider’s model list, without requiring a model or running inference. cURL comments
preserve the provider, connection name, and selected model for import. Commands read
their options from stdin, and required omitted keys use `YOUR_API_KEY`, which import
treats as missing. Native local model connections without an HTTP endpoint cannot be
exported as cURL. Included keys are readable in the copied command. The default chat
provider preference and downloaded model files are not exported.

## Chat model picker

Start with **Local** or **Remote**, or search across providers. The picker
includes models you have yet to configure. Choose a ready model to switch
immediately or select another to see its setup requirements. See
[chat controls and shortcuts](chat.md#model-selection-and-keyboard-shortcuts).

## Model metadata

Supplemental model capabilities, metadata, and prices live in the single
`Sources/Fritz/ModelCatalog.json`. The app seeds from the bundled file and checks the
getfritz.app catalog on every Models load with HTTP conditional requests. Provider APIs
continue to determine which models your account can access. Models.dev is used only by
the repository's import script, never by the app.

See [chat controls](chat.md#model-selection-and-keyboard-shortcuts), [local
models](local-models.md), and [decision models](decision-models.md).
