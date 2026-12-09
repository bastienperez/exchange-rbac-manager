// Forms and pickers. Each returns a Promise with the form result, or null on cancel.
// They only collect input. The caller runs the dry-run, preview and write.

import { el, clear, text, debounce } from './util.js';
import { openModal } from './modal.js';
import { createTable } from './table.js';
import { downloadCsv } from './export.js';

let uid = 0;
const nextId = (p) => `${p}-${++uid}`;

function field(label, control, hint) {
  const id = control.id || (control.id = nextId('f'));
  return el('div', { class: 'field' }, el('label', { for: id, text: label }), control, hint ? el('div', { class: 'hint', text: hint }) : null);
}

function input(value = '', attrs = {}) {
  const i = el('input', { type: 'text', autocomplete: 'off', spellcheck: 'false', ...attrs });
  i.value = value || '';
  return i;
}

function area(value = '', attrs = {}) {
  const t = el('textarea', { rows: '3', spellcheck: 'false', ...attrs });
  t.value = value || '';
  return t;
}

function datalist(values) {
  const dl = el('datalist', { id: nextId('dl') });
  for (const v of values || []) dl.append(el('option', { value: v }));
  return dl;
}

/** Editable list: a text box with suggestions, Add, and removable items. */
function listEditor(label, initial, { suggestions = [], suggest, placeholder } = {}) {
  const items = [...new Set((initial || []).filter(Boolean))];
  const dl = datalist(suggestions);
  const box = input('', { list: dl.id, placeholder: placeholder || '', class: 'no-enter' });
  const add = el('button', { type: 'button', class: 'btn btn-small', text: 'Add' });
  const ul = el('ul', { class: 'list-edit', 'aria-label': label });
  const render = () => {
    clear(ul);
    if (!items.length) ul.append(el('li', { class: 'muted', text: 'None' }));
    items.forEach((v, i) => {
      const rm = el('button', { type: 'button', class: 'icon-btn', 'aria-label': `Remove ${v}`, text: '×' });
      rm.addEventListener('click', () => { items.splice(i, 1); render(); });
      ul.append(el('li', {}, el('span', { text: v }), rm));
    });
  };
  const doAdd = () => {
    const v = box.value.trim();
    if (v && !items.some((x) => x.toLowerCase() === v.toLowerCase())) items.push(v);
    box.value = '';
    render();
    box.focus();
  };
  add.addEventListener('click', doAdd);
  box.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); doAdd(); } });
  if (suggest) {
    box.addEventListener('input', debounce(async () => {
      const q = box.value.trim();
      if (q.length < 2) return;
      const values = await suggest(q).catch(() => []);
      clear(dl);
      for (const v of values) dl.append(el('option', { value: v }));
    }, 120));
  }
  render();
  const wrap = el('div', { class: 'field' },
    el('label', { for: box.id || (box.id = nextId('f')), text: label }),
    el('div', { class: 'row' }, box, add), dl, ul);
  return { node: wrap, values: () => [...items] };
}

function errorLine() {
  return el('div', { class: 'form-error', role: 'alert', hidden: true });
}
function fail(errNode, msg) {
  errNode.textContent = msg;
  errNode.hidden = false;
  return false;
}

/** Role group form. mode: new, edit, copy. */
export function roleGroupForm({ mode, source, roleNames }) {
  const isEdit = mode === 'edit';
  const isCopy = mode === 'copy';
  const name = input(isCopy ? `${source.Name} - Copy` : (source && source.Name) || '', isEdit ? { readonly: true } : {});
  let descValue = (source && source.Description) || '';
  if (isCopy) descValue = source.Description ? `${source.Description} (copy of ${source.Name})` : '';
  const desc = area(descValue);
  const roles = listEditor('Roles', source ? source.Roles : [], { suggestions: roleNames, placeholder: 'Role name' });
  const members = listEditor('Members (UPN or alias)', source ? source.Members : [], { placeholder: 'user@contoso.com' });
  const include = el('input', { type: 'checkbox', id: nextId('f') });
  const err = errorLine();
  let result = null;
  const title = isEdit ? `Edit role group: ${source.Name}` : isCopy ? `Copy role group: ${source.Name}` : 'New role group';
  return openModal({
    title,
    width: '620px',
    build(body) {
      body.append(field(isCopy ? 'New name' : 'Name', name), field('Description', desc));
      if (isCopy) {
        body.append(el('p', { class: 'hint', text: 'The copy takes the roles and scopes of the source. The lists below are shown for reference and cannot be changed here.' }));
        const ro = (label, values) => el('div', { class: 'field' }, el('div', { class: 'label', text: label }),
          el('ul', { class: 'list-edit readonly' }, ...(values && values.length ? values : ['None']).map((v) => el('li', { text: v }))));
        body.append(ro('Roles', source.Roles), ro('Members', source.Members),
          el('label', { class: 'check' }, include, ' Include members from the source'));
      } else {
        body.append(roles.node, members.node);
      }
      body.append(err);
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: isEdit ? 'Review changes' : isCopy ? 'Review copy' : 'Review',
        kind: 'primary',
        default: true,
        onClick: (close) => {
          if (!name.value.trim()) return fail(err, 'Enter a name.');
          result = { name: name.value.trim(), description: desc.value, roles: roles.values(), members: members.values(), includeMembers: include.checked };
          close(result);
          return false;
        }
      }
    ]
  });
}

