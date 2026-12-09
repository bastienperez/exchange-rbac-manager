# Web UI migration: WPF parity inventory

This document is step 0 of the web UI plan. It lists what the current WPF GUI does, so the web front can reach functional parity. It is a reference, not a design.

Sources read:

- `Private/Invoke-ExchangeGUI.ps1` (7146 lines, the whole GUI)
- `Private/Show-RBACSplash.ps1`
- `Private/Get-ExchangeRBACData.ps1`, `Private/Set-ExchangeRBACWrite.ps1`, `Private/Compare-ExchangeRBACBaselineData.ps1`, `Private/Export-RBACReport.ps1`, `Private/RBACConnection.ps1`
- `Public/Invoke-ExchangeRBACManager.ps1`, `Public/Compare-ExchangeRBACBaseline.ps1`

All line numbers below point to `Private/Invoke-ExchangeGUI.ps1` unless another file is named.

## 1. Counts

| Item | Count | Notes |
|---|---|---|
| Sidebar views | 11 | Role Groups, Roles, Role Assignments, Applications, Scopes, User Rights, Command Lookup, My Cmdlets, RBAC Visualizer, Drift, Audit Log. The brief says ten. Audit Log is wired but disabled (see 8.1). |
| XAML dialogs | 10 | Cmdlet preview, role group form, role form, new assignment form, edit assignment form, scope form, scope preview, assignment picker, user input, role picker. |
| MessageBox prompts | 9 | Field validation (7), WAM help, Audit "coming soon". |
| `.Add_*` event registrations | 90 | Main window, dialogs and dynamically built nodes, chips and buttons. |
| Toolbar or floating actions | 53 | Built per view by `Get-ActionsForView` (4633). |
| Write flows | 14 | New, Edit, Copy, Delete on role groups and roles, New, Edit, Delete on assignments and scopes. |

## 2. Window layout

Main window built from XAML at 29 to 843.

- Sidebar (368). Product title, connection card, 11 nav toggles in three groups, footer with module version and three external links.
- Content head (482). Breadcrumb, title and one-line description per view.
- Toolbar (509). Search box with suggestion popup, grid modifiers (Filter, Wrap, Auto-fit), view tools zone, primary action zone.
- Chips row (572). Hidden when a view has no chips.
- Content (582). DataGrid or Visualizer canvas, plus a loading overlay, plus a slide-out details panel (360 px).
- Floating action bar (761). Shown only when at least one grid row is selected. Shows "N selected", selection actions, then a separated destructive zone.
- Activity log drawer (784). Collapsed expander above the status bar.
- Status bar (806). Coloured dot, status text, item count, ExchangeOnlineManagement version.

Nav toggles cannot be unchecked by clicking the active one (6884 to 6890).

## 3. Shared grid behaviour

These apply to every table view.

- Columns come from `$script:Views` (2403). Each column has a header, a property path, a width, an optional badge map, optional right alignment and an optional format.
- Sort on every column (click header, arrow glyph shows direction). Resize on every column. First column frozen.
- Empty or null cell shows a grey `-` (2757).
- Every cell has a tooltip with its full value (2750).
- Badge columns colour known values (2769). Unknown values render as plain text.
- Disabled rows (property `Enabled` is false) render grey and italic (330).
- Wrap toggle (default on). Off means single line with ellipsis and 34 px rows (2731, 2811).
- Filter toggle adds a text box under every column header (2674). Column filters are case-insensitive "contains", combined with AND. They are cleared when the toggle is turned off and on every view switch (4597).
- Auto-fit sizes each column to content, then freezes that width so the user can still drag (2815).
- Selection mode is Extended (multi-select). The floating bar shows the count. Every action still works on `SelectedItem` only, the first row. The details panel opens only when exactly one row is selected (7043).

### 3.1 Live filter

`Apply-Filters` (4393). Called 250 ms after the last keystroke in the search box (debounce at 2561), on chip click, and on column filter change.

- Search text is trimmed and matched as a case-insensitive literal substring (`Test-ContainsCI`, 2593) against every property of the row whose name does not start with `_`. Hidden properties also match, for example a role group matches on a member name even though Members is not a column.
- Then the active chip (`Test-ChipMatch`, 4330), then the column filters. All three combine with AND.
- The status bar then shows a diagnostic line, for example `chip='custom' src=42 -> shown=7 (search='mail')`. This also goes to the activity log, so every keystroke adds a log line.
- User Rights and Command Lookup do not filter live. Typing there does nothing until Enter or the Lookup button, because those views query Exchange.

### 3.2 Details panel (inspector)

`Show-Details` (2857).

- Header: "INSPECTOR", a type badge derived from the view (ROLE GROUP, ROLE, ASSIGNMENT, APPLICATION, SCOPE, USER RIGHT, CMDLET, AUDIT EVENT, DRIFT), and the title (Name, else Cmdlet, else User, else RoleName).
- Body: one key and value pair per row property, skipping `_*` properties. Keys use the column header when the property is a column, else the raw property name. Values are selectable read-only text.
- Roles view: appends "Cmdlets (N)" and the list of cmdlet names. Fetched with `Get-ManagementRoleEntry '<role>\*'` directly (2948), cached per role in `$script:Cache.RoleCmdlets`.
- Scopes view: appends "Used by (N assignments)" and one line per assignment, `<assignment> [read|write -> <role>]` (2913). This is the scope cross-reference. It calls `Get-VizRelatedAssignments` (5459), which matches cached assignments on scope name and also runs `Get-ManagementRoleAssignment -CustomRecipientWriteScope <scope>` to catch AutoManaged assignments whose own objects carry no scope name. This runs on every row click in Scopes.
- Buttons: copy all details (key: value lines), copy name, close. A "Open in ..." link appears only for Visualizer nodes (see 6.4).

