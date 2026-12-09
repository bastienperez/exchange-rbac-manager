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
import { VIEWS, NAV_GROUPS, VIZ_PICK_COLUMNS } from './views.js';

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
  loading: 0
};

let table, details, log, status, viz;
let vizShifted = false;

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
  $('conn-dot').className = 'dot ' + (c.connected ? 'dot-ok' : 'dot-off');
  $('conn-text').textContent = c.connected ? 'Connected' : 'Not connected';
  $('conn-tenant').textContent = c.connected ? c.tenant : '';
  $('btn-connect').disabled = c.connected;
  $('btn-disconnect').disabled = !c.connected;
  $('mod-version').textContent = c.moduleVersion ? `Module v${c.moduleVersion}` : '';
  $('status-exo').textContent = c.exoVersion ? `ExchangeOnlineManagement ${c.exoVersion}` : (c.demo ? 'Demo session' : '');
  $('demo-banner').hidden = !c.demo;
  $('opt-device-row').hidden = c.platform === 'windows';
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
      const b = el('button', { type: 'button', class: 'nav-item', 'data-view': key, text: VIEWS[key].nav });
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
  details.hide();
  hideSuggest();
  const isViz = key === 'Visualizer';
  $('grid-host').hidden = isViz;
  $('viz-host').hidden = !isViz;
  $('search-wrap').hidden = isViz;
  $('grid-mods').hidden = isViz;
  $('tg-filter').setAttribute('aria-pressed', 'false');
  const search = $('search');
  search.value = v.lookup ? (opts.lookup ?? state.lookup[key] ?? '') : (state.search[key] || '');
  search.placeholder = v.placeholder || 'Search';
  if (!isViz) table.setColumns(v.columns);
  renderChips();
  renderTools();
  renderActionBar(null);
  if (isViz) { $('status-count').textContent = ''; return enterVisualizer(opts); }
  if (v.lookup && opts.lookup) return runLookup(opts.lookup);
  loadView(false).then(() => {
    if (opts.select) {
      const ok = table.selectBy('Name', opts.select);
      if (!ok) status.set('warn', `"${opts.select}" is not in the current list. Clear the filters and try again.`);
    }
  });
}

function renderChips() {
  const v = VIEWS[state.view];
  const host = $('chips');
  clear(host);
  host.hidden = !v.chips;
  if (!v.chips) return;
  if (!state.chip[state.view]) state.chip[state.view] = v.chips[0][0];
  for (const [key, label] of v.chips) {
    const b = el('button', { type: 'button', class: 'chip', 'aria-pressed': String(state.chip[state.view] === key), text: label });
    b.addEventListener('click', () => {
      state.chip[state.view] = key;
      renderChips();
      if (v.chipReloads) loadView(true); else applyFilters();
    });
    host.append(b);
  }
}

/* ---------------------------------------------------------------- data */

const LOADERS = {
  RoleGroups: () => api.get('/api/rolegroups'),
  Roles: async () => { const r = await api.get('/api/roles'); state.cache.roles = r; return r; },
  Assignments: async () => { const r = await api.get('/api/assignments'); state.cache.assignments = r; return r; },
  Applications: () => api.get('/api/applications'),
  Scopes: async () => { const r = await api.get('/api/scopes'); state.cache.scopes = r; return r; },
  MyCmdlets: async () => (await api.get('/api/session-cmdlets')).map((c) => ({ ...c, Parameters: Array.isArray(c.Parameters) ? c.Parameters.join(' | ') : c.Parameters })),
  Drift: () => api.get('/api/baseline/compare'),
  Audit: () => api.get('/api/audit', { days: state.chip.Audit || '7' })
};
const LOAD_MSG = {
  RoleGroups: 'Loading role groups', Roles: 'Loading roles', Assignments: 'Loading role assignments', Applications: 'Loading application assignments',
  Scopes: 'Loading management scopes', MyCmdlets: 'Reading the session cmdlets', Drift: 'Comparing with the built-in reference', Audit: 'Searching the admin audit log'
};

