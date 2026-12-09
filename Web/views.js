// View definitions: title, description, columns, chips. Behaviour lives in app.js.

const tone = (map) => (value) => {
  for (const [k, t] of Object.entries(map)) if (String(value).toLowerCase().includes(k.toLowerCase())) return t;
  return '';
};
const ORIGIN = tone({ 'Built-in': 'green', Custom: 'blue', Implicit: 'grey' });
const ROLE_TYPE = (v) => (v === 'UnScoped' ? 'blue' : 'grey');
const ASSIGNEE = tone({ RoleGroup: 'red', ServicePrincipal: 'app', User: 'user', SecurityGroup: 'group', Policy: 'grey', Computer: 'teal' });
const REACH = tone({ 'Whole organization': 'red', Scoped: 'blue' });
const ROLE_ORIGIN = tone({ 'Built-in': 'grey', Custom: 'blue', Unknown: 'amber' });
const SCOPE_TYPE = tone({ Recipient: 'blue', Server: 'orange', Implicit: 'grey', Organization: 'grey', MyGAL: 'grey', Custom: 'blue' });
const CHANGE = tone({ Added: 'green', Modified: 'amber', Removed: 'red' });
const EAC_NOTE = 'Direct assignment: not listed in the Exchange admin center (Roles > Admin roles shows role groups only). Visible via Get-ManagementRoleAssignment.';

export const NAV_GROUPS = [
  { label: 'Directory', views: ['RoleGroups', 'Roles', 'Assignments', 'Applications', 'Scopes'] },
  { label: 'Lookup', views: ['UserRights', 'Commands', 'MyCmdlets'] },
  { label: 'Analysis', views: ['Visualizer', 'Drift', 'Audit'] }
];