### 3.3 Toolbar search suggestions

Only in Command Lookup.

- Source: `Get-Command` on the EXO session proxy module named by `Get-ConnectionInformation` (`Ensure-CommandSuggestions`, 6950). Built once per session, warmed right after connect (6789).
- Triggered 120 ms after the last keystroke, from 2 characters (2576, 6978).
- Ranking: starts-with first, then contains. 30 results shown at most.
- Keyboard: Down and Up cycle, Enter picks and runs the lookup, Escape closes. Mouse click picks and runs.

## 4. Views

Each view lists columns, chips, actions and the function behind the data. "Primary" is the top-right button. "Tool" is the top toolbar. "Selection" and "Destructive" live in the floating bar. Every view also has the Export CSV tool unless stated.

### 4.1 Role Groups

- Data: `Get-RBACRoleGroups` (data layer). Cached in `$script:Cache.RoleGroups`.
- Columns: Name, Origin (badge Built-in, Custom, Implicit), Description, Members (count, right, N0), Roles (count, right, N0).
- Hidden row properties: Members, Roles (arrays). They feed the edit and copy forms and the live search.
- Chips: all, built-in, custom. Match on `Origin`.
- Actions: Primary "+ New Role Group". Tool Refresh, Export CSV. Selection Edit, Copy, Visualize. Destructive Delete.
- Visualize: `Visualize-Related` (5512). Finds assignments whose assignee is this role group. One match opens the Visualizer. Several open the assignment picker pre-filtered.

### 4.2 Roles

- Data: `Get-RBACRoles`, reprojected to Name, RoleType, Origin, Parent, Description, `_raw` (4168).
- Columns: Role Name, Type (badge UnScoped, Role), Origin (badge), Parent Role, Description.
- Chips: all, built-in, custom, unassigned. "unassigned" keeps roles with no assignment in `$script:Cache.Assignments`. If that cache is empty, every role passes (4348), so the chip shows all roles until the Assignments view has been loaded once.
- Actions: Primary "+ New Role". Tool Refresh, Export CSV. Selection Edit, Copy, Visualize. Destructive Delete.
- New Role pre-fills the parent with the selected role (4830).
- Details panel lists the role cmdlets (3.2).

### 4.3 Role Assignments

- Data: `Get-RBACRoleAssignments`. Cached in `$script:Cache.Assignments`, which several other views reuse.
- Columns: Assignment Name, Role, Assignee (RoleAssigneeName), Type (badge per assignee type, tooltip "Direct assignment: not listed in the Exchange admin center..." on every type except RoleGroup), Read Scope, Write Scope.
- Read and Write Scope are preformatted strings, for example `Custom: <scope> (Filter: <opath>)`.
- Chips: all, enabled, disabled.
- Actions: Primary "+ New Assignment". Tool Refresh, Export CSV. Selection Edit, Visualize. Destructive Delete. No Copy.
- Visualize: `Visualize-Selected` (5445), opens the Visualizer on this assignment.

### 4.4 Applications

- Data: `Get-RBACApplicationAssignments -Assignments <cached assignments> -Roles (Get-RBACRoles)` (4197). Roles are re-read on every load.
- Columns: Application, Role, Applies to (badge Whole organization, Scoped), Scope, Role type (badge Built-in role, Custom role, Unknown role), Created (yyyy-MM-dd), Enabled.
- Chips: all, whole organization, scoped, custom role.
- Status line counts the "Whole organization" rows.
- Actions: Tool Refresh, Export CSV. No write, no selection action.

### 4.5 Scopes

- Data: `Get-RBACManagementScopes`. Rows carry `_raw`.
- Columns: Scope Name, Origin (badge), Type (badge Recipient, Server, Implicit, Custom, OrganizationConfig, MyGAL), OU (RecipientRoot), Recipient Filter (FilterSummary).
- Chips: all, implicit, recipient, server. Match with `-like '*<word>*'` on ScopeRestrictionType.
- Actions: Primary "+ New Scope". Tool Refresh, Export CSV. Selection Edit, Preview members, Visualize. Destructive Delete.
- Preview members: `Preview-ScopeMembers` (5295). Runs `Get-Recipient -RecipientPreviewFilter <filter> -OrganizationalUnit <root> -ResultSize 500` directly. Opens the scope preview dialog (5.8).
- Visualize: `Visualize-Related` on assignments that use this scope.
- Details panel shows the "Used by" cross-reference (3.2).

### 4.6 User Rights

- Data: nested `Get-RBACUserEffectiveRoles` (4471), a copy of the data-layer function that also returns `_raw` (the assignment). Runs on Enter or the Lookup button.
- Matching: the input is matched with `-like "*<input>*"` on RoleAssigneeName, else on members of each role-group assignee, read one `Get-RoleGroup` call per role-group assignment.
- Columns: User, Role, Granted Via, Read Scope, Write Scope.
- Chips: expand role groups, show scopes. They have no effect (8.4).
- Actions: Primary Lookup. Tool Export CSV. Selection Visualize (uses `_raw` to open the assignment).
- No live filter. No Require-Connected guard on entry, only on lookup.