/** Role form. mode: new, edit, copy. */
export function roleForm({ mode, source, roleNames, cmdlets, suggest }) {
  const isEdit = mode === 'edit';
  const isCopy = mode === 'copy';
  const name = input(isCopy ? `${source.Name} - Copy` : isEdit ? source.Name : '', isEdit ? { readonly: true } : {});
  const parentDl = datalist(roleNames);
  const parent = input(isEdit ? source.Parent : isCopy ? source.Name : (source && source.Name) || '', { list: parentDl.id, readonly: isEdit || isCopy });
  let descValue = isEdit ? source.Description : '';
  if (isCopy) descValue = source.Description ? `${source.Description} (copy of ${source.Name})` : '';
  const desc = area(descValue);
  const cmdList = isEdit ? listEditor(`Cmdlets (${(cmdlets || []).length})`, cmdlets, { suggest, placeholder: 'Cmdlet name' }) : null;
  const err = errorLine();
  return openModal({
    title: isEdit ? `Edit role: ${source.Name}` : isCopy ? `Copy role: ${source.Name}` : 'New role',
    width: '620px',
    build(body) {
      body.append(field('Name', name), field('Parent role', parent, isCopy ? 'A copy is a new role whose parent is the source role.' : ''), parentDl, field('Description', desc));
      if (cmdList) body.append(cmdList.node);
      body.append(err);
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: 'Review',
        kind: 'primary',
        default: true,
        onClick: (close) => {
          if (!name.value.trim()) return fail(err, 'Enter a name.');
          if (!isEdit && !parent.value.trim()) return fail(err, 'Pick a parent role.');
          close({ name: name.value.trim(), parent: parent.value.trim(), description: desc.value, cmdlets: cmdList ? cmdList.values() : null });
          return false;
        }
      }
    ]
  });
}

/** New assignment form. */
export function assignmentForm({ roleNames, scopeNames, role }) {
  const name = input('');
  const roleDl = datalist(roleNames);
  const roleBox = input(role || '', { list: roleDl.id });
  const kind = el('select', {}, ...['SecurityGroup', 'User', 'Computer', 'Policy', 'App'].map((k) => el('option', { value: k, text: k })));
  const assignee = input('', { placeholder: 'user@contoso.com, alias or DN' });
  const ou = input('', { placeholder: 'OU distinguished name' });
  const scopeDl = datalist(scopeNames);
  const scope = input('', { list: scopeDl.id, placeholder: 'Management scope name' });
  const err = errorLine();
  return openModal({
    title: 'New role assignment',
    width: '600px',
    build(body) {
      body.append(field('Assignment name', name), field('Role', roleBox), roleDl, field('Assignee kind', kind),
        field('Assignee', assignee), field('Recipient OU scope (optional)', ou), field('Custom write scope (optional)', scope, 'Use an OU scope or a custom scope, not both.'), scopeDl, err);
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: 'Review',
        kind: 'primary',
        default: true,
        onClick: (close) => {
          if (!name.value.trim() || !roleBox.value.trim() || !assignee.value.trim()) return fail(err, 'Name, role and assignee are required.');
          if (ou.value.trim() && scope.value.trim()) return fail(err, 'Use an OU scope or a custom scope, not both.');
          close({
            name: name.value.trim(), role: roleBox.value.trim(), assigneeKind: kind.value, assignee: assignee.value.trim(),
            recipientOrganizationalUnitScope: ou.value.trim(), customRecipientWriteScope: scope.value.trim()
          });
          return false;
        }
      }
    ]
  });
}

