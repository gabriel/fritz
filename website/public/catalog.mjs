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
  const table = section.querySelector('table');
  const headings = [...table.tHead.rows[0].cells];
  const collation = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });
  const body = table.tBodies[0];
  const rows = [...body.rows].map((element) => {
    const values = [...element.cells].map((cell, index) => {
      if (cell.dataset.value === '') return null;
      return headings[index].dataset.sortType === 'number' ? Number(cell.dataset.value) : cell.dataset.value;
    });
    const { modelId, creator, type, capabilities = '' } = element.dataset;
    const [name, , provider, memory, score] = values;
    const source = local ? values.at(-1) : provider;
    const searchable = [name, modelId, creator, source, type, capabilities,
      element.hasAttribute('data-abliterated') ? 'abliterated' : ''].join(' ').toLowerCase();
    return { element, values, creator, type, source, memory, score, searchable, capabilities: capabilities.split(', ') };
  });

  let sortColumn;
  function sort(index, direction) {
    if (sortColumn !== undefined) headings[sortColumn].removeAttribute('aria-sort');
    sortColumn = index;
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
    body.append(...rows.map((row) => row.element));
  }

  function applyFilters() {
    const filters = Object.fromEntries(new FormData(form));
    const query = filters.query.toLowerCase().trim();
    let matches = 0;
    for (const row of rows) {
      const visible = row.searchable.includes(query)
        && (!filters.creator || filters.creator === row.creator)
        && (!filters.type || filters.type === row.type)
        && (!filters.capability || row.capabilities.includes(filters.capability))
        && (!filters.source || filters.source === row.source)
        && (!filters.provider || filters.provider === row.source)
        && (!filters.memory || (row.memory !== null && row.memory <= Number(filters.memory)))
        && (!filters.hardware || !row.element.hasAttribute('data-metal'))
        && (!filters.abliterated || row.element.hasAttribute('data-abliterated'))
        && (!local || matchesScore(row.score, filters.score));
      row.element.hidden = !visible;
      if (visible) matches++;
    }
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
  form.addEventListener('input', applyFilters);
  // The reset event fires before the browser restores the controls.
  form.addEventListener('reset', () => requestAnimationFrame(applyFilters));
  form.hidden = false;
  status.hidden = false;
  applyFilters();
}

function matchesScore(score, filter) {
  switch (filter) {
    case '': return true;
    case 'scored': return score !== null;
    case 'unscored': return score === null;
    default: return score !== null && score >= Number(filter);
  }
}
