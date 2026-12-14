# Read functions that used to live only in the WPF GUI (Invoke-ExchangeGUI.ps1).
# They back the web API and stay usable from the CLI. No UI code here.

$script:RBACVerbToGroup = @{
    'Get' = 'Read'; 'Find' = 'Read'; 'Search' = 'Read'; 'Test' = 'Read'; 'Measure' = 'Read'
    'Set' = 'Modify'; 'Update' = 'Modify'; 'Edit' = 'Modify'; 'Sync' = 'Modify'
    'Remove' = 'Destructive'; 'Disable' = 'Destructive'; 'Stop' = 'Destructive'; 'Clear' = 'Destructive'
    'New' = 'Create'; 'Add' = 'Create'; 'Enable' = 'Create'; 'Start' = 'Create'; 'Install' = 'Create'
}
$script:RBACGroupOrder = @{ Read = 0; Modify = 1; Destructive = 2; Create = 3; Other = 4 }
$script:RBACScopeNameCache = @{}
$script:RBACWriteScopeMap = $null
$script:RBACCommandNames = $null
$script:RBACEacDirectNote = 'Direct assignment: not listed in the Exchange admin center (Roles > Admin roles shows role groups only). Visible via Get-ManagementRoleAssignment.'

function Get-RBACConnectionState {
    <#
    .SYNOPSIS
        Connection state for the UI: connected flag, tenant label, organization, account, versions, platform.
    .DESCRIPTION
        The tenant label is the first non-empty value of Organization,
        UserPrincipalName, TenantId and ConnectionUri from Get-ConnectionInformation,
        as in the WPF sidebar.
    #>
    [CmdletBinding()]
    param()

    $connected = [bool](Test-RBACExchangeConnection)
    $tenant = ''
    $organization = ''
    $account = ''
    if ($connected) {
        try {
            $info = Get-ConnectionInformation -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($info) {
                $organization = "$($info.Organization)".Trim()
                $account = "$($info.UserPrincipalName)".Trim()
                foreach ($prop in 'Organization', 'UserPrincipalName', 'TenantId', 'ConnectionUri') {
                    $val = "$($info.$prop)".Trim()
                    if ($val) { $tenant = $val; break }
                }
            }
        }
        catch { }
        if (-not $tenant) { $tenant = 'Exchange Online' }
    }
    $modVer = Get-RBACModuleVersion
    $exoVer = (Get-Module -Name 'ExchangeOnlineManagement' -ListAvailable -ErrorAction SilentlyContinue |
            Sort-Object Version -Descending | Select-Object -First 1).Version
    $platform = if ($IsMacOS) { 'macos' } elseif ($IsLinux) { 'linux' } else { 'windows' }
    return [ordered]@{
        connected     = $connected
        tenant        = $tenant
        organization  = $organization
        account       = $account
        moduleVersion = if ($modVer) { "$modVer" } else { '' }
        exoVersion    = if ($exoVer) { "$exoVer" } else { '' }
        platform      = $platform
    }
}

function Clear-RBACViewCache {
    <#
    .SYNOPSIS
        Forget the session caches (scope names, scope map, cmdlet names).
    .DESCRIPTION
        Call on disconnect, so a reconnect to another tenant starts clean.
    #>
    [CmdletBinding()]
    param()
    $script:RBACScopeNameCache = @{}
    $script:RBACWriteScopeMap = $null
    $script:RBACCommandNames = $null
}

function ConvertTo-RBACFilterString {
    <#
    .SYNOPSIS
        Flatten a possibly multi-valued RecipientFilter into one OPATH string.
    #>
    [CmdletBinding()]
    param([Parameter()] [AllowNull()] $RawFilter)

    if ($null -eq $RawFilter) { return '' }
    if ($RawFilter -is [string]) { return $RawFilter.Trim() }
    if ($RawFilter -is [System.Collections.IEnumerable]) {
        $parts = foreach ($p in $RawFilter) { $t = "$p".Trim(); if ($t) { "($t)" } }
        return ((@($parts) -join ' -or ').Trim())
    }
    return ([string]$RawFilter).Trim()
}

function Get-RBACScopeMembers {
    <#
    .SYNOPSIS
        Preview the recipients a management scope matches (capped).
    .DESCRIPTION
        Reads the scope, then runs Get-Recipient with its filter and root. Capped at
        -Cap recipients (500 by default, as in the GUI) so large tenants stay fast.
    .PARAMETER Name
        Management scope name.
    .PARAMETER Cap
        Maximum number of recipients to read.
    .EXAMPLE
        Get-RBACScopeMembers -Name 'Sales recipients'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Name,
        [Parameter()] [ValidateRange(1, 5000)] [int]$Cap = 500
    )

    $scope = Get-ManagementScope -Identity $Name -ErrorAction Stop
    $filter = ConvertTo-RBACFilterString -RawFilter $scope.RecipientFilter
    $root = "$($scope.RecipientRoot)".Trim()
    $recipients = @()
    if ($filter -or $root) {
        $recipientArgs = @{ ResultSize = $Cap; ErrorAction = 'Stop' }
        if ($filter) { $recipientArgs.RecipientPreviewFilter = $filter }
        if ($root) { $recipientArgs.OrganizationalUnit = $root }
        $recipients = @(Get-Recipient @recipientArgs | ForEach-Object {
                [PSCustomObject][ordered]@{
                    Name                 = "$($_.Name)"
                    RecipientTypeDetails = "$($_.RecipientTypeDetails)"
                    PrimarySmtpAddress   = "$($_.PrimarySmtpAddress)"
                    OrganizationalUnit   = "$($_.OrganizationalUnit)"
                }
            })
    }
    return [PSCustomObject][ordered]@{
        Name            = "$($scope.Name)"
        RecipientRoot   = $root
        RecipientFilter = $filter
        Resolvable      = [bool]($filter -or $root)
        Recipients      = $recipients
        Truncated       = ($recipients.Count -ge $Cap)
        Cap             = $Cap
    }
}

