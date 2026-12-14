// Exchange RBAC Manager web UI. Plain ES modules, no build step.

import * as api from './api.js';
import { el, clear, text, debounce, stamp, safeFilePart } from './components/util.js';
import { createTable } from './components/table.js';
import { createDetails } from './components/details.js';
import { createLog, createStatus } from './components/log.js';
import { showPreview, confirmBox, infoBox, openModal } from './components/modal.js';
import { download, downloadCsv } from './components/export.js';
import * as forms from './components/forms.js';
import { createVisualizer } from './visualizer.js';
import { VIEWS, NAV_GROUPS, VIZ_PICK_COLUMNS, scopeTypeLabel, assigneeName, assigneeTypeLabel, isDelegating, writeScopeOf, hasCustomScope } from './views.js';

const $ = (id) => document.getElementById(id);

const state = {
  view: null,
  conn: { connected: false, demo: false },
  data: {},          // view key -> rows
  chip: {},          // view key -> chip key
  search: {},        // view key -> search text
  lookup: {},        // lookup view key -> last value
  cache: {},         // assignments, roles, scopes
  viz: null,         // { kind, name }
  loading: 0,
  readAt: {}         // view key -> Date of the last read
};

let table, details, log, status, viz;

const icon = (name) => el('i', { class: `fa-solid fa-${name}`, 'aria-hidden': 'true' });
const q = (v) => `'${String(v ?? '').replace(/'/g, "''")}'`;

/* ---------------------------------------------------------------- helpers */

function setLoading(on, msg) {
  state.loading = Math.max(0, state.loading + (on ? 1 : -1));
  $('loading').hidden = state.loading === 0;
  if (on && msg) $('loading-msg').textContent = msg;
}

async function withLoading(msg, fn) {
  setLoading(true, msg);
  try { return await fn(); } finally { setLoading(false); }
}

function reportError(prefix, e) {
  const msg = e && e.message ? e.message : String(e);
  status.set('error', `${prefix}: ${msg}${e && e.detail ? ` (${e.detail})` : ''}`);
}

async function getCached(key, path, query) {
  if (!state.cache[key]) state.cache[key] = await api.get(path, query);
  return state.cache[key];
}

function invalidate(...keys) {
  for (const k of keys) { delete state.cache[k]; delete state.data[k]; }
}

/* ---------------------------------------------------------------- connection */

function renderConnection() {
  const c = state.conn;
  $('session').classList.toggle('on', Boolean(c.connected));
  $('conn-org').textContent = c.connected ? (c.organization || c.tenant || 'Exchange Online') : 'Not connected';
  const org = $('conn-org').textContent;
  const sub = c.connected ? (c.account || (c.organization ? '' : c.tenant) || '') : 'Connect to read the RBAC data.';
  // Shown once: the second line repeats nothing when the account is also the heading.
  $('conn-tenant').textContent = sub === org ? '' : sub;
  $('conn-tenant').hidden = !$('conn-tenant').textContent;
  $('conn-state').classList.toggle('off', !c.connected);
  $('conn-demo').hidden = !c.demo;
  $('btn-connect').hidden = Boolean(c.connected);
  $('btn-disconnect').hidden = !c.connected;
  $('opt-wam-row').hidden = Boolean(c.connected);
  $('opt-device-row').hidden = Boolean(c.connected) || c.platform === 'windows';
  $('session').title = c.exoVersion ? `ExchangeOnlineManagement ${c.exoVersion}` : (c.demo ? 'Demo session with contoso.com data' : '');
  $('mod-version').textContent = c.moduleVersion ? `v${c.moduleVersion}` : '';
  $('demo-banner').hidden = !c.demo;
  if (table) table.setEmptyText(c.connected ? 'Nothing to show.' : 'Not connected. Use Connect at the top right.');
}

async function connect() {
  const body = { disableWam: !$('opt-wam').checked, device: $('opt-device').checked };
  status.set('info', body.device ? 'Connecting. Follow the device code instructions in the PowerShell console.' : 'Connecting to Exchange Online. Finish the sign-in in the browser window that opens.');
  try {
    state.conn = await withLoading('Connecting to Exchange Online', () => api.post('/api/connect', body));
    state.cache = {};
    state.data = {};
    renderConnection();
    status.set('ok', `Connected to ${state.conn.tenant}.`);
    loadView(true);
  } catch (e) {
    reportError('Connect failed', e);
    if (state.conn.platform !== 'windows' && !body.device) status.set('warn', 'On macOS or Linux, tick "Device code sign-in" and try again if the browser sign-in does not finish.');
  }
}

async function disconnect() {
  try {
    state.conn = await api.post('/api/disconnect');
    state.cache = {};
    state.data = {};
    state.viz = null;
    renderConnection();
    status.set('info', 'Disconnected. Caches cleared.');
    loadView(true);
  } catch (e) { reportError('Disconnect failed', e); }
}

/* ---------------------------------------------------------------- navigation */

function renderNav() {
  const nav = $('nav');
  clear(nav);
  for (const g of NAV_GROUPS) {
    nav.append(el('div', { class: 'nav-group', text: g.label }));
    for (const key of g.views) {
      const b = el('button', { type: 'button', class: 'nav-item', 'data-view': key }, icon(VIEWS[key].icon), el('span', { text: VIEWS[key].nav }), el('span', { class: 'nav-n' }));
      b.addEventListener('click', () => switchView(key));
      nav.append(b);
    }
  }
  nav.addEventListener('keydown', (e) => {
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    const items = [...nav.querySelectorAll('.nav-item')];
    const i = items.indexOf(document.activeElement);
    if (i < 0) return;
    e.preventDefault();
    items[(i + (e.key === 'ArrowDown' ? 1 : items.length - 1)) % items.length].focus();
  });
}

function switchView(key, opts = {}) {
  if (state.view && state.view !== key) state.search[state.view] = $('search').value;
  state.view = key;
  const v = VIEWS[key];
  for (const b of document.querySelectorAll('.nav-item')) {
    const on = b.dataset.view === key;
    b.classList.toggle('active', on);
    if (on) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
  }
  $('crumbs').textContent = v.crumbs;
  $('view-title').textContent = v.title;
  $('view-desc').textContent = v.desc;
  $('view-info').title = v.desc;
  $('view-note').textContent = v.note || '';
  details.hide();
  hideSuggest();
  closeMenus();
  const isViz = key === 'Visualizer';
  $('grid-host').hidden = isViz;
  $('viz-host').hidden = !isViz;
  $('search-wrap').hidden = isViz;
  $('tabsrow').hidden = isViz;
  setFilterRow(false);
  const search = $('search');
  search.value = v.lookup ? (opts.lookup ?? state.lookup[key] ?? '') : (opts.search ?? state.search[key] ?? '');
  search.placeholder = v.placeholder || 'Search (/)';
  if (!isViz) {
    table.setColumns(v.columns);
    table.setRowClass(v.custom ? (r) => (v.custom(r) ? 'is-custom' : v.synced && v.synced(r) ? 'is-synced' : '') : null);
    table.setRowTags(v.tags || null);
  }
  renderReadAt();
  renderChips();
  renderTools();
  renderNavCount();
  if (isViz) { $('status-count').textContent = ''; return enterVisualizer(opts); }
  if (v.lookup && opts.lookup) return runLookup(opts.lookup);
  loadView(false).then(() => {
    if (opts.select) {
      const ok = table.selectBy('Name', opts.select);
      if (!ok) status.set('warn', `"${opts.select}" is not in the current list. Clear the filters and try again.`);
    }
  });
}

function chipContext() {
  return { assignedRoles: new Set((state.cache.assignments || []).map((a) => a.Role)) };
}

