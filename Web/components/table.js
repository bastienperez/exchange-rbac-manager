// Data table: sortable and resizable columns, optional column filters, wrap toggle,
// auto-fit, single-row selection, keyboard navigation.
//
// createTable(host, { onSelect(row|null), onOpen(row), onFilter() }) returns
//   setColumns(columns)  columns: [{ key, header, width, align, format, badge, tip, tipSkip }]
//   setRows(rows)        rows already filtered by search and chip
//   visibleRows()        rows after the column filters, in display order
//   selected()           the selected row or null
//   selectBy(key, value) select and scroll to the first matching row
//   setWrap(bool), setFilterRow(bool), autoFit(), focus()
//   setRowClass(fn(row)), position() { index, total }, step(delta)
// A badge function returns a tone (warn, ok, err) or null for plain text.

import { el, clear, text } from './util.js';

export function createTable(host, { onSelect, onOpen, onFilter } = {}) {
  let rowClass = null;
  let emptyText = 'Nothing to show.';
  let columns = [];
  let rows = [];
  let shown = [];
  let sort = { key: null, dir: 1 };
  let filters = {};
  let filterRow = false;
  let selectedRow = null;
  let widths = {};

  const table = el('table', { class: 'grid', role: 'grid' });
  const colgroup = el('colgroup');
  const thead = el('thead');
  const tbody = el('tbody');
  table.append(colgroup, thead, tbody);
  const empty = el('div', { class: 'grid-empty', hidden: true });
  const scroller = el('div', { class: 'grid-scroll' }, table, empty);
  clear(host).append(scroller);

  function cellValue(row, col) {
    return row[col.key];
  }

  function compare(a, b) {
    const col = columns.find((c) => c.key === sort.key);
    if (!col) return 0;
    const va = cellValue(a, col);
    const vb = cellValue(b, col);
    if (typeof va === 'number' && typeof vb === 'number') return (va - vb) * sort.dir;
    return text(va).localeCompare(text(vb), undefined, { sensitivity: 'base', numeric: true }) * sort.dir;
  }

  function renderHead() {
    clear(colgroup);
    clear(thead);
    const tr = el('tr');
    // Columns without a width share what is left, but never shrink below 200 px.
    const fixed = columns.reduce((n, c) => n + (Number(widths[c.key] || c.width) || 0), 0);
    const flexible = columns.filter((c) => !(widths[c.key] || c.width)).length;
    table.style.minWidth = `${fixed + flexible * 200}px`;
    columns.forEach((col, i) => {
      const c = el('col');
      const w = widths[col.key] || col.width;
      if (w) c.style.width = typeof w === 'number' ? w + 'px' : w;
      colgroup.append(c);
      const arrow = sort.key === col.key ? (sort.dir > 0 ? ' ▲' : ' ▼') : '';
      const th = el('th', {
        scope: 'col',
        class: (col.align === 'right' ? 'num ' : '') + (i === 0 ? 'frozen' : ''),
        'aria-sort': sort.key === col.key ? (sort.dir > 0 ? 'ascending' : 'descending') : 'none'
      });
      const btn = el('button', { type: 'button', class: 'th-btn', text: col.header + arrow });
      btn.addEventListener('click', () => {
        sort = sort.key === col.key ? { key: col.key, dir: -sort.dir } : { key: col.key, dir: 1 };
        renderHead();
        renderBody();
      });
      const grip = el('span', { class: 'th-grip', 'aria-hidden': 'true' });
      grip.addEventListener('pointerdown', (e) => startResize(e, col, c, th));
      th.append(btn, grip);
      tr.append(th);
    });
    thead.append(tr);
    if (filterRow) {
      const fr = el('tr', { class: 'filter-row' });
      columns.forEach((col) => {
        const input = el('input', { type: 'text', class: 'col-filter', placeholder: 'contains', 'aria-label': `Filter ${col.header}` });
        input.value = filters[col.key] || '';
        input.addEventListener('input', () => {
          filters[col.key] = input.value;
          renderBody();
          if (onFilter) onFilter();
        });
        fr.append(el('th', {}, input));
      });
      thead.append(fr);
    }
  }

  function startResize(e, col, colEl, th) {
    e.preventDefault();
    const startX = e.clientX;
    const startW = th.getBoundingClientRect().width;
    const move = (ev) => {
      const w = Math.max(60, startW + ev.clientX - startX);
      widths[col.key] = w;
      colEl.style.width = w + 'px';
    };
    const up = () => {
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  }

  function passesFilters(row) {
    for (const [key, f] of Object.entries(filters)) {
      const needle = (f || '').trim().toLowerCase();
      if (!needle) continue;
      if (!text(row[key]).toLowerCase().includes(needle)) return false;
    }
    return true;
  }

  function renderCell(row, col) {
    const value = cellValue(row, col);
    const display = text(value, col.format);
    const cls = [col.align === 'right' ? 'num' : '', value === 0 ? 'zero' : '', col.muted ? 'sec' : '', col.mono ? 'mono' : ''].filter(Boolean).join(' ');
    const td = el('td', { class: cls });
    if (!display) {
      td.append(el('span', { class: 'nil', text: '-' }));
      return td;
    }
    td.title = col.tip && display !== col.tipSkip ? `${display}. ${col.tip}` : display;
    const tone = col.badge ? col.badge(display) : null;
    if (tone) {
      td.append(el('span', { class: 'badge badge-' + tone, text: display }));
    } else {
      td.textContent = display;
    }
    return td;
  }

  function renderBody() {
    shown = rows.filter(passesFilters);
    if (sort.key) shown = [...shown].sort(compare);
    clear(tbody);
    const frag = document.createDocumentFragment();
    shown.forEach((row, i) => {
      const tr = el('tr', {
        tabindex: '-1',
        'data-i': i,
        'aria-selected': row === selectedRow ? 'true' : 'false',
        class: [row.Enabled === false ? 'row-disabled' : '', rowClass ? rowClass(row) : ''].filter(Boolean).join(' ')
      });
      columns.forEach((col) => tr.append(renderCell(row, col)));
      frag.append(tr);
    });
    tbody.append(frag);
    empty.hidden = shown.length > 0;
    empty.textContent = rows.length ? 'No row matches the filters.' : emptyText;
    if (selectedRow && !shown.includes(selectedRow)) select(null);
  }

  function select(row, focus) {
    selectedRow = row;
    for (const tr of tbody.children) {
      const r = shown[Number(tr.dataset.i)];
      tr.setAttribute('aria-selected', r === row ? 'true' : 'false');
      if (r === row) {
        tr.tabIndex = 0;
        if (focus) tr.focus();
        tr.scrollIntoView({ block: 'nearest' });
      } else tr.tabIndex = -1;
    }
    if (onSelect) onSelect(row);
  }

  tbody.addEventListener('click', (e) => {
    const tr = e.target.closest('tr');
    if (!tr) return;
    const row = shown[Number(tr.dataset.i)];
    select(row === selectedRow ? row : row, true);
  });
  tbody.addEventListener('dblclick', (e) => {
    const tr = e.target.closest('tr');
    if (tr && onOpen) onOpen(shown[Number(tr.dataset.i)]);
  });
  table.addEventListener('keydown', (e) => {
    if (e.target.closest('thead')) return;
    const idx = selectedRow ? shown.indexOf(selectedRow) : -1;
    let next = null;
    if (e.key === 'ArrowDown') next = shown[Math.min(shown.length - 1, idx + 1)];
    else if (e.key === 'ArrowUp') next = shown[Math.max(0, idx - 1)];
    else if (e.key === 'Home') next = shown[0];
    else if (e.key === 'End') next = shown[shown.length - 1];
    else if (e.key === 'Enter' && selectedRow && onOpen) { e.preventDefault(); onOpen(selectedRow); return; }
    else if (e.key === 'Escape') { select(null); return; }
    if (next) { e.preventDefault(); select(next, true); }
  });

  return {
    setColumns(cols) {
      columns = cols;
      sort = { key: null, dir: 1 };
      filters = {};
      widths = {};
      renderHead();
    },
    setRows(r) {
      rows = r || [];
      renderBody();
    },
    visibleRows: () => shown,
    setRowClass(fn) { rowClass = fn; },
    setEmptyText(t) { emptyText = t || 'Nothing to show.'; },
    position: () => ({ index: selectedRow ? shown.indexOf(selectedRow) : -1, total: shown.length }),
    step(delta) {
      const i = selectedRow ? shown.indexOf(selectedRow) : -1;
      const next = shown[i + delta];
      if (next) select(next, true);
    },
    selected: () => selectedRow,
    select: (row) => select(row, true),
    selectBy(key, value) {
      const row = shown.find((r) => String(r[key]) === String(value)) || rows.find((r) => String(r[key]) === String(value));
      if (row && !shown.includes(row)) return false;
      if (row) select(row, true);
      return Boolean(row);
    },
    setWrap(on) { table.classList.toggle('nowrap', !on); },
    setFilterRow(on) {
      filterRow = on;
      filters = {};
      renderHead();
      renderBody();
    },
    autoFit() {
      table.classList.add('measuring');
      const ths = [...thead.querySelectorAll('tr:first-child th')];
      const measured = ths.map((th) => Math.ceil(th.getBoundingClientRect().width));
      table.classList.remove('measuring');
      columns.forEach((col, i) => { widths[col.key] = Math.min(520, Math.max(70, measured[i])); });
      renderHead();
    },
    focus() {
      const tr = tbody.querySelector('tr[tabindex="0"]') || tbody.querySelector('tr');
      if (tr) { tr.tabIndex = 0; tr.focus(); }
    }
  };
}