### 4.7 Command Lookup

- Data: `Get-ManagementRole -Cmdlet <name>` directly (`Lookup-Command`, 4513). The data layer has `Get-RBACCommandRoles` with the same projection plus a Cmdlet column, not used by the GUI.
- Columns: Role (RoleName), Type (badge), Origin (badge), Description.
- Origin here is `IsRootRole -or IsEndUserRole`. Other views use the built-in reference file. The two can disagree.
- Chips: none.
- Actions: Primary Lookup. Tool Export CSV. Selection "View role" (`Show-RoleFromSelection`, 4568) jumps to Roles and selects the role.
- Suggestions: see 3.3.

### 4.8 My Cmdlets

- Data: `Get-RBACSessionCmdlets`. Local `Get-Command` on the session module, no Exchange round trip.
- Columns: Cmdlet, Parameters (joined with ` | `).
- Chips: none. Actions: Tool Refresh, Export CSV.

### 4.9 RBAC Visualizer

See section 6.

### 4.10 Drift

- Data: `Compare-ExchangeRBACBaseline` with no argument (4276), so the live tenant is compared to `Data/BuiltInBaseline.json`.
- Columns: Category, Name, Change (badge Added, Modified, Removed), Property, Reference (Baseline), Current.
- Chips: all, added, modified, removed.
- Status: "No drift" in green, else "N difference(s)" as a warning.
- Actions: Tool Refresh, Export CSV.

### 4.11 Audit Log

- Nav click shows a "Coming soon" MessageBox and unchecks the button (6902). The view is never reached from the UI.
- The code behind it still exists. `Load-Audit` (4299) calls `Search-AdminAuditLog -ResultSize 500` directly. The data layer has `Get-RBACAuditLog` (default ResultSize Unlimited, warns on cap).
- Columns: Timestamp, Caller, Cmdlet, Object, Parameters. Rows also carry Succeeded, not shown.
- Chips: last 7 days, last 30 days, last 90 days. Chip clicks do not reload (4378). The tool buttons "7 days", "30 days", "90 days" do.
- Actions: Tool 7 days, 30 days, 90 days, Export CSV.

### 4.12 Load and cache rules

`Load-ViewData` (4139).

- Every view except User Rights, Command Lookup and Visualizer requires a connection. Without it, the grid empties and the status says "Not connected".
- Every load shows the loading overlay with a view-specific message.
- Applications, Scopes and Drift paint through `Apply-Filters`. The others assign the data directly. The comment at 4210 says direct assignment rendered only one row on Scopes. This is a WPF quirk and does not apply to the web.
- Caches live in `$script:Cache` per view. Refresh always re-reads. Assignments, Roles and Scopes caches are reused by forms, pickers and the Visualizer.
- Disconnect clears every cache, the suggestion list and the scope name caches (6807).

## 5. Dialogs and forms

Every write follows the same path, `Handle-WriteResult` (2276):

1. The form returns a result object, or null on Cancel.
2. The handler calls the write function with `-DryRun`. It returns `{ Preview, Result, Executed, Error }` from `Invoke-RBACWrite` (`Set-ExchangeRBACWrite.ps1`:35). Some functions return an array of steps.
3. Any `Error` in the dry-run stops here with an error status. No preview.
4. The preview text (steps joined by newlines) opens in the cmdlet preview dialog.
5. "Run cmdlet" calls the same function without `-DryRun`. Any returned `Error`, or any `Executed = $false`, is shown as an error. Else the success message shows and the view reloads.

The GUI enforces some rules before the write layer. The web server must keep them (see 8.7).

### 5.1 Cmdlet preview

`Show-CmdletPreview` (1529). 720 x 380.

- Title, subtitle "Review the command that will be executed on Exchange Online."
- Read-only monospace text of the cmdlet line(s), built by `Format-RBACCmdletPreview` (`Set-ExchangeRBACWrite.ps1`:1).
- Buttons: Copy cmdlet (clipboard, dialog stays open), Cancel (Escape), Run cmdlet (default, Enter).

### 5.2 Role group form

`Show-RoleGroupForm` (1660). Used for New, Edit and Copy.

| Field | Control | New | Edit | Copy |
|---|---|---|---|---|
| Name | text | required | read-only | label "New name", default `<source> - Copy` |
| Description | multi-line text | optional | prefilled | `<source description> (copy of <source>)` |
| Roles | editable combo + Add + Remove + list | from `Get-RBACRoles` names | prefilled | prefilled |
| Members (UPN or alias) | text + Add + Remove + list | free text | prefilled | prefilled |
| Include members from source | checkbox | hidden | hidden | shown, default off |

- Enter in the combo or text box adds. Delete in a list removes the selected items. Duplicates are ignored.
- Validation: Name required (MessageBox).
- New: `New-RBACRoleGroup -Name -Description -Roles -Members`. Built-in check: none needed.
- Edit: refused for Built-in groups (4761). Calls `Set-RBACRoleGroup -Identity -Description -Members`. Roles from the form are not sent (8.2). Members always sent, so `Update-RoleGroupMember` always runs.
- Copy: `Copy-RBACRoleGroup -SourceName -NewName -NewDescription -IncludeMembers`. The roles and members lists in the form are ignored (8.3). The write function refuses mixed scopes, disabled or delegating assignments, OU, AU, group, exclusive and config scopes, and returns the reason as `Error`.
- Delete: refused for Built-in groups. `Remove-RBACRoleGroup -Identity`.