/** Quick filters as tabs, each with the number of rows it keeps. */
function renderChips() {
  const view = state.view;
  const v = VIEWS[view];
  const host = $('chips');
  clear(host);
  if (!v.chips) return;
  if (!state.chip[view]) state.chip[view] = v.chips[0][0];
  const rows = state.data[view];
  // Unassigned needs the assignments: fetch them once in the background so the tab gets its count.
  if (view === 'Roles' && rows && !state.cache.assignments && state.conn.connected && !state.loadingAssignments) {
    state.loadingAssignments = true;
    LOADERS.Assignments()
      .then(() => { if (state.view === 'Roles') renderChips(); })
      .catch(() => { })
      .finally(() => { state.loadingAssignments = false; });
  }
  const ctx = chipContext();
  for (const [key, label] of v.chips) {
    const on = state.chip[view] === key;
    let n = '';
    if (rows && v.chipReloads) n = on ? rows.length : '';
    else if (rows && !(key === 'unassigned' && !state.cache.assignments)) n = v.chipMatch ? rows.filter((r) => v.chipMatch(r, key, ctx)).length : rows.length;
    // A tab that can only be empty (Disabled with nothing disabled) is noise: hide it unless selected.
    if (n === 0 && !on && (v.chipHideEmpty || []).includes(key)) continue;
    const b = el('button', { type: 'button', role: 'tab', class: 'tab', 'aria-selected': String(on), 'data-chip': key }, label, n === '' ? null : el('span', { class: 'tnum', text: String(n) }));
    b.addEventListener('click', async () => {
      state.chip[view] = key;
      renderChips();
      if (v.chipReloads) await loadView(true); else await applyFilters();
      renderChips();
    });
    host.append(b);
  }
}

function renderNavCount() {
  for (const b of document.querySelectorAll('.nav-item')) {
    const rows = state.data[b.dataset.view];
    const on = b.dataset.view === state.view;
    b.querySelector('.nav-n').textContent = on && rows && !VIEWS[b.dataset.view].lookup ? `(${rows.length})` : '';
  }
}

function renderReadAt() {
  const at = state.readAt[state.view];
  const node = $('read-at');
  node.hidden = !at || state.view === 'Visualizer';
  if (!at) return;
  const time = at.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
  const today = at.toDateString() === new Date().toDateString();
  node.textContent = today ? `Read today at ${time}` : `Read ${at.toLocaleDateString('en-US', { month: 'short', day: 'numeric' })} at ${time}`;
}

/* ---------------------------------------------------------------- data */

const LOADERS = {
  RoleGroups: () => api.get('/api/rolegroups'),
  Roles: async () => { const r = await api.get('/api/roles'); state.cache.roles = r; return r; },
  Assignments: async () => { const r = await api.get('/api/assignments'); state.cache.assignments = r; return r; },
  Applications: () => api.get('/api/applications'),
  UserRights: async () => { const r = await api.get('/api/permissions', state.permRefresh ? { refresh: '1' } : {}); state.permRefresh = false; state.cache.permissions = r; return r; },
  Scopes: async () => { const r = await api.get('/api/scopes'); state.cache.scopes = r; return r; },
  MyCmdlets: async () => (await api.get('/api/session-cmdlets')).map((c) => ({ ...c, Parameters: Array.isArray(c.Parameters) ? c.Parameters.join(' | ') : c.Parameters })),
  Drift: () => api.get('/api/baseline/compare'),
  Audit: () => api.get('/api/audit', { days: state.chip.Audit || '7' })
};
const LOAD_MSG = {
  RoleGroups: 'Loading role groups', UserRights: 'Reading who holds which role', Roles: 'Loading roles', Assignments: 'Loading role assignments', Applications: 'Loading application assignments',
  Scopes: 'Loading management scopes', MyCmdlets: 'Reading the session cmdlets', Drift: 'Comparing with the built-in reference', Audit: 'Searching the admin audit log'
};

/**
 * Assignment and holder counts on the Roles and Role assignments rows, from the
 * cached assignments and permissions. Both are read once in the background.
 */
function enrichCounts() {
  const asg = state.cache.assignments;
  const perms = state.cache.permissions;
  const holdersBy = (key) => {
    const m = new Map();
    for (const p of perms || []) {
      const k = p[key];
      if (!m.has(k)) m.set(k, new Set());
      m.get(k).add(`${p.Type}|${p.Identity || p.Who}`);
    }
    return m;
  };
  if (state.data.Roles) {
    const n = new Map();
    for (const a of asg || []) n.set(a.Role, (n.get(a.Role) || 0) + 1);
    const h = perms ? holdersBy('Role') : null;
    for (const r of state.data.Roles) {
      if (asg) r.AssignmentCount = n.get(r.Name) || 0;
      if (h) r.Holders = (h.get(r.Name) || new Set()).size;
    }
  }
  if (state.data.Assignments && perms) {
    const h = holdersBy('Assignment');
    for (const r of state.data.Assignments) r.Holders = (h.get(r.Name) || new Set()).size;
  }
}

/** Read what the counts need, once, then redraw the list if it is still on screen. */
function loadCounts() {
  const view = state.view;
  if (!['Roles', 'Assignments'].includes(view) || !state.conn.connected || state.loadingCounts) return;
  const need = [];
  if (view === 'Roles' && !state.cache.assignments) need.push(LOADERS.Assignments());
  if (!state.cache.permissions) {
    const q = state.permRefresh ? { refresh: '1' } : {};
    state.permRefresh = false;
    need.push(api.get('/api/permissions', q).then((r) => { state.cache.permissions = r; }));
  }
  enrichCounts();
  if (!need.length) return;
  state.loadingCounts = true;
  Promise.allSettled(need).then(() => {
    state.loadingCounts = false;
    enrichCounts();
    if (state.view === view) { applyFilters(); renderChips(); }
  });
}

async function loadView(force) {
  const key = state.view;
  const v = VIEWS[key];
  if (key === 'Visualizer') return;
  if (v.lookup) { applyFilters(); return; }
  if (!state.conn.connected) {
    // Show an empty table but cache nothing: an empty list kept here would stick after Connect.
    delete state.data[key];
    table.setRows([]);
    updateCount();
    status.set('warn', 'Not connected. Connect to Exchange Online to load data.');
    return;
  }
  if (!force && state.data[key]) { enrichCounts(); await applyFilters(); renderChips(); renderNavCount(); loadCounts(); status.set('info', `${v.title}: ${state.data[key].length} items (cached). Refresh to read again.`); return; }
  try {
    if (force && key === 'UserRights') state.permRefresh = true;
    const rows = await withLoading(LOAD_MSG[key], LOADERS[key]);
    if (state.view !== key) { state.data[key] = rows; return; }
    state.data[key] = rows;
    state.readAt[key] = new Date();
    renderReadAt();
    if (force && key !== 'UserRights') { state.cache.permissions = null; state.permRefresh = true; }
    enrichCounts();
    await applyFilters();
    renderChips();
    renderNavCount();
    loadCounts();
    if (key === 'Drift') status.set(rows.length ? 'warn' : 'ok', rows.length ? `${rows.length} difference(s) against the built-in reference.` : 'No drift against the built-in reference.');
    else if (key === 'Applications') status.set('ok', `${rows.length} application assignment(s), ${rows.filter((r) => r.Reach === 'Whole organization').length} apply to the whole organization.`);
    else status.set('ok', `${v.title}: ${rows.length} loaded.`);
  } catch (e) {
    state.data[key] = [];
    applyFilters();
    reportError(`Could not load ${v.title}`, e);
  }
}

async function applyFilters() {
  const key = state.view;
  const v = VIEWS[key];
  const rows = state.data[key] || [];
  const q = v.lookup ? '' : $('search').value.trim().toLowerCase();
  const chip = state.chip[key] || 'all';
  const ctx = {};
  if (key === 'Roles' && chip === 'unassigned') {
    if (!state.cache.assignments && state.conn.connected) {
      try { await withLoading('Loading role assignments', LOADERS.Assignments); } catch (e) { reportError('Could not load assignments', e); }
    }
    ctx.assignedRoles = chipContext().assignedRoles;
  }
  const out = rows.filter((r) => {
    if (q && !Object.entries(r).some(([k, val]) => !k.startsWith('_') && text(val).toLowerCase().includes(q))) return false;
    if (v.chipMatch && !v.chipReloads && !v.chipMatch(r, chip, ctx)) return false;
    return true;
  });
  if (v.order) out.sort(v.order);
  table.setRows(out);
  updateCount();
}

function updateCount() {
  const total = (state.data[state.view] || []).length;
  const shown = table.visibleRows().length;
  status.count(null);
  $('status-count').textContent = `${shown} of ${total}`;
}

/* ---------------------------------------------------------------- lookups */

