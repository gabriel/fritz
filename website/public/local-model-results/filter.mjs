const filters = document.querySelector('.filters');
const search = filters.querySelector('[type=search]');
const perfect = filters.querySelector('[type=checkbox]');
const rows = [...document.querySelectorAll('.chat-results tbody tr')];

function filter() {
  const query = search.value.trim().toLowerCase();
  let visible = 0;
  for (const row of rows) {
    row.hidden = !row.cells[0].textContent.toLowerCase().includes(query)
      || (perfect.checked && row.querySelectorAll('[data-result=Pass]').length !== 5);
    if (!row.hidden) visible++;
  }
  filters.querySelector('output').textContent = visible ? `${visible} of ${rows.length} models` : 'No matching models';
}

filters.hidden = false;
filters.addEventListener('input', filter);
filter();