### 5.3 Role form

`Show-RoleForm` (1879). Used for New, Edit and Copy.

| Field | Control | New | Edit | Copy |
|---|---|---|---|---|
| Name | text | required | read-only | default `<source> - Copy` |
| Parent role | editable combo from `Get-RBACRoles` names | prefilled with selected role | read-only | read-only, the source |
| Description | multi-line text | optional | prefilled | `<source description> (copy of <source>)` |
| Cmdlets | editable combo + Add + Remove + list | hidden | shown, prefilled from `Get-ManagementRoleEntry` | hidden |

- Cmdlet suggestions come from `Ensure-CommandSuggestions` (3.3).
- Validation: Name required (MessageBox). Parent required for New (status warning after the form closes, 4837).
- New and Copy: `New-RBACRole -Name -Parent -Description`.
- Edit: refused for Built-in roles. Diffs the cmdlet list. Builds one combined preview from `Set-RBACRole -Description` (only when changed), one `Add-RBACRoleEntry -Identity '<role>\<cmdlet>'` per added cmdlet and one `Remove-RBACRoleEntry` per removed cmdlet. "Nothing to update" when no change. The run block pipes each call to Out-Null (4914 to 4918), see 8.5.
- Delete: refused for Built-in roles. `Remove-RBACRole -Identity`.

### 5.4 New assignment form

`Show-AssignmentForm` (2053).

| Field | Control | Rule |
|---|---|---|
| Assignment name | text | required |
| Role | text (no picker) | required |
| Assignee kind | combo SecurityGroup, User, Computer, Policy, App | default SecurityGroup |
| Assignee (UPN, alias or DN) | text | required |
| RecipientOrganizationalUnitScope (DN) | text | optional |
| CustomRecipientWriteScope (scope name) | text | optional |

- Validation: Name, Role and Assignee required (MessageBox). The form does not stop both scopes being filled, Exchange rejects that.
- Write: `New-RBACAssignment -Name -Role -AssigneeKind -Assignee [-RecipientOrganizationalUnitScope] [-CustomRecipientWriteScope]`.

### 5.5 Edit assignment form

`Show-EditAssignmentForm` (4981). Fixed width 520, no resize.

- Read-only block: Assignment, Role, Assignee (with type), Read scope "(implicit, from Role)".
- Write scope mode combo: Keep current, Predefined, Custom scope, Organizational Unit (DN), Clear.
  - Predefined shows a combo: Organization, Self, MyGAL, MyDirectReports, MyDistributionGroups, NotApplicable.
  - Custom shows an editable combo of recipient-type scopes (from cache or `Get-RBACManagementScopes`), prefilled with the current custom scope.
  - OU shows a text box.
  - Clear shows a red note.
- Enabled checkbox.
- Validation: the chosen mode needs a value (MessageBox).
- Write: `Set-RBACAssignment -Identity` plus only what changed. Enabled is sent only when it differs (avoids an Exchange warning). Clear sends `-CustomRecipientWriteScope ''`. "Nothing to update" when only Identity remains.
- Delete (no form): `Remove-RBACAssignment -Identity`.

### 5.6 Scope form

`Show-ScopeForm` (2173). Used for New and Edit.

| Field | New | Edit |
|---|---|---|
| Name | required | read-only |
| New name (rename) | hidden | shown, prefilled |
| Recipient root (OU DN) | optional | prefilled |
| Recipient restriction filter (OPATH) | optional, multi-line | prefilled |

- Validation: Name required (MessageBox). Root or Filter required for New (status warning, 5235). The write layer checks it too.
- New: `New-RBACScope -Name [-RecipientRoot] [-RecipientRestrictionFilter]`.
- Edit: refused for implicit scopes. `Set-RBACScope -Identity [-NewName] [-RecipientRoot] [-RecipientRestrictionFilter]`, only changed fields.
- Delete: refused for implicit scopes. `Remove-RBACScope -Identity`.

### 5.7 Other dialogs

| Dialog | Line | Content | Calls |
|---|---|---|---|
| Scope preview | 5333 | Title, OU or "Organization-wide", read-only filter, count badge (with "truncated at 500"), list Name, Type, Primary SMTP, OU. Buttons Export CSV, Close. | `Get-Recipient` (direct) |
| Assignment picker | 5538 | Title and subtitle (overridable), search box (Name, Role, Assignee, Scope), count badge, sortable list, double-click picks. Buttons Cancel, Visualize. | cached `Get-RBACRoleAssignments` |
| User input | 5883 | One text box. Buttons Cancel, Visualize. | none |
| Role picker | 5924 | Search box, list Name, Type, Origin. Buttons Cancel, Visualize. | cached `Get-RBACRoles` |
| WAM help | 6827 | MessageBox explaining WAM and when to disable it. | none |

## 6. Visualizer

### 6.1 Subjects

The Visualizer draws one of three subjects (`$script:VizKind`, 930). The title, breadcrumb and description follow the subject (`Update-VizHeader`, 3054). The search box and the grid modifiers are hidden.