async function runLookup(value) {
  const key = state.view;
  const v = VIEWS[key];
  value = (value ?? $('search').value).trim();
  $('search').value = value;
  hideSuggest();
  if (!value) { status.set('warn', v.lookup === 'user' ? 'Type a user (UPN or alias).' : 'Type a cmdlet name.'); return; }
  if (!state.conn.connected) { status.set('warn', 'Not connected. Connect to Exchange Online first.'); return; }
  state.lookup[key] = value;
  try {
    const rows = await withLoading(v.lookup === 'user' ? `Resolving rights of ${value}` : `Looking up ${value}`,
      () => (v.lookup === 'user' ? api.get('/api/users/rights', { user: value }) : api.get('/api/commands/roles', { cmdlet: value })));
    state.data[key] = rows;
    state.readAt[key] = new Date();
    renderReadAt();
    applyFilters();
    status.set(rows.length ? 'ok' : 'warn', rows.length ? `${rows.length} result(s) for ${value}.` : `No result for ${value}.`);
  } catch (e) {
    state.data[key] = [];
    applyFilters();
    reportError('Lookup failed', e);
  }
}

let suggestIdx = -1;
function hideSuggest() { $('suggest').hidden = true; suggestIdx = -1; }
const fetchSuggest = debounce(async () => {
  if (state.view !== 'Commands') return;
  const q = $('search').value.trim();
  if (q.length < 2) return hideSuggest();
  let names = [];
  try { names = await api.get('/api/commands/suggest', { q }); } catch { names = []; }
  const ul = $('suggest');
  clear(ul);
  suggestIdx = -1;
  names.forEach((n, i) => {
    const li = el('li', { role: 'option', id: `sg-${i}`, text: n });
    li.addEventListener('mousedown', (e) => { e.preventDefault(); runLookup(n); });
    ul.append(li);
  });
  ul.hidden = names.length === 0;
}, 120);

function moveSuggest(delta) {
  const items = [...$('suggest').children];
  if ($('suggest').hidden || !items.length) return false;
  suggestIdx = (suggestIdx + delta + items.length) % items.length;
  items.forEach((li, i) => li.setAttribute('aria-selected', String(i === suggestIdx)));
  $('search').setAttribute('aria-activedescendant', `sg-${suggestIdx}`);
  return true;
}

/* ---------------------------------------------------------------- toolbar and actions */

function button(label, onClick, kind, title, ic) {
  const b = el('button', { type: 'button', class: 'btn' + (kind ? ' ' + kind : ''), title }, ic ? icon(ic) : null, label);
  b.addEventListener('click', onClick);
  return b;
}

function exportCsv() {
  const rows = table.visibleRows();
  if (!rows.length) { status.set('warn', 'Nothing to export.'); return; }
  const name = `rbac-${state.view}-${stamp()}.csv`;
  downloadCsv(rows, name);
  status.set('ok', `Exported ${rows.length} row(s) to ${name}.`);
}

function refreshView() {
  if (state.view === 'Visualizer') { if (state.viz) drawViz(); return; }
  if (VIEWS[state.view].lookup) { runLookup(); return; }
  if (state.view === 'Assignments') invalidate('assignments');
  loadView(true);
}

/** Head actions (Refresh, the primary New button), toolbar tools and the Export menu. */
function renderTools() {
  const tools = clear($('tools'));
  const head = clear($('head-actions'));
  const key = state.view;
  const refresh = el('button', { type: 'button', class: 'btn', id: 'btn-refresh', title: 'Read the data again (R)' }, 'Refresh', el('kbd', { text: 'R' }));
  refresh.addEventListener('click', refreshView);
  const NEW = {
    RoleGroups: ['New role group', newRoleGroup], Roles: ['New role', () => newRole(null)],
    Assignments: ['New assignment', () => newAssignment()], Scopes: ['New scope', newScope]
  };
  if (key !== 'Visualizer') head.append(refresh);
  if (NEW[key]) head.append(button(NEW[key][0], NEW[key][1], 'primary', null, 'plus'));
  if (VIEWS[key].lookup) tools.append(button('Look up', () => runLookup(), 'primary', 'Run the lookup (Enter)'));
  if (key === 'Visualizer') renderVizTools(tools);
  const menu = clear($('export-menu'));
  const item = el('button', { type: 'button', role: 'menuitem', class: 'menu-item' }, icon('file-csv'), 'Export the shown rows to CSV');
  item.addEventListener('click', () => { closeMenus(); exportCsv(); });
  menu.append(item);
}

function closeMenus() {
  for (const m of document.querySelectorAll('.menu')) m.hidden = true;
  for (const b of document.querySelectorAll('[aria-haspopup="true"]')) b.setAttribute('aria-expanded', 'false');
}

function toggleMenu(btn, menu) {
  const open = menu.hidden;
  closeMenus();
  menu.hidden = !open;
  btn.setAttribute('aria-expanded', String(open));
  if (open) { const first = menu.querySelector('.menu-item'); if (first) first.focus(); }
}

function setFilterRow(on) {
  $('tg-filter').setAttribute('aria-pressed', String(on));
  $('tg-filter-menu').setAttribute('aria-checked', String(on));
  table.setFilterRow(on);
}

/* ---------------------------------------------------------------- details */

function rowTitle(row) {
  return row.Name || row.Cmdlet || row.User || row.RoleName || row.Application || row.Object || '';
}

function openAudit(name) {
  state.search.Audit = name;
  switchView('Audit', { search: name });
}

/** Drawer head buttons for the selected row: actions beside the command, links beside the title. */
function rowButtons(row) {
  const key = state.view;
  const actions = [];
  const links = [];
  const vizLink = (fn) => links.push({ label: 'Visualizer', icon: 'diagram-project', onClick: fn });
  const auditLink = (name) => links.push({ label: 'Audit log', icon: 'clock-rotate-left', onClick: () => openAudit(name) });
  const edit = (fn) => actions.push({ label: 'Edit', icon: 'pen', onClick: fn });
  const del = (kind, path, reload) => actions.push({ label: 'Delete', icon: 'trash', danger: true, onClick: () => deleteObject(kind, path, row.Name, reload) });
  switch (key) {
    case 'RoleGroups':
      vizLink(() => openViz('RoleGroup', row.Name)); auditLink(row.Name);
      edit(() => editRoleGroup(row));
      actions.push({ label: 'Copy group', icon: 'copy', onClick: () => copyRoleGroup(row) });
      del('role group', '/api/rolegroups', ['RoleGroups']);
      break;
    case 'Roles':
      vizLink(() => openViz('Role', row.Name)); auditLink(row.Name);
      edit(() => editRole(row));
      actions.push({ label: 'Copy role', icon: 'copy', onClick: () => newRole(row, true) });
      del('role', '/api/roles', ['Roles']);
      break;
    case 'Assignments':
      vizLink(() => openViz('Assignment', row.Name)); auditLink(row.Name);
      if (row.RoleAssigneeType === 'ServicePrincipal') links.push({ label: 'All roles of this app', icon: 'diagram-project', onClick: () => openViz('Application', row.RoleAssignee) });
      edit(() => editAssignment(row));
      del('role assignment', '/api/assignments', ['Assignments', 'assignments']);
      break;
    case 'Scopes':
      // Members sits with the read-only links so every button fits on one line.
      links.push({ label: 'Members', icon: 'users-viewfinder', onClick: () => previewScope(row.Name) });
      vizLink(() => visualizeRelated('Scope', row.Name)); auditLink(row.Name);
      edit(() => editScope(row));
      del('scope', '/api/scopes', ['Scopes']);
      break;
    case 'Applications':
      if (row.Name) vizLink(() => openViz('Assignment', row.Name));
      if (row.AppName || row.Application) links.push({ label: 'All roles of this app', icon: 'diagram-project', onClick: () => openViz('Application', row.AppName || row.Application) });
      break;
    case 'UserRights':
      if (row.Assignment) vizLink(() => openViz('Assignment', row.Assignment));
      if (row.Type === 'App') links.push({ label: 'All roles of this app', icon: 'diagram-project', onClick: () => openViz('Application', row.Who) });
      if (row.RoleGroup) links.push({ label: 'Open role group', icon: 'users', onClick: () => switchView('RoleGroups', { select: row.RoleGroup }) });
      break;
    case 'Commands':
      vizLink(() => openViz('Role', row.RoleName));
      actions.push({ label: 'View role', icon: 'arrow-right', onClick: () => switchView('Roles', { select: row.RoleName }) });
      break;
    case 'MyCmdlets':
      actions.push({ label: 'Roles that grant it', icon: 'magnifying-glass', onClick: () => switchView('Commands', { lookup: row.Name }) });
      break;
  }
  return { actions, links };
}