function Get-RBACRelatedAssignments {
    <#
    .SYNOPSIS
        Role assignments related to a role, a role group or a management scope.
    .DESCRIPTION
        Role: assignments of that role. RoleGroup: assignments whose assignee is the
        group. Scope: assignments that reference the scope as custom read or write
        scope or in the resolved scope text, plus the AutoManaged assignments found by
        Get-ManagementRoleAssignment -CustomRecipientWriteScope. Each row gets a
        Usage of 'read' or 'write' for scopes.
    .EXAMPLE
        Get-RBACRelatedAssignments -Kind Scope -Name 'Sales recipients'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [ValidateSet('Role', 'RoleGroup', 'Scope')] [string]$Kind,
        [Parameter(Mandatory = $true)] [string]$Name,
        [Parameter()] [object[]]$Assignments
    )

    if (-not $Assignments) { $Assignments = @(Get-RBACRoleAssignments) }
    $all = @($Assignments)
    $n = $Name.Trim()
    switch ($Kind) {
        'Role' { return @($all | Where-Object { "$($_.Role)" -eq $n }) }
        'RoleGroup' {
            return @($all | Where-Object { "$($_.RoleAssigneeType)" -eq 'RoleGroup' -and "$($_.RoleAssignee)" -eq $n })
        }
        'Scope' {
            $related = [System.Collections.Generic.List[object]]::new()
            $seen = @{}
            foreach ($a in $all) {
                if ("$($a.CustomRecipientReadScope)" -eq $n -or "$($a.CustomRecipientWriteScope)" -eq $n -or
                    "$($a.RecipientReadScope)".Contains($n) -or "$($a.RecipientWriteScope)".Contains($n)) {
                    $related.Add($a); $seen["$($a.Name)"] = $true
                }
            }
            try {
                $governed = @(Get-ManagementRoleAssignment -CustomRecipientWriteScope $n -ErrorAction Stop | ForEach-Object { "$($_.Name)" })
                foreach ($a in $all) {
                    if (($governed -contains "$($a.Name)") -and -not $seen.ContainsKey("$($a.Name)")) {
                        $related.Add($a); $seen["$($a.Name)"] = $true
                    }
                }
            }
            catch { Write-Verbose "Reverse scope lookup failed for '$n': $($_.Exception.Message)" }
            return @($related | ForEach-Object {
                    $usage = if ("$($_.CustomRecipientReadScope)" -eq $n) { 'read' } else { 'write' }
                    $_ | Select-Object *, @{ Name = 'Usage'; Expression = { $usage } }
                } | Sort-Object Name)
        }
    }
}

function Get-RBACClassifiedRoleEntries {
    <#
    .SYNOPSIS
        A role's cmdlets tagged with their verb group (Read, Modify, Destructive, Create, Other).
    .DESCRIPTION
        Sorted by group, verb, then name. Same classification as the WPF visualizer.
    .EXAMPLE
        Get-RBACClassifiedRoleEntries -Role 'Mail Recipients'
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Role)

    $names = @(Get-RBACRoleEntries -Role $Role)
    $rows = foreach ($full in $names) {
        $short = ("$full" -split '\\')[-1]
        $verb = ($short -split '-', 2)[0]
        $group = $script:RBACVerbToGroup[$verb]
        if (-not $group) { $group = 'Other' }
        [PSCustomObject][ordered]@{
            Name       = "$full"
            ShortName  = $short
            Verb       = $verb
            Group      = $group
            GroupOrder = $script:RBACGroupOrder[$group]
        }
    }
    return @($rows | Sort-Object GroupOrder, Verb, ShortName)
}

function Get-RBACScopeName {
    <#
    .SYNOPSIS
        Custom scope name carried by an assignment object, or ''.
    .DESCRIPTION
        Tries Custom*Scope, then *ScopeDetails.Name or ScopeName, then the
        'Custom: <name> (Filter: ...)' text written by Get-RBACRoleAssignments.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Assignment,
        [Parameter()] [ValidateSet('Write', 'Read')] [string]$Which = 'Write'
    )

    if ($Which -eq 'Write') {
        $custom = "$($Assignment.CustomRecipientWriteScope)".Trim(); $details = $Assignment.WriteScopeDetails; $fallback = "$($Assignment.RecipientWriteScope)".Trim()
    }
    else {
        $custom = "$($Assignment.CustomRecipientReadScope)".Trim(); $details = $Assignment.ReadScopeDetails; $fallback = "$($Assignment.RecipientReadScope)".Trim()
    }
    if ($custom) { return $custom }
    if ($details) {
        foreach ($prop in 'Name', 'ScopeName') {
            if ($details.PSObject.Properties.Match($prop).Count -gt 0) {
                $dn = "$($details.$prop)".Trim()
                if ($dn) { return $dn }
            }
        }
    }
    $m = [regex]::Match($fallback, '^Custom:\s*(.+?)(?:\s*\(Filter:.*)?$')
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return ''
}

