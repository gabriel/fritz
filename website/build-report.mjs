// Render the reviewed report at deploy time. No client-side Markdown or data fetches.
import { copyFileSync, readFileSync, writeFileSync } from 'node:fs';
import { Marked, Renderer } from 'marked';

const source = new URL('../evals/results/', import.meta.url);
const output = new URL('public/local-model-results/', import.meta.url);
const report = '2026-12-14-local-models.md';
const github = 'https://github.com/gabriel/fritz/blob/main/evals/results/';
const downloads = ['2026-12-14-local-models.csv', '2026-12-14-local-rechecks.csv'];

class ReportRenderer extends Renderer {
  heading(token) {
    this.section = token.text.toLowerCase().replace(/[^a-z0-9]+/g, '-');
    return `<h${token.depth} id="${this.section}">${this.parser.parseInline(token.tokens)}</h${token.depth}>\n`;
  }

  link(token) {
    const { href } = token;
    if (href.startsWith('#')) return super.link(token);
    return super.link({ ...token, href: downloads.includes(href) ? './' + href : new URL(href, github).href });
  }

  table({ header, rows }) {
    const chat = this.section === 'chat-results';
    const cases = this.section === 'what-the-five-tasks-test';
    const inline = cell => this.parser.parseInline(cell.tokens);
    const controls = chat ? `<div class="filters" hidden>
      <input type="search" aria-label="Find a chat model" placeholder="Find a chat model">
      <label><input type="checkbox"> Passed all five</label>
      <output aria-live="polite"></output>
    </div>` : '';
    const body = rows.map(([first, ...rest]) => {
      const id = first.tokens.find(t => t.type === 'codespan')?.text;
      if (!cases && !/^[a-z0-9._-]+$/.test(id ?? '')) throw new Error('Missing catalog ID in ' + first.text);
      const anchor = id ? ` id="model-${id}"` : '';
      const cells = rest.map(cell => {
        const label = chat && ({ '✓': 'Pass', '×': 'Miss', E: 'Error' })[cell.text];
        return label ? `<td data-result="${label}"><span aria-hidden="true">${cell.text}</span><span class="visually-hidden">${label}</span></td>`
          : `<td>${inline(cell)}</td>`;
      });
      return `<tr${anchor}><th scope="row">${inline(first)}</th>${cells.join('')}</tr>`;
    });
    if (cases) {
      this.chart = rows.map(([name, , , pass, miss, error]) => {
        const total = Number(pass.text) + Number(miss.text) + Number(error.text);
        return `<li>${inline(name)}<progress aria-label="${inline(name)} passes" max="${total}" value="${pass.text}"></progress>
          <strong>${pass.text} / ${total}</strong></li>`;
      }).join('');
    }
    return `${controls}<div class="scroll ${this.section}" role="region" aria-labelledby="${this.section}" tabindex="0">
      <table><thead><tr>${header.map(cell => `<th scope="col">${inline(cell)}</th>`).join('')}</tr></thead>
      <tbody>${body.join('\n')}</tbody></table></div>`;
  }
}

export function renderReport() {
  const renderer = new ReportRenderer();
  const markdown = readFileSync(new URL(report, source), 'utf8');
  const [intro, ...sections] = markdown.split(/^## /m);
  const parser = new Marked().setOptions({ renderer });
  const lead = parser.parse(intro);
  const article = parser.parse(sections.map(s => '## ' + s).join(''));
  return `<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Local model test results · Fritz</title>
<meta name="description" content="Compare 152 local chat models and four decision models on five everyday tasks in Fritz on a 32 GiB Mac. Explore results, timings and the exact prompts.">
<link rel="canonical" href="https://getfritz.app/local-model-results/">
<link rel="icon" href="/favicon.svg"><link rel="stylesheet" href="/styles.css">
<link rel="stylesheet" href="./report.css"><script src="./filter.mjs" type="module"></script>
</head><body>
<header class="nav"><div class="nav-inner">
<a class="wordmark" href="/" aria-label="Fritz home"><span class="raven raven--mark" aria-hidden="true"></span>fritz</a>
<a href="/catalog#local">Model catalog</a>
<a class="github" href="https://github.com/gabriel/fritz"><svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0a8 8 0 0 0-2.53 15.59c.4.07.55-.17.55-.38v-1.49c-2.23.48-2.7-.95-2.7-.95-.36-.92-.89-1.17-.89-1.17-.73-.5.05-.49.05-.49.81.06 1.23.83 1.23.83.72 1.23 1.88.87 2.34.67.07-.52.28-.88.51-1.08-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82a7.6 7.6 0 0 1 4 0c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48v2.2c0 .21.15.46.55.38A8 8 0 0 0 8 0Z"/></svg><span>GitHub</span></a>
</div></header>
<main>
<div class="report-lead">
<div><p class="date">Local model tests · December 14–15, 2026</p>${lead}</div>
<figure><figcaption>Chat models passing each task</figcaption><ul>${renderer.chart}</ul>
<a href="#chat-results">Compare chat models ↓</a>
<a href="#reminder-intent">Decision results ↓</a></figure>
</div>
${article}
<footer><a href="${github + report}">Read on GitHub ↗</a> · <a href="/catalog#local">Browse the model catalog</a></footer>
</main></body></html>\n`;
}

if (import.meta.main) {
  writeFileSync(new URL('index.html', output), renderReport());
  for (const file of downloads) copyFileSync(new URL(file, source), new URL(file, output));
}