function rowPill(row) {
  const v = VIEWS[state.view];
  if (v.custom) return v.custom(row) ? { text: 'Custom', accent: true } : { text: row.Origin || 'Built-in' };
  if (row.Change) return { text: row.Change, accent: row.Change !== 'Added' };
  if (row.Enabled === false) return { text: 'Disabled' };
  return null; // the title already says what it is
}

function rowSub(row) {
  const v = VIEWS[state.view];
  const d = row.Description ? ` ${String(row.Description).trim()}` : '';
  switch (state.view) {
    case 'RoleGroups': return `Role group.${d}`;
    case 'Roles': return `${row.Origin === 'Custom' ? 'Custom role' : 'Role'}${row.Parent ? `, parent ${row.Parent}` : ''}.${d}`;
    case 'Assignments': return `${row.Role} assigned to ${assigneeName(row)}${row.RoleAssigneeType ? ` (${assigneeTypeLabel(row.RoleAssigneeType).toLowerCase()})` : ''}${isDelegating(row) ? '. Delegating: lets the assignee grant this role, not use it' : ''}.`;
    case 'Applications': return `${row.Role} for ${row.AppName || row.Application}, ${row.Reach === 'Scoped' ? `limited to ${row.ScopeName || row.Scope}` : 'on the whole organization'}.`;
    case 'Scopes': return `${scopeTypeLabel(row.ScopeRestrictionType)} scope${scopeIsTrue(row.Exclusive) ? ', exclusive' : ''}${row.UsedBy === undefined ? '' : `, used by ${row.UsedBy} assignment${row.UsedBy === 1 ? '' : 's'}`}.${d}`;
    case 'UserRights': return ` for ${row.Who}, granted ${row.RoleGroup ? `through the role group ${row.RoleGroup}` : 'directly'}.`;
    case 'Commands': return `Grants ${state.lookup.Commands || 'the cmdlet'}.${d}`;
    default: return d.trim() || v.desc;
  }
}

function rowChips(row) {
  switch (state.view) {
    case 'RoleGroups': return [{ label: 'Members', value: row.MemberCount ?? 0 }, { label: 'Roles', value: row.RoleCount ?? 0 }];
    case 'Roles': return [{ label: 'Type', value: row.RoleType }];
    case 'Assignments': return []; // the Where block already gives both scopes
    case 'Applications': return [];
    case 'Scopes': return [];
    case 'UserRights': return [{ label: 'Write scope', value: row.WriteScope }, { label: 'Read scope', value: row.ReadScope }];
    default: return [];
  }
}

async function showRowDetails(row) {
  if (!row) { details.hide(); return; }
  const view = state.view;
  const v = VIEWS[view];
  const header = Object.fromEntries((v.columns || []).map((c) => [c.key, c.header]));
  const hidden = new Set(['Name', 'Members', 'Roles', 'MemberCount', 'RoleCount', 'Origin']);
  const hiddenPerm = new Set(['Who', 'Identity', 'RoleGroup']);
  const rows = Object.entries(row).filter(([k]) => !k.startsWith('_') && !(view === 'RoleGroups' && hidden.has(k)) && !(view === 'UserRights' && hiddenPerm.has(k))).map(([k, val]) => ({ key: header[k] || k, value: val }));
  const { actions, links } = rowButtons(row);
  const grouped = view === 'Assignments' ? assignmentGroups(row) : view === 'Applications' ? applicationGroups(row) : view === 'Scopes' ? scopeGroups(row) : null;
  details.show({
    pill: rowPill(row), title: rowTitle(row), sub: rowSub(row), chips: rowChips(row),
    command: v.command ? v.command(row) : '', actions, links,
    rows: grouped ? [] : rows, groups: grouped || [], pos: table.position()
  });
  setDrawerOpen(true);
  try {
    if (view === 'RoleGroups') await roleGroupDrawer(row);
    else if (view === 'Roles') {
      const entries = await api.get('/api/roles/entries', { name: row.Name });
      if (details.isOpen() && state.view === view) {
        details.setChip('Cmdlets', entries.length);
        details.addBlock(`Cmdlets (${entries.length})`, cmdletGroups(entries), true);
      }
    } else if (view === 'Scopes') {
      const used = await api.get('/api/related', { kind: 'Scope', name: row.Name });
      if (details.isOpen() && state.view === view) {
        details.addSection(`Used by (${used.length} assignments)`, used.map((a) => ({ text: a.Name, note: `${a.Usage}, ${a.Role}`, nav: { view: 'Assignments', name: a.Name } })), true);
      }
    }
  } catch (e) { reportError('Could not read details', e); }
}

/** An assignment's fields as Who / What / Where, readable labels, empty fields left out. */
function assignmentGroups(row) {
  const yes = (b) => (b === false || b === 'False' ? 'No' : 'Yes');
  const strip = (s) => String(s || '').replace(/^Custom: /, '').replace(/ \(Filter: .*\)$/, '');
  const filterOf = (s) => (String(s || '').match(/ \(Filter: (.*)\)$/) || [])[1] || '';
  const isApp = row.RoleAssigneeType === 'ServicePrincipal';
  const notDefault = (s) => (s && s !== 'OrganizationConfig' ? s : ''); // the default says nothing
  return [
    { heading: 'Who', rows: [
      { key: isApp ? 'Application' : 'Assignee', value: assigneeName(row) },
      { key: 'App object id', value: isApp && row.AssigneeDisplayName ? row.RoleAssignee : '' },
      { key: 'Type', value: isApp ? '' : assigneeTypeLabel(row.RoleAssigneeType) }
    ] },
    { heading: 'What', rows: [
      { key: 'Role', value: row.Role },
      { key: 'Delegating', value: isDelegating(row) ? 'Yes, grants the role to others' : '' },
      { key: 'Enabled', value: yes(row.Enabled) },
      { key: 'Created', value: row.WhenCreated ? text(row.WhenCreated, 'date') : '' }
    ] },
    { heading: 'Where', rows: [
      { key: 'Write scope', value: writeScopeOf(row) },
      { key: 'Write filter', value: filterOf(row.RecipientWriteScope) },
      { key: 'Scope type', value: hasCustomScope(row) ? strip(row.RecipientWriteScope).replace(/([a-z])([A-Z])/g, '$1 $2').replace(/^(\w)(.*)/, (m, a, b) => a + b.toLowerCase()) : '' },
      { key: 'Exclusive scope', value: row.ExclusiveRecipientWriteScope },
      { key: 'Administrative unit', value: row.RecipientAdministrativeUnitScope },
      { key: 'Organizational unit', value: row.RecipientOrganizationalUnitScope },
      { key: 'Read scope', value: strip(row.RecipientReadScope) },
      { key: 'Read filter', value: filterOf(row.RecipientReadScope) },
      { key: 'Config write', value: notDefault(row.CustomConfigWriteScope || row.ConfigWriteScope) },
      { key: 'Config read', value: notDefault(row.ConfigReadScope) }
    ] }
  ];
}

const scopeIsTrue = (v) => v === true || v === 'True' || v === 'true';

/** A scope: its filter once, in monospace, then only the fields that are set. */
function scopeGroups(row) {
  const filter = row.RecipientFilter || row.FilterSummary;
  return [
    { heading: 'Filter', rows: [
      { key: 'Recipients', mono: true, value: filter },
      { key: 'Root OU', value: row.RecipientRoot },
      { key: 'Databases', mono: true, value: row.DatabaseRestrictionFilter },
      { key: 'Servers', mono: true, value: row.ServerRestrictionFilter }
    ] },
    { heading: 'Settings', rows: [
      { key: 'Type', value: scopeTypeLabel(row.ScopeRestrictionType) },
      { key: 'Exclusive', value: scopeIsTrue(row.Exclusive) ? 'Yes, overrides regular scopes' : 'No' },
      { key: 'Default', value: scopeIsTrue(row.Default) ? 'Yes' : '' },
      { key: 'Origin', value: row.Origin }
    ] }
  ];
}