async function loadView(force) {
  const key = state.view;
  const v = VIEWS[key];
  if (key === 'Visualizer') return;
  if (v.lookup) { applyFilters(); return; }
  if (!state.conn.connected) {
    state.data[key] = [];
    applyFilters();
    status.set('warn', 'Not connected. Connect to Exchange Online to load data.');
    return;
  }
  if (!force && state.data[key]) { applyFilters(); status.set('info', `${v.title}: ${state.data[key].length} items (cached). Refresh to read again.`); return; }
  try {
    const rows = await withLoading(LOAD_MSG[key], LOADERS[key]);
    if (state.view !== key) { state.data[key] = rows; return; }
    state.data[key] = rows;
    applyFilters();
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
    ctx.assignedRoles = new Set((state.cache.assignments || []).map((a) => a.Role));
  }
  const out = rows.filter((r) => {
    if (q && !Object.entries(r).some(([k, val]) => !k.startsWith('_') && text(val).toLowerCase().includes(q))) return false;
    if (v.chipMatch && !v.chipReloads && !v.chipMatch(r, chip, ctx)) return false;
    return true;
  });
  table.setRows(out);
  updateCount();
}

function updateCount() {
  const total = (state.data[state.view] || []).length;
  const shown = table.visibleRows().length;
  status.count(null);
  $('status-count').textContent = shown === total ? `${total} items` : `${shown} of ${total} items`;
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

function button(label, onClick, kind, title) {
  const b = el('button', { type: 'button', class: 'btn' + (kind ? ' btn-' + kind : ''), text: label, title });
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

function renderTools() {
  const tools = clear($('tools'));
  const primary = clear($('primary'));
  const key = state.view;
  const refresh = () => button('Refresh', () => { if (key === 'Assignments') invalidate('assignments'); loadView(true); });
  const csv = () => button('Export CSV', exportCsv);
  switch (key) {
    case 'RoleGroups': tools.append(refresh(), csv()); primary.append(button('+ New Role Group', newRoleGroup, 'primary')); break;
    case 'Roles': tools.append(refresh(), csv()); primary.append(button('+ New Role', () => newRole(null), 'primary')); break;
    case 'Assignments': tools.append(refresh(), csv()); primary.append(button('+ New Assignment', () => newAssignment(), 'primary')); break;
    case 'Scopes': tools.append(refresh(), csv()); primary.append(button('+ New Scope', newScope, 'primary')); break;
    case 'Applications': case 'MyCmdlets': case 'Drift': tools.append(refresh(), csv()); break;
    case 'Audit': tools.append(refresh(), csv()); break;
    case 'UserRights': case 'Commands': tools.append(csv()); primary.append(button('Lookup', () => runLookup(), 'primary')); break;
    case 'Visualizer': renderVizTools(tools); break;
  }
}

function renderActionBar(row) {
  const bar = clear($('actionbar'));
  const key = state.view;
  const sel = [];
  const danger = [];
  if (row) {
    if (key === 'RoleGroups') {
      sel.push(button('Edit', () => editRoleGroup(row)), button('Copy', () => copyRoleGroup(row)), button('Visualize', () => visualizeRelated('RoleGroup', row.Name)));
      danger.push(button('Delete', () => deleteObject('role group', '/api/rolegroups', row.Name, ['RoleGroups']), 'danger'));
    } else if (key === 'Roles') {
      sel.push(button('Edit', () => editRole(row)), button('Copy', () => newRole(row, true)), button('Visualize', () => openViz('Role', row.Name)));
      danger.push(button('Delete', () => deleteObject('role', '/api/roles', row.Name, ['Roles']), 'danger'));
    } else if (key === 'Assignments') {
      sel.push(button('Edit', () => editAssignment(row)), button('Visualize', () => openViz('Assignment', row.Name)));
      danger.push(button('Delete', () => deleteObject('role assignment', '/api/assignments', row.Name, ['Assignments', 'assignments']), 'danger'));
    } else if (key === 'Scopes') {
      sel.push(button('Edit', () => editScope(row)), button('Preview members', () => previewScope(row.Name)), button('Visualize', () => visualizeRelated('Scope', row.Name)));
      danger.push(button('Delete', () => deleteObject('scope', '/api/scopes', row.Name, ['Scopes']), 'danger'));
    } else if (key === 'UserRights' && row.Assignment) {
      sel.push(button('Visualize', () => openViz('Assignment', row.Assignment)));
    } else if (key === 'Commands') {
      sel.push(button('View role', () => switchView('Roles', { select: row.RoleName })));
    }
  }
  bar.hidden = !(sel.length || danger.length);
  if (bar.hidden) return;
  bar.append(el('span', { class: 'sel-count', text: '1 selected' }), ...sel);
  if (danger.length) bar.append(el('span', { class: 'sep', 'aria-hidden': 'true' }), ...danger);
}

/* ---------------------------------------------------------------- details */

async function showRowDetails(row) {
  renderActionBar(row);
  if (!row) { details.hide(); return; }
  const v = VIEWS[state.view];
  const header = Object.fromEntries((v.columns || []).map((c) => [c.key, c.header]));
  const rows = Object.entries(row).filter(([k]) => !k.startsWith('_')).map(([k, val]) => ({ key: header[k] || k, value: val }));
  const title = row.Name || row.Cmdlet || row.User || row.RoleName || row.Application || '';
  details.show({ badge: v.badge, title, rows });
  try {
    if (state.view === 'Roles') {
      const entries = await api.get('/api/roles/entries', { name: row.Name });
      if (details.isOpen()) details.addSection(`Cmdlets (${entries.length})`, entries.map((e) => ({ text: e.ShortName, nav: { view: 'Commands', name: e.ShortName } })));
    } else if (state.view === 'Scopes') {
      const used = await api.get('/api/related', { kind: 'Scope', name: row.Name });
      if (details.isOpen()) details.addSection(`Used by (${used.length} assignments)`, used.map((a) => ({ text: `${a.Name} [${a.Usage} → ${a.Role}]`, nav: { view: 'Assignments', name: a.Name } })));
    }
  } catch (e) { reportError('Could not read details', e); }
}

function navigate(nav) {
  if (!nav) return;
  const view = nav.view;
  if (VIEWS[view] && VIEWS[view].lookup) switchView(view, { lookup: nav.name });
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
    $('view-title').textContent = `RBAC Visualizer: ${model.meta.title}`;
    $('crumbs').textContent = `RBAC / Visualizer / ${kind}`;
    $('view-desc').textContent = kind === 'Assignment'
      ? 'One assignment in the centre, three spokes out: Role, Assignee, Scope.'
      : kind === 'User' ? 'Every role the account holds, with how it is granted and where it applies.'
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
  tools.append(
    button('Assignment…', pickVizAssignment),
    button('User…', pickVizUser),
    button('Role…', pickVizRole),
    el('span', { class: 'sep', 'aria-hidden': 'true' }),
    button('Zoom in', () => viz.zoom(1.2)),
    button('Zoom out', () => viz.zoom(1 / 1.2)),
    button('Center', () => viz.center()),
    button(viz && viz.membersOpen() ? 'Hide scope members' : 'Scope members', toggleMembers, null, isAssign ? '' : 'Pick an assignment to visualize first.'),
    button(`Layout: ${viz ? viz.layoutName() : 'Blocks'}`, (e) => { e.currentTarget.textContent = `Layout: ${viz.cycleLayout()}`; }),
    el('span', { class: 'sep', 'aria-hidden': 'true' }),
    button('Export PNG', exportPng),
    button('Export HTML', exportHtml)
  );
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
  if (!details.isOpen()) { viz.panBy(-180); vizShifted = true; }
  details.show({ badge: node.badge || node.type.toUpperCase(), title: node.label, rows: (node.rows || []).map((r) => ({ key: r.key, value: r.value })), nav: node.nav });
  if (node.cmdletsRole) {
    try {
      const entries = await api.get('/api/roles/entries', { name: node.cmdletsRole });
      if (details.isOpen()) details.addSection(`Cmdlets (${entries.length})`, entries.map((e) => ({ text: `${e.ShortName} (${e.Group})`, nav: { view: 'Commands', name: e.ShortName } })));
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
    onClose: () => { if (vizShifted && state.view === 'Visualizer') viz.panBy(180); vizShifted = false; }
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

  $('tg-filter').addEventListener('click', (e) => {
    const on = e.currentTarget.getAttribute('aria-pressed') !== 'true';
    e.currentTarget.setAttribute('aria-pressed', String(on));
    table.setFilterRow(on);
    updateCount();
  });
  $('tg-wrap').addEventListener('click', (e) => {
    const on = e.currentTarget.getAttribute('aria-pressed') !== 'true';
    e.currentTarget.setAttribute('aria-pressed', String(on));
    table.setWrap(on);
  });
  $('btn-autofit').addEventListener('click', () => table.autoFit());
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
    if (e.key === '/' && !['INPUT', 'TEXTAREA'].includes(document.activeElement.tagName) && !$('search-wrap').hidden) {
      e.preventDefault();
      $('search').focus();
    } else if (e.key === 'Escape' && details.isOpen() && document.activeElement.tagName !== 'INPUT') {
      details.hide();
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
