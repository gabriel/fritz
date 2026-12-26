const theme = document.querySelector('.theme');
const systemDark = matchMedia('(prefers-color-scheme: dark)');
const themeKey = 'fritz.catalog.theme';
let preference;
try {
  preference = localStorage.getItem(themeKey);
} catch { /* Storage is optional in private browsing. */ }

function applyTheme() {
  const mode = preference || (systemDark.matches ? 'dark' : 'light');
  document.documentElement.dataset.theme = mode;
  for (const button of theme.querySelectorAll('button')) {
    button.setAttribute('aria-pressed', String(button.dataset.theme === mode));
  }
}

for (const button of theme.querySelectorAll('button')) {
  button.addEventListener('click', () => {
    preference = button.dataset.theme;
    applyTheme();
    try {
      localStorage.setItem(themeKey, preference);
    } catch { /* Keep the choice for this page. */ }
  });
}
systemDark.addEventListener('change', applyTheme);
applyTheme();
theme.hidden = false;

const navigation = document.querySelector('.catalog-nav');
if (navigation) {
  const links = [...navigation.querySelectorAll('a')];
  const sections = links.map((link) => document.getElementById(link.hash.slice(1)));
  for (const section of sections) enableCatalog(section);
  function showLocation() {
    const active = links.find((link) => link.hash === location.hash) ?? links[0];
    for (const [index, link] of links.entries()) {
      if (link === active) link.setAttribute('aria-current', 'page');
      else link.removeAttribute('aria-current');
      sections[index].hidden = link !== active;
    }
  }
  for (const link of links) {
    link.addEventListener('click', (event) => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      if (location.hash !== link.hash) history.pushState(null, '', link.hash);
      showLocation();
    });
  }
  window.addEventListener('hashchange', showLocation);
  showLocation();
}