/** An application assignment as Who / What / Where. */
function applicationGroups(row) {
  return [
    { heading: 'Who', rows: [
      { key: 'Application', value: row.AppName || row.Application },
      { key: 'App object id', value: row.AppName ? row.Application : '' }
    ] },
    { heading: 'What', rows: [
      { key: 'Role', value: row.Role },
      { key: 'Role type', value: row.RoleOrigin },
      { key: 'Enabled', value: row.Enabled === false || row.Enabled === 'False' ? 'No' : 'Yes' },
      { key: 'Created', value: row.Created ? text(row.Created, 'date') : '' }
    ] },
    { heading: 'Where', rows: [
      { key: 'Scope', value: row.ScopeName || row.Scope },
      { key: 'Scope type', value: row.Reach === 'Scoped' && row.ScopeName && row.Scope !== row.ScopeName ? String(row.Scope).replace(/([a-z])([A-Z])/g, '$1 $2').replace(/^(\w)(.*)/, (m, a, b) => a + b.toLowerCase()) : '' },
      { key: 'Applies to', value: row.Reach }
    ] }
  ];
}

/** Cmdlets of a role, grouped by verb group, in monospace. */
function cmdletGroups(entries) {
  const box = el('div');
  const groups = new Map();
  for (const e of entries) {
    const g = e.Group || 'Other';
    if (!groups.has(g)) groups.set(g, []);
    groups.get(g).push(e.ShortName);
  }
  for (const [g, names] of groups) box.append(el('div', { class: 'cm' }, el('span', { class: 'grp', text: `${g}:` }), names.join(', ')));
  if (!entries.length) box.append(el('p', { class: 'dempty', text: 'No cmdlet.' }));
  return box;
}

/**
 * Members, roles and assignments of a role group. A first quick read (no cmdlets) fills
 * the drawer; the cmdlets of every role come in a second read, as it takes a while on
 * groups with many roles. Each role folds its cmdlet list behind a count.
 */
async function roleGroupDrawer(row) {
  const still = () => details.isOpen() && state.view === 'RoleGroups' && rowTitle(table.selected() || {}) === row.Name;
  // Loading skeleton in the 365Boost way: the real headings already in place, a grey
  // bar with a soft shimmer where each name and its sub line will be.
  const W = [72, 48, 86, 60, 40, 78, 54, 66];
  const skelList = (n, from) => el('div', { class: 'skel', role: 'status' }, el('span', { class: 'sr-only', text: 'Loading' }),
    el('ul', { class: 'skel-list', 'aria-hidden': 'true' }, ...Array.from({ length: n }, (_, i) => el('li', {},
      el('span', { class: 'skel-bar', style: `width: ${W[(i + from) % W.length]}%` }),
      el('span', { class: 'skel-bar sub', style: `width: ${Math.max(24, W[(i + from + 3) % W.length] - 24)}%` })))));
  const loaders = [
    details.addBlock('Members', skelList(2, 0), true),
    details.addBlock('Roles', skelList(4, 2), true),
    details.addBlock('Assignments', skelList(2, 4), true)
  ];
  const loading = { remove: () => loaders.forEach((b) => b && b.remove()) };  let d;
  try { d = await api.get('/api/rolegroups/detail', { name: row.Name, cmdlets: '0' }); }
  finally { if (loading) loading.remove(); }
  if (!still()) return;
  details.setChip('Write scope', (d.WriteScopes || []).join(', ') || 'Organization');
  details.addRows([
    { key: 'Managed by', value: (d.ManagedBy || []).join(', ') },
    { key: 'Created', value: d.WhenCreated ? text(d.WhenCreated, 'date') : '' }
  ]);
  const sub = document.querySelector('#details .dh .sub');
  if (sub) sub.textContent = `Role group${d.ManagedBy && d.ManagedBy.length ? `, managed by ${d.ManagedBy.join(', ')}` : ''}.${d.Description ? ` ${d.Description}` : ''}`;

  // One member per line: the full name, then address and type under it, nothing cut.
  const members = el('ul', { class: 'member-list' });
  for (const m of d.Members || []) {
    const kind = m.Resolved === false ? 'Group or account, not a mail recipient' : (m.Department || m.RecipientTypeDetails || '');
    const meta = [m.PrimarySmtpAddress, kind].filter(Boolean).join(' · ');
    members.append(el('li', {}, el('div', { class: 'mname', text: m.Name }), meta ? el('div', { class: 'mmeta', text: meta }) : ''));
  }
  const memberBox = el('div', {}, members);
  if (!(d.Members || []).length) memberBox.replaceChildren(el('p', { class: 'dempty', text: 'No members.' }));
  if (d.MemberCount > d.MembersShown) memberBox.append(el('p', { class: 'hint', text: `Showing ${d.MembersShown} of ${d.MemberCount} members.` }));

  const roles = el('div', { class: 'role-list' });
  const drawRoles = (list, withCmdlets) => {
    roles.replaceChildren();
    for (const r of list) {
      const nameBtn = el('button', { type: 'button', class: 'link-btn', text: r.Name });
      nameBtn.addEventListener('click', () => navigate({ view: 'Roles', name: r.Name }));
      const meta = [r.Origin === 'Custom' ? 'custom' : (r.Origin ? r.Origin.toLowerCase() : ''), r.Parent ? `parent ${r.Parent}` : ''].filter(Boolean).join(', ');
      const n = (r.Cmdlets || []).length;
      const fold = withCmdlets
        ? el('details', { class: 'cm-fold' }, el('summary', { text: `${n} cmdlet${n === 1 ? '' : 's'}` }), el('div', { class: 'cm', text: n ? r.Cmdlets.join(', ') : 'No cmdlet.' }))
        : el('span', { class: 'muted', text: 'cmdlets loading...' });
      roles.append(el('div', { class: 'role-item' }, el('div', { class: 'role-line' }, el('b', {}, nameBtn), meta ? el('span', { class: 'muted', text: meta }) : '', fold)));
    }
    if (!list.length) roles.append(el('p', { class: 'dempty', text: 'No roles.' }));
  };
  drawRoles(d.Roles || [], false);

  details.addBlock(`Members (${d.MemberCount})`, memberBox, true);
  details.addBlock(`Roles (${(d.Roles || []).length})`, roles, true);
  details.addSection(`Assignments (${(d.Assignments || []).length})`, (d.Assignments || []).map((a) => ({
    text: a.Name, note: `write scope ${a.CustomScope || a.WriteScope || 'Organization'}${a.Enabled === false ? ', disabled' : ''}`, nav: { view: 'Assignments', name: a.Name }
  })), true);

  try {
    const full = await api.get('/api/rolegroups/detail', { name: row.Name });
    if (!still()) return;
    details.setChip('Cmdlets', full.CmdletCount);
    drawRoles(full.Roles || [], true);
  } catch (e) { if (still()) drawRoles(d.Roles || [], false); reportError('Could not read the cmdlets of the roles', e); }
}
/**
 * Every view makes room for the drawer, so it never hides rows or the visualizer's
 * tools (Export PNG sat under it). The visualizer fits its graph to the space left.
 */
function setDrawerOpen(open) {
  const shell = $('app');
  const inViz = state.view === 'Visualizer';
  const was = shell.classList.contains('drawer-open');
  shell.classList.toggle('drawer-open', open);
  shell.classList.toggle('drawer-wide', open && !inViz && details.isWide());
  if (inViz && was !== open) requestAnimationFrame(() => viz.resize());
}

function navigate(nav) {
  if (!nav) return;
  const view = nav.view;
  if (VIEWS[view] && VIEWS[view].lookup) switchView(view, { lookup: nav.name });
  else if (view === 'UserRights') { state.search.UserRights = nav.name; switchView(view, { search: nav.name }); }
  else switchView(view, { select: nav.name });
}

/* ---------------------------------------------------------------- writes */

/**
 * Dry-run, preview, confirm, run. send(dryRun) performs the call.
 * Resolves true when the write ran.
 */
