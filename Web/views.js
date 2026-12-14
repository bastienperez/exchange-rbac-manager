// View definitions: title, description, columns, chips. Behaviour lives in app.js.

// Colour only where it carries meaning. A badge function returns a tone or null (plain text).
const REACH = (v) => (v === 'Whole organization' ? 'warn' : null);
const CHANGE = (v) => ({ Added: 'ok', Modified: 'warn', Removed: 'err' }[v] || null);
const EAC_NOTE = 'Direct assignment: not listed in the Exchange admin center (Roles > Admin roles shows role groups only). Visible via Get-ManagementRoleAssignment.';
const isCustom = (row) => row.Origin === 'Custom';
// Technical role groups that Microsoft synchronises from Entra ID (TenantAdmins_-120969450,
// RIM-MailboxAdmins<guid>...). They carry a numeric or GUID suffix and are not managed in Exchange.
// Exchange may report them as Custom, so the name pattern wins over Origin.
const isSynced = (row) => /(_-?\d{6,}|[0-9a-f]{32})$/i.test(String(row.Name || ''));
const isOwnCustom = (row) => isCustom(row) && !isSynced(row);
// Role assignments.
const ASSIGNEE_TYPES = { RoleGroup: 'Role group', RoleAssignmentPolicy: 'Assignment policy', ServicePrincipal: 'Application', PartnerLinkedRoleGroup: 'Partner group', User: 'User', SecurityGroup: 'Security group' };
export const assigneeTypeLabel = (v) => ASSIGNEE_TYPES[v] || String(v || '');
// Exchange cuts names at 64 characters, so a delegating name may end on '-Delegati'.
export const isDelegating = (r) => {
  const n = String(r.Name || '');
  if (/-Delegating$/.test(n)) return true;
  const m = n.match(/-(D[a-z]{2,9})$/);
  return Boolean(m && n.length >= 60 && 'Delegating'.startsWith(m[1]));
};
/** The scope that really limits writes: a named custom, resource, exclusive, OU or AU scope before the built-in label. */
export const writeScopeOf = (r) => {
  const named = r.CustomRecipientWriteScope || r.CustomResourceScope || r.ExclusiveRecipientWriteScope || r.RecipientAdministrativeUnitScope || r.RecipientOrganizationalUnitScope;
  if (named) return String(named);
  if (/^(NoScope|None)$/.test(String(r.RecipientWriteScope || ''))) return 'Read only';
  return String(r.RecipientWriteScope || '').replace(/^Custom: /, '').replace(/ \(Filter: .*\)$/, '');
};
export const hasCustomScope = (r) => Boolean(r.CustomRecipientWriteScope || r.CustomResourceScope || r.ExclusiveRecipientWriteScope || r.RecipientAdministrativeUnitScope || r.RecipientOrganizationalUnitScope || r.CustomRecipientReadScope || r.CustomConfigWriteScope);
const isDefaultScope = (v) => v === 'Organization' || v === 'Read only';
export const assigneeName = (r) => r.AssigneeDisplayName || r.RoleAssignee;
const assignmentRank = (r) => (hasCustomScope(r) ? 0 : r.RoleAssigneeType === 'ServicePrincipal' ? 1 : isDelegating(r) ? 3 : 2);
// Scopes.
const isTrue = (v) => v === true || v === 'True' || v === 'true';
export const scopeTypeLabel = (v) => String(v || '').replace(/Scope$/, '') || '-';
const groupRank =(row) => (isOwnCustom(row) ? 0 : isSynced(row) ? 2 : 1);
/** PowerShell single-quoted string. */
const q = (v) => `'${String(v ?? '').replace(/'/g, "''")}'`;

export const NAV_GROUPS = [
  { label: 'Directory', views: ['UserRights', 'RoleGroups', 'Roles', 'Assignments', 'Applications', 'Scopes'] },
  { label: 'Lookup', views: ['Commands', 'MyCmdlets'] },
  { label: 'Analysis', views: ['Visualizer', 'Drift', 'Audit'] }
];