- Assignment (default). On first entry with no subject, the first cached assignment is shown.
  - Hub: the assignment name.
  - Three spokes: "What . Role", "Who . Assignee" (with assignee type), "Where . Scope" (write scope name, read scope, member count once resolved).
  - Cmdlet nodes fan around the Role spoke, coloured by verb group: Read (Get, Find, Search, Test, Measure), Modify (Set, Update, Edit, Sync), Destructive (Remove, Disable, Stop, Clear), Create (New, Add, Enable, Start, Install), Other. Sorted by group, verb, name (`Get-VizClassifiedEntries`, 6059).
  - Scope member nodes fan around the Scope spoke once resolved (6.3).
  - Legend: cmdlets by group with counts, then recipient families (Mailboxes, Groups, Other recipients).
- User. Picked with "User..." (`Pick-VizUser`, 5841). Hub is the account. One node per effective role, in rings of 12, each showing Via, role and write scope. Cmdlets are not drawn.
- Role. Picked with "Role..." (`Pick-VizRole`, 5862). Hub is the role. Cmdlets in rings of 16, coloured by group. A left column lists every assignment that uses the role ("Used by"). Legend for cmdlet groups.

Scope name resolution (6084 to 6183) is the hard part. It tries CustomRecipientWriteScope, then WriteScopeDetails.Name, then the `Custom: <name>` string, then a by-identity `Get-ManagementRoleAssignment`, then a reverse map built from `Get-ManagementScope` plus one `Get-ManagementRoleAssignment -CustomRecipientWriteScope` call per non-default scope. Results are cached per session.

### 6.2 Interaction in WPF

- Pan: drag on empty canvas (7091 to 7117).
- Zoom: mouse wheel, centred on the pointer, factor 1.1, range 0.2 to 5 (7119). Toolbar Zoom in and Zoom out, factor 1.2, centred on the canvas.
- Center: resets pan and zoom, scrolls the hub into view, redraws (`Reset-VizTransform`, 2982).
- Drag nodes: every node is draggable. Its edges, arrowheads and "+" buttons follow. The canvas grows when a node is dragged past its edge (3271 to 3340).
- Click a node (press and release without moving more than 3 px): opens its details in the inspector (`Show-VizNodeDetails`, 6006).
- Resize of the canvas redraws the whole diagram and resets dragged positions, except during a drag-grow (7078).
- Layout button cycles Blocks, Fan, Rings for the cmdlet and member fans (`Switch-VizLayout`, 5803). The button label shows the current layout. An overlap pass then moves fan nodes off the hub and spokes (`Move-VizOverlaps`).

### 6.3 Scope member toggle

- Toolbar "Scope members" and the round "+" on the Scope spoke both call `Toggle-VizScope` (5788).
- First open: `Show-VizScopeMembers` (6197) resolves the custom write scope name, reads the scope with `Get-ManagementScope`, flattens its filter, then runs `Get-Recipient -RecipientPreviewFilter -OrganizationalUnit -ResultSize 500`.
- Built-in write scopes have nothing to resolve. The status explains it.
- Up to 5 recipients are drawn directly. Above 5, one bubble per RecipientTypeDetails with its count. The "+" on a bubble opens that type and draws up to 60 of its recipients (`Update-VizScopeDrawItems`, 5756).
- The second click closes the fan without re-reading. Changing subject resets everything.
- Only works for the Assignment subject. In User or Role subject it warns "Pick an assignment to visualize first."

### 6.4 Node details and cross-links

Each node fills the inspector and may set a "Open in ..." link (`Navigate-ToEntity`, 4538).

| Node | Rows | Link |
|---|---|---|
| Assignment hub | Role, Assignee, Assignee type, Write scope, Read scope, Enabled, Cmdlets, EAC visibility note for non role-group assignees | Open in Role Assignments |
| Role spoke | Cmdlets granted, By group | Open in Roles |
| Assignee spoke | Type, EAC visibility note | Look up in User Rights |
| Scope spoke | Write scope, Read scope, Recipient filter, Recipient root, Members resolved | Open in Scopes (custom scopes only) |
| Cmdlet | Full name, Group, Verb | Look up in Command Lookup |
| Scope member | Type, Primary SMTP, Organizational unit | Look up in User Rights |
| User hub | Effective roles | Look up in User Rights |
| User role node | Granted, Write scope, Read scope, then the role cmdlets (lazy) | Open in Roles |
| Role hub | Cmdlets, Used by, then the role cmdlets (lazy) | Open in Roles |
| Role "Used by" node | Assignment, Type, Write scope | User Rights for RoleGroup, User, SecurityGroup, else Role Assignments |

`Navigate-ToEntity` switches view and selects the row by Name for grid views, or fills the search box and runs the lookup for User Rights and Command Lookup.

### 6.5 Visualizer toolbar

Assignment..., User..., Role..., Zoom in, Zoom out, Center, Scope members, Layout: <mode>, Export PNG, Export HTML (4695).

### 6.6 Build-VizHtmlDocument (HTML export)

`Export-VizHtml` (6348) calls `Get-VizGraphModel` (6256), serialises it to JSON, and injects it into `Build-VizHtmlDocument` (6372). Then it opens the file with `Start-Process`.

The graph model:

