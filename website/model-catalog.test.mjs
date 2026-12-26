import assert from 'node:assert/strict';
import test from 'node:test';
import worker from './worker.mjs';

const request = (path, init) => worker.fetch(new Request(`https://getfritz.app${path}`, init));

test('catalog HTTP representation supports revalidation and HEAD', async () => {
  const fetch = (method, headers = {}) => request('/supported-models.json', { method, headers });
  const response = await fetch('GET');
  assert.equal(response.status, 200);
  const catalog = await response.json();
  assert.ok(Number.isSafeInteger(catalog.catalog_version) && catalog.catalog_version > 0);
  assert.ok(catalog.local_chat.models.some((model) => model.id === 'qwen3-0.6b-q4_k_m'));
  assert.ok(catalog.local_decision.models.some((model) => model.id === 'laya-en'));
  assert.equal(catalog.remote_decision.jev.id, 'jev-latest');
  assert.equal(catalog.model_info.currency, 'USD');
  assert.equal(catalog.model_info.unit, 'per_million_tokens');
  assert.equal(catalog.model_info.providers.openai.models['gpt-6-luna'].cost.input, 0.1);
  assert.ok(catalog.reviewed_openai.models['gpt-6-luna'].reasoningEfforts.includes('medium'));
  const etag = response.headers.get('etag');
  assert.match(etag, /^"[0-9a-f]{64}"$/);
  for (const value of [etag, `W/${etag}`, `"old", ${etag}`, '*']) {
    const unchanged = await fetch('GET', { 'If-None-Match': value });
    assert.equal(unchanged.status, 304);
    assert.equal(await unchanged.text(), '');
    assert.equal(unchanged.headers.get('etag'), etag);
  }
  assert.equal((await fetch('GET', { 'If-None-Match': '"old"' })).status, 200);
  const head = await fetch('HEAD');
  assert.equal(head.headers.get('etag'), etag);
  assert.equal(await head.text(), '');
  assert.equal((await fetch('POST')).status, 405);
});