export const VIEWS = {
  RoleGroups: {
    nav: 'Role groups', icon: 'users', crumbs: 'RBAC / Role Groups', title: 'Role groups', kind: 'Role group', noun: 'role group',
    desc: 'Universal Security Groups that bundle roles, members and scopes.',
    custom: isOwnCustom,
    synced: isSynced,
    tags: (r) => (isOwnCustom(r) ?[['Custom', 'warn']] : isSynced(r) ? [['Synced', 'neutral']] : []),
    // Custom groups first, then built-in, then the synced technical groups; by name inside each.
    order: (a, b) => groupRank(a) - groupRank(b) || String(a.Name).localeCompare(String(b.Name), undefined, { sensitivity: 'base' }),
    command: (r) => `Get-RoleGroup -Identity ${q(r.Name)}`,
    columns: [
      { key: 'Name', header: 'Name', width: 340 },
      { key: 'MemberCount', header: 'Members', width: 90, align: 'right', format: 'number' },
      { key: 'RoleCount', header: 'Roles', width: 80, align: 'right', format: 'number' },
      { key: 'Description', header: 'Description', muted: true }
    ],
    chips: [['all', 'All'], ['built-in', 'Built-in'], ['custom', 'Custom'], ['empty', 'No members']],
    chipMatch: (row, chip) => chip === 'built-in' ? !isOwnCustom(row) : chip === 'custom' ? isOwnCustom(row) : chip === 'empty' ? !row.MemberCount : true
  },
  Roles: {
    nav: 'Roles', icon: 'id-badge', crumbs: 'RBAC / Management Roles', title: 'Roles', kind: 'Role', noun: 'role',
    desc: 'Containers of cmdlets and parameters that grant capabilities.',
    note: 'A custom role is a copy of a parent role with fewer cmdlets.',
    custom: isCustom,
    tags: (r) => (isCustom(r) ? [['Custom', 'warn']] : []),
    order: (a, b) => (isCustom(b) - isCustom(a)) || String(a.Name).localeCompare(String(b.Name), undefined, { sensitivity: 'base' }),
    command: (r) => `Get-ManagementRole -Identity ${q(r.Name)}`,
    columns: [
      { key: 'Name', header: 'Name', width: 320 },
      { key: 'RoleType', header: 'Type', width: 200, mono: true, muted: true, nowrap: true },
      // Exchange returns the parent as tenant\Name: the tenant adds nothing in a single-tenant view.
      { key: 'Parent', header: 'Parent role', width: 220, show: (v) => String(v).replace(/^[^\\]+\\/, '') },
      // Filled once the assignments and the permissions are read (enrichCounts in app.js).
      { key: 'AssignmentCount', header: 'Assignments', width: 110, align: 'right', dim: (v) => !Number(v) },
      { key: 'Holders', header: 'Holders', width: 90, align: 'right', dim: (v) => !Number(v) },
      { key: 'Description', header: 'Description', muted: true }
    ],
    chips: [['all', 'All'], ['built-in', 'Built-in'], ['custom', 'Custom'], ['unassigned', 'Unassigned']],
    chipMatch: (row, chip, ctx) => {
      if (chip === 'built-in') return row.Origin === 'Built-in';
      if (chip === 'custom') return row.Origin === 'Custom';
      if (chip === 'unassigned') return !ctx.assignedRoles.has(row.Name);
      return true;
    }
  },
  Assignments: {
    nav: 'Role assignments', icon: 'link', crumbs: 'RBAC / Role Assignments', title: 'Role assignments', kind: 'Assignment', noun: 'role assignment',
    desc: 'Bindings of Role + Assignee + Scope.',
    note: 'Each row binds one role to one assignee, with a read and a write scope. Delegating rows let the assignee grant the role, not use it.',
    command: (r) => `Get-ManagementRoleAssignment -Identity ${q(r.Name)}`,
    tags: (r) => [...(isDelegating(r) ? [['Delegating', 'neutral']] : []), ...(hasCustomScope(r) ? [['Custom scope', 'warn']] : [])],
    // What stands out first: custom scopes, then applications, then the rest; delegating rows last.
    order: (a, b) => assignmentRank(a) - assignmentRank(b) || String(a.Role).localeCompare(String(b.Role), undefined, { sensitivity: 'base' }) || String(a.RoleAssignee).localeCompare(String(b.RoleAssignee)),
    columns: [
      { key: 'Role', header: 'Role', width: 300 },
      { key: 'RoleAssignee', header: 'Assignee', width: 230, display: assigneeName },
      { key: 'RoleAssigneeType', header: 'Assignee type', width: 150, show: assigneeTypeLabel, tip: EAC_NOTE, tipSkip: 'RoleGroup' },
      { key: 'RecipientWriteScope', header: 'Write scope', width: 220, display: writeScopeOf, dim: isDefaultScope },
      { key: 'RecipientReadScope', header: 'Read scope', width: 160, dim: isDefaultScope },
      { key: 'Holders', header: 'Holders', width: 90, align: 'right', dim: (v) => !Number(v) },
      { key: 'WhenCreated', header: 'Created', width: 110, format: 'date', muted: true },
      { key: 'Name', header: 'Name', width: 360, muted: true, nowrap: true }
    ],
    chips: [['all', 'All'], ['rolegroup', 'Role groups'], ['policy', 'Policies'], ['app', 'Applications'], ['delegating', 'Delegating'], ['customscope', 'Custom scope'], ['disabled', 'Disabled']],
    chipHideEmpty: ['disabled'],
    chipMatch: (row, chip) => {
      const t = String(row.RoleAssigneeType || '');
      if (chip === 'rolegroup') return /RoleGroup/.test(t);
      if (chip === 'policy') return t === 'RoleAssignmentPolicy';
      if (chip === 'app') return t === 'ServicePrincipal';
      if (chip === 'delegating') return isDelegating(row);
      if (chip === 'customscope') return hasCustomScope(row);
      if (chip === 'disabled') return row.Enabled === false;
      return true;
    }
  },
  Applications: {
    nav: 'Applications', icon: 'cube', crumbs: 'RBAC / Applications', title: 'Applications', kind: 'Application', noun: 'application assignment',
    desc: 'Service principals that hold an Exchange application role (RBAC for Applications), and where each one applies.',
    note: 'Whole organization means no scope limits the app: it can act on every mailbox.',
    tags: (r) => [...(r.Reach === 'Whole organization' ? [['Whole organization', 'warn']] : []), ...(/Custom/.test(r.RoleOrigin || '') ? [['Custom role', 'neutral']] : [])],
    // Apps that reach the whole organization first, then by app and role.
    order: (a, b) => (a.Reach === 'Whole organization' ? 0 : 1) - (b.Reach === 'Whole organization' ? 0 : 1) ||
      String(a.AppName || a.Application).localeCompare(String(b.AppName || b.Application)) || String(a.Role).localeCompare(String(b.Role)),
    command: (r) => (r.Name ? `Get-ManagementRoleAssignment -Identity ${q(r.Name)}` : ''),
    columns: [
      { key: 'Role', header: 'Role', width: 440 },
      { key: 'Application', header: 'Application', width: 220, display: (r) => r.AppName || r.Application },
      { key: 'ScopeName', header: 'Scope', width: 200, display: (r) => r.ScopeName || r.Scope, dim: isDefaultScope },
      { key: 'Created', header: 'Created', width: 110, format: 'date', muted: true },
      { key: 'Enabled', header: 'Enabled', width: 90, show: (v) => (v === 'false' || v === 'False' ? 'No' : 'Yes'), muted: true }
    ],
    chips: [['all', 'All'], ['org', 'Whole organization'], ['scoped', 'Scoped'], ['custom', 'Custom role']],
    chipMatch: (row, chip) => chip === 'org' ? row.Reach === 'Whole organization' : chip === 'scoped' ? row.Reach === 'Scoped' : chip === 'custom' ? /Custom/.test(row.RoleOrigin) : true
  },
  Scopes: {
    nav: 'Scopes', icon: 'crosshairs', crumbs: 'RBAC / Management Scopes', title: 'Scopes', kind: 'Scope', noun: 'scope',
    desc: 'Where a role applies: recipient or server filters.',
    note: 'A scope limits where a role applies. An unused scope limits nothing and can be removed.',
    tags: (r) => [...(isTrue(r.Exclusive) ? [['Exclusive', 'warn']] : []), ...(r.UsedBy === 0 ? [['Unused', 'neutral']] : [])],
    // Exclusive first (they change who can act), unused last.
    order: (a, b) => (isTrue(b.Exclusive) - isTrue(a.Exclusive)) || ((a.UsedBy === 0) - (b.UsedBy === 0)) || String(a.Name).localeCompare(String(b.Name)),
    command: (r) => (/Implicit/i.test(r.ScopeRestrictionType || '') ? '' : `Get-ManagementScope -Identity ${q(r.Name)}`),
    columns: [
      { key: 'Name', header: 'Name', width: 260 },
      { key: 'ScopeRestrictionType', header: 'Type', width: 130, show: scopeTypeLabel },
      { key: 'UsedBy', header: 'Used by', width: 90, align: 'right' },
      { key: 'RecipientRoot', header: 'OU', width: 200, hideEmpty: true },
      { key: 'FilterSummary', header: 'Filter', mono: true, nowrap: true }
    ],
    chips: [['all', 'All'], ['implicit', 'Implicit'], ['recipient', 'Recipient'], ['server', 'Server']],
    chipHideEmpty: ['implicit', 'recipient', 'server'],
    chipMatch: (row, chip) => chip === 'all' || String(row.ScopeRestrictionType || '').toLowerCase().includes(chip)
  },
  UserRights: {
    nav: 'Permissions', icon: 'user-shield', crumbs: 'RBAC / Permissions', title: 'Permissions', kind: 'Permission', noun: 'permission',
    note: 'One row per holder and role, role groups unfolded into their members. Delegating and disabled assignments are left out, and so are the rights an Entra admin role gives (Global administrator, Exchange administrator).',
    order: (a, b) => String(a.Who).localeCompare(String(b.Who), undefined, { sensitivity: 'base' }) || String(a.Role).localeCompare(String(b.Role)),
    command: (r) => (r.Assignment ? `Get-ManagementRoleAssignment -Identity ${q(r.Assignment)}` : ''),
    desc: 'Who holds which role, and where it applies.',
    placeholder: 'Name, UPN, app, role or scope',
    columns: [
      { key: 'Who', header: 'Who', width: 240 },
      { key: 'Type', header: 'Type', width: 80, muted: true },
      { key: 'Role', header: 'Role', width: 280 },
      { key: 'Via', header: 'Granted via', width: 260 },
      { key: 'WriteScope', header: 'Write scope', width: 200, dim: isDefaultScope },
      { key: 'ReadScope', header: 'Read scope', width: 150, dim: isDefaultScope },
      { key: 'Address', header: 'Address', muted: true, nowrap: true }
    ],
    chips: [['all', 'All'], ['users', 'Users'], ['apps', 'Apps'], ['groups', 'Groups'], ['viagroup', 'Via role group'], ['direct', 'Direct']],
    chipHideEmpty: ['groups'],
    chipMatch: (r, chip) => chip === 'users' ? r.Type === 'User' : chip === 'apps' ? r.Type === 'App' : chip === 'groups' ? r.Type === 'Group'
      : chip === 'viagroup' ? Boolean(r.RoleGroup) : chip === 'direct' ? !r.RoleGroup : true
  },
  Commands: {
    nav: 'Command lookup', icon: 'terminal', crumbs: 'RBAC / Command Lookup', title: 'Command lookup', kind: 'Role', lookup: 'cmdlet',
    note: 'Type a cmdlet and press Enter. Each row is a role that grants it, custom roles first.',
    custom: isCustom,
    tags: (r) => (isCustom(r) ? [['Custom', 'warn']] : []),
    order: (a, b) => (isCustom(b) - isCustom(a)) || String(a.RoleName).localeCompare(String(b.RoleName), undefined, { sensitivity: 'base' }),
    command: (r) => `Get-ManagementRole -Identity ${q(r.RoleName)}`,
    desc: 'Reverse lookup: which roles grant a given cmdlet?',
    placeholder: 'Set-Mailbox, then Enter',
    columns: [
      { key: 'RoleName', header: 'Role', width: 320 },
      { key: 'RoleType', header: 'Type', width: 260, mono: true, muted: true, nowrap: true },
      { key: 'Description', header: 'Description', muted: true }
    ]
  },
  MyCmdlets: {
    nav: 'My cmdlets', icon: 'user', crumbs: 'RBAC / My Cmdlets', title: 'My cmdlets', kind: 'Cmdlet',
    note: 'What the signed-in account can run in this PowerShell session.',
    command: (r) => `Get-Command -Name ${r.Name} -Syntax`,
    desc: 'Cmdlets the connected account can run in this session, with their parameters.',
    columns: [
      { key: 'Name', header: 'Cmdlet', width: 300, mono: true },
      { key: 'Parameters', header: 'Parameters', muted: true }
    ]
  },
  Visualizer: {
    nav: 'RBAC visualizer', icon: 'diagram-project', crumbs: 'RBAC / Visualizer', title: 'RBAC visualizer', kind: 'Node',
    desc: 'One assignment in the centre, three spokes out: Role, Assignee, Scope.'
  },
  Drift: {
    nav: 'Drift', icon: 'code-compare', crumbs: 'RBAC / Drift', title: 'Drift', kind: 'Difference',
    note: 'Differences between this tenant and the built-in reference shipped with the module.',
    desc: "How this tenant's RBAC differs from the Microsoft built-in reference shipped with the module.",
    columns: [
      { key: 'Category', header: 'Category', width: 140 },
      { key: 'Name', header: 'Name', width: 260 },
      { key: 'Change', header: 'Change', width: 110, badge: CHANGE },
      { key: 'Property', header: 'Property', width: 140 },
      { key: 'Baseline', header: 'Reference' },
      { key: 'Current', header: 'Current' }
    ],
    chips: [['all', 'All'], ['added', 'Added'], ['modified', 'Modified'], ['removed', 'Removed']],
    chipMatch: (row, chip) => chip === 'all' || String(row.Change || '').toLowerCase() === chip
  },
  Audit: {
    nav: 'Audit log', icon: 'clock-rotate-left', crumbs: 'RBAC / Audit Log', title: 'Audit log', kind: 'Audit event',
    note: 'RBAC cmdlets run in the period, newest first. The search box filters every column.',
    desc: 'Recent RBAC changes from Search-AdminAuditLog (500 results at most).',
    columns: [
      { key: 'Timestamp', header: 'Timestamp', width: 170 },
      { key: 'Caller', header: 'Caller', width: 200 },
      { key: 'Cmdlet', header: 'Cmdlet', width: 230, mono: true },
      { key: 'Object', header: 'Object', width: 260 },
      { key: 'Parameters', header: 'Parameters', muted: true }
    ],
    chips: [['7', 'Last 7 days'], ['30', 'Last 30 days'], ['90', 'Last 90 days']],
    chipReloads: true
  }
};

export const VIZ_PICK_COLUMNS = {
  assignments: [
    { key: 'Name', header: 'Assignment', width: 260 }, { key: 'Role', header: 'Role', width: 190 },
    { key: 'RoleAssignee', header: 'Assignee', width: 170 }, { key: 'RecipientWriteScope', header: 'Write Scope' }
  ],
  roles: [
    { key: 'Name', header: 'Role', width: 300 }, { key: 'RoleType', header: 'Type', width: 180 }, { key: 'Origin', header: 'Origin' }
  ]
};