async function runWrite(title, send, reload) {
  let dry;
  try {
    dry = await withLoading('Preparing the command', () => send(true));
  } catch (e) {
    const steps = e.body && e.body.steps ? e.body.steps.filter((s) => s.preview).map((s) => s.preview).join('\n') : '';
    reportError(`${title} refused`, e);
    if (steps) log.write('info', `Preview before the refusal:\n${steps}`);
    return false;
  }
  if (!(await showPreview(title, dry.preview))) { status.set('info', `${title}: cancelled.`); return false; }
  try {
    await withLoading('Running on Exchange Online', () => send(false));
    log.write('info', dry.preview);
    for (const k of reload || []) invalidate(k);
    await loadView(true);
    status.set('ok', `${title}: done.${state.conn.demo ? ' Demo mode: nothing was changed.' : ''}`);
    return true;
  } catch (e) {
    const steps = e.body && e.body.steps ? e.body.steps : [];
    const doneSteps = steps.filter((s) => s.executed).length;
    for (const k of reload || []) invalidate(k);
    await loadView(true);
    reportError(`${title} failed`, e);
    if (steps.length > 1) log.write('warn', `${doneSteps} of ${steps.length} step(s) ran before the failure. Steps after it were skipped.`);
    return false;
  }
}

function needConnection() {
  if (state.conn.connected) return true;
  status.set('warn', 'Not connected. Connect to Exchange Online first.');
  return false;
}

async function roleNames() {
  try { return (await getCached('roles', '/api/roles')).map((r) => r.Name); } catch { return []; }
}
async function recipientScopeNames() {
  try { return (await getCached('scopes', '/api/scopes')).filter((s) => /Recipient/i.test(s.ScopeRestrictionType || '')).map((s) => s.Name); } catch { return []; }
}

async function newRoleGroup() {
  if (!needConnection()) return;
  const r = await forms.roleGroupForm({ mode: 'new', roleNames: await roleNames() });
  if (!r) return;
  await runWrite(`New role group ${r.name}`, (dryRun) => api.post('/api/rolegroups', { name: r.name, description: r.description, roles: r.roles, members: r.members, dryRun }), ['RoleGroups', 'assignments']);
}

async function editRoleGroup(row) {
  if (!needConnection()) return;
  if (row.Origin === 'Built-in') { status.set('warn', `Built-in role group '${row.Name}' cannot be edited.`); return; }
  const r = await forms.roleGroupForm({ mode: 'edit', source: row, roleNames: await roleNames() });
  if (!r) return;
  const before = new Set(row.Roles || []);
  const after = new Set(r.roles);
  const body = { name: row.Name };
  if (r.description !== (row.Description || '')) body.description = r.description;
  const sameMembers = (row.Members || []).length === r.members.length && r.members.every((m) => (row.Members || []).includes(m));
  if (!sameMembers) body.members = r.members;
  const add = [...after].filter((x) => !before.has(x));
  const remove = [...before].filter((x) => !after.has(x));
  if (add.length) body.addRoles = add;
  if (remove.length) body.removeRoles = remove;
  if (Object.keys(body).length === 1) { status.set('info', 'Nothing to update.'); return; }
  await runWrite(`Edit role group ${row.Name}`, (dryRun) => api.patch('/api/rolegroups', { ...body, dryRun }), ['RoleGroups', 'assignments']);
}

async function copyRoleGroup(row) {
  if (!needConnection()) return;
  const r = await forms.roleGroupForm({ mode: 'copy', source: row, roleNames: [] });
  if (!r) return;
  await runWrite(`Copy role group ${row.Name}`, (dryRun) => api.post('/api/rolegroups/copy', { sourceName: row.Name, newName: r.name, newDescription: r.description, includeMembers: r.includeMembers, dryRun }), ['RoleGroups', 'assignments']);
}

async function newRole(source, copy) {
  if (!needConnection()) return;
  const r = await forms.roleForm({ mode: copy ? 'copy' : 'new', source, roleNames: await roleNames() });
  if (!r) return;
  await runWrite(`New role ${r.name}`, (dryRun) => api.post('/api/roles', { name: r.name, parent: r.parent, description: r.description, dryRun }), ['Roles', 'roles']);
}

async function editRole(row) {
  if (!needConnection()) return;
  if (row.Origin === 'Built-in') { status.set('warn', `Built-in role '${row.Name}' cannot be edited.`); return; }
  let current;
  try { current = (await withLoading('Reading the role cmdlets', () => api.get('/api/roles/entries', { name: row.Name }))).map((e) => e.ShortName); }
  catch (e) { reportError('Could not read the role cmdlets', e); return; }
  const r = await forms.roleForm({ mode: 'edit', source: row, cmdlets: current, suggest: (q) => api.get('/api/commands/suggest', { q }) });
  if (!r) return;
  const body = { name: row.Name, cmdlets: r.cmdlets };
  if (r.description !== (row.Description || '')) body.description = r.description;
  const same = current.length === r.cmdlets.length && r.cmdlets.every((c) => current.includes(c));
  if (same && body.description === undefined) { status.set('info', 'Nothing to update.'); return; }
  await runWrite(`Edit role ${row.Name}`, (dryRun) => api.patch('/api/roles', { ...body, dryRun }), ['Roles', 'roles']);
}

async function newAssignment(role) {
  if (!needConnection()) return;
  const r = await forms.assignmentForm({ roleNames: await roleNames(), scopeNames: await recipientScopeNames(), role });
  if (!r) return;
  await runWrite(`New assignment ${r.name}`, (dryRun) => api.post('/api/assignments', { ...r, dryRun }), ['Assignments', 'assignments']);
}

async function editAssignment(row) {
  if (!needConnection()) return;
  const r = await forms.editAssignmentForm({ row, scopeNames: await recipientScopeNames() });
  if (!r) return;
  await runWrite(`Edit assignment ${row.Name}`, (dryRun) => api.patch('/api/assignments', { ...r, dryRun }), ['Assignments', 'assignments']);
}

async function newScope() {
  if (!needConnection()) return;
  const r = await forms.scopeForm({ mode: 'new' });
  if (!r) return;
  await runWrite(`New scope ${r.name}`, (dryRun) => api.post('/api/scopes', { ...r, dryRun }), ['Scopes', 'scopes']);
}

async function editScope(row) {
  if (!needConnection()) return;
  if (/Implicit/i.test(row.ScopeRestrictionType || '')) { status.set('warn', `Implicit scope '${row.Name}' cannot be edited.`); return; }
  const r = await forms.scopeForm({ mode: 'edit', source: row });
  if (!r) return;
  await runWrite(`Edit scope ${row.Name}`, (dryRun) => api.patch('/api/scopes', { ...r, dryRun }), ['Scopes', 'scopes']);
}

async function deleteObject(kind, path, name, reload) {
  if (!needConnection()) return;
  if (!(await confirmBox(`Delete ${kind}`, `Delete the ${kind} "${name}"? The next screen shows the exact command.`, { okLabel: 'Continue', danger: true }))) return;
  const ok = await runWrite(`Delete ${kind} ${name}`, (dryRun) => api.del(path, { name, dryRun: String(dryRun) }), reload);
  if (ok) details.hide();
}

async function previewScope(name) {
  try {
    const data = await withLoading(`Reading the members of ${name}`, () => api.get('/api/scopes/members', { name }));
    status.set('ok', `${data.Recipients.length} recipient(s) in ${name}${data.Truncated ? ' (truncated)' : ''}.`);
    await forms.scopePreview(data, `scope-preview-${safeFilePart(name)}-${stamp()}.csv`);
  } catch (e) { reportError('Scope preview failed', e); }
}

/* ---------------------------------------------------------------- visualizer */

async function assignmentsList() {
  return getCached('assignments', '/api/assignments');
}

async function visualizeRelated(kind, name) {
  if (!needConnection()) return;
  try {
    const related = await withLoading('Finding related assignments', () => api.get('/api/related', { kind, name }));
    if (!related.length) { status.set('warn', `No assignment uses ${name}.`); return; }
    if (related.length === 1) return openViz('Assignment', related[0].Name);
    const pick = await forms.pickFromList({ title: 'Pick an assignment', subtitle: `${related.length} assignments relate to ${name}.`, items: related, columns: VIZ_PICK_COLUMNS.assignments });
    if (pick) openViz('Assignment', pick.Name);
  } catch (e) { reportError('Could not find related assignments', e); }
}