- `meta`: title, role, assignee, assigneeType, scope, readScope, cmdletCount, memberCount, memberTruncated, generated.
- `nodes`: id, type (hub, role, assignee, scope, cmdlet, member), group, label, sub, bg, border, fg, tooltip.
- `edges`: source, target, kind (spoke, cmdlet, member), group.
- `legend`: key, label, color, border.

The document:

- One self-contained HTML file. Inline `<style>` and inline `<script>`, no external library.
- Top bar with title, export date, Fit and Re-layout buttons.
- SVG with arrow marker. Layout computed in JS: hub at centre, three spokes, cmdlets and members fanned in rings with an overlap pass.
- Wheel zoom, drag empty space to pan, drag nodes, hover highlights a node and its neighbours and fades the rest, click opens a side panel (type badge, detail, info). Legend at bottom left. Fit on window resize.
- Only the Assignment subject can be exported. User and Role subjects give "Pick an assignment to visualize first."
- Scope members are included only when the fan is open at export time.

Differences from the WPF canvas: no Blocks, Fan, Rings choice, no bubble "+" toggle, no "Open in ..." links, no lazy role cmdlets.

## 7. Cross-cutting features

### 7.1 Exports

| Export | Line | Content | Mechanism |
|---|---|---|---|
| Current view CSV | 4727 | The rows currently shown (after search, chip and column filters), every property except `_raw`, UTF-8 | SaveFileDialog, `Export-Csv` |
| Scope preview CSV | 5431 | The previewed recipients | SaveFileDialog, `Export-Csv` |
| Visualizer PNG | 5723 | Canvas rendered at its actual size, 96 dpi | SaveFileDialog, `RenderTargetBitmap` |
| Visualizer HTML | 6348 | See 6.6 | SaveFileDialog, file write, `Start-Process` |
| Activity log | 6859 | The log text, .log or .txt, UTF-8 with BOM | SaveFileDialog |

File names use `rbac-<view>-yyyyMMdd-HHmmss.csv`, `scope-preview-<scope>-...csv`, `rbac-viz-...png`, `rbac-viz-<assignment>-...html`, `ExchangeRBACManager-...log`.

`Export-RBACReport` (CLI) neutralises formula injection in cells (`ConvertTo-RBACSafeCell`). The GUI CSV export does not.

### 7.2 Clipboard

- Cmdlet preview: Copy cmdlet (1651).
- Inspector: copy name (7050), copy all details (7059).

### 7.3 Activity log

- `Write-GuiLog` (1195). Line format `HH:mm:ss [TAG  ] message`, tags INFO, OK, WARN, ERROR.
- Every `Set-Status` call is mirrored to the log (1244).
- Counter in the drawer header. The drawer opens itself on the first ERROR.
- Clear button, Export button.
- Also appended to a per-session file `$env:TEMP\ExchangeRBACManager-<timestamp>.log` (1192).

### 7.4 Status bar

- `Set-Status` (1216). Levels info (blue dot), ok (green), warn (amber), error (red).
- First line only, capped at 220 characters. Full text in the tooltip and the log.
- Right side: item count, ExchangeOnlineManagement version.

### 7.5 Loading overlay

- `Show-Loading`, `Hide-Loading`, `Invoke-WithLoading` (4114 to 4137). Re-entrant depth counter. Message text per operation.
- Forces a render before each blocking call. All Exchange calls run on the UI thread.

### 7.6 Connection flow

- Sidebar card: status dot and text, tenant label, "Use WAM (broker)" checkbox (default off), WAM info button, Connect, Disconnect.
- `Do-Connect` (6740): unchecked WAM passes `-DisableWAM` to `Connect-RBACExchangeOnline` (`RBACConnection.ps1`:1). The SynchronizationContext is cleared around the call to avoid an MSAL deadlock on the WPF thread. After connect, the cmdlet suggestions are warmed.
- `Update-ConnectionUI` (1248): uses `Test-RBACExchangeConnection`, then `Get-ConnectionInformation` and shows the first non-empty of Organization, UserPrincipalName, TenantId, ConnectionUri.
- `Do-Disconnect` (6807): `Disconnect-RBACExchange`, clears every cache.
- Start state: status "Ready. Connect to Exchange Online to load data.", then Role Groups view (which warns "Not connected").

### 7.7 Splash

`Show-RBACSplash` (`Show-RBACSplash.ps1`). Small topmost WPF window in its own STA runspace, logo drawn at runtime, version text, indeterminate progress bar. Returns an object with `.Update(message)` and `.Close()`. The main window closes it on ContentRendered. `Invoke-ExchangeRBACManager` uses it while it checks for ExchangeOnlineManagement.

### 7.8 Sidebar footer

Module version, and three links opened with `Start-Process` (LinkedIn, GitHub repo, Clidsys).

## 8. Ambiguous or broken in the current GUI