test('browser catalog exposes prices, capabilities, metadata and conditional HTML', async () => {
  const response = await request('/catalog');
  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-type'), /^text\/html/);
  const html = await response.text();
  assert.match(html, /<title>Fritz model catalog<\/title>/);
  assert.match(html, /<h2>Local models<\/h2>/);
  assert.match(html, /<h2>Remote models<\/h2>/);
  assert.match(html, /qwen3-0.6b-q4_k_m/);
  assert.match(html, /laya-en/);
  assert.ok(html.includes('data-model-id="ollama-tinyllama-latest-2af3b81862c6"'));
  assert.ok(html.includes('data-model-id="pplx-decider-flash-v1.2-q8_0"'));
  assert.ok(html.includes('data-model-id="ollama:qwen3.6"'));
  assert.ok(html.includes('data-model-id="ollama:kev"'));
  assert.ok(!html.includes('data-model-id="ollama:tinyllama"'));
  assert.ok(!html.includes('data-model-id="ollama:pplx-decider-flash"'));
  assert.match(html, /gpt-6-luna/);
  assert.ok(html.includes('data-model-id="global.amazon.ergo-1.0"'));
  assert.match(html, />Amazon Bedrock</);
  assert.doesNotMatch(html, /Amazon Bedrock Runtime/);
  // Retired, deprecated, unlisted and restricted records remain in the JSON for saved sessions.
  for (const id of ['gpt-5-chat-latest', 'gpt-4o', 'claude-sonnet-4-5', 'anthropic/claude-mythos-5.2']) {
    assert.ok(!html.includes(`data-model-id="${id}"`), id);
  }
  assert.match(html, /jev-latest/);
  assert.match(html, /USD per million tokens/);
  assert.match(html, /reviewed_request_capabilities/);
  for (const [id, date] of [['ollama:alfred', '2023-11-17'], ['gpt-6.3-astra', '2026-12-11'],
    ['jev-latest', '2026-09-15'], ['gemini-4-live', '2026-12-02']]) {
    const start = html.indexOf(`data-model-id="${id}"`);
    assert.notEqual(start, -1, `Expected a catalog row for ${id}`);
    const row = html.slice(start, html.indexOf('</tr>', start));
    assert.ok(row.includes(`datetime="${date}"`), `Expected a visible release date for ${id}`);
  }
  assert.ok(!html.includes('data-model-id="ollama:qwen4"'));
  const qwenStart = html.indexOf('data-model-id="qwen4-35b-a3b-ollama-q4_k_m"');
  assert.notEqual(qwenStart, -1);
  const qwenRow = html.slice(qwenStart, html.indexOf('</tr>', qwenStart));
  assert.ok(qwenRow.includes('datetime="2026-12-03"'));
  assert.match(qwenRow, /Reasoning effort · Off, Low, High \(default\), Extra High/);
  assert.match(qwenRow, /<a href="https:\/\/huggingface\.co\/Qwen\/Qwen4-35B-A3B-FP8">FP8 weights/);
  assert.match(qwenRow, /<a href="https:\/\/ollama\.com\/library\/qwen4%3A35b-a3b-nvfp4">35b-a3b-nvfp4<\/a> · 36 GB/);
  assert.ok(html.includes('href="#local"') && html.includes('href="#remote"'));
  assert.ok(html.includes('type="search"'));
  assert.equal(html.match(/name="archive"/g).length, 1);
  const { local_chat } = await (await request('/supported-models.json')).json();
  const archived = local_chat.models.filter(model => model.archived).map(model => model.id);
  assert.ok(archived.length > 0);
  assert.deepEqual([...html.matchAll(/data-model-id="([^"]+)" data-archived/g)].map(match => match[1]).sort(),
    archived.sort());
  // Both locations expose individual models without a creator disclosure step.
  const tables = [...html.matchAll(/<table>(.*?)<\/table>/gs)];
  assert.equal(tables.length, 2);
  for (const [, table] of tables) {
    const rows = [...table.matchAll(/<tr\b([^>]*)>(.*?)<\/tr>/gs)].slice(1);
    assert.ok(rows.length > 1);
    for (const [, attributes, cells] of rows) {
      assert.match(attributes, /data-model-id="[^"]+"/);
      assert.match(attributes, /data-creator="[^"]+"/);
      assert.ok(cells.includes('<summary>'));
      assert.match(cells, /<p class="guidance">[^<]+<\/p>/, attributes);
    }
  }
  assert.match(html, /&quot;cache_read&quot;/);
  const etag = response.headers.get('etag');
  const unchanged = await request('/catalog', { headers: { 'If-None-Match': etag } });
  assert.equal(unchanged.status, 304);
  assert.equal(await unchanged.text(), '');
  const head = await request('/catalog', { method: 'HEAD' });
  assert.equal(head.headers.get('etag'), etag);
  assert.equal(await head.text(), '');
});