function enableCatalog(section) {
  const local = section.id === 'local';
  section.querySelector('h2').classList.add('visually-hidden');
  const form = section.querySelector('form');
  const status = section.querySelector('.catalog-status');
  const clear = form.querySelector('[type="reset"]');
  const more = form.querySelector('.more');
  const extra = form.querySelector('.extra');
  const count = more.querySelector('span');
  more.addEventListener('click', () => {
    extra.hidden = !extra.hidden;
    more.setAttribute('aria-expanded', String(!extra.hidden));
  });
  const groups = form.querySelectorAll('.pills:not(.features)');
  const features = [...form.querySelectorAll('.features button')];
  for (const feature of features) {
    feature.addEventListener('click', () => {
      feature.setAttribute('aria-pressed', String(feature.getAttribute('aria-pressed') !== 'true'));
      applyFilters();
    });
  }
  function selectPill(group, value) {
    group.querySelector('input').value = value;
    for (const button of group.querySelectorAll('button')) {
      button.setAttribute('aria-pressed', String(button.value === value));
    }
  }
  for (const group of groups) {
    group.addEventListener('click', (event) => {
      const button = event.target.closest('button');
      if (!button) return;
      selectPill(group, button.getAttribute('aria-pressed') === 'true' ? '' : button.value);
      applyFilters();
    });
  }
  const table = section.querySelector('table');
  const headings = [...table.tHead.rows[0].cells];
  const mobileSort = document.createElement('select');
  mobileSort.setAttribute('aria-label', 'Sort models');
  for (const [index, heading] of headings.entries()) {
    for (const direction of [1, -1]) {
      mobileSort.add(new Option(`${heading.textContent} ${direction === 1 ? '↑' : '↓'}`, `${index}:${direction}`));
    }
  }
  mobileSort.addEventListener('change', () => sort(...mobileSort.value.split(':').map(Number)));
  form.querySelector('.results').append(mobileSort);
  const collation = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });
  const body = table.tBodies[0];
  const rows = [...body.rows].map((element) => {
    const values = [...element.cells].map((cell, index) => {
      cell.dataset.label = headings[index].textContent;
      if (cell.dataset.value === '') return null;
      return headings[index].dataset.sortType === 'number' ? Number(cell.dataset.value) : cell.dataset.value;
    });
    const { modelId, creator, type, capabilities = '' } = element.dataset;
    const [name, , provider, memory] = values;
    const source = local ? values.at(-1) : provider;
    const searchable = [name, modelId, creator, source, type, capabilities,
      ...Array.from(element.querySelectorAll('.guidance, .hardware-summary, .hardware-results'), node => node.textContent),
      element.hasAttribute('data-abliterated') ? 'abliterated' : ''].join(' ').toLowerCase();
    return { element, values, creator, type, source, memory, searchable, capabilities: capabilities.split(', ') };
  });

  // Keep the full data set available for filtering and sorting. Only mount
  // the next batch when the last rendered row approaches the viewport.
  const batchSize = 50;
  let results = [];
  const observer = new IntersectionObserver((entries) => {
    if (entries.some((entry) => entry.isIntersecting && entry.target === body.lastElementChild)) appendBatch();
  }, { rootMargin: '500px 0px' });

  function appendBatch() {
    observer.disconnect();
    const start = body.rows.length;
    body.append(...results.slice(start, start + batchSize).map((row) => row.element));
    if (body.rows.length < results.length) observer.observe(body.lastElementChild);
  }

  let sortColumn;
  function sort(index, direction) {
    if (sortColumn !== undefined) headings[sortColumn].removeAttribute('aria-sort');
    sortColumn = index;
    // Clearing filters should retain the current order on mobile too.
    mobileSort.value = `${index}:${direction}`;
    for (const option of mobileSort.options) option.defaultSelected = option.selected;
    headings[index].setAttribute('aria-sort', direction > 0 ? 'ascending' : 'descending');
    rows.sort((a, b) => {
      const left = a.values[index];
      const right = b.values[index];
      if (left === null || right === null) {
        if (left !== right) return left === null ? 1 : -1;
      } else {
        const order = typeof left === 'number' ? left - right : collation.compare(left, right);
        if (order) return direction * order;
      }
      return collation.compare(a.values[0], b.values[0]);
    });
    applyFilters();
  }

  function applyFilters() {
    const filters = Object.fromEntries(new FormData(form));
    const query = filters.query.toLowerCase().trim();
    const active = [...extra.querySelectorAll('input, select')].filter((control) => filters[control.name]);
    count.hidden = !active.length;
    count.textContent = active.length;
    const required = features.filter(button => button.getAttribute('aria-pressed') === 'true').map(button => button.value);
    clear.hidden = !required.length && !Object.values(filters).some(Boolean);
    results = rows.filter((row) => row.searchable.includes(query)
      && row.element.hasAttribute('data-archived') === Boolean(filters.archive)
      && required.every(tag => row.capabilities.includes(tag))
      && (!filters.creator || filters.creator === row.creator)
      && (!filters.type || filters.type === row.type)
      && (!filters.capability || row.capabilities.includes(filters.capability))
      && (!filters.source || filters.source === row.source)
      && (!filters.provider || filters.provider === row.source)
      && (!filters.memory || (row.memory !== null && row.memory <= Number(filters.memory)))
      && (!filters.hardware || !row.element.hasAttribute('data-metal'))
      && (!filters.abliterated || row.element.hasAttribute('data-abliterated')));
    body.replaceChildren();
    appendBatch();
    const matches = results.length;
    status.classList.toggle('empty', !matches);
    status.textContent = matches ? `${matches} ${matches === 1 ? 'model' : 'models'}` : 'No models match your filters.';
    table.parentElement.hidden = matches === 0;
  }

  for (const [index, heading] of headings.entries()) {
    const button = heading.querySelector('button');
    button.disabled = false;
    button.addEventListener('click', () => sort(index, heading.getAttribute('aria-sort') === 'ascending' ? -1 : 1));
  }
  sort(1, -1); // Released, newest first.
  form.addEventListener('submit', (event) => event.preventDefault());
  form.addEventListener('input', (event) => {
    if (event.target !== mobileSort) applyFilters();
  });
  // The reset event fires before the browser restores the controls.
  form.addEventListener('reset', () => requestAnimationFrame(() => {
    for (const group of groups) selectPill(group, '');
    for (const feature of features) feature.setAttribute('aria-pressed', 'false');
    applyFilters();
    form.elements.query.focus();
  }));
  form.hidden = false;
}