function Get-RBACWriteScopeMap {
    <#
    .SYNOPSIS
        Map 'assignment name (lower)' to custom write scope name, built once per session.
    .DESCRIPTION
        One Get-ManagementRoleAssignment -CustomRecipientWriteScope call per
        non-default scope. The only reliable link for AutoManaged assignments.
    #>
    [CmdletBinding()]
    param()

    if ($null -ne $script:RBACWriteScopeMap) { return $script:RBACWriteScopeMap }
    $map = @{}
    try {
        foreach ($s in @(Get-ManagementScope -ErrorAction Stop | Where-Object { -not $_.Default })) {
            try {
                foreach ($u in @(Get-ManagementRoleAssignment -CustomRecipientWriteScope $s.Name -ErrorAction Stop)) {
                    $k = "$($u.Name)".Trim().ToLowerInvariant()
                    if ($k) { $map[$k] = "$($s.Name)" }
                }
            }
            catch { }
        }
    }
    catch { }
    $script:RBACWriteScopeMap = $map
    return $map
}

function Resolve-RBACScopeName {
    <#
    .SYNOPSIS
        Resolve the custom scope name of an assignment, with Exchange lookups if needed.
    .DESCRIPTION
        Object first, then the assignment re-read by identity, then (write side) the
        reverse scope map. Cached per assignment and side for the session.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Assignment,
        [Parameter()] [ValidateSet('Write', 'Read')] [string]$Which = 'Write'
    )

    $name = Get-RBACScopeName -Assignment $Assignment -Which $Which
    if ($name) { return $name }
    $key = "$($Assignment.Name)|$Which"
    if ($script:RBACScopeNameCache.ContainsKey($key)) { return $script:RBACScopeNameCache[$key] }

    $resolved = ''
    $type = if ($Which -eq 'Write') { "$($Assignment.RecipientWriteScope)" } else { "$($Assignment.RecipientReadScope)" }
    if ($type -match 'Custom' -and $Assignment.Name) {
        try {
            $full = Get-ManagementRoleAssignment -Identity $Assignment.Name -ErrorAction Stop | Select-Object -First 1
            if ($full) { $resolved = Get-RBACScopeName -Assignment $full -Which $Which }
        }
        catch { $resolved = '' }
        if (-not $resolved -and $Which -eq 'Write') {
            $map = Get-RBACWriteScopeMap
            $mk = "$($Assignment.Name)".Trim().ToLowerInvariant()
            if ($map.ContainsKey($mk)) { $resolved = $map[$mk] }
        }
    }
    $script:RBACScopeNameCache[$key] = $resolved
    return $resolved
}

function Get-RBACScopeDisplay {
    <#
    .SYNOPSIS
        Scope label for a node: the resolved name, else the scope type, else Organization.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Assignment,
        [Parameter()] [ValidateSet('Write', 'Read')] [string]$Which = 'Write'
    )
    $name = Resolve-RBACScopeName -Assignment $Assignment -Which $Which
    if ($name) { return $name }
    $fallback = if ($Which -eq 'Write') { "$($Assignment.RecipientWriteScope)" } else { "$($Assignment.RecipientReadScope)" }
    $fallback = $fallback.Trim()
    if ($Which -eq 'Write' -and @('NoScope', 'None') -contains $fallback) { return 'Read only' }
    if (-not $fallback) { return 'Organization' }
    return $fallback
}

function Get-RBACCommandSuggestions {
    <#
    .SYNOPSIS
        Cmdlet names for the Command Lookup typeahead.
    .DESCRIPTION
        Names come from the session cmdlets (in-memory, built once per session).
        Ranking: starts-with first, then contains. Needs at least 2 characters.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Query,
        [Parameter()] [int]$Max = 30
    )

    $q = $Query.Trim().ToLowerInvariant()
    if ($q.Length -lt 2) { return @() }
    if ($null -eq $script:RBACCommandNames) {
        $script:RBACCommandNames = @(Get-RBACSessionCmdlets | ForEach-Object { "$($_.Name)" } | Sort-Object -Unique)
    }
    $starts = [System.Collections.Generic.List[string]]::new()
    $contains = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $script:RBACCommandNames) {
        $low = $name.ToLowerInvariant()
        if ($low.StartsWith($q)) { $starts.Add($name) }
        elseif ($low.Contains($q)) { $contains.Add($name) }
    }
    return @(@($starts) + @($contains) | Select-Object -First $Max)
}

function New-RBACGraphNode {
    <#
    .SYNOPSIS
        Build one node of a visualizer model.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Id,
        [Parameter(Mandatory = $true)] [string]$Type,
        [Parameter()] [AllowEmptyString()] [string]$Label = '',
        [Parameter()] [AllowEmptyString()] [string]$Sub = '',
        [Parameter()] [AllowEmptyString()] [string]$Group = '',
        [Parameter()] [AllowEmptyString()] [string]$Badge = '',
        [Parameter()] [AllowEmptyString()] [string]$Tooltip = '',
        [Parameter()] [object[]]$Rows = @(),
        [Parameter()] [AllowNull()] $Nav = $null,
        [Parameter()] [AllowEmptyString()] [string]$CmdletsRole = ''
    )
    return [ordered]@{
        id = $Id; type = $Type; label = $Label; sub = $Sub; group = $Group; badge = $Badge
        tooltip = $Tooltip; rows = @($Rows); nav = $Nav; cmdletsRole = $CmdletsRole
    }
}

function New-RBACGraphRow {
    <#
    .SYNOPSIS
        One key and value row of a node detail.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Key, [Parameter()] [AllowNull()] $Value)
    $v = "$Value"
    if (-not $v) { $v = '-' }
    return [ordered]@{ key = $Key; value = $v }
}

