# Strip a tenant-specific numeric suffix from a backing-group name
# (e.g. TenantAdmins_645169969 -> TenantAdmins), so names match across tenants.
function Get-RBACNormalizedName {
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return $Name }
    # Only the known Microsoft backing-group names carry a tenant-specific suffix
    # (a number or a hex hash). Normalise just those, never an arbitrary custom name.
    $backingPrefixes = @('TenantAdmins', 'ExchangeServiceAdmins', 'HelpdeskAdmins', 'GlobalReaders',
        'SecurityAdmins', 'SecurityReaders', 'MailboxAdmins', 'ISVMailboxUsers')
    foreach ($prefix in $backingPrefixes) {
        # Exact Microsoft format only: Prefix_<number> (optionally negative).
        if ($Name -match ('^' + [regex]::Escape($prefix) + '_-?\d{5,}$')) { return $prefix }
    }
    # RIM backing group: RIM-MailboxAdmins<32 hex>.
    if ($Name -match '^RIM-MailboxAdmins[0-9a-fA-F]{16,}$') { return 'RIM-MailboxAdmins' }
    return $Name
}

# The Microsoft built-in RBAC reference shipped with the module (Data/BuiltInBaseline.json):
# the standard role groups, roles and their cmdlets. Presence in it is the source
# of truth for 'built-in vs new'. Loaded once and cached. No tenant data inside.
$script:RBACBuiltInReference = $null
function Get-RBACBuiltInReference {
    if ($null -ne $script:RBACBuiltInReference) { return $script:RBACBuiltInReference }
    $empty = [PSCustomObject]@{ RoleGroups = @{}; Roles = @{}; Scopes = @{} }
    $path = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Data/BuiltInBaseline.json'
    if (-not (Test-Path -LiteralPath $path)) {
        $script:RBACBuiltInReference = $empty
        return $script:RBACBuiltInReference
    }
    try {
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $roleGroups = @{}
        foreach ($g in @($json.RoleGroups)) { $roleGroups[(Get-RBACNormalizedName "$($g.Name)").ToLowerInvariant()] = $true }
        $roles = @{}
        foreach ($r in @($json.Roles)) { $roles["$($r.Name)".Trim().ToLowerInvariant()] = $true }
        $scopes = @{}
        foreach ($s in @($json.Scopes)) { $scopes["$($s.Name)".Trim().ToLowerInvariant()] = $true }
        $script:RBACBuiltInReference = [PSCustomObject]@{ RoleGroups = $roleGroups; Roles = $roles; Scopes = $scopes }
    }
    catch {
        Write-Host "[!] Could not read the built-in reference: $($_.Exception.Message). Falling back to heuristics." -ForegroundColor Yellow
        $script:RBACBuiltInReference = $empty
    }
    return $script:RBACBuiltInReference
}

# Is this name a Microsoft built-in, per the shipped reference? Type: RoleGroups, Roles or Scopes.
function Test-RBACReferenceBuiltIn {
    param([string]$Name, [ValidateSet('RoleGroups', 'Roles', 'Scopes')][string]$Type)
    $reference = Get-RBACBuiltInReference
    $set = $reference.$Type
    if (($null -eq $set) -or ($set.Count -eq 0)) { return $null }   # no reference: caller falls back
    $key = (Get-RBACNormalizedName "$Name").Trim().ToLowerInvariant()
    return [bool]$set.ContainsKey($key)
}