test('local catalog separates the RAM reference window from the model limit', async () => {
  const html = await (await request('/catalog')).text();
  const row = (id) => {
    const start = html.indexOf(`data-model-id="${id}"`);
    assert.ok(start >= 0, id);
    return html.slice(start, html.indexOf('</tr>', start));
  };
  // Qwen4 streams part of its weights from disk. Both models support a 1M window.
  assert.match(row('inkling-2-mini-iq4_nl'), /16,384 tokens">19\.5 GiB/);
  assert.match(row('qwen4-35b-a3b-iq3_xxs'), /8,192 tokens">15\.6 GiB/);
  for (const id of ['inkling-2-mini-iq4_nl', 'qwen4-35b-a3b-iq3_xxs']) {
    assert.match(row(id), /<td data-value="1048576">1,048,576<\/td>/);
  }
  assert.doesNotMatch(html, /name="score"|>Score<|benchmark_score|artificialanalysis\.ai/);
});

test('hardware observations belong to the tested weights and appear outside technical JSON', async () => {
  const { local_chat } = await (await request('/supported-models.json')).json();
  const html = await (await request('/catalog')).text();
  const visible = id => {
    const start = html.indexOf(`data-model-id="${id}"`);
    assert.ok(start >= 0, id);
    return html.slice(start, html.indexOf('<pre>', start));
  };
  for (const model of local_chat.models) {
    for (const run of model.hardware_verifications ?? []) {
      assert.match(run.weights_sha256, /^[a-f0-9]{64}$/);
      assert.equal(run.weights_sha256, model.sha256, `Stale measurements for ${model.id}`);
      assert.ok(run.context_tokens > 0 && run.context_tokens <= model.limit.context);
      assert.ok(run.measurements.length);
      for (const result of run.measurements) {
        assert.ok(['standard', 'q8_0'].includes(result.kv_cache));
        assert.ok(0 <= result.minimum_available_gib && result.minimum_available_gib <= result.start_available_gib);
        assert.ok(result.start_available_gib <= run.memory_gb);
      }
    }
  }
  const [summary, details] = visible('qwen4-35b-a3b-iq3_xxs').split('</summary>')
    .map(part => part.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' '));
  assert.match(summary, /Verified on M2 Pro · 32 GB · 3\.38 GiB left/);
  assert.match(details, /2026-12-25 · 32,768-token window/);
  assert.match(details, /Fritz · Standard KV 19\.60 → 3\.38 GiB/);
  assert.match(details, /Hancho · 8-bit KV 20\.02 → 4\.13 GiB/);
  const reference = visible('qwen3-8b-abliterated-v2-q4_k_m');
  assert.match(reference, /7\.84 GiB left in Fritz/);
  assert.doesNotMatch(reference, /Hancho/);
  assert.doesNotMatch(visible('qwen4-35b-a3b-iq1_m'), /Verified on/);
  assert.doesNotMatch(visible('qwen4-35b-a3b-ollama-q4_k_m'), /Verified on/);
});

test('Hugging Face pins remain visible with verification status and weight links', async () => {
  const catalog = await (await request('/supported-models.json')).json();
  const html = await (await request('/catalog')).text();
  const pins = catalog.local_chat.models.filter(model => typeof model.runtime_verified === 'boolean');
  assert.ok(pins.length);
  for (const model of pins) {
    const start = html.indexOf(`data-model-id="${model.id}"`);
    assert.notEqual(start, -1, model.name);
    const row = html.slice(start, html.indexOf('</tr>', start));
    assert.equal(row.includes('>Unverified</span>'), !model.runtime_verified, model.name);
    assert.ok(row.includes(`href="${model.weights_url}"`), model.name);
  }
});

test('catalog distinguishes tool mode, verified tool use and chat verification', async () => {
  const html = await (await request('/catalog')).text();
  const catalog = await (await request('/supported-models.json')).json();
  const rows = new Map([...html.matchAll(/<tr [^>]*data-model-id="([^"]+)"[^>]*data-capabilities="([^"]*)"/g)]
    .map(([, id, tags]) => [id, tags.split(', ')]));
  for (const model of catalog.local_chat.models) {
    const tags = rows.get(model.id);
    if (!tags && ['unlisted', 'deprecated', 'retired', 'unavailable', 'discontinued'].includes(model.status)) continue;
    assert.ok(tags?.includes('Tools'), model.id);
    assert.notEqual(tags.includes('Native tools'), tags.includes('Emulated tools'), model.id);
    const evidence = model.capability_tests ?? {};
    assert.equal(tags.includes('Verified tools'),
      ['tool_selection', 'tool_arguments', 'tool_result'].every(key => evidence[key] === true), model.id);
    assert.equal(tags.includes('Verified chat'), model.runtime_verified === true, model.id);
  }
  assert.ok(rows.get('dolphin3.0-llama3.2-3b-q4_k_m').includes('Emulated tools'));
  assert.ok(rows.get('qwen3-0.6b-q4_k_m').includes('Native tools'));
});

test('local trials show separate chat and decision scores only for evaluated pins', async () => {
  const catalog = await (await request('/supported-models.json')).json();
  const html = await (await request('/catalog')).text();
  const cases = ['handoff', 'revision', 'departure', 'lookup', 'repair'];
  for (const [group, title] of [[catalog.local_chat, 'Chat and file actions'], [catalog.local_decision, 'Reminder intent']]) {
    assert.ok(group.models.some(model => model.local_evaluation));
    for (const model of group.models) {
      const start = html.indexOf(`data-model-id="${model.id}"`);
      if (model.status === 'unavailable') {
        assert.equal(start, -1, model.id);
        continue;
      }
      const row = html.slice(start, html.indexOf('</tr>', start));
      const score = model.local_evaluation;
      assert.equal(row.includes(`href="/local-model-results/#model-${model.id}"`), !!score, model.id);
      if (!score) continue;
      assert.deepEqual(score.passed, cases.filter(name => score.passed.includes(name)), model.id);
      assert.ok(row.includes(`${title} · ${score.passed.length} of 5 passed`), model.id);
    }
  }
});