function Get-RBACVisualizerModel {
    <#
    .SYNOPSIS
        Graph model for the visualizer: an assignment, a user, a role, an application or a role group.
    .DESCRIPTION
        Returns { kind, meta, nodes, edges }. Nodes carry their detail rows and an
        optional nav target ({ view, name, label }) for "Open in ..." links. Colours
        and layout belong to the front end. Scope members are fetched separately with
        Get-RBACScopeMembers using meta.customWriteScope.
    .EXAMPLE
        Get-RBACVisualizerModel -Kind Assignment -Name 'Mail Recipients-Helpdesk'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [ValidateSet('Assignment', 'User', 'Role', 'Application', 'RoleGroup')] [string]$Kind,
        [Parameter(Mandatory = $true)] [string]$Name,
        [Parameter()] [object[]]$Assignments
    )

    if (-not $Assignments) { $Assignments = @(Get-RBACRoleAssignments) }
    $nodes = [System.Collections.Generic.List[object]]::new()
    $edges = [System.Collections.Generic.List[object]]::new()
    $groupSummary = {
        param($entries)
        $counts = @{}
        foreach ($e in $entries) { $counts[$e.Group] = 1 + [int]$counts[$e.Group] }
        (@('Read', 'Modify', 'Destructive', 'Create', 'Other') | Where-Object { $counts[$_] } | ForEach-Object { "$_ $($counts[$_])" }) -join ', '
    }
    $addCmdlets = {
        param($entries, $parentId)
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            $nodes.Add((New-RBACGraphNode -Id "cmd$i" -Type 'cmdlet' -Label $e.ShortName -Group $e.Group -Badge 'CMDLET' `
                        -Tooltip "$($e.Name) [$($e.Group), $($e.Verb)]" `
                        -Rows @((New-RBACGraphRow 'Full name' $e.Name), (New-RBACGraphRow 'Group' $e.Group), (New-RBACGraphRow 'Verb' $e.Verb)) `
                        -Nav @{ view = 'Commands'; name = $e.ShortName; label = 'Look up in Command Lookup' }))
            $edges.Add([ordered]@{ source = $parentId; target = "cmd$i"; kind = 'cmdlet'; group = $e.Group })
        }
    }
    $readEntries = {
        param($role)
        try { return @(Get-RBACClassifiedRoleEntries -Role $role) }
        catch { Write-Warning "$($_.Exception.Message)"; return @() }
    }

    switch ($Kind) {
        'Assignment' {
            $a = @($Assignments | Where-Object { "$($_.Name)" -eq $Name }) | Select-Object -First 1
            if (-not $a) { throw [System.Management.Automation.ItemNotFoundException]::new("Assignment '$Name' not found.") }
            $entries = & $readEntries "$($a.Role)"
            $customWrite = Resolve-RBACScopeName -Assignment $a -Which Write
            $write = Get-RBACScopeDisplay -Assignment $a -Which Write
            $read = Get-RBACScopeDisplay -Assignment $a -Which Read
            $eac = if ("$($a.RoleAssigneeType)" -ne 'RoleGroup') { $script:RBACEacDirectNote } else { '' }
            $summary = & $groupSummary $entries

            $hubRows = @(
                (New-RBACGraphRow 'Role' $a.Role), (New-RBACGraphRow 'Assignee' $a.RoleAssignee),
                (New-RBACGraphRow 'Assignee type' $a.RoleAssigneeType), (New-RBACGraphRow 'Write scope' $write),
                (New-RBACGraphRow 'Read scope' $read), (New-RBACGraphRow 'Enabled' $a.Enabled),
                (New-RBACGraphRow 'Cmdlets' $entries.Count))
            if ($eac) { $hubRows += (New-RBACGraphRow 'EAC visibility' $eac) }
            $nodes.Add((New-RBACGraphNode -Id 'hub' -Type 'hub' -Label "$($a.Name)" -Sub 'ASSIGNMENT' -Badge 'ASSIGNMENT' -Rows $hubRows `
                        -Tooltip "Assignment: $($a.Name)" -Nav @{ view = 'Assignments'; name = "$($a.Name)"; label = 'Open in Role Assignments' }))

            $roleRows = @(New-RBACGraphRow 'Cmdlets granted' $entries.Count)
            if ($summary) { $roleRows += (New-RBACGraphRow 'By group' $summary) }
            $nodes.Add((New-RBACGraphNode -Id 'role' -Type 'role' -Label "$($a.Role)" -Sub 'What: Role' -Badge 'ROLE' -Rows $roleRows `
                        -Tooltip "Role: $($a.Role)" -Nav @{ view = 'Roles'; name = "$($a.Role)"; label = 'Open in Roles' }))

            $asgRows = @(New-RBACGraphRow 'Type' $a.RoleAssigneeType)
            if ($eac) { $asgRows += (New-RBACGraphRow 'EAC visibility' $eac) }
            $asgLabel = if ($a.AssigneeDisplayName) { "$($a.AssigneeDisplayName)" } else { "$($a.RoleAssignee)" }
            $nodes.Add((New-RBACGraphNode -Id 'assignee' -Type 'assignee' -Label $asgLabel -Sub "Who: $($a.RoleAssigneeType)" -Badge 'ASSIGNEE' `
                        -Rows $asgRows -Tooltip "Assignee: $($a.RoleAssignee) ($($a.RoleAssigneeType))" `
                        -Nav @{ view = 'UserRights'; name = "$($a.RoleAssignee)"; label = 'Open in Permissions' }))

            $scopeRows = @((New-RBACGraphRow 'Write scope' $write), (New-RBACGraphRow 'Read scope' $read))
            $scopeNav = if ($customWrite) { @{ view = 'Scopes'; name = $customWrite; label = 'Open in Scopes' } } else { $null }
            $nodes.Add((New-RBACGraphNode -Id 'scope' -Type 'scope' -Label $write -Sub "Where. Read: $read" -Badge 'SCOPE' -Rows $scopeRows `
                        -Tooltip "Write scope: $write. Read scope: $read" -Nav $scopeNav))

            foreach ($t in 'role', 'assignee', 'scope') { $edges.Add([ordered]@{ source = 'hub'; target = $t; kind = 'spoke'; group = '' }) }
            & $addCmdlets $entries 'role'
            $meta = [ordered]@{
                title = "$($a.Name)"; role = "$($a.Role)"; assignee = "$($a.RoleAssignee)"; assigneeType = "$($a.RoleAssigneeType)"
                scope = $write; readScope = $read; customWriteScope = $customWrite; cmdletCount = $entries.Count
                enabled = [bool]$a.Enabled
            }
        }
        'User' {
            $rights = @(Get-RBACUserEffectiveRoles -User $Name -Assignments $Assignments)
            $nodes.Add((New-RBACGraphNode -Id 'hub' -Type 'account' -Label $Name -Sub 'ACCOUNT' -Badge 'ACCOUNT' `
                        -Rows @(New-RBACGraphRow 'Effective roles' $rights.Count) `
                        -Nav @{ view = 'UserRights'; name = $Name; label = 'Open in Permissions' }))
            for ($i = 0; $i -lt $rights.Count; $i++) {
                $r = $rights[$i]
                $nodes.Add((New-RBACGraphNode -Id "r$i" -Type 'role' -Label "$($r.Role)" -Sub "$($r.Via)" -Group "Scope: $($r.WriteScope)" -Badge 'ROLE' `
                            -Tooltip "$($r.Role). $($r.Via). Write: $($r.WriteScope). Read: $($r.ReadScope)" `
                            -Rows @((New-RBACGraphRow 'Granted' $r.Via), (New-RBACGraphRow 'Write scope' $r.WriteScope), (New-RBACGraphRow 'Read scope' $r.ReadScope)) `
                            -Nav @{ view = 'Roles'; name = "$($r.Role)"; label = 'Open in Roles' } -CmdletsRole "$($r.Role)"))
                $edges.Add([ordered]@{ source = 'hub'; target = "r$i"; kind = 'spoke'; group = '' })
            }
            $meta = [ordered]@{ title = $Name; roleCount = $rights.Count }
        }
        'Application' {
            # One service principal: its roles round it, each role to its write scope,
            # a scope shared by several roles drawn once.
            $mine = @($Assignments | Where-Object {
                    "$($_.RoleAssigneeType)" -eq 'ServicePrincipal' -and
                    ("$($_.RoleAssignee)" -eq $Name -or "$($_.AssigneeDisplayName)" -eq $Name) })
            if (-not $mine) { throw [System.Management.Automation.ItemNotFoundException]::new("No assignment for application '$Name'.") }
            $appLabel = if ($mine[0].AssigneeDisplayName) { "$($mine[0].AssigneeDisplayName)" } else { $Name }
            $nodes.Add((New-RBACGraphNode -Id 'hub' -Type 'hub' -Label $appLabel -Sub 'APPLICATION' -Badge 'APPLICATION' `
                        -Tooltip "Application: $appLabel" `
                        -Rows @((New-RBACGraphRow 'Object id' $mine[0].RoleAssignee), (New-RBACGraphRow 'Roles' $mine.Count))))
            $scopeIds = @{}
            for ($i = 0; $i -lt $mine.Count; $i++) {
                $a = $mine[$i]
                $write = Get-RBACScopeDisplay -Assignment $a -Which Write
                $read = Get-RBACScopeDisplay -Assignment $a -Which Read
                $nodes.Add((New-RBACGraphNode -Id "r$i" -Type 'role' -Label "$($a.Role)" -Sub 'What: Role' -Badge 'ROLE' -CmdletsRole "$($a.Role)" `
                            -Tooltip "Assignment: $($a.Name)" `
                            -Rows @((New-RBACGraphRow 'Assignment' $a.Name), (New-RBACGraphRow 'Write scope' $write), (New-RBACGraphRow 'Read scope' $read), (New-RBACGraphRow 'Enabled' $a.Enabled)) `
                            -Nav @{ view = 'Assignments'; name = "$($a.Name)"; label = 'Open in Role Assignments' }))
                $edges.Add([ordered]@{ source = 'hub'; target = "r$i"; kind = 'spoke'; group = '' })
                if (-not $scopeIds.ContainsKey($write)) {
                    $sid = "s$($scopeIds.Count)"
                    $scopeIds[$write] = $sid
                    $customWrite = Resolve-RBACScopeName -Assignment $a -Which Write
                    $scopeNav = if ($customWrite) { @{ view = 'Scopes'; name = $customWrite; label = 'Open in Scopes' } } else { $null }
                    $nodes.Add((New-RBACGraphNode -Id $sid -Type 'scope' -Label $write -Sub "Where. Read: $read" -Badge 'SCOPE' `
                                -Rows @((New-RBACGraphRow 'Write scope' $write), (New-RBACGraphRow 'Read scope' $read)) `
                                -Tooltip "Write scope: $write" -Nav $scopeNav))
                }
                $edges.Add([ordered]@{ source = "r$i"; target = $scopeIds[$write]; kind = 'spoke'; group = '' })
            }
            $meta = [ordered]@{ title = $appLabel; roleCount = $mine.Count }
        }
        'RoleGroup' {
            # One role group: members on one side, roles on the other, each role to its
            # write scope, a scope shared by several roles drawn once.
            $group = Get-RoleGroup -Identity $Name -ErrorAction Stop | Select-Object -First 1
            if (-not $group) { throw [System.Management.Automation.ItemNotFoundException]::new("Role group '$Name' not found.") }
            $gName = "$($group.Name)"
            $mine = @($Assignments | Where-Object { "$($_.RoleAssigneeType)" -eq 'RoleGroup' -and "$($_.RoleAssignee)" -eq $gName -and "$($_.RoleAssignmentDelegationType)" -notlike 'Delegating*' })
            $memberNames = @($group.Members | ForEach-Object { "$_" } | Where-Object { $_ })
            $nodes.Add((New-RBACGraphNode -Id 'hub' -Type 'hub' -Label $gName -Sub 'ROLE GROUP' -Badge 'ROLE GROUP' `
                        -Tooltip "Role group: $gName" `
                        -Rows @((New-RBACGraphRow 'Members' $memberNames.Count), (New-RBACGraphRow 'Roles' $mine.Count)) `
                        -Nav @{ view = 'RoleGroups'; name = $gName; label = 'Open in Role Groups' }))
            $memberCap = 40
            for ($i = 0; $i -lt [Math]::Min($memberNames.Count, $memberCap); $i++) {
                $m = $memberNames[$i]
                $rcp = $null
                try { $rcp = Get-Recipient -Identity $m -ErrorAction Stop | Select-Object -First 1 } catch { $rcp = $null }
                $label = if ($rcp -and $rcp.DisplayName) { "$($rcp.DisplayName)" } else { $m }
                $type = if ($rcp) { "$($rcp.RecipientTypeDetails)" } else { 'Unresolved' }
                $addr = if ($rcp) { "$($rcp.PrimarySmtpAddress)" } else { '' }
                $nodes.Add((New-RBACGraphNode -Id "m$i" -Type 'assignee' -Label $label -Sub "Member: $type" -Badge 'MEMBER' `
                            -Tooltip "$label ($type)" `
                            -Rows @((New-RBACGraphRow 'Type' $type), (New-RBACGraphRow 'Address' $addr)) `
                            -Nav @{ view = 'UserRights'; name = $label; label = 'Open in Permissions' }))
                $edges.Add([ordered]@{ source = 'hub'; target = "m$i"; kind = 'spoke'; group = '' })
            }
            if ($memberNames.Count -gt $memberCap) {
                $nodes.Add((New-RBACGraphNode -Id 'mmore' -Type 'assignee' -Label "+$($memberNames.Count - $memberCap) more" -Sub 'Members' -Badge 'MEMBER' `
                            -Tooltip 'Open the role group to see every member.' -Nav @{ view = 'RoleGroups'; name = $gName; label = 'Open in Role Groups' }))
                $edges.Add([ordered]@{ source = 'hub'; target = 'mmore'; kind = 'spoke'; group = '' })
            }
            $scopeIds = @{}
            for ($i = 0; $i -lt $mine.Count; $i++) {
                $a = $mine[$i]
                $write = Get-RBACScopeDisplay -Assignment $a -Which Write
                $read = Get-RBACScopeDisplay -Assignment $a -Which Read
                $nodes.Add((New-RBACGraphNode -Id "r$i" -Type 'role' -Label "$($a.Role)" -Sub 'What: Role' -Badge 'ROLE' -CmdletsRole "$($a.Role)" `
                            -Tooltip "Assignment: $($a.Name)" `
                            -Rows @((New-RBACGraphRow 'Assignment' $a.Name), (New-RBACGraphRow 'Write scope' $write), (New-RBACGraphRow 'Read scope' $read), (New-RBACGraphRow 'Enabled' $a.Enabled)) `
                            -Nav @{ view = 'Assignments'; name = "$($a.Name)"; label = 'Open in Role Assignments' }))
                $edges.Add([ordered]@{ source = 'hub'; target = "r$i"; kind = 'spoke'; group = '' })
                if (-not $scopeIds.ContainsKey($write)) {
                    $sid = "s$($scopeIds.Count)"
                    $scopeIds[$write] = $sid
                    $customWrite = Resolve-RBACScopeName -Assignment $a -Which Write
                    $scopeNav = if ($customWrite) { @{ view = 'Scopes'; name = $customWrite; label = 'Open in Scopes' } } else { $null }
                    $tip = if ($write -eq 'Read only') { 'This role has no write cmdlets' } else { "Write scope: $write" }
                    $nodes.Add((New-RBACGraphNode -Id $sid -Type 'scope' -Label $write -Sub "Where. Read: $read" -Badge 'SCOPE' `
                                -Rows @((New-RBACGraphRow 'Write scope' $write), (New-RBACGraphRow 'Read scope' $read)) `
                                -Tooltip $tip -Nav $scopeNav))
                }
                $edges.Add([ordered]@{ source = "r$i"; target = $scopeIds[$write]; kind = 'spoke'; group = '' })
            }
            $meta = [ordered]@{ title = $gName; roleCount = $mine.Count; memberCount = $memberNames.Count }
        }
        'Role' {
            $entries = & $readEntries $Name
            $usedBy = @($Assignments | Where-Object { "$($_.Role)" -eq $Name })
            $nodes.Add((New-RBACGraphNode -Id 'hub' -Type 'rolehub' -Label $Name -Sub 'ROLE' -Badge 'ROLE' -CmdletsRole $Name `
                        -Rows @((New-RBACGraphRow 'Cmdlets' $entries.Count), (New-RBACGraphRow 'Used by' "$($usedBy.Count) assignment(s)")) `
                        -Nav @{ view = 'Roles'; name = $Name; label = 'Open in Roles' }))
            & $addCmdlets $entries 'hub'
            for ($i = 0; $i -lt $usedBy.Count; $i++) {
                $u = $usedBy[$i]
                $toRights = @('RoleGroup', 'User', 'SecurityGroup') -contains "$($u.RoleAssigneeType)"
                $nav = if ($toRights) { @{ view = 'UserRights'; name = "$($u.RoleAssignee)"; label = 'Open in Permissions' } }
                else { @{ view = 'Assignments'; name = "$($u.Name)"; label = 'Open in Role Assignments' } }
                $nodes.Add((New-RBACGraphNode -Id "u$i" -Type 'usedby' -Label "$($u.RoleAssignee)" -Sub "Used by: $($u.RoleAssigneeType)" -Badge 'ASSIGNEE' `
                            -Tooltip "Assignment: $($u.Name)" -Nav $nav `
                            -Rows @((New-RBACGraphRow 'Assignment' $u.Name), (New-RBACGraphRow 'Type' $u.RoleAssigneeType), (New-RBACGraphRow 'Write scope' $u.RecipientWriteScope))))
                $edges.Add([ordered]@{ source = 'hub'; target = "u$i"; kind = 'usedby'; group = '' })
            }
            $meta = [ordered]@{ title = $Name; cmdletCount = $entries.Count; usedBy = $usedBy.Count }
        }
    }
    $meta.generated = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    return [ordered]@{ kind = $Kind; meta = $meta; nodes = @($nodes); edges = @($edges) }
}