function openViz(kind, name) {
  state.viz = { kind, name };
  switchView('Visualizer', { keepSubject: true });
}

async function enterVisualizer() {
  if (!state.conn.connected) { viz.clear('Connect to Exchange Online, then pick an assignment, a user or a role.'); status.set('warn', 'Not connected.'); return; }
  if (!state.viz) {
    try {
      const list = await withLoading('Loading role assignments', assignmentsList);
      if (!list.length) { viz.clear('No assignment to show.'); return; }
      state.viz = { kind: 'Assignment', name: list[0].Name };
    } catch (e) { reportError('Could not load assignments', e); return; }
  }
  await drawViz();
}

async function drawViz() {
  const { kind, name } = state.viz;
  if (details.isOpen()) details.hide();
  try {
    const model = await withLoading(`Drawing ${name}`, () => api.get('/api/visualizer', { kind, name }));
    viz.render(model);
    $('view-title').textContent = `RBAC visualizer: ${model.meta.title}`;
    $('crumbs').textContent = `RBAC / Visualizer / ${kind}`;
    $('view-desc').textContent = kind === 'Assignment'
      ? 'One assignment in the centre, three spokes out: Role, Assignee, Scope.'
      : kind === 'User' ? 'Every role the account holds, with how it is granted and where it applies.'
        : kind === 'Application' ? 'Every role the application holds, each with the scope it is limited to.'
        : kind === 'RoleGroup' ? 'The members of the group, the roles they receive, and the scope each role is limited to.'
        : 'Every cmdlet the role grants, grouped by verb, and the assignments that use it.';
    renderTools();
    status.set('ok', `${kind} ${name}: ${model.nodes.length} node(s).`);
  } catch (e) {
    viz.clear('Could not draw this subject.');
    reportError('Visualizer', e);
  }
}

function renderVizTools(tools) {
  const isAssign = state.viz && state.viz.kind === 'Assignment';
  const layout = button(`Layout: ${viz ? viz.layoutName() : 'By type'}`, () => { layout.lastChild.textContent = `Layout: ${viz.cycleLayout()}`; }, null, 'Change the layout', 'shapes');
  tools.append(
    button('Assignment', pickVizAssignment, null, 'Pick an assignment', 'link'),
    button('User', pickVizUser, null, 'Pick a user', 'user'),
    button('Role', pickVizRole, null, 'Pick a role', 'id-badge'),
    el('span', { class: 'sep', 'aria-hidden': 'true' }),
    button('', () => viz.zoom(1.2), 'icon', 'Zoom in', 'magnifying-glass-plus'),
    button('', () => viz.zoom(1 / 1.2), 'icon', 'Zoom out', 'magnifying-glass-minus'),
    button('Center', () => viz.center(), null, 'Fit the graph', 'compress'),
    button(viz && viz.membersOpen() ? 'Hide scope members' : 'Scope members', toggleMembers, null, isAssign ? 'Show the recipients of the write scope' : 'Pick an assignment to visualize first.', 'users'),
    layout,
    el('span', { class: 'sep', 'aria-hidden': 'true' }),
    button('Export PNG', exportPng, null, 'Download the graph as PNG', 'image'),
    button('Export HTML', exportHtml, null, 'Download the graph as an HTML page', 'file-code')
  );
  for (const b of tools.querySelectorAll('.btn.icon')) b.setAttribute('aria-label', b.title);
}

async function pickVizAssignment() {
  if (!needConnection()) return;
  try {
    const list = await withLoading('Loading role assignments', assignmentsList);
    const pick = await forms.pickFromList({ title: 'Visualize an assignment', subtitle: 'Search by name, role, assignee or scope.', items: list, columns: VIZ_PICK_COLUMNS.assignments });
    if (pick) { state.viz = { kind: 'Assignment', name: pick.Name }; drawViz(); }
  } catch (e) { reportError('Could not load assignments', e); }
}

async function pickVizUser() {
  if (!needConnection()) return;
  const user = await forms.askText({ title: 'Visualize a user', label: 'User (UPN or alias)', placeholder: 'user@contoso.com', okLabel: 'Visualize' });
  if (user) { state.viz = { kind: 'User', name: user }; drawViz(); }
}

async function pickVizRole() {
  if (!needConnection()) return;
  try {
    const roles = await withLoading('Loading roles', () => getCached('roles', '/api/roles'));
    const pick = await forms.pickFromList({ title: 'Visualize a role', items: roles, columns: VIZ_PICK_COLUMNS.roles });
    if (pick) { state.viz = { kind: 'Role', name: pick.Name }; drawViz(); }
  } catch (e) { reportError('Could not load roles', e); }
}

async function toggleMembers() {
  const model = viz.model();
  if (!model || model.kind !== 'Assignment') { status.set('warn', 'Pick an assignment to visualize first.'); return; }
  if (viz.membersOpen()) { viz.setMembers(null); renderTools(); return; }
  const scope = model.meta.customWriteScope;
  if (!scope) { status.set('info', `The write scope "${model.meta.scope}" is built in. There is no member list to resolve.`); return; }
  try {
    const data = await withLoading(`Reading the members of ${scope}`, () => api.get('/api/scopes/members', { name: scope }));
    viz.setMembers(data);
    renderTools();
    status.set('ok', `${data.Recipients.length} member(s) in ${scope}${data.Truncated ? `, truncated at ${data.Cap}` : ''}.`);
  } catch (e) { reportError('Scope members', e); }
}

async function onVizNode(node) {
  const label = String(node.badge || node.type || 'Node');
  details.show({
    pill: { text: label.charAt(0) + label.slice(1).toLowerCase(), kind: true }, title: node.label,
    rows: (node.rows || []).map((r) => ({ key: r.key, value: r.value })),
    nav: node.nav ? { ...node.nav, label: `${node.nav.label} →`.replace(/ → →$/, ' →') } : null
  });
  setDrawerOpen(true);
  if (node.cmdletsRole) {
    try {
      const entries = await api.get('/api/roles/entries', { name: node.cmdletsRole });
      if (details.isOpen()) {
        details.setChip('Cmdlets', entries.length);
        details.addBlock(`Cmdlets (${entries.length})`, cmdletGroups(entries), true);
      }
    } catch (e) { reportError('Could not read the role cmdlets', e); }
  }
}

async function exportPng() {
  if (!viz.model()) return;
  try {
    const name = `rbac-viz-${safeFilePart(viz.model().meta.title)}-${stamp()}.png`;
    download(await viz.toPng(), name);
    status.set('ok', `Exported ${name}.`);
  } catch (e) { reportError('PNG export', e); }
}

async function exportHtml() {
  if (!viz.model()) return;
  const name = `rbac-viz-${safeFilePart(viz.model().meta.title)}-${stamp()}.html`;
  download(await viz.toHtml(), name);
  status.set('ok', `Exported ${name}.`);
}

/* ---------------------------------------------------------------- wiring */