const PREDEFINED = ['Organization', 'Self', 'MyGAL', 'MyDirectReports', 'MyDistributionGroups', 'NotApplicable'];

/** Edit assignment: write scope mode and Enabled. */
export function editAssignmentForm({ row, scopeNames }) {
  const mode = el('select', {},
    el('option', { value: 'keep', text: 'Keep current' }), el('option', { value: 'relative', text: 'Predefined' }),
    el('option', { value: 'custom', text: 'Custom scope' }), el('option', { value: 'ou', text: 'Organizational unit (DN)' }),
    el('option', { value: 'clear', text: 'Clear custom scope' }));
  const predefined = el('select', {}, ...PREDEFINED.map((v) => el('option', { value: v, text: v })));
  const scopeDl = datalist(scopeNames);
  const custom = input(row.CustomRecipientWriteScope || '', { list: scopeDl.id });
  const ou = input('', { placeholder: 'OU distinguished name' });
  const enabled = el('input', { type: 'checkbox', id: nextId('f') });
  enabled.checked = row.Enabled !== false;
  const note = el('p', { class: 'note-danger', text: 'The custom write scope will be removed. The role then applies to its implicit scope.' });
  const err = errorLine();
  const slots = { relative: field('Predefined scope', predefined), custom: field('Scope name', custom), ou: field('OU', ou), clear: note };
  const sync = () => { for (const [k, n] of Object.entries(slots)) n.hidden = mode.value !== k; };
  mode.addEventListener('change', sync);
  return openModal({
    title: 'Edit role assignment',
    width: '540px',
    build(body) {
      const ro = (k, v) => el('div', { class: 'ro' }, el('span', { class: 'muted', text: k }), el('span', { text: v || '-' }));
      body.append(ro('Assignment', row.Name), ro('Role', row.Role), ro('Assignee', `${row.RoleAssignee} (${row.RoleAssigneeType})`),
        ro('Read scope', `${row.RecipientReadScope || '-'} (implicit, from the role)`), ro('Write scope', row.RecipientWriteScope),
        field('Write scope', mode), slots.relative, slots.custom, scopeDl, slots.ou, slots.clear,
        el('label', { class: 'check' }, enabled, ' Enabled'), err);
      sync();
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: 'Review',
        kind: 'primary',
        default: true,
        onClick: (close) => {
          const out = { name: row.Name, mode: mode.value };
          if (mode.value === 'relative') out.value = predefined.value;
          if (mode.value === 'custom') { if (!custom.value.trim()) return fail(err, 'Pick or type a scope name.'); out.value = custom.value.trim(); }
          if (mode.value === 'ou') { if (!ou.value.trim()) return fail(err, 'Enter the OU distinguished name.'); out.value = ou.value.trim(); }
          if (enabled.checked !== (row.Enabled !== false)) out.enabled = enabled.checked;
          if (out.mode === 'keep' && out.enabled === undefined) return fail(err, 'Nothing to update.');
          close(out);
          return false;
        }
      }
    ]
  });
}

/** Scope form. mode: new, edit. */
export function scopeForm({ mode, source }) {
  const isEdit = mode === 'edit';
  const name = input(isEdit ? source.Name : '', isEdit ? { readonly: true } : {});
  const newName = input(isEdit ? source.Name : '');
  const root = input(isEdit ? source.RecipientRoot : '', { placeholder: 'contoso.com/Sales' });
  const filter = area(isEdit ? source.RecipientFilter || source.FilterSummary : '', { placeholder: "Department -eq 'Sales'" });
  const err = errorLine();
  return openModal({
    title: isEdit ? `Edit scope: ${source.Name}` : 'New management scope',
    width: '600px',
    build(body) {
      body.append(field('Name', name));
      if (isEdit) body.append(field('New name', newName));
      body.append(field('Recipient root (OU)', root), field('Recipient restriction filter (OPATH)', filter), err);
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: 'Review',
        kind: 'primary',
        default: true,
        onClick: (close) => {
          if (!name.value.trim()) return fail(err, 'Enter a name.');
          if (!isEdit && !root.value.trim() && !filter.value.trim()) return fail(err, 'Provide a recipient root, a filter, or both.');
          const out = { name: name.value.trim() };
          if (isEdit) {
            if (newName.value.trim() && newName.value.trim() !== source.Name) out.newName = newName.value.trim();
            if (root.value.trim() !== (source.RecipientRoot || '')) out.recipientRoot = root.value.trim();
            if (filter.value.trim() !== (source.RecipientFilter || source.FilterSummary || '')) out.recipientRestrictionFilter = filter.value.trim();
            if (Object.keys(out).length === 1) return fail(err, 'Nothing to update.');
          } else {
            out.recipientRoot = root.value.trim();
            out.recipientRestrictionFilter = filter.value.trim();
          }
          close(out);
          return false;
        }
      }
    ]
  });
}