1. **Audit Log is disabled.** The nav shows "Coming soon" (6902) although the view, columns and loader exist. Its chips never reload data. The loader calls `Search-AdminAuditLog` directly instead of `Get-RBACAuditLog`.
2. **Edit role group drops role changes.** The form lets the user add or remove roles, but `Do-EditRoleGroup` only sends Description and Members (4774). `Set-RBACRoleGroup` has no Roles parameter. Members are always sent, so `Update-RoleGroupMember` runs even with no change.
3. **Copy role group ignores the form lists.** The roles and members shown in the copy form can be edited, but `Copy-RBACRoleGroup` reads them from the source group again (4803).
4. **User Rights chips do nothing.** "expand role groups" and "show scopes" have no case in `Test-ChipMatch`. Clicking one re-runs the lookup.
5. **Edit role hides failures.** The run block pipes each write to Out-Null (4914 to 4918), so `Handle-WriteResult` sees no result and reports success even when a step failed.
6. **Multi-select is misleading.** The floating bar says "N selected", but every action uses only the first selected row. Delete on 3 rows deletes 1.
7. **Built-in and implicit guards live only in the GUI.** The write layer does not refuse edits or deletes of built-in role groups, built-in roles or implicit scopes.
8. **Two definitions of Origin.** Command Lookup uses `IsRootRole -or IsEndUserRole`. Other views use the shipped built-in reference.
9. **Duplicate `Get-RBACUserEffectiveRoles`.** The GUI defines its own copy (4471) that shadows the data-layer one and adds `_raw`. The data-layer version cannot drive "Visualize" from User Rights.
10. **Several Exchange calls bypass the data layer.** `Get-ManagementRoleEntry` (2948, 4861, 6029, 6062), `Get-ManagementRole -Cmdlet` (4517), `Get-Recipient` (5315, 6227), `Get-ManagementScope` and `Get-ManagementRoleAssignment` for scope resolution (5490, 6120, 6156, 6212), `Search-AdminAuditLog` (4306), `Get-ConnectionInformation` (1257).
11. **"unassigned" chip depends on load order.** It shows every role until Role Assignments has been loaded once.
12. **CSV export of arrays.** Current view CSV exports every property except `_raw`. Role group Members and Roles, and assignment ReadScopeDetails and WriteScopeDetails, are objects. They likely land as type names in the CSV. Not verified on a live tenant.
13. **Every keystroke logs.** The live filter writes a diagnostic status line, so the activity log fills with filter lines.
14. **Stale help text.** `Invoke-ExchangeRBACManager` help says the GUI is read-only. It is not.
15. **`$env:TEMP` is null on macOS and Linux.** The log file path (1192) and `Invoke-ExchangeRBACRelationship` default path fail there.

## 9. Windows-only dependencies

| Dependency | Location | Web replacement |
|---|---|---|
| `Add-Type PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms` | 23 to 26, `Show-RBACSplash.ps1`:21 and 43 | None. Loaded inside the functions, not at module import, so the module already imports on macOS. |
| XAML main window and 10 dialogs, `XamlReader::Load`, `ShowDialog` | 29, 846, 1638, 1768, 1966, 2129, 2237, 5059, 5416, 5633, 5913, 5994, 7144 | HTML views and modals |
| `System.Windows.MessageBox` | 1857, 2035, 2153, 2258, 5146, 5160, 5169, 6841, 6903 | Inline form errors, help popover |
| `System.Windows.Clipboard` | 1651, 7054, 7067 | `navigator.clipboard.writeText` |
| `System.Windows.Forms.SaveFileDialog` | 4729, 5432, 5724, 6352, 6861 | Blob download |
| `RenderTargetBitmap`, `PngBitmapEncoder` | 889 (icon), 5730 (PNG export), splash logo | SVG to canvas to PNG in the browser |
| `DispatcherTimer` (debounce) | 2561, 2576 | `setTimeout` |
| `Dispatcher.Invoke` render pumps | 4121, 6759, 6801 | Not needed, the browser stays responsive |
| `SynchronizationContext` reset for MSAL | 6776 to 6782 | Re-test the connect call from the HttpListener loop. No WPF context there. |
| `Start-Process <file or url>` | 6364, 6877 | Download link, plain `<a target=_blank>` |
| `$env:TEMP` | 1192 | `[System.IO.Path]::GetTempPath()` |
| STA runspace splash | `Show-RBACSplash.ps1`:30 | Console message, then a loading state in the page |
| `Out-GridView` | `Public/Invoke-ExchangeRBACRelationship.ps1`:101 | Out of scope for the web UI. Still Windows-only. |
| Segoe UI, Segoe MDL2 Assets, Consolas | XAML | System font stack, inline SVG icons |

## 10. Proposed API routes

Backing function for each route. "GAP" marks logic that lives only in the GUI today, or does not exist. Each gap needs a data-layer function before the route can be thin.

Path note: role, assignment and scope names can contain spaces, slashes and backslashes. Role entry identities are `<role>\<cmdlet>`. Prefer a `name` query parameter or a JSON body over path segments, or require strict percent-encoding on both sides.

### 10.1 Session

| Method | Route | Backing | Notes |
|---|---|---|---|
| GET | `/api/connection` | `Test-RBACExchangeConnection` + `Get-ConnectionInformation` | GAP: tenant label logic is in `Update-ConnectionUI`. Add `Get-RBACConnectionState`. Also return module and EXO versions (`Get-RBACModuleVersion`). |
| POST | `/api/connect` | `Connect-RBACExchangeOnline -DisableWAM` | GAP: no `-Device` option in the wrapper for macOS fallback. |
| POST | `/api/disconnect` | `Disconnect-RBACExchange` | Server must clear its caches too. |
| POST | `/api/shutdown` | none | Server only. |

### 10.2 Reads