export const VIEWS = {
  RoleGroups: {
    nav: 'Role Groups', crumbs: 'RBAC / Role Groups', title: 'Role Groups', badge: 'ROLE GROUP',
    desc: 'Universal Security Groups that bundle roles, members and scopes.',
    columns: [
      { key: 'Name', header: 'Name', width: 240 },
      { key: 'Origin', header: 'Origin', width: 100, badge: ORIGIN },
      { key: 'Description', header: 'Description' },
      { key: 'MemberCount', header: 'Members', width: 90, align: 'right', format: 'number' },
      { key: 'RoleCount', header: 'Roles', width: 80, align: 'right', format: 'number' }
    ],
    chips: [['all', 'All'], ['built-in', 'Built-in'], ['custom', 'Custom']],
    chipMatch: (row, chip) => chip === 'built-in' ? row.Origin === 'Built-in' : chip === 'custom' ? row.Origin === 'Custom' : true
  },
  Roles: {
    nav: 'Roles', crumbs: 'RBAC / Management Roles', title: 'Roles', badge: 'ROLE',
    desc: 'Containers of cmdlets and parameters that grant capabilities.',
    columns: [
      { key: 'Name', header: 'Role Name', width: 240 },
      { key: 'RoleType', header: 'Type', width: 170, badge: ROLE_TYPE },
      { key: 'Origin', header: 'Origin', width: 100, badge: ORIGIN },
      { key: 'Parent', header: 'Parent Role', width: 190 },
      { key: 'Description', header: 'Description' }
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
    nav: 'Role Assignments', crumbs: 'RBAC / Role Assignments', title: 'Role Assignments', badge: 'ASSIGNMENT',
    desc: 'Bindings of Role + Assignee + Scope.',
    columns: [
      { key: 'Name', header: 'Assignment Name', width: 280 },
      { key: 'Role', header: 'Role', width: 210 },
      { key: 'RoleAssignee', header: 'Assignee', width: 200 },
      { key: 'RoleAssigneeType', header: 'Type', width: 140, badge: ASSIGNEE, tip: EAC_NOTE, tipSkip: 'RoleGroup' },
      { key: 'RecipientReadScope', header: 'Read Scope' },
      { key: 'RecipientWriteScope', header: 'Write Scope' }
    ],
    chips: [['all', 'All'], ['enabled', 'Enabled'], ['disabled', 'Disabled']],
    chipMatch: (row, chip) => chip === 'enabled' ? row.Enabled !== false : chip === 'disabled' ? row.Enabled === false : true
  },
  Applications: {
    nav: 'Applications', crumbs: 'RBAC / Applications', title: 'Applications', badge: 'APPLICATION',
    desc: 'Service principals that hold an Exchange application role (RBAC for Applications), and where each one applies.',
    columns: [
      { key: 'Application', header: 'Application', width: 220 },
      { key: 'Role', header: 'Role', width: 230 },
      { key: 'Reach', header: 'Applies to', width: 160, badge: REACH },
      { key: 'Scope', header: 'Scope' },
      { key: 'RoleOrigin', header: 'Role type', width: 130, badge: ROLE_ORIGIN },
      { key: 'Created', header: 'Created', width: 110, format: 'date' },
      { key: 'Enabled', header: 'Enabled', width: 90 }
    ],
    chips: [['all', 'All'], ['org', 'Whole organization'], ['scoped', 'Scoped'], ['custom', 'Custom role']],
    chipMatch: (row, chip) => chip === 'org' ? row.Reach === 'Whole organization' : chip === 'scoped' ? row.Reach === 'Scoped' : chip === 'custom' ? /Custom/.test(row.RoleOrigin) : true
  },
  Scopes: {
    nav: 'Scopes', crumbs: 'RBAC / Management Scopes', title: 'Scopes', badge: 'SCOPE',
    desc: 'Where a role applies: recipient or server filters.',
    columns: [
      { key: 'Name', header: 'Scope Name', width: 220 },
      { key: 'Origin', header: 'Origin', width: 100, badge: ORIGIN },
      { key: 'ScopeRestrictionType', header: 'Type', width: 160, badge: SCOPE_TYPE },
      { key: 'RecipientRoot', header: 'OU', width: 200 },
      { key: 'FilterSummary', header: 'Recipient Filter' }
    ],
    chips: [['all', 'All'], ['implicit', 'Implicit'], ['recipient', 'Recipient'], ['server', 'Server']],
    chipMatch: (row, chip) => chip === 'all' || String(row.ScopeRestrictionType || '').toLowerCase().includes(chip)
  },
  UserRights: {
    nav: 'User Rights', crumbs: 'RBAC / User Rights', title: 'User Rights', badge: 'USER RIGHT', lookup: 'user',
    desc: 'Effective permissions for a user: what they can run, where.',
    placeholder: 'user@contoso.com, then Enter',
    columns: [
      { key: 'User', header: 'User', width: 220 },
      { key: 'Role', header: 'Role', width: 220 },
      { key: 'Via', header: 'Granted Via', width: 220 },
      { key: 'ReadScope', header: 'Read Scope', width: 180 },
      { key: 'WriteScope', header: 'Write Scope' }
    ]
  },
  Commands: {
    nav: 'Command Lookup', crumbs: 'RBAC / Command Lookup', title: 'Command Lookup', badge: 'CMDLET', lookup: 'cmdlet',
    desc: 'Reverse lookup: which roles grant a given cmdlet?',
    placeholder: 'Set-Mailbox, then Enter',
    columns: [
      { key: 'RoleName', header: 'Role', width: 240 },
      { key: 'RoleType', header: 'Type', width: 170, badge: ROLE_TYPE },
      { key: 'Origin', header: 'Origin', width: 110, badge: ORIGIN },
      { key: 'Description', header: 'Description' }
    ]
  },
  MyCmdlets: {
    nav: 'My Cmdlets', crumbs: 'RBAC / My Cmdlets', title: 'My Cmdlets', badge: 'CMDLET',
    desc: 'Cmdlets the connected account can run in this session, with their parameters.',
    columns: [
      { key: 'Name', header: 'Cmdlet', width: 320 },
      { key: 'Parameters', header: 'Parameters' }
    ]
  },
  Visualizer: {
    nav: 'RBAC Visualizer', crumbs: 'RBAC / Visualizer', title: 'RBAC Visualizer', badge: 'NODE',
    desc: 'One assignment in the centre, three spokes out: Role, Assignee, Scope.'
  },
  Drift: {
    nav: 'Drift', crumbs: 'RBAC / Drift', title: 'Drift', badge: 'DRIFT',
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
    nav: 'Audit Log', crumbs: 'RBAC / Audit Log', title: 'Audit Log', badge: 'AUDIT EVENT',
    desc: 'Recent RBAC changes from Search-AdminAuditLog (500 results at most).',
    columns: [
      { key: 'Timestamp', header: 'Timestamp', width: 170 },
      { key: 'Caller', header: 'Caller', width: 200 },
      { key: 'Cmdlet', header: 'Cmdlet', width: 230 },
      { key: 'Object', header: 'Object', width: 260 },
      { key: 'Parameters', header: 'Parameters' }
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