function wire() {
  table = createTable($('grid-host'), {
    onSelect: (row) => showRowDetails(row),
    onOpen: (row) => {
      if (state.view === 'Assignments') openViz('Assignment', row.Name);
      else if (state.view === 'Commands') switchView('Roles', { select: row.RoleName });
    },
    onFilter: updateCount
  });
  details = createDetails($('details'), {
    onNavigate: navigate,
    onClose: () => setDrawerOpen(false),
    onStep: (delta) => table.step(delta),
    onWide: () => setDrawerOpen(true)
  });
  log = createLog({ text: $('log-text'), count: $('log-count'), body: $('log-body'), toggle: $('log-toggle') });
  status = createStatus({ dot: $('status-dot'), text: $('status-text'), count: $('status-count') }, log);
  viz = createVisualizer($('viz-host'), { onNodeClick: onVizNode });
  $('viz-host').addEventListener('viz-toggle-members', toggleMembers);
  window.addEventListener('resize', debounce(() => { if (state.view === 'Visualizer') viz.resize(); }, 200));

  const search = $('search');
  const live = debounce(() => applyFilters(), 250);
  search.addEventListener('input', () => {
    if (state.view === 'Commands') fetchSuggest();
    else if (!VIEWS[state.view].lookup) live();
  });
  search.addEventListener('keydown', (e) => {
    const v = VIEWS[state.view];
    if (e.key === 'ArrowDown' && moveSuggest(1)) { e.preventDefault(); return; }
    if (e.key === 'ArrowUp' && moveSuggest(-1)) { e.preventDefault(); return; }
    if (e.key === 'Escape') { if (!$('suggest').hidden) { hideSuggest(); e.preventDefault(); } return; }
    if (e.key === 'Enter') {
      e.preventDefault();
      if (v.lookup) {
        const items = [...$('suggest').children];
        runLookup(suggestIdx >= 0 && items[suggestIdx] ? items[suggestIdx].textContent : undefined);
      } else table.focus();
    }
    if (e.key === 'ArrowDown' && !v.lookup) { e.preventDefault(); table.focus(); }
  });
  search.addEventListener('blur', () => setTimeout(hideSuggest, 150));

  const toggleFilter = () => { setFilterRow($('tg-filter').getAttribute('aria-pressed') !== 'true'); updateCount(); closeMenus(); };
  $('tg-filter').addEventListener('click', toggleFilter);
  $('tg-filter-menu').addEventListener('click', toggleFilter);
  $('tg-wrap').addEventListener('click', (e) => {
    const on = e.currentTarget.getAttribute('aria-checked') !== 'true';
    e.currentTarget.setAttribute('aria-checked', String(on));
    table.setWrap(on);
    closeMenus();
  });
  $('btn-autofit').addEventListener('click', () => { table.autoFit(); closeMenus(); });
  $('btn-view-menu').addEventListener('click', (e) => { e.stopPropagation(); toggleMenu(e.currentTarget, $('view-menu')); });
  $('btn-export-menu').addEventListener('click', (e) => { e.stopPropagation(); toggleMenu(e.currentTarget, $('export-menu')); });
  document.addEventListener('click', (e) => { if (!e.target.closest('.menu-wrap')) closeMenus(); });
  const toggleSidebar = () => {
    const off = $('app').classList.toggle('no-sidebar');
    $('btn-sidebar').setAttribute('aria-expanded', String(!off));
    $('btn-expand').setAttribute('aria-pressed', String(off));
    if (state.view === 'Visualizer') viz.resize();
  };
  $('btn-sidebar').addEventListener('click', toggleSidebar);
  $('btn-expand').addEventListener('click', toggleSidebar);
  wireGoto();
  $('btn-connect').addEventListener('click', connect);
  $('btn-disconnect').addEventListener('click', disconnect);
  $('btn-quit').addEventListener('click', quit);
  $('log-clear').addEventListener('click', () => log.clear());
  $('log-export').addEventListener('click', () => download(new Blob([log.exportText()], { type: 'text/plain;charset=utf-8' }), `ExchangeRBACManager-${stamp()}.log`));
  $('opt-wam').addEventListener('change', (e) => {
    if (e.target.checked) infoBox('Web Account Manager', 'WAM is the Windows sign-in broker. Leave it off unless your organization requires it.\n\nIf sign-in hangs or fails with WAM, untick it and connect again.');
  });

  document.addEventListener('keydown', (e) => {
    if (document.querySelector('.modal')) return;
    const typing = ['INPUT', 'TEXTAREA', 'SELECT'].includes(document.activeElement.tagName);
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      $('goto').focus();
    } else if (e.key === '/' && !typing && !$('search-wrap').hidden) {
      e.preventDefault();
      $('search').focus();
    } else if ((e.key === 'r' || e.key === 'R') && !typing && !e.ctrlKey && !e.metaKey && !e.altKey) {
      e.preventDefault();
      refreshView();
    } else if ((e.key === 'ArrowDown' || e.key === 'ArrowUp') && !typing && details.isOpen() && !e.altKey &&
               !document.activeElement.closest('.grid, nav, .menu')) {
      // With the drawer open, arrows browse rows wherever the focus is (the table handles its own).
      e.preventDefault();
      table.step(e.key === 'ArrowDown' ? 1 : -1);
    } else if (e.key === 'Escape' && !typing) {
      if (document.querySelector('.menu:not([hidden])')) closeMenus();
      else if (details.isOpen()) details.hide();
    }
  });
}

/* ---------------------------------------------------------------- go to (Ctrl K) */

const GOTO_SOURCES = [
  ['RoleGroups', 'Role group', 'Name'], ['Roles', 'Role', 'Name'], ['Scopes', 'Scope', 'Name'], ['Assignments', 'Assignment', 'Name']
];
let gotoIdx = -1;
let gotoLoaded = false;

async function gotoEnsureData() {
  if (gotoLoaded || !state.conn.connected) return;
  gotoLoaded = true;
  for (const [key] of GOTO_SOURCES) {
    if (state.data[key]) continue;
    try { state.data[key] = await LOADERS[key](); state.readAt[key] = new Date(); } catch { gotoLoaded = false; }
  }
}

const gotoSearch = debounce(async () => {
  const qv = $('goto').value.trim().toLowerCase();
  const ul = clear($('goto-list'));
  gotoIdx = -1;
  if (qv.length < 2) { ul.hidden = true; return; }
  await gotoEnsureData();
  const hits = [];
  for (const [key, kind, field] of GOTO_SOURCES) {
    for (const r of state.data[key] || []) {
      if (String(r[field] || '').toLowerCase().includes(qv)) hits.push({ kind, name: r[field], go: () => switchView(key, { select: r[field], search: '' }) });
      if (hits.length > 40) break;
    }
  }
  if (state.conn.connected) {
    try {
      for (const c of (await api.get('/api/commands/suggest', { q: qv })).slice(0, 8)) hits.push({ kind: 'Cmdlet', name: c, cmd: true, go: () => switchView('Commands', { lookup: c }) });
    } catch { /* suggestions are optional */ }
  }
  hits.slice(0, 30).forEach((h, i) => {
    const li = el('li', { role: 'option', id: `go-${i}` }, el('span', { class: 'kind', text: h.kind }), el('span', { class: h.cmd ? 'cmdname' : '', text: h.name }));
    li.addEventListener('mousedown', (e) => { e.preventDefault(); gotoPick(h); });
    li._hit = h;
    ul.append(li);
  });
  if (!hits.length) ul.append(el('li', { class: 'muted', text: state.conn.connected ? 'No match.' : 'Connect first.' }));
  ul.hidden = false;
}, 150);

function gotoPick(h) {
  $('goto').value = '';
  $('goto-list').hidden = true;
  $('goto').blur();
  h.go();
}

function wireGoto() {
  const input = $('goto');
  input.addEventListener('input', gotoSearch);
  input.addEventListener('blur', () => setTimeout(() => { $('goto-list').hidden = true; }, 150));
  input.addEventListener('keydown', (e) => {
    const items = [...$('goto-list').children].filter((li) => li._hit);
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      if (!items.length) return;
      e.preventDefault();
      gotoIdx = (gotoIdx + (e.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
      items.forEach((li, i) => li.setAttribute('aria-selected', String(i === gotoIdx)));
    } else if (e.key === 'Enter') {
      e.preventDefault();
      const li = items[Math.max(0, gotoIdx)];
      if (li) gotoPick(li._hit);
    } else if (e.key === 'Escape') {
      $('goto-list').hidden = true;
      input.blur();
    }
  });
}

async function quit() {
  if (!(await confirmBox('Quit', 'Stop the local server and disconnect from Exchange Online?', { okLabel: 'Quit' }))) return;
  try { await api.post('/api/shutdown'); } catch { /* the server may already be gone */ }
  $('app').hidden = true;
  $('boot').hidden = false;
  $('boot-msg').textContent = 'The server stopped. You can close this tab.';
}

async function boot() {
  try {
    await api.startSession();
  } catch (e) {
    $('boot-msg').textContent = `${e.message} Press L in the PowerShell console to open a new session.`;
    return;
  }
  $('boot').hidden = true;
  $('app').hidden = false;
  wire();
  renderNav();
  try { state.conn = await api.get('/api/connection'); } catch (e) { reportError('Could not read the connection state', e); }
  renderConnection();
  status.set('info', state.conn.connected ? `Connected to ${state.conn.tenant}.` : 'Ready. Connect to Exchange Online to load data.');
  switchView('RoleGroups');
}

boot();

// Exposed for the demo walk tests only.
export const _test = { state, switchView, openModal };