function Get-RBACRoleGroupDetail {
    <#
    .SYNOPSIS
        Everything the role group drawer shows: members, roles with cmdlets, assignments.
    .DESCRIPTION
        Reads the role group, resolves each member with Get-Recipient (display name,
        primary SMTP address, type, department; up to -MemberCap members), lists each
        role with its origin, parent and cmdlets, and the group's role assignments
        with their write scope. Returns one object. Members that cannot be resolved
        keep the name stored on the group.
    .PARAMETER Name
        Role group name.
    .PARAMETER Assignments
        Optional assignments already read, to skip a Get-ManagementRoleAssignment call.
    .PARAMETER Roles
        Optional roles already read (Get-RBACRoles), for origin and parent.
    .EXAMPLE
        Get-RBACRoleGroupDetail -Name 'Help Desk'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Name,
        [Parameter()] [object[]]$Assignments,
        [Parameter()] [object[]]$Roles,
        [Parameter()] [int]$MemberCap = 200,
        [Parameter()] [switch]$SkipCmdlets
    )

    $group = Get-RoleGroup -Identity $Name -ErrorAction Stop | Select-Object -First 1
    if (-not $group) { throw [System.Management.Automation.ItemNotFoundException]::new("Role group '$Name' not found.") }
    if (-not $Assignments) { $Assignments = @(Get-RBACRoleAssignments) }
    if (-not $Roles) { $Roles = @(Get-RBACRoles) }
    $roleByName = @{}
    foreach ($r in $Roles) { $roleByName["$($r.Name)"] = $r }

    $memberNames = @($group.Members | ForEach-Object { "$_" } | Where-Object { $_ })
    $members = foreach ($m in ($memberNames | Select-Object -First $MemberCap)) {
        $rcp = $null
        try { $rcp = Get-Recipient -Identity $m -ErrorAction Stop | Select-Object -First 1 } catch { $rcp = $null }
        [PSCustomObject][ordered]@{
            Name                 = if ($rcp) { "$($rcp.Name)" } else { $m }
            PrimarySmtpAddress   = if ($rcp) { "$($rcp.PrimarySmtpAddress)" } else { '' }
            RecipientTypeDetails = if ($rcp) { "$($rcp.RecipientTypeDetails)" } else { '' }
            Department           = if ($rcp -and $rcp.PSObject.Properties['Department']) { "$($rcp.Department)" } else { '' }
            Resolved             = [bool]$rcp
        }
    }

    $allCmdlets = @{}
    $roleRows = foreach ($roleName in @($group.Roles | ForEach-Object { "$_" } | Where-Object { $_ })) {
        $cmdlets = @()
        if (-not $SkipCmdlets) { try { $cmdlets = @(Get-RBACRoleEntries -Role $roleName | ForEach-Object { ("$_" -split '\\')[-1] }) } catch { $cmdlets = @() } }
        foreach ($c in $cmdlets) { $allCmdlets[$c] = $true }
        $info = $roleByName[$roleName]
        [PSCustomObject][ordered]@{
            Name    = $roleName
            Origin  = if ($info) { "$($info.Origin)" } else { '' }
            Parent  = if ($info) { "$($info.Parent)" } else { '' }
            Cmdlets = if ($SkipCmdlets) { $null } else { $cmdlets }
        }
    }

    $related = @(Get-RBACRelatedAssignments -Kind RoleGroup -Name "$($group.Name)" -Assignments $Assignments | ForEach-Object {
            [PSCustomObject][ordered]@{
                Name        = "$($_.Name)"
                Role        = "$($_.Role)"
                WriteScope  = if (@('NoScope', 'None') -contains "$($_.RecipientWriteScope)") { 'Read only' } else { "$($_.RecipientWriteScope)" }
                CustomScope = "$($_.CustomRecipientWriteScope)"
                Enabled     = [bool]$_.Enabled
            }
        })
    $scopes = @($related | ForEach-Object { if ($_.CustomScope) { $_.CustomScope } elseif ($_.WriteScope) { $_.WriteScope } else { 'Organization' } } | Sort-Object -Unique)

    $origin = ''
    $listed = @(Get-RBACRoleGroups) | Where-Object { "$($_.Name)" -eq "$($group.Name)" } | Select-Object -First 1
    if ($listed) { $origin = "$($listed.Origin)" }

    return [PSCustomObject][ordered]@{
        Name           = "$($group.Name)"
        Description    = "$($group.Description)"
        Origin         = $origin
        ManagedBy      = @($group.ManagedBy | ForEach-Object { "$_" } | Where-Object { $_ })
        WhenCreated    = $group.WhenCreated
        MemberCount    = $memberNames.Count
        MembersShown   = @($members).Count
        Members        = @($members)
        Roles          = @($roleRows)
        Assignments    = $related
        WriteScopes    = $scopes
        CmdletCount    = if ($SkipCmdlets) { $null } else { $allCmdlets.Count }
    }
}