| Method | Route | Backing | Notes |
|---|---|---|---|
| GET | `/api/rolegroups` | `Get-RBACRoleGroups` | Members and Roles must serialise as string arrays. |
| GET | `/api/roles` | `Get-RBACRoles` | Drop `_raw` or keep only plain fields. |
| GET | `/api/roles/{name}/entries` | `Get-RBACRoleEntries` | GAP: verb group classification is in `Get-VizClassifiedEntries`. Move it to the data layer or to `visualizer.js`. |
| GET | `/api/assignments` | `Get-RBACRoleAssignments` | Flatten ReadScopeDetails and WriteScopeDetails. |
| GET | `/api/applications` | `Get-RBACApplicationAssignments -Assignments -Roles` | Server composes the two inputs. |
| GET | `/api/scopes` | `Get-RBACManagementScopes` | Drop `_raw`. |
| GET | `/api/scopes/{name}/members` | GAP | `Get-Recipient` preview with cap 500 is in `Preview-ScopeMembers` and `Show-VizScopeMembers`. Add `Get-RBACScopeMembers -Name -Cap`, returning recipients and a truncated flag. |
| GET | `/api/scopes/{name}/assignments` | GAP | The "Used by" cross-reference is `Get-VizRelatedAssignments`. Not in the brief. Needed for the Scopes details panel. |
| GET | `/api/rolegroups/{name}/assignments`, `/api/roles/{name}/assignments` | GAP | Same function, for Visualize from Role Groups and Roles. Could be done client-side from `/api/assignments`. |
| GET | `/api/users/{upn}/rights` | `Get-RBACUserEffectiveRoles` | GAP: data-layer rows lack the assignment name, so "Visualize" from User Rights cannot work. Add an Assignment field. |
| GET | `/api/commands/{cmdlet}/roles` | `Get-RBACCommandRoles` | Origin logic differs from other views (8.8). |
| GET | `/api/commands/suggest?q=` | GAP | `Ensure-CommandSuggestions` and ranking are GUI-only. Could reuse `Get-RBACSessionCmdlets` names and rank client-side. |
| GET | `/api/session-cmdlets` | `Get-RBACSessionCmdlets` | |
| GET | `/api/audit?days=` | `Get-RBACAuditLog -Days -ResultSize` | Decide the cap. GUI used 500, CLI defaults to Unlimited. |
| GET | `/api/baseline/compare` | `Compare-ExchangeRBACBaseline` | Or `Get-RBACBaselineState` + `Compare-RBACState` to avoid the public wrapper's export switches. |
| GET | `/api/visualizer/assignments/{name}` | GAP | `Get-VizGraphModel` and the scope name resolution chain (`Resolve-VizScopeName`, `Get-VizWriteScopeMap`) are GUI-only. Move them to the data layer. |
| GET | `/api/visualizer/users/{upn}`, `/api/visualizer/roles/{name}` | GAP | No model function. Compose from rights, entries and assignments. |

### 10.3 Writes

Every write accepts `dryRun`. The response carries `{ preview, executed, error }` from `Invoke-RBACWrite`, or an array of steps.

| Method | Route | Backing | Notes |
|---|---|---|---|
| POST | `/api/rolegroups` | `New-RBACRoleGroup` | |
| PATCH | `/api/rolegroups/{name}` | `Set-RBACRoleGroup` | GAP: no way to change roles (8.2). Needs role add and remove through assignments. Server must refuse Built-in. |
| DELETE | `/api/rolegroups/{name}` | `Remove-RBACRoleGroup` | Server must refuse Built-in. |
| POST | `/api/rolegroups/{name}/copy` | `Copy-RBACRoleGroup` | Refusal reasons come back in `Error`. Map to 409. |
| POST | `/api/roles` | `New-RBACRole` | Parent required. Also serves Copy. |
| PATCH | `/api/roles/{name}` | `Set-RBACRole` + `Add-RBACRoleEntry` + `Remove-RBACRoleEntry` | GAP: the diff and multi-step run live in `Do-EditRole`. Add one orchestrating function that returns every step result. Server must refuse Built-in. |
| DELETE | `/api/roles/{name}` | `Remove-RBACRole` | Server must refuse Built-in. |
| POST | `/api/roles/{name}/entries` | `Add-RBACRoleEntry` | Optional finer route. |
| DELETE | `/api/roles/{name}/entries/{cmdlet}` | `Remove-RBACRoleEntry` | Optional finer route. |
| POST | `/api/assignments` | `New-RBACAssignment` | Reject both OU and custom scope in one call. |
| PATCH | `/api/assignments/{name}` | `Set-RBACAssignment` | Send Enabled only when changed. Clear means `CustomRecipientWriteScope = ''`. |
| DELETE | `/api/assignments/{name}` | `Remove-RBACAssignment` | |
| POST | `/api/scopes` | `New-RBACScope` | |
| PATCH | `/api/scopes/{name}` | `Set-RBACScope` | Server must refuse implicit scopes. |
| DELETE | `/api/scopes/{name}` | `Remove-RBACScope` | Server must refuse implicit scopes. |

### 10.4 Not in the GUI, available in the CLI

`Export-ExchangeRBACBaseline` and `Compare-ExchangeRBACBaseline -BaselinePath` (compare to a saved baseline). The GUI only compares to the shipped reference. No route is proposed unless parity is extended.