/** Searchable picker. items: rows. columns: table columns. Resolves the picked row. */
export function pickFromList({ title, subtitle, items, columns, okLabel = 'Visualize', initialSearch = '' }) {
  let table = null;
  const search = input(initialSearch, { type: 'search', placeholder: 'Search', class: 'no-enter' });
  const count = el('span', { class: 'badge badge-neutral' });
  const apply = () => {
    const q = search.value.trim().toLowerCase();
    const rows = q ? items.filter((r) => columns.some((c) => text(r[c.key]).toLowerCase().includes(q))) : items;
    table.setRows(rows);
    count.textContent = `${rows.length} of ${items.length}`;
  };
  return openModal({
    title,
    subtitle,
    width: '820px',
    className: 'modal-tall',
    build(body, close) {
      const host = el('div', { class: 'picker-grid' });
      body.append(el('div', { class: 'row' }, search, count), host);
      table = createTable(host, { onOpen: (row) => close(row) });
      table.setColumns(columns);
      apply();
      search.addEventListener('input', debounce(apply, 150));
      search.addEventListener('keydown', (e) => { if (e.key === 'ArrowDown') { e.preventDefault(); table.focus(); } });
    },
    buttons: [
      { label: 'Cancel', value: null },
      {
        label: okLabel,
        kind: 'primary',
        default: true,
        onClick: (close) => {
          const row = table.selected() || (table.visibleRows().length === 1 ? table.visibleRows()[0] : null);
          if (row) close(row);
          return false;
        }
      }
    ]
  });
}

/** One text box. */
export function askText({ title, label, placeholder, okLabel = 'OK' }) {
  const box = input('', { placeholder });
  const err = errorLine();
  return openModal({
    title,
    width: '460px',
    build(body) { body.append(field(label, box), err); },
    buttons: [
      { label: 'Cancel', value: null },
      { label: okLabel, kind: 'primary', default: true, onClick: (close) => { if (!box.value.trim()) return fail(err, 'Enter a value.'); close(box.value.trim()); return false; } }
    ]
  });
}

/** Scope member preview dialog. data: Get-RBACScopeMembers output. */
export function scopePreview(data, fileName) {
  const rows = data.Recipients || [];
  return openModal({
    title: `Scope preview: ${data.Name}`,
    subtitle: data.RecipientRoot ? `OU: ${data.RecipientRoot}` : 'Organization-wide',
    width: '860px',
    className: 'modal-tall',
    build(body) {
      body.append(field('Recipient filter', area(data.RecipientFilter || '(none)', { readonly: true, rows: '2' })));
      const label = data.Resolvable
        ? `${rows.length} recipient(s)${data.Truncated ? `, truncated at ${data.Cap}` : ''}`
        : 'This scope has no recipient filter or root to preview.';
      body.append(el('p', {}, el('span', { class: 'badge badge-neutral', text: label })));
      const host = el('div', { class: 'picker-grid' });
      body.append(host);
      const t = createTable(host);
      t.setColumns([
        { key: 'Name', header: 'Name', width: 200 }, { key: 'RecipientTypeDetails', header: 'Type', width: 170 },
        { key: 'PrimarySmtpAddress', header: 'Primary SMTP', width: 240 }, { key: 'OrganizationalUnit', header: 'OU' }
      ]);
      t.setRows(rows);
    },
    buttons: [
      { label: 'Export CSV', onClick: () => { downloadCsv(rows, fileName); return false; } },
      { label: 'Close', kind: 'primary', value: true, default: true }
    ]
  });
}