function Get-RBACPermissions {
    <#
    .SYNOPSIS
        Who holds which role, with role groups unfolded into their members.
    .DESCRIPTION
        One row per holder and role assignment. A role group assignment gives one row
        per member of the group (resolved with Get-Recipient, each name read once).
        A direct assignment to a user, a security group or an application gives one
        row. Delegating, disabled and role assignment policy rows are left out: they
        do not let anybody run the role. Members that Entra adds through an admin role
        (a nested Entra group) are not unfolded.
    .PARAMETER Assignments
        Optional assignments already read, to skip a Get-ManagementRoleAssignment call.
    .EXAMPLE
        Get-RBACPermissions | Where-Object Role -eq 'Mail Recipients'
    #>
    [CmdletBinding()]
    param([Parameter()] [object[]]$Assignments)

    if (-not $Assignments) { $Assignments = @(Get-RBACRoleAssignments) }

    $recipients = @{}
    $resolve = {
        param($name)
        $key = "$name"
        if (-not $recipients.ContainsKey($key)) {
            $r = $null
            try { $r = Get-Recipient -Identity $key -ErrorAction Stop | Select-Object -First 1 } catch { $r = $null }
            $recipients[$key] = $r
        }
        return $recipients[$key]
    }
    $typeOf = {
        param($r)
        if (-not $r) { return 'User' }
        if ("$($r.RecipientTypeDetails)" -match 'Group') { return 'Group' }
        return 'User'
    }

    $groupMembers = @{}
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($a in @($Assignments)) {
        if ($a.Enabled -eq $false) { continue }
        $delegating = "$($a.RoleAssignmentDelegationType)"
        if ($delegating -like 'Delegating*' -or "$($a.Name)" -match '-Delegating$') { continue }
        $type = "$($a.RoleAssigneeType)"
        $write = Get-RBACScopeDisplay -Assignment $a -Which Write
        $read = Get-RBACScopeDisplay -Assignment $a -Which Read
        $base = [ordered]@{ Role = "$($a.Role)"; WriteScope = $write; ReadScope = $read; Assignment = "$($a.Name)" }

        switch ($type) {
            'RoleGroup' {
                $gName = "$($a.RoleAssignee)"
                if (-not $groupMembers.ContainsKey($gName)) {
                    $names = @()
                    try { $names = @((Get-RoleGroup -Identity $gName -ErrorAction Stop).Members | ForEach-Object { "$_" } | Where-Object { $_ }) }
                    catch { Write-Verbose "Get-RoleGroup '$gName': $($_.Exception.Message)" }
                    $groupMembers[$gName] = $names
                }
                foreach ($m in $groupMembers[$gName]) {
                    $r = & $resolve $m
                    $row = [ordered]@{
                        Who     = if ($r) { "$($r.DisplayName)" } else { $m }
                        Type    = & $typeOf $r
                        Address = if ($r) { "$($r.PrimarySmtpAddress)" } else { '' }
                        Via     = "Role group $gName"
                        RoleGroup = $gName
                        Identity  = $m
                    }
                    foreach ($k in $base.Keys) { $row[$k] = $base[$k] }
                    $rows.Add([PSCustomObject]$row)
                }
            }
            'ServicePrincipal' {
                $name = if ($a.AssigneeDisplayName) { "$($a.AssigneeDisplayName)" } else { "$($a.RoleAssignee)" }
                $row = [ordered]@{ Who = $name; Type = 'App'; Address = "$($a.RoleAssignee)"; Via = 'Direct'; RoleGroup = ''; Identity = "$($a.RoleAssignee)" }
                foreach ($k in $base.Keys) { $row[$k] = $base[$k] }
                $rows.Add([PSCustomObject]$row)
            }
            { $_ -in 'User', 'SecurityGroup', 'LinkedSecurityGroup' } {
                $r = & $resolve $a.RoleAssignee
                $row = [ordered]@{
                    Who     = if ($r) { "$($r.DisplayName)" } else { "$($a.RoleAssignee)" }
                    Type    = if ($type -eq 'User') { 'User' } else { 'Group' }
                    Address = if ($r) { "$($r.PrimarySmtpAddress)" } else { '' }
                    Via     = 'Direct'
                    RoleGroup = ''
                    Identity  = "$($a.RoleAssignee)"
                }
                foreach ($k in $base.Keys) { $row[$k] = $base[$k] }
                $rows.Add([PSCustomObject]$row)
            }
        }
    }
    return @($rows)
}