// View definitions: title, description, columns, chips. Behaviour lives in app.js.

// Colour only where it carries meaning. A badge function returns a tone or null (plain text).
const REACH = (v) => (v === 'Whole organization' ? 'warn' : null);
const CHANGE = (v) => ({ Added: 'ok', Modified: 'warn', Removed: 'err' }[v] || null);
const EAC_NOTE = 'Direct assignment: not listed in the Exchange admin center (Roles > Admin roles shows role groups only). Visible via Get-ManagementRoleAssignment.';
const isCustom = (row) => row.Origin === 'Custom';
/** PowerShell single-quoted string. */
const q = (v) => `'${String(v ?? '').replace(/'/g, "''")}'`;

export const NAV_GROUPS = [
  { label: 'Directory', views: ['RoleGroups', 'Roles', 'Assignments', 'Applications', 'Scopes'] },
  { label: 'Lookup', views: ['UserRights', 'Commands', 'MyCmdlets'] },
  { label: 'Analysis', views: ['Visualizer', 'Drift', 'Audit'] }
];

export const VIEWS = {
  RoleGroups: {
    nav: 'Role groups', icon: 'users', crumbs: 'RBAC / Role Groups', title: 'Role groups', kind: 'Role group', noun: 'role group',
    desc: 'Universal Security Groups that bundle roles, members and scopes.',
    note: 'An orange bar marks a custom group. Built-in groups come with Exchange Online.',
    custom: isCustom,
    command: (r) => `Get-RoleGroup -Identity ${q(r.Name)}`,
    columns: [
      { key: 'Name', header: 'Name', width: 300 },
      { key: 'MemberCount', header: 'Members', width: 90, align: 'right', format: 'number' },
      { key: 'RoleCount', header: 'Roles', width: 80, align: 'right', format: 'number' },
      { key: 'Description', header: 'Description', muted: true }
    ],
    chips: [['all', 'All'], ['built-in', 'Built-in'], ['custom', 'Custom'], ['empty', 'No members']],
    chipMatch: (row, chip) => chip === 'built-in' ? row.Origin === 'Built-in' : chip === 'custom' ? row.Origin === 'Custom' : chip === 'empty' ? !row.MemberCount : true
  },
  Roles: {
    nav: 'Roles', icon: 'id-badge', crumbs: 'RBAC / Management Roles', title: 'Roles', kind: 'Role', noun: 'role',
    desc: 'Containers of cmdlets and parameters that grant capabilities.',
    note: 'An orange bar marks a custom role. A custom role is a copy of a parent role with fewer cmdlets.',
    custom: isCustom,
    command: (r) => `Get-ManagementRole -Identity ${q(r.Name)}`,
    columns: [
      { key: 'Name', header: 'Name', width: 280 },
      { key: 'RoleType', header: 'Type', width: 190 },
      { key: 'Parent', header: 'Parent role', width: 200 },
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
    note: 'Each row binds one role to one assignee, with a read and a write scope. Disabled rows are in italics.',
    command: (r) => `Get-ManagementRoleAssignment -Identity ${q(r.Name)}`,
    columns: [
      { key: 'Name', header: 'Name', width: 280 },
      { key: 'Role', header: 'Role', width: 210 },
      { key: 'RoleAssignee', header: 'Assignee', width: 200 },
      { key: 'RoleAssigneeType', header: 'Assignee type', width: 140, tip: EAC_NOTE, tipSkip: 'RoleGroup' },
      { key: 'RecipientReadScope', header: 'Read scope', muted: true },
      { key: 'RecipientWriteScope', header: 'Write scope' }
    ],
    chips: [['all', 'All'], ['enabled', 'Enabled'], ['disabled', 'Disabled']],
    chipMatch: (row, chip) => chip === 'enabled' ? row.Enabled !== false : chip === 'disabled' ? row.Enabled === false : true
  },
  Applications: {
    nav: 'Applications', icon: 'cube', crumbs: 'RBAC / Applications', title: 'Applications', kind: 'Application', noun: 'application assignment',
    desc: 'Service principals that hold an Exchange application role (RBAC for Applications), and where each one applies.',
    note: 'An orange bar marks a custom application role. Whole organization means no scope limits the app.',
    custom: (r) => /Custom/.test(r.RoleOrigin || ''),
    command: (r) => (r.Name ? `Get-ManagementRoleAssignment -Identity ${q(r.Name)}` : ''),
    columns: [
      { key: 'Application', header: 'Application', width: 240 },
      { key: 'Role', header: 'Role', width: 240 },
      { key: 'Reach', header: 'Applies to', width: 160, badge: REACH },
      { key: 'Scope', header: 'Scope' },
      { key: 'Created', header: 'Created', width: 110, format: 'date' },
      { key: 'Enabled', header: 'Enabled', width: 90 }
    ],
    chips: [['all', 'All'], ['org', 'Whole organization'], ['scoped', 'Scoped'], ['custom', 'Custom role']],
    chipMatch: (row, chip) => chip === 'org' ? row.Reach === 'Whole organization' : chip === 'scoped' ? row.Reach === 'Scoped' : chip === 'custom' ? /Custom/.test(row.RoleOrigin) : true
  },
  Scopes: {
    nav: 'Scopes', icon: 'crosshairs', crumbs: 'RBAC / Management Scopes', title: 'Scopes', kind: 'Scope', noun: 'scope',
    desc: 'Where a role applies: recipient or server filters.',
    note: 'An orange bar marks a custom scope. Implicit scopes come from the role itself.',
    custom: isCustom,
    command: (r) => (/Implicit/i.test(r.ScopeRestrictionType || '') ? '' : `Get-ManagementScope -Identity ${q(r.Name)}`),
    columns: [
      { key: 'Name', header: 'Name', width: 240 },
      { key: 'ScopeRestrictionType', header: 'Type', width: 170 },
      { key: 'RecipientRoot', header: 'OU', width: 200 },
      { key: 'FilterSummary', header: 'Recipient filter', mono: true }
    ],
    chips: [['all', 'All'], ['implicit', 'Implicit'], ['recipient', 'Recipient'], ['server', 'Server']],
    chipMatch: (row, chip) => chip === 'all' || String(row.ScopeRestrictionType || '').toLowerCase().includes(chip)
  },
  UserRights: {
    nav: 'User rights', icon: 'user-shield', crumbs: 'RBAC / User Rights', title: 'User rights', kind: 'User right', lookup: 'user',
    note: 'Type a user and press Enter. Each row is one role the user holds, and how it is granted.',
    command: (r) => (r.Assignment ? `Get-ManagementRoleAssignment -Identity ${q(r.Assignment)}` : ''),
    desc: 'Effective permissions for a user: what they can run, where.',
    placeholder: 'user@contoso.com, then Enter',
    columns: [
      { key: 'User', header: 'User', width: 220 },
      { key: 'Role', header: 'Role', width: 220 },
      { key: 'Via', header: 'Granted via', width: 220 },
      { key: 'ReadScope', header: 'Read scope', width: 180, muted: true },
      { key: 'WriteScope', header: 'Write scope' }
    ]
  },
  Commands: {
    nav: 'Command lookup', icon: 'terminal', crumbs: 'RBAC / Command Lookup', title: 'Command lookup', kind: 'Role', lookup: 'cmdlet',
    note: 'Type a cmdlet and press Enter. An orange bar marks a custom role.',
    custom: isCustom,
    command: (r) => `Get-ManagementRole -Identity ${q(r.RoleName)}`,
    desc: 'Reverse lookup: which roles grant a given cmdlet?',
    placeholder: 'Set-Mailbox, then Enter',
    columns: [
      { key: 'RoleName', header: 'Role', width: 280 },
      { key: 'RoleType', header: 'Type', width: 190 },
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
