import catalog from '../Sources/Fritz/ModelCatalog.json' with { type: 'json' };

const body = `${JSON.stringify(catalog, null, 2)}\n`;
const validatorsByBody = new Map();

export async function serveModelCatalog(request) {
  return serve(request, body, 'application/json; charset=utf-8');
}

async function serve(request, representation, contentType) {
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return new Response('Method Not Allowed', { status: 405, headers: { Allow: 'GET, HEAD' } });
  }
  if (!validatorsByBody.has(representation)) validatorsByBody.set(representation, crypto.subtle.digest('SHA-256', new TextEncoder().encode(representation))
    .then((digest) => `"${Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('')}"`));
  const etag = await validatorsByBody.get(representation);
  const headers = {
    'Access-Control-Allow-Origin': '*',
    'Cache-Control': 'public, max-age=300, s-maxage=300',
    'Content-Type': contentType,
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'strict-origin-when-cross-origin',
    'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    ETag: etag,
  };
  const validators = request.headers.get('If-None-Match')?.split(',').map((value) => value.trim().replace(/^W\//, ''));
  if (validators?.some((value) => value === '*' || value === etag)) return new Response(null, { status: 304, headers });
  return new Response(request.method === 'HEAD' ? null : representation, { headers });
}

const escape = (value) => String(value ?? '').replace(/[&<>"']/g, (character) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character]);
const price = (value) => typeof value === 'number' ? `$${value.toLocaleString('en-US', { maximumFractionDigits: 6 })}` : 'Unavailable';
const number = (value) => typeof value === 'number' ? value.toLocaleString('en-US') : 'Unavailable';
let page;

export async function serveModelCatalogPage(request) {
  page ??= renderPage();
  return serve(request, page, 'text/html; charset=utf-8');
}

const providerNames = {
  openai: 'OpenAI', anthropic: 'Anthropic', gemini: 'Google Gemini', openrouter: 'OpenRouter',
  'amazon-bedrock-runtime': 'Amazon Bedrock',
};
const creatorNames = {
  ...providerNames,
  gemini: 'Google', google: 'Google', qwen: 'Qwen', meta: 'Meta', 'meta-llama': 'Meta',
  mistralai: 'Mistral AI', deepseek: 'DeepSeek', 'x-ai': 'xAI', 'z-ai': 'Z.ai',
  moonshotai: 'Moonshot AI', nvidia: 'NVIDIA', nousresearch: 'Nous Research',
};
const gigabytes = (bytes) => `${(bytes / 1e9).toLocaleString('en-US', { maximumFractionDigits: 2 })} GB`;
const ollamaListings = new Map(catalog.ollama_local.models.map((model) => [model.id, model]));
const ollamaURL = (id) => `https://ollama.com/library/${encodeURIComponent(id)}`;
const ollamaLink = (id) => `<a href="${ollamaURL(id)}">Ollama</a>`;

const icons = {
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"/>',
  moon: '<path d="M20.5 14A9 9 0 0 1 10 3.5 9 9 0 1 0 20.5 14Z"/>',
  code: '<path d="m7 7-5 5 5 5m10-10 5 5-5 5M14 4l-4 16"/>',
  laptop: '<rect x="4" y="4" width="16" height="13" rx="2"/><path d="M2 20h20"/>',
  cloud: '<path d="M7 19a5 5 0 0 1-1-10 7 7 0 0 1 13 2 4 4 0 0 1-1 8Z"/>',
  search: '<circle cx="10.5" cy="10.5" r="7"/><path d="m16 16 5 5"/>',
  filters: '<path d="M3 7h4m4 0h10M3 17h10m4 0h4"/><circle cx="9" cy="7" r="2"/><circle cx="15" cy="17" r="2"/>',
};

function icon(name) {
  return `<svg class="icon" aria-hidden="true" viewBox="0 0 24 24">${icons[name]}</svg>`;
}

function localEvaluation(model) {
  const result = model.local_evaluation;
  if (result?.suite !== '2026-12-14') return '';
  const label = model.category === 'decision' ? 'Reminder intent' : 'Chat and file actions';
  const report = '/local-model-results/#model-' + encodeURIComponent(model.id);
  return `<p><a href="${report}">${label} · ${result.passed.length} of 5 passed</a> in one local run</p>`;
}

function hardwareResults(model) {
  const runs = model.hardware_verifications?.filter(run => run.measurements.length);
  if (!runs?.length) return { summary: '', details: '' };
  const first = runs[0];
  const low = Math.min(...first.measurements.map(result => result.minimum_available_gib));
  const chip = first.chip.replace(/^Apple /, '');
  const apps = new Set(first.measurements.map(result => result.app));
  const scope = apps.size === 1 ? ` in ${escape(first.measurements[0].app)}` : '';
  const summary = `<span class="hardware-summary"><span>Verified on ${escape(chip)} · ${number(first.memory_gb)} GB</span> · <span>${low.toFixed(2)} GiB left${scope}</span></span>`;
  const details = runs.map(run => {
    const rows = run.measurements.map(result => {
      const cache = result.kv_cache === 'q8_0' ? '8-bit' : 'Standard';
      return `<dt>${escape(result.app)} · ${cache} KV</dt><dd>${result.start_available_gib.toFixed(2)} → ${result.minimum_available_gib.toFixed(2)} GiB</dd>`;
    }).join('');
    return `<div class="hardware-results">
      <strong>Verified on ${escape(run.chip)} · ${number(run.memory_gb)} GB</strong>
      <small>${escape(run.verified_at)} · ${number(run.context_tokens)}-token window</small>
      <p>Estimated available memory at start → lowest during chat</p>
      <dl>${rows}</dl>
      <small>Other apps affect available memory.</small>
    </div>`;
  }).join('');
  return { summary, details };
}

function reasoningSummary(model) {
  const reviewed = model.reviewed_request_capabilities;
  const option = model.reasoning_options?.find(item => item.default &&
    (!item.tags || item.tags.includes(model.reference_variant?.tag ?? 'latest')));
  const selected = reviewed?.defaultReasoning ?? option?.default;
  if (!selected) {
    return model.reasoning || model.capabilities?.some(tag => tag === 'Reasoning' || tag === 'thinking')
      ? 'Reasoning managed by the model' : '';
  }
  const values = reviewed?.reasoningEfforts ?? (option.type === 'toggle' ? ['none', 'on'] : option.values);
  const names = { none: 'Off', xhigh: 'Extra High' };
  const label = value => names[value] ?? value[0].toUpperCase() + value.slice(1);
  const levels = values.length === 1 ? `${label(selected)} only`
    : values.map(value => label(value) + (value === selected ? ' (default)' : '')).join(', ');
  return `Reasoning effort · ${levels}`;
}

function modelDetails(id, name, creator, type, metadata, listing = metadata) {
  const hardware = hardwareResults(metadata);
  const guidance = [metadata.description ?? listing.description, reasoningSummary(metadata)]
    .filter(Boolean).map(text => `<p class="guidance">${escape(text)}</p>`).join('');
  const verification = metadata.runtime_verified === false
    ? '<span class="model-type verification" title="Fritz has no recorded pass for the separate streaming, cancellation and shutdown check">Unverified</span>' : '';
  const sources = metadata.weight_variants ?? listing.weight_variants ?? [{ url: metadata.weights_url ?? listing.weights_url }];
  const weights = sources.filter(({ url }) => url?.startsWith('https://huggingface.co/'))
    .map(({ format, url }) => `<p><a href="${escape(url)}">${format ? `${escape(format)} weights` : 'Weights'} on Hugging Face</a></p>`).join('');
  const variants = listing.variants?.map(({ tag, download_sizes: sizes }) =>
    `<li><a href="${ollamaURL(`${listing.id ?? id}:${tag}`)}">${escape(tag)}</a> · ${escape(sizes.join('–'))}</li>`).join('');
  const tags = variants ? `<ul aria-label="Ollama tags">${variants}</ul>` : '';
  return `<details><summary>
    <span class="identity">${escape(name || id)} <span class="model-type">${escape(type)}</span>${hardware.summary}</span>${verification}
    </summary><div class="metadata"><small>${escape(creator)} · ${escape(id)}</small>${hardware.details}${guidance}${localEvaluation(metadata)}${weights}${tags}<details><summary>Technical details</summary><pre>${escape(JSON.stringify(metadata, null, 2))}</pre></details></div></details>`;
}

function cell(value, format = escape, className = '') {
  return `<td${className ? ` class="${className}"` : ''} data-value="${escape(value)}">${value == null ? '—' : format(value)}</td>`;
}

function capabilityCell(capabilities) {
  if (capabilities.includes('Native tools') || capabilities.includes('Emulated tools')) {
    capabilities = capabilities.filter(tag => tag !== 'Tools');
  }
  return cell(capabilities.join(', ') || null, (text) => `<span title="${escape(text)}">${escape(text)}</span>`, 'capabilities');
}

function releaseCell(model) {
  const date = model.release_date;
  if (typeof date !== 'string' || !/^\d{4}(?:-\d{2}(?:-\d{2})?)?$/.test(date)) return cell(null);
  return cell(date, (value) => {
    const label = /^\d{4}$/.test(value) ? escape(value) : `<time datetime="${escape(value)}">${escape(value)}</time>`;
    const source = model.release_date_source_url;
    const hint = model.release_date_basis === 'weight_publication' ? ' title="Publisher weight publication"' : '';
    return typeof source === 'string' && source.startsWith('https://')
      ? `<a href="${escape(source)}"${hint}>${label}</a>` : label;
  });
}

function modelRow({ id, name, creator, type, metadata, listing, abliterated, metal, capabilities = [], cells }) {
  const model = `<td data-value="${escape(name || id)}">${modelDetails(id, name, creator, type, metadata, listing)}</td>`;
  const released = releaseCell(metadata.release_date ? metadata : listing ?? metadata);
  return {
    creator, capabilities,
    html: `<tr data-creator="${escape(creator)}" data-type="${type}" data-model-id="${escape(id)}"${metadata.archived ? ' data-archived' : ''}${abliterated ? ' data-abliterated' : ''}${metal ? ' data-metal' : ''}${capabilities.length ? ` data-capabilities="${escape(capabilities.join(', '))}"` : ''}>${model}${released}${cells}</tr>`,
  };
}

function table(title, headings, models) {
  const columns = headings.map(([heading, mode]) =>
    `<th scope="col" data-sort-type="${mode}"><button type="button" disabled>${escape(heading)}</button></th>`).join('');
  return `<div class="catalog-table" role="region" aria-label="${escape(title)}">
    <table><thead><tr>${columns}</tr></thead><tbody>${models.map(({ html }) => html).join('')}</tbody></table></div>`;
}

const linkedOllamaID = (model) => model.ollama_library_id
  ?? (model.ollama_tag ? model.repository.split('/').at(-1) : undefined);

function memoryCell(model, maximum) {
  const cache = model.kv_cache_estimate;
  if (!cache || !(cache.tokens > 0 && cache.tokens <= maximum)) return cell(null);
  const resident = Math.max(0, model.size - (model.disk_backed_weight_bytes ?? 0));
  const gib = (resident + cache.standard_bytes) / 2 ** 30;
  return cell(gib, () => `<span title="Resident weights and standard KV cache at ${number(cache.tokens)} tokens">${number(Math.ceil(gib * 10) / 10)} GiB</span>`);
}

function libraryTags(listing) {
  return (listing?.capabilities ?? []).map(tag => tag === 'thinking' ? 'Reasoning' : tag[0].toUpperCase() + tag.slice(1));
}

function localRow(model) {
  const type = model.category === 'decision' ? 'Decision' : 'LLM';
  const { benchmark_score, ...metadata } = model;
  const maximum = model.limit.context ?? model.limit.input;
  const ollamaID = linkedOllamaID(model);
  const listing = ollamaListings.get(ollamaID);
  const tests = model.capability_tests ?? {};
  const verified = tests.tool_selection && tests.tool_arguments && tests.tool_result;
  const tags = model.capabilities ?? [];
  const capabilities = [...new Set([
    ...tags, verified && 'Verified tools', tests.structured_output && 'Structured output',
    tests.reasoning_control && 'Verified reasoning control',
    ...libraryTags(listing).filter(tag => tag !== 'Tools'),
    tags.some(tag => tag.endsWith(' tools')) && 'Tools',
    model.runtime_verified === true && 'Verified chat', model.runtime_verified === false && 'Unverified chat',
  ].filter(Boolean))];
  return modelRow({
    id: model.id, name: model.name, creator: model.family, type, capabilities, metadata, listing,
    abliterated: model.abliterated === true, metal: type === 'LLM' || ['bosun', 'pplx'].includes(model.engine),
    cells: [
      cell(model.size, gigabytes),
      memoryCell(model, maximum),
      cell(maximum, number),
      capabilityCell(capabilities.filter(tag => tag !== 'Unverified chat')),
      model.ollama_tag && ollamaID ? cell('Ollama', () => ollamaLink(ollamaID)) : cell('Local'),
    ].join(''),
  });
}

// Match OllamaModelListing.Kind in the app.
function ollamaType(id, capabilities) {
  if (capabilities.includes('decision')) return 'Decision';
  if (capabilities.includes('embedding')) return 'Embedding';
  if (id === 'phonon') return 'Speech';
  if (id === 'glm-ocr' || id === 'deepseek-ocr') return 'OCR';
  return 'LLM';
}

function ollamaRow(model) {
  const { id, reference_variant: variant } = model;
  const capabilities = libraryTags(model);
  const sizes = variant?.download_sizes ?? [];
  const size = /^(\d+(?:\.\d+)?) ([KMGT])B$/.exec(sizes[0]);
  const bytes = size ? Number(size[1]) * 1000 ** ('KMGT'.indexOf(size[2]) + 1) : null;
  const context = /^(\d+(?:\.\d+)?)([KM])?$/.exec(variant?.context_window);
  const tokens = context ? Number(context[1]) * ({ K: 1e3, M: 1e6 }[context[2]] ?? 1) : null;
  return modelRow({
    id: `ollama:${id}`, name: model.name, creator: model.family, type: ollamaType(id, model.capabilities), capabilities, metadata: model,
    cells: [
      cell(bytes, () => escape(sizes.join('–'))),
      cell(null), cell(tokens, number),
      capabilityCell(capabilities), cell('Ollama', () => ollamaLink(id)),
    ].join(''),
  });
}

function remoteCreator(provider, id) {
  const namespace = provider === 'openrouter' && id.includes('/') ? id.split('/')[0].replace(/^~/, '') : provider;
  if (Object.hasOwn(creatorNames, namespace)) return creatorNames[namespace];
  return namespace.replace(/(^|-)([a-z])/g, (_, boundary, letter) =>
    `${boundary ? ' ' : ''}${letter.toUpperCase()}`);
}

function remoteRow(provider, id, model, { creator = model.creator ?? remoteCreator(provider, id), type = model.api_method === 'BidiGenerateContent' ? 'Speech' : 'LLM' } = {}) {
  const emulated = provider === 'openrouter' && model.tool_call === false
    && model.structured_output === true && model.modalities?.output?.includes('text');
  const capabilities = [
    model.reasoning && 'Reasoning', model.tool_call && 'Native tools', emulated && 'Emulated tools',
    (model.tool_call || emulated) && 'Tools',
    model.modalities?.input?.includes('image') && 'Vision', model.structured_output && 'Structured output',
    /code[r]?|coding/i.test(model.name) && 'Coding', model.attachment && 'Attachments',
    ...(model.modalities?.input ?? []).map((value) => `${value} input`),
    ...(model.modalities?.output ?? []).map((value) => `${value} output`),
  ].filter(Boolean);
  const reviewed = provider === 'openai' ? catalog.reviewed_openai.models[id] : undefined;
  const metadata = reviewed ? { ...model, reviewed_request_capabilities: reviewed } : model;
  return modelRow({
    id, name: model.name, creator, type, capabilities, metadata,
    cells: [
      cell(providerNames[provider] ?? provider),
      cell((model.cost ?? model.audio_cost)?.input, price), cell((model.cost ?? model.audio_cost)?.output, price),
      cell(model.cost?.cache_read, price),
      cell((model.limit?.context || model.limit?.input) || null, number), capabilityCell(capabilities),
    ].join(''),
  });
}

function select(label, name, entries) {
  return `<label><span>${escape(label)}</span><select name="${name}">${entries.map(([value, text]) =>
    `<option value="${escape(value)}">${escape(text)}</option>`).join('')}</select></label>`;
}

function pills(label, name, entries, selected = '') {
  return `<div class="pills" role="group" aria-label="${label}">
    <input type="hidden" name="${name}" value="${selected}">
    ${entries.map(([value, title]) =>
      `<button type="button" aria-pressed="${value === selected}" value="${value}">${title}</button>`).join('')}
  </div>`;
}

function filters({ local = false, models }) {
  const creators = [...new Set(models.map(({ creator }) => creator))].sort((a, b) => a.localeCompare(b));
  const creatorFilter = select('Creator', 'creator', [['', 'All creators'], ...creators.map((name) => [name, name])]);
  const localFilters = [
    '<label>Max RAM (GiB) <input name="memory" type="number" min="0.1" step="0.1" inputmode="decimal"></label>',
    select('Hardware', 'hardware', [['', 'Any hardware'], ['cpu', 'CPU only']]),
    '<label class="check"><input name="abliterated" type="checkbox"> Abliterated</label>',
  ];
  const remoteFilters = [
    select('Provider', 'provider', [['', 'All providers'], ...Object.values(providerNames).concat(
      Object.values(catalog.remote_decision).map((model) => model.provider_name)).map((name) => [name, name])]),
  ];
  const capabilities = [...new Set(models.flatMap((model) => model.capabilities))]
    .sort((a, b) => a.localeCompare(b));
  const types = [['LLM', 'LLMs'], ['Decision', 'Decision Models'], ['Speech', 'Speech']];
  if (local) {
    types.splice(2, 0, ['Embedding', 'Embeddings']);
    types.push(['OCR', 'OCR']);
  }
  const id = local ? 'local' : 'remote';
  return `<form class="catalog-filters" hidden>
    <label class="catalog-search">${icon('search')}<input name="query" type="search" aria-label="Search models" placeholder="Search models, creators, capabilities…"></label>
    ${creatorFilter}
    <button class="more" type="button" aria-expanded="false" aria-controls="${id}-filters">${icon('filters')} Filters <span hidden></span></button>
    <div class="extra" id="${id}-filters" hidden>
    ${(local ? localFilters : remoteFilters).join('')}
    ${select('Capability', 'capability', [['', 'All capabilities'],
      ...capabilities.map((value) => [value, value[0].toUpperCase() + value.slice(1)])])}
    </div>
    <div class="results"><p class="catalog-status" role="status"></p><button type="reset" hidden>Clear filters</button></div>
    <div class="quick">
      ${local ? pills('Source', 'source', [['Local', 'Local'], ['Ollama', 'Ollama']], 'Local') : ''}
      <div class="pills features" role="group" aria-label="Capabilities">
        ${['Reasoning', 'Tools', 'Vision', 'Coding', 'Verified tools'].filter(tag => capabilities.includes(tag))
          .map(tag => `<button type="button" aria-pressed="false" value="${tag}">${tag}</button>`).join('')}
      </div>
      ${pills('Model type', 'type', types)}
      ${local ? pills('Archive', 'archive', [['archived', 'Archived models']]) : ''}
    </div>
  </form>`;
}

const unavailableStatuses = new Set(['deprecated', 'discontinued', 'retired', 'unavailable']);

function isListed(model) {
  return !model.unlisted && model.available !== false && model.access !== 'restricted'
    && !unavailableStatuses.has(model.status);
}

function renderPage() {
  const native = catalog.local_chat.models.concat(catalog.local_decision.models).filter(isListed);
  const nativeOllamaIDs = new Set(native.map(linkedOllamaID));
  const local = native.map(localRow).concat(catalog.ollama_local.models
    .filter((model) => isListed(model) && !nativeOllamaIDs.has(model.id))
    .map(ollamaRow));
  const remote = Object.entries(catalog.model_info.providers).flatMap(([provider, { models }]) =>
    Object.entries(models)
      .filter(([id, model]) => isListed(model)
        && (provider !== 'openai' || !unavailableStatuses.has(catalog.reviewed_openai.models[id]?.status)))
      .map(([id, model]) => remoteRow(provider, id, model)));
  for (const [id, reviewed] of Object.entries(catalog.reviewed_openai.models)) {
    if (reviewed.limit && isListed(reviewed) && !catalog.model_info.providers.openai.models[id]) {
      remote.push(remoteRow('openai', id, { name: reviewed.displayName, limit: reviewed.limit }));
    }
  }
  for (const [provider, model] of Object.entries(catalog.remote_decision)) {
    if (!isListed(model)) continue;
    remote.push(remoteRow(model.provider_name, model.id, model, {
      creator: provider === 'openai-decisions' ? 'OpenAI' : model.provider_name, type: 'Decision',
    }));
  }
  const localColumns = [['Model', 'text'], ['Released', 'text'], ['Download', 'number'], ['Est. RAM', 'number'],
    ['Context', 'number'], ['Capabilities', 'text'], ['Source', 'text']];
  const remoteColumns = [['Model', 'text'], ['Released', 'text'], ['Provider', 'text'], ['Input', 'number'],
    ['Output', 'number'], ['Cache read', 'number'], ['Context', 'number'], ['Capabilities', 'text']];
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fritz model catalog</title><link rel="icon" href="/favicon.svg"><link rel="stylesheet" href="/styles.css">
<link rel="stylesheet" href="/catalog.css?v=10"><script src="/catalog.mjs?v=10" type="module"></script></head>
<body><header><div class="bar">
  <a class="wordmark" href="/" aria-label="Fritz home"><span class="raven raven--mark" aria-hidden="true"></span><span>fritz</span></a>
  <a class="github" href="https://github.com/gabriel/fritz"><svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0a8 8 0 0 0-2.53 15.59c.4.07.55-.17.55-.38v-1.49c-2.23.48-2.7-.95-2.7-.95-.36-.92-.89-1.17-.89-1.17-.73-.5.05-.49.05-.49.81.06 1.23.83 1.23.83.72 1.23 1.88.87 2.34.67.07-.52.28-.88.51-1.08-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82a7.6 7.6 0 0 1 4 0c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48v2.2c0 .21.15.46.55.38A8 8 0 0 0 8 0Z"/></svg><span>GitHub</span></a>
  <a class="json" href="/supported-models.json">${icon('code')} View JSON</a>
  <div class="theme" role="group" aria-label="Appearance" hidden>
    <button type="button" data-theme="light" aria-label="Light mode" title="Light mode">${icon('sun')}</button>
    <button type="button" data-theme="dark" aria-label="Dark mode" title="Dark mode">${icon('moon')}</button>
  </div>
</div></header>
<main class="catalog">
  <div class="title"><h1>Model catalog</h1><span class="catalog-version">Version ${escape(catalog.catalog_version)}</span></div>
  <nav class="catalog-nav" aria-label="Model locations">
    <a href="#local">${icon('laptop')} Local models <span>${local.length}</span></a>
    <a href="#remote">${icon('cloud')} Remote models <span>${remote.length}</span></a>
  </nav>
  <section id="local" data-catalog-location>
    <h2>Local models</h2>
    ${filters({ local: true, models: local })}
    <p class="catalog-note"><a href="/local-model-results/">Compare local model test results</a> across five everyday tasks.</p>
    <details class="capability-key"><summary>About capabilities</summary>
    <p>Native and emulated tools describe how Fritz requests actions. Verified tools passed a call, argument and result check. Reasoning and vision can reflect the publisher’s model. Fritz runs local GGUFs in text mode. Chat verification is separate.</p></details>
    ${table('Local models', localColumns, local)}
    <p class="catalog-note">Context shows the published maximum. Fritz <a href="https://github.com/gabriel/fritz/blob/main/docs/local-models.md#context-and-memory">fits the local chat window to available memory</a> at startup. Est. RAM includes resident weights and the standard KV cache at the token count shown on hover. Runtime buffers require additional memory.</p>
  </section>
  <section id="remote" data-catalog-location>
    <h2>Remote models</h2>
    <p class="catalog-note">Pricing from provider documentation and <a href="https://models.dev">Models.dev</a> is shown in USD per million tokens. Context limits are published snapshots. Providers can apply different limits to your account or route.</p>
    ${filters({ models: remote })}
    ${table('Remote models', remoteColumns, remote)}
  </section>
</main></body></html>`;
}