function Get-RBACRoleGroups {
    <#
    .SYNOPSIS
        Get Exchange RBAC role groups
    .DESCRIPTION
        Retrieves role groups from Exchange with formatted data for display
    .EXAMPLE
        Get-RBACRoleGroups
    #>
    [CmdletBinding()]
    param()

    # Built-in Exchange Online role groups - exact names.
    $builtInRoleGroupNames = @(
        'Compliance Administrator', 'Compliance Management',
        'Communication Compliance', 'Communication Compliance Administrators',
        'Communication Compliance Investigators',
        'Delegated Setup', 'Discovery Management',
        'Help Desk', 'Hygiene Management',
        'Information Protection', 'Information Protection Admins',
        'Information Protection Analysts', 'Information Protection Investigators',
        'Information Protection Readers',
        'Insider Risk Management', 'Insider Risk Management Admins',
        'Insider Risk Management Investigators',
        'MailboxSearch', 'Organization Management',
        'Places Administrators',
        'Privacy Management', 'Privacy Management Administrators',
        'Privacy Management Investigators',
        'Public Folder Management', 'Recipient Management', 'Records Management',
        'Security Administrator', 'Security Operator', 'Security Reader',
        'Server Management', 'UM Management',
        'View-Only Organization Management', 'View-Only Recipient Management'
    )
    # Built-in role groups whose tenant-scoped suffix varies (e.g. "MailboxAdmins_1e071").
    $builtInRoleGroupPrefixes = @(
        'ISVMailboxUsers_', 'MailboxAdmins_', 'HelpdeskAdmins_',
        'TenantAdmins_', 'ExchangeServiceAdmins_',
        'GlobalReaders_', 'SecurityAdmins_', 'SecurityReaders_'
    )

    function Test-IsBuiltInRoleGroup {
        param($Group, [string[]]$Names, [string[]]$Prefixes)
        # Do NOT trust Get-RoleGroup's RoleGroupType for this check: in Exchange
        # Online both built-in and custom role groups commonly report
        # RoleGroupType='Standard', so matching on it classified every role group
        # as built-in and made the 'custom' chip return nothing.
        # The reliable signal is the curated name list + tenant-suffixed prefixes.
        $name = "$($Group.Name)".Trim()
        if ([string]::IsNullOrEmpty($name)) { return $false }
        foreach ($n in $Names) {
            if ([string]::Equals($n, $name, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
        foreach ($p in $Prefixes) {
            if ($name.StartsWith($p, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
        return $false
    }

    try {
        $roleGroups = Get-RoleGroup -ErrorAction Stop
        if (-not $roleGroups) { return @() }

        $displayData = foreach ($g in $roleGroups) {
            # Built-in if the reference knows it (role group names are unique, so a
            # match is authoritative) OR the curated/heuristic signal says so. The
            # reference only upgrades to built-in, it never overrides the heuristic.
            $refBuiltIn = Test-RBACReferenceBuiltIn -Name $g.Name -Type 'RoleGroups'
            $isBuiltIn = ($refBuiltIn -eq $true) -or (Test-IsBuiltInRoleGroup -Group $g -Names $builtInRoleGroupNames -Prefixes $builtInRoleGroupPrefixes)
            $origin = if ($isBuiltIn) { 'Built-in' } else { 'Custom' }

            [PSCustomObject]@{
                Name        = $g.Name
                Description = $g.Description
                Origin      = $origin
                MemberCount = if ($g.Members) { @($g.Members).Count } else { 0 }
                RoleCount   = if ($g.Roles)   { @($g.Roles).Count   } else { 0 }
                Members     = $g.Members
                Roles       = $g.Roles
            }
        }
        return $displayData
    }
    catch {
        throw "Error loading role groups: $_"
    }
}

function Get-RBACRoles {
    <#
    .SYNOPSIS
        Get Exchange RBAC roles
    .DESCRIPTION
        Retrieves management roles from Exchange and tags each with an Origin
        (Built-in vs Custom) using algorithmic signals only - no curated name
        list to maintain.

        A role is classified Built-in if any of these hold:
          - IsRootRole = $true (top-level shipped role)
          - IsEndUserRole = $true (the My* self-service roles)
          - The role's Name appears as the Parent of at least one other role
            (= intermediate node of the built-in role tree)

        Anything else is Custom (admin-created via New-ManagementRole).
    .EXAMPLE
        Get-RBACRoles
    #>
    [CmdletBinding()]
    param()

    try {
        $roles = Get-ManagementRole -ErrorAction Stop
        if (-not $roles -or $roles.Count -eq 0) { return @() }

        # Build the set of names that act as a Parent for at least one role.
        $parentNames = @{}
        foreach ($r in $roles) {
            $p = "$($r.Parent)"
            if ($p) { $parentNames[$p] = $true }
        }

        foreach ($r in $roles) {
            # Built-in if the reference knows it (it upgrades Microsoft roles like
            # RIM and Places that the heuristic alone missed; role names are unique)
            # OR the IsRootRole / parent heuristic says so. The reference only
            # upgrades to built-in, it never marks a heuristic-built-in role Custom.
            $refBuiltIn = Test-RBACReferenceBuiltIn -Name $r.Name -Type 'Roles'
            $isBuiltIn = ($refBuiltIn -eq $true) -or $r.IsRootRole -or $r.IsEndUserRole -or $parentNames.ContainsKey([string]$r.Name)
            $origin = if ($isBuiltIn) { 'Built-in' } else { 'Custom' }
            $r | Add-Member -NotePropertyName 'Origin' -NotePropertyValue $origin -Force
        }
        return $roles
    }
    catch {
        throw "Failed to retrieve roles: $($_.Exception.Message)"
    }
}

function Get-RBACRoleAssignments {
    <#
    .SYNOPSIS
        Get Exchange RBAC role assignments
    .DESCRIPTION
        Retrieves role assignments from Exchange with formatted data for display
    .EXAMPLE
        Get-RBACRoleAssignments
    #>
    [CmdletBinding()]
    param()
    
    try {
        # Get all role assignments
        $rawRoleAssignments = Get-ManagementRoleAssignment

        # Remove duplicates by grouping on Name
        $roleAssignments = $rawRoleAssignments | Group-Object -Property Name | ForEach-Object { $_.Group[0] }

        if ($roleAssignments) {
            # An application is assigned by its service principal id: resolve the display name
            # once (Get-ServicePrincipal is the Exchange cmdlet, absent in older sessions and the demo).
            $appNames = @{}
            if (@($roleAssignments | Where-Object { "$($_.RoleAssigneeType)" -match 'ServicePrincipal' }).Count) {
                try {
                    foreach ($sp in @(Get-ServicePrincipal -ErrorAction Stop)) {
                        foreach ($id in @($sp.ObjectId, $sp.AppId, $sp.Identity, $sp.Name)) {
                            if ($id -and $sp.DisplayName) { $appNames["$id"] = "$($sp.DisplayName)" }
                        }
                    }
                }
                catch { Write-Warning "Application names not resolved, Get-ServicePrincipal failed: $($_.Exception.Message)" }
                Write-Verbose "Application names resolved: $($appNames.Count) keys."
            }

            # Prepare data for display
            $displayData = $roleAssignments | ForEach-Object {
                # Format read scope with details if available
                $readScope = $_.RecipientReadScope
                if ($_.CustomRecipientReadScope) {
                    $readScope = "Custom: $($_.CustomRecipientReadScope)"
                    if ($_.ReadScopeDetails -and $_.ReadScopeDetails.RecipientFilter) {
                        $readScope += " (Filter: $($_.ReadScopeDetails.RecipientFilter))"
                    }
                }
                
                # Format write scope with details if available
                $writeScope = $_.RecipientWriteScope
                if ($_.CustomRecipientWriteScope) {
                    $writeScope = "Custom: $($_.CustomRecipientWriteScope)"
                    if ($_.WriteScopeDetails -and $_.WriteScopeDetails.RecipientFilter) {
                        $writeScope += " (Filter: $($_.WriteScopeDetails.RecipientFilter))"
                    }
                }
                
                [PSCustomObject]@{
                    Name                      = $_.Name
                    Role                      = $_.Role
                    RoleAssignee              = $_.RoleAssigneeName
                    RoleAssigneeType          = $_.RoleAssigneeType
                    # Display name of an application assignee; empty for every other type.
                    AssigneeDisplayName       = $appNames["$($_.RoleAssigneeName)"]
                    Enabled                   = $_.Enabled
                    WhenCreated               = $_.WhenCreated
                    RecipientReadScope        = $readScope
                    RecipientWriteScope       = $writeScope
                    CustomRecipientReadScope  = $_.CustomRecipientReadScope
                    CustomRecipientWriteScope = $_.CustomRecipientWriteScope
                    # Every scope field, so the drift report catches a change in
                    # any of them (not only the friendly read/write labels).
                    ExclusiveRecipientWriteScope     = $_.ExclusiveRecipientWriteScope
                    CustomResourceScope              = $_.CustomResourceScope
                    RecipientOrganizationalUnitScope = $_.RecipientOrganizationalUnitScope
                    RecipientAdministrativeUnitScope = $_.RecipientAdministrativeUnitScope
                    CustomConfigWriteScope           = $_.CustomConfigWriteScope
                    ConfigWriteScope                 = $_.ConfigWriteScope
                    ConfigReadScope                  = $_.ConfigReadScope
                    ReadScopeDetails          = $_.ReadScopeDetails
                    WriteScopeDetails         = $_.WriteScopeDetails
                }
            }
            return $displayData
        }
        else {
            return @()
        }
    }
    catch {
        throw "Error loading role assignments: $_"
    }
}

function Get-RBACApplicationAssignments {
    <#
    .SYNOPSIS
        The role assignments held by applications (RBAC for Applications).
    .DESCRIPTION
        Keeps the assignments whose assignee is a service principal and adds, for
        each, where it applies and where its role comes from:
          - Reach: 'Whole organization' when the write scope is 'Organization',
            'Scoped' when anything else (a management scope, an administrative
            unit, an OU) limits it.
          - RoleOrigin: Built-in or Custom, from Get-RBACRoles.
        Nothing is read from Exchange here: both inputs are already loaded.
    .PARAMETER Assignments
        The output of Get-RBACRoleAssignments.
    .PARAMETER Roles
        The output of Get-RBACRoles.
    .EXAMPLE
        Get-RBACApplicationAssignments -Assignments (Get-RBACRoleAssignments) -Roles (Get-RBACRoles)
    #>
    [CmdletBinding()]
    param(
        [object[]]$Assignments,
        [object[]]$Roles
    )

    $originByRole = @{}
    foreach ($role in @($Roles)) {
        if ($role -and $role.Name) { $originByRole["$($role.Name)"] = "$($role.Origin)" }
    }

    [System.Collections.Generic.List[PSCustomObject]]$rows = @()
    foreach ($assignment in @($Assignments)) {
        if ("$($assignment.RoleAssigneeType)" -notmatch 'ServicePrincipal') { continue }

        # The scope as Get-RBACRoleAssignments writes it: 'Organization' when nothing
        # limits the role, else the custom scope (with its filter), an administrative
        # unit or another limit.
        $scopeText = "$($assignment.RecipientWriteScope)"
        if (-not $scopeText) { $scopeText = "$($assignment.RecipientReadScope)" }
        if (-not $scopeText) { $scopeText = 'Organization' }
        $scoped = ($scopeText -ne 'Organization')

        # Where the ROLE comes from (the assignment itself is always an admin's:
        # an application is never assigned by default).
        $originValue = switch ($originByRole["$($assignment.Role)"]) {
            'Built-in' { 'Built-in role' }
            'Custom'   { 'Custom role' }
            default    { 'Unknown role' }
        }

        # The named scope that limits the app (the write scope label is only its type).
        $scopeName = @($assignment.CustomRecipientWriteScope, $assignment.CustomResourceScope, $assignment.ExclusiveRecipientWriteScope,
            $assignment.RecipientAdministrativeUnitScope, $assignment.RecipientOrganizationalUnitScope) | Where-Object { $_ } | Select-Object -First 1
        $scopeLabel = 'Organization'
        if ($scopeName) { $scopeLabel = "$scopeName" }
        elseif ($scoped) { $scopeLabel = ($scopeText -replace '^Custom: ') -replace ' \(Filter: .*\)$' }
        $rows.Add([PSCustomObject]@{
                Name        = $assignment.Name
                Application = $assignment.RoleAssignee
                AppName     = $assignment.AssigneeDisplayName
                ScopeName   = $scopeLabel
                Role        = $assignment.Role
                Reach       = if ($scoped) { 'Scoped' } else { 'Whole organization' }
                Scope       = $scopeText
                RoleOrigin  = $originValue
                Created     = $assignment.WhenCreated
                Enabled     = $assignment.Enabled
            })
    }
    return @($rows | Sort-Object Application, Role)
}

function Get-RBACManagementScopes {
    <#
    .SYNOPSIS
        Get Exchange RBAC management scopes
    .DESCRIPTION
        Retrieves management scopes from Exchange with formatted data for display
    .EXAMPLE
        Get-RBACManagementScopes
    #>
    [CmdletBinding()]
    param()
    
    try {
        $scopes = @(Get-ManagementScope -ErrorAction Stop)
    }
    catch {
        throw "Error loading management scopes: $_"
    }
    if ($scopes.Count -eq 0) { return @() }
    Write-Verbose "Get-RBACManagementScopes: Get-ManagementScope returned $($scopes.Count) scope(s)"

    # Per-scope try/catch so one bad scope doesn't silently drop all the
    # others. Symptom we just hit: 3 scopes in the tenant, only 1 reaching
    # the UI - the property-projection for a single scope was throwing and
    # an outer try/catch was swallowing the iteration mid-flight.
    $displayData = [System.Collections.Generic.List[object]]::new()
    foreach ($s in $scopes) {
        try {
            # EXO can return RecipientFilter as a multi-valued property
            # (one entry per OR'd clause). Naively interpolating it joins
            # with a single space and the resulting OPATH is invalid.
            $rawFilter = $s.RecipientFilter
            $filterStr = ''
            if ($null -ne $rawFilter) {
                if ($rawFilter -is [string]) {
                    $filterStr = $rawFilter
                }
                elseif ($rawFilter -is [System.Collections.IEnumerable]) {
                    $parts = [System.Collections.Generic.List[string]]::new()
                    foreach ($p in $rawFilter) {
                        $t = "$p".Trim()
                        if ($t) { $null = $parts.Add("($t)") }
                    }
                    if ($parts.Count -gt 0) { $filterStr = ($parts -join ' -or ') }
                }
                else {
                    $filterStr = [string]$rawFilter
                }
            }
            $origin = if ($s.Default) { 'Built-in' } else { 'Custom' }
            $obj = [PSCustomObject]@{
                Name                      = "$($s.Name)"
                ScopeRestrictionType      = "$($s.ScopeRestrictionType)"
                RecipientRoot             = "$($s.RecipientRoot)"
                RecipientFilter           = $filterStr
                DatabaseRestrictionFilter = "$($s.DatabaseRestrictionFilter)"
                ServerRestrictionFilter   = "$($s.ServerRestrictionFilter)"
                Exclusive                 = [bool]$s.Exclusive
                Default                   = [bool]$s.Default
                FilterSummary             = $filterStr
                Origin                    = $origin
                _raw                      = $s
            }
            $null = $displayData.Add($obj)
        }
        catch {
            Write-Warning "Get-RBACManagementScopes: skipping scope '$($s.Name)' - $($_.Exception.Message)"
        }
    }
    # Comma operator forces PowerShell to return the array as-is instead of
    # unwrapping a single-element collection into a scalar.
    return ,@($displayData)
}

function Get-RBACSessionCmdlets {
    <#
    .SYNOPSIS
        List the cmdlets the connected account can run in this Exchange Online session.
    .DESCRIPTION
        When you connect to Exchange Online, EXO generates a session module that
        contains only the cmdlets your RBAC roles grant you. This returns each of
        those cmdlets with its own parameters (the 15 PowerShell common/optional-common
        parameters are removed, since they are present on every cmdlet and add noise).

        The data is local to the already-loaded session module, so it is fast and
        needs no extra Exchange Online round-trip.
    .OUTPUTS
        PSCustomObject with Name and Parameters (parameters '|'-joined).
    .EXAMPLE
        Get-RBACSessionCmdlets
    #>
    [CmdletBinding()]
    param()

    # Common + optional-common parameters are on every cmdlet - hide them so the
    # Parameters column shows only the cmdlet-specific switches/arguments.
    $common = [System.Collections.Generic.HashSet[string]]::new(
        [string[]](
            [System.Management.Automation.Cmdlet]::CommonParameters +
            [System.Management.Automation.Cmdlet]::OptionalCommonParameters
        ),
        [System.StringComparer]::OrdinalIgnoreCase)

    # Resolve the connected session module: prefer the name reported by
    # Get-ConnectionInformation, and also match the classic tmpEXO_* temporary
    # module as a fallback across EXO module versions.
    $moduleNames = @(
        Get-ConnectionInformation -ErrorAction SilentlyContinue |
            Where-Object { $_.ModuleName } |
            Select-Object -ExpandProperty ModuleName -Unique
    )
    $moduleNames += @(Get-Module | Where-Object { $_.Name -like 'tmpEXO_*' } | ForEach-Object Name)
    $moduleNames = @($moduleNames | Where-Object { $_ } | Select-Object -Unique)
    if ($moduleNames.Count -eq 0) { return @() }

    try {
        $cmds = Get-Command -Module $moduleNames -CommandType Function, Cmdlet -ErrorAction SilentlyContinue
    }
    catch {
        throw "Failed to enumerate session cmdlets: $($_.Exception.Message)"
    }

    $rows = foreach ($c in @($cmds | Sort-Object Name -Unique)) {
        $params = @($c.Parameters.Keys | Where-Object { -not $common.Contains($_) })
        [PSCustomObject]@{
            Name       = $c.Name
            Parameters = ($params -join ' | ')
        }
    }
    return @($rows)
}
function Get-RBACUserEffectiveRoles {
    <#
    .SYNOPSIS
        Resolve a user's effective RBAC role assignments (direct and via role groups).
    .DESCRIPTION
        Walks the role assignments and keeps those that reach the user, either because
        the assignee name matches the user or because the user is a member of an
        assigned role group. Returns one row per effective role with the path (Via),
        read scope, write scope and the assignment name. This is the CLI counterpart of the User Rights
        section of the GUI.
    .PARAMETER User
        UPN or alias (or any fragment) to resolve.
    .PARAMETER Assignments
        Optional pre-collected output of Get-RBACRoleAssignments, to avoid re-querying
        Exchange when the caller already has it.
    .EXAMPLE
        Get-RBACUserEffectiveRoles -User 'john@contoso.com'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$User,
        [Parameter()]                   [object[]]$Assignments
    )

    if ((-not $Assignments) -or (@($Assignments).Count -eq 0)) {
        $Assignments = @(Get-RBACRoleAssignments)
    }

    # Role group members and assignees are stored by object name (often not the UPN):
    # resolve every name the user is known by, then compare whole names.
    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$names.Add($User)
    try {
        $u = Get-User -Identity $User -ErrorAction Stop | Select-Object -First 1
        foreach ($v in @($u.Name, $u.DisplayName, $u.UserPrincipalName, $u.WindowsEmailAddress, $u.Identity, $u.Guid, $u.ExternalDirectoryObjectId)) {
            if ("$v") { [void]$names.Add("$v") }
        }
    }
    catch { Write-Verbose "Get-User '$User': $($_.Exception.Message)" }
    $isUser = { param($n) $n = "$n"; $names.Contains($n) -or ($n -like "*$User*") }

    $groupHit = @{}
    [System.Collections.Generic.List[PSCustomObject]]$matchesList = @()
    foreach ($assignment in @($Assignments)) {
        $hit = $false
        $via = ''

        if (& $isUser $assignment.RoleAssignee) {
            $hit = $true
            $via = 'Direct'
        }

        if ((-not $hit) -and ("$($assignment.RoleAssigneeType)" -eq 'RoleGroup')) {
            $gName = "$($assignment.RoleAssignee)"
            if (-not $groupHit.ContainsKey($gName)) {
                $groupHit[$gName] = $false
                try {
                    $group = Get-RoleGroup -Identity $gName -ErrorAction Stop
                    $groupHit[$gName] = [bool]@($group.Members | Where-Object { & $isUser $_ }).Count
                }
                catch { Write-Verbose "Get-RoleGroup '$gName': $($_.Exception.Message)" }
            }
            if ($groupHit[$gName]) {
                $hit = $true
                $via = "Role group $gName"
            }
        }

        if ($hit) {
            $matchesList.Add([PSCustomObject][ordered]@{
                    User       = $User
                    Role       = $assignment.Role
                    Via        = $via
                    ReadScope  = $assignment.RecipientReadScope
                    WriteScope = $assignment.RecipientWriteScope
                    Assignment = $assignment.Name
                })
        }
    }

    return $matchesList
}

function Get-RBACCommandRoles {
    <#
    .SYNOPSIS
        List the management roles that grant a given cmdlet.
    .DESCRIPTION
        Wraps Get-ManagementRole -Cmdlet and tags each returned role with an Origin
        (Built-in vs Custom). CLI counterpart of the GUI's Command Lookup section.
    .PARAMETER Cmdlet
        The cmdlet to look up (e.g. 'Set-Mailbox').
    .EXAMPLE
        Get-RBACCommandRoles -Cmdlet 'Set-Mailbox'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Cmdlet
    )

    try {
        $roles = @(Get-ManagementRole -Cmdlet $Cmdlet -ErrorAction Stop)
    }
    catch {
        throw "Failed to look up roles granting '$Cmdlet': $($_.Exception.Message)"
    }

    [System.Collections.Generic.List[PSCustomObject]]$rows = @()
    foreach ($role in $roles) {
        $isBuiltIn = $role.IsRootRole -or $role.IsEndUserRole
        $origin = if ($isBuiltIn) { 'Built-in' } else { 'Custom' }
        $rows.Add([PSCustomObject][ordered]@{
                Cmdlet      = $Cmdlet
                RoleName    = $role.Name
                RoleType    = $role.RoleType
                Origin      = $origin
                Description = $role.Description
            })
    }

    return $rows
}

function Get-RBACAuditLog {
    <#
    .SYNOPSIS
        Query the Exchange admin audit log for the last N days.
    .DESCRIPTION
        Wraps Search-AdminAuditLog and projects each entry to a flat row. CLI
        counterpart of the GUI's Audit Log section.
    .PARAMETER Days
        Number of days back to query (default 7).
    .EXAMPLE
        Get-RBACAuditLog -Days 30
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Days = 7,
        # Cap on the number of audit entries read. 'Unlimited' reads them all.
        [Parameter()] [string]$ResultSize = 'Unlimited'
    )

    try {
        $endDate = Get-Date
        $startDate = $endDate.AddDays(-$Days)
        $searchParams = @{
            StartDate   = $startDate
            EndDate     = $endDate
            ResultSize  = $ResultSize
            ErrorAction = 'Stop'
        }
        $raw = @(Search-AdminAuditLog @searchParams)
    }
    catch {
        throw "Search-AdminAuditLog failed: $($_.Exception.Message)"
    }
    # Warn when a numeric cap was hit, so a truncated log is never read as complete.
    if (($ResultSize -ne 'Unlimited') -and ($raw.Count -ge [int]$ResultSize)) {
        Write-Host "[!] The audit log hit the ResultSize cap of $ResultSize entries: results may be truncated. Use -ResultSize Unlimited or a larger value." -ForegroundColor Yellow
    }

    [System.Collections.Generic.List[PSCustomObject]]$rows = @()
    foreach ($entry in $raw) {
        [System.Collections.Generic.List[string]]$paramParts = @()
        foreach ($cmdletParameter in @($entry.CmdletParameters)) {
            $paramParts.Add("$($cmdletParameter.Name)=$($cmdletParameter.Value)")
        }
        $parameters = ($paramParts -join '; ')

        $runDate = $entry.RunDate
        $timestamp = if ($runDate) { $runDate.ToString('yyyy-MM-dd HH:mm:ss') } else { '' }

        $rows.Add([PSCustomObject][ordered]@{
                Timestamp  = $timestamp
                Caller     = $entry.Caller
                Cmdlet     = $entry.CmdletName
                Object     = $entry.ObjectModified
                Parameters = $parameters
                Succeeded  = $entry.Succeeded
            })
    }

    return $rows
}

function Get-RBACRoleEntries {
    <#
    .SYNOPSIS
        Return the cmdlet names a management role grants (its role entries).
    .DESCRIPTION
        Wraps Get-ManagementRoleEntry '<Role>\*' and returns the sorted, unique set of
        cmdlet names. Used to capture the cmdlets of a role in the baseline.
    .PARAMETER Role
        The management role name.
    .EXAMPLE
        Get-RBACRoleEntries -Role 'Mail Recipients'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Role
    )

    # The role name is an Exchange identity: pass it as-is ('<Role>\*' selects
    # this role's entries). PowerShell wildcard escaping does not apply here.
    # Do not fail open: a read error must not look like a role with no cmdlets,
    # which the drift report would show as every cmdlet removed. Fail loud.
    try {
        $entries = @(Get-ManagementRoleEntry -Identity "$Role\*" -ErrorAction Stop)
    }
    catch {
        throw "Failed to read the role entries of '$Role': $($_.Exception.Message). The drift report will not compare it against an empty set."
    }

    return @($entries | ForEach-Object { "$($_.Name)" } | Sort-Object -Unique)
}
