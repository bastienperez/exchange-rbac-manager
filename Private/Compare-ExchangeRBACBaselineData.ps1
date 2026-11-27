function Get-RBACBaselineState {
    <#
    .SYNOPSIS
        Collect the current RBAC state into a single structured object.
    .DESCRIPTION
        Builds the canonical baseline snapshot used by both Export-ExchangeRBACBaseline
        and Compare-ExchangeRBACBaseline, so capture and comparison share one collection
        code path. It calls the existing private Get-RBAC* read functions only; it does
        not query Exchange directly except through them and Get-RBACRoleEntries.

        The returned object has: GeneratedOn, ModuleVersion, RoleGroups (with Members
        and Roles), Roles (with their granted Cmdlets), Assignments and Scopes.
    .EXAMPLE
        Get-RBACBaselineState
    #>
    [CmdletBinding()]
    param()

    Write-Host '[i] Collecting role groups...' -ForegroundColor Cyan
    $roleGroups = @(Get-RBACRoleGroups)
    [System.Collections.Generic.List[PSCustomObject]]$roleGroupState = @()
    foreach ($group in $roleGroups) {
        $members = @()
        if ($group.Members) {
            $members = @($group.Members | ForEach-Object { "$_" } | Sort-Object)
        }
        $roles = @()
        if ($group.Roles) {
            $roles = @($group.Roles | ForEach-Object { "$_" } | Sort-Object)
        }
        $roleGroupState.Add([PSCustomObject][ordered]@{
                Name        = "$($group.Name)"
                Description = "$($group.Description)"
                Origin      = "$($group.Origin)"
                Members     = $members
                Roles       = $roles
            })
    }

    Write-Host '[i] Collecting roles and their cmdlets...' -ForegroundColor Cyan
    $roles = @(Get-RBACRoles)
    [System.Collections.Generic.List[PSCustomObject]]$roleState = @()
    foreach ($role in $roles) {
        $cmdlets = @(Get-RBACRoleEntries -Role "$($role.Name)")
        $roleState.Add([PSCustomObject][ordered]@{
                Name     = "$($role.Name)"
                Origin   = "$($role.Origin)"
                Parent   = "$($role.Parent)"
                RoleType = "$($role.RoleType)"
                Cmdlets  = $cmdlets
            })
    }

    Write-Host '[i] Collecting role assignments...' -ForegroundColor Cyan
    $assignments = @(Get-RBACRoleAssignments)
    [System.Collections.Generic.List[PSCustomObject]]$assignmentState = @()
    foreach ($assignment in $assignments) {
        $assignmentState.Add([PSCustomObject][ordered]@{
                Name                = "$($assignment.Name)"
                Role                = "$($assignment.Role)"
                RoleAssignee        = "$($assignment.RoleAssignee)"
                RoleAssigneeType    = "$($assignment.RoleAssigneeType)"
                Enabled             = [bool]$assignment.Enabled
                RecipientReadScope  = "$($assignment.RecipientReadScope)"
                RecipientWriteScope = "$($assignment.RecipientWriteScope)"
                CustomRecipientReadScope         = "$($assignment.CustomRecipientReadScope)"
                CustomRecipientWriteScope        = "$($assignment.CustomRecipientWriteScope)"
                ExclusiveRecipientWriteScope     = "$($assignment.ExclusiveRecipientWriteScope)"
                CustomResourceScope              = "$($assignment.CustomResourceScope)"
                RecipientOrganizationalUnitScope = "$($assignment.RecipientOrganizationalUnitScope)"
                RecipientAdministrativeUnitScope = "$($assignment.RecipientAdministrativeUnitScope)"
                CustomConfigWriteScope           = "$($assignment.CustomConfigWriteScope)"
                ConfigWriteScope                 = "$($assignment.ConfigWriteScope)"
                ConfigReadScope                  = "$($assignment.ConfigReadScope)"
            })
    }

    Write-Host '[i] Collecting management scopes...' -ForegroundColor Cyan
    $scopes = @(Get-RBACManagementScopes)
    [System.Collections.Generic.List[PSCustomObject]]$scopeState = @()
    foreach ($scope in $scopes) {
        $scopeState.Add([PSCustomObject][ordered]@{
                Name                 = "$($scope.Name)"
                ScopeRestrictionType = "$($scope.ScopeRestrictionType)"
                RecipientRoot        = "$($scope.RecipientRoot)"
                RecipientFilter      = "$($scope.RecipientFilter)"
                DatabaseRestrictionFilter = "$($scope.DatabaseRestrictionFilter)"
                ServerRestrictionFilter   = "$($scope.ServerRestrictionFilter)"
                Exclusive            = [bool]$scope.Exclusive
                Default              = [bool]$scope.Default
                Origin               = "$($scope.Origin)"
            })
    }

    $version = Get-RBACModuleVersion

    return [PSCustomObject][ordered]@{
        GeneratedOn   = (Get-Date).ToString('o')
        ModuleVersion = "$version"
        RoleGroups    = $roleGroupState
        Roles         = $roleState
        Assignments   = $assignmentState
        Scopes        = $scopeState
    }
}

function Compare-RBACState {
    <#
    .SYNOPSIS
        Diff two RBAC baseline snapshots and return one row per difference.
    .DESCRIPTION
        Compares a baseline snapshot (read from JSON) against a current snapshot
        (from Get-RBACBaselineState) for the requested categories and emits ordered
        PSCustomObjects with Category, Name, Change (Added | Modified | Removed),
        Property, Baseline and Current.

        Whole-object add/remove is reported once under RoleGroups / Roles /
        Assignments / Scopes. Element-level deltas (Members, RoleEntries) are reported
        only for objects present in both snapshots.
    .PARAMETER Baseline
        The baseline snapshot object (ConvertFrom-Json of an exported baseline).
    .PARAMETER Current
        The current snapshot object (Get-RBACBaselineState).
    .PARAMETER Category
        Categories to compare: RoleGroups, Roles, RoleEntries, Assignments, Members, Scopes.
    .EXAMPLE
        Compare-RBACState -Baseline $base -Current $current -Category 'RoleGroups','Roles'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Baseline,
        [Parameter(Mandatory = $true)] $Current,
        [Parameter(Mandatory = $true)] [string[]]$Category,
        # Only when comparing against the shipped built-in reference do we normalise
        # volatile values (GUIDs, tenant suffixes). For a user-supplied tenant
        # baseline we compare values exactly, so real scope/identity drift shows.
        [switch]$AgainstReference
    )

    [System.Collections.Generic.List[PSCustomObject]]$differences = @()

    function New-RBACDiffRow {
        param(
            [string]$DiffCategory,
            [string]$Name,
            [string]$Change,
            [string]$Property,
            $BaselineValue,
            $CurrentValue
        )
        return [PSCustomObject][ordered]@{
            Category = $DiffCategory
            Name     = $Name
            Change   = $Change
            Property = $Property
            Baseline = $BaselineValue
            Current  = $CurrentValue
        }
    }

    function Get-RBACByName {
        param($Items, [switch]$Normalize)
        $map = @{}
        foreach ($item in @($Items)) {
            if (($item) -and ($item.Name)) {
                $key = if ($Normalize) { Get-RBACNormalizedName "$($item.Name)" } else { "$($item.Name)" }
                $map[$key] = $item
            }
        }
        return $map
    }

    # Normalise a value for comparison so volatile per-tenant identifiers do not
    # read as drift: GUIDs become <guid>, tenant-suffixed names drop their number.
    function ConvertTo-RBACComparable {
        param($Value)
        if ($null -eq $Value) { return '' }
        $text = "$Value"
        $text = $text -replace '[0-9a-fA-F]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '<guid>'
        $text = $text -replace '_-?\d{5,}', ''
        return $text
    }

    # Equal for the diff: exact for a user-supplied tenant baseline (so scope and
    # identity drift is never hidden); volatile-normalised only against the reference.
    function Test-RBACValueEqual {
        param($A, $B)
        if ($AgainstReference) { return (ConvertTo-RBACComparable $A) -eq (ConvertTo-RBACComparable $B) }
        return ("$A" -eq "$B")
    }

    # ---------------- Role groups (existence + scalar properties) ----------------
    if ($Category -contains 'RoleGroups') {
        $baseMap = Get-RBACByName $Baseline.RoleGroups -Normalize:$AgainstReference
        $currMap = Get-RBACByName $Current.RoleGroups -Normalize:$AgainstReference

        foreach ($name in $baseMap.Keys) {
            if (-not $currMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'RoleGroups' $name 'Removed' '' 'Present' 'Absent'))
            }
        }
        foreach ($name in $currMap.Keys) {
            if (-not $baseMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'RoleGroups' $name 'Added' '' 'Absent' 'Present'))
            }
        }
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseObj = $baseMap[$name]
                $currObj = $currMap[$name]
                foreach ($property in @('Description', 'Origin')) {
                    $baseValue = "$($baseObj.$property)"
                    $currValue = "$($currObj.$property)"
                    # The shipped reference may not carry this property: skip it then.
                    if ([string]::IsNullOrEmpty($baseValue)) { continue }
                    if (-not (Test-RBACValueEqual $baseValue $currValue)) {
                        $differences.Add((New-RBACDiffRow 'RoleGroups' $name 'Modified' $property $baseValue $currValue))
                    }
                }
            }
        }
    }

    # ---------------- Members (per role group present in both) ----------------
    if ($Category -contains 'Members') {
        $baseMap = Get-RBACByName $Baseline.RoleGroups -Normalize:$AgainstReference
        $currMap = Get-RBACByName $Current.RoleGroups -Normalize:$AgainstReference
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseMembers = @($baseMap[$name].Members | ForEach-Object { "$_" })
                $currMembers = @($currMap[$name].Members | ForEach-Object { "$_" })
                foreach ($member in $baseMembers) {
                    if ($member -notin $currMembers) {
                        $differences.Add((New-RBACDiffRow 'Members' $name 'Removed' 'Member' $member ''))
                    }
                }
                foreach ($member in $currMembers) {
                    if ($member -notin $baseMembers) {
                        $differences.Add((New-RBACDiffRow 'Members' $name 'Added' 'Member' '' $member))
                    }
                }
            }
        }
    }

    # ---------------- Roles (existence + scalar properties) ----------------
    if ($Category -contains 'Roles') {
        $baseMap = Get-RBACByName $Baseline.Roles
        $currMap = Get-RBACByName $Current.Roles

        foreach ($name in $baseMap.Keys) {
            if (-not $currMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Roles' $name 'Removed' '' 'Present' 'Absent'))
            }
        }
        foreach ($name in $currMap.Keys) {
            if (-not $baseMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Roles' $name 'Added' '' 'Absent' 'Present'))
            }
        }
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseObj = $baseMap[$name]
                $currObj = $currMap[$name]
                foreach ($property in @('Origin', 'Parent', 'RoleType')) {
                    $baseValue = "$($baseObj.$property)"
                    $currValue = "$($currObj.$property)"
                    if (-not (Test-RBACValueEqual $baseValue $currValue)) {
                        $differences.Add((New-RBACDiffRow 'Roles' $name 'Modified' $property $baseValue $currValue))
                    }
                }
            }
        }
    }

    # ---------------- Role entries (cmdlets per role present in both) ----------------
    if ($Category -contains 'RoleEntries') {
        $baseMap = Get-RBACByName $Baseline.Roles
        $currMap = Get-RBACByName $Current.Roles
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseCmdlets = @($baseMap[$name].Cmdlets | ForEach-Object { "$_" })
                $currCmdlets = @($currMap[$name].Cmdlets | ForEach-Object { "$_" })
                foreach ($cmdlet in $baseCmdlets) {
                    if ($cmdlet -notin $currCmdlets) {
                        $differences.Add((New-RBACDiffRow 'RoleEntries' $name 'Removed' 'Cmdlet' $cmdlet ''))
                    }
                }
                foreach ($cmdlet in $currCmdlets) {
                    if ($cmdlet -notin $baseCmdlets) {
                        $differences.Add((New-RBACDiffRow 'RoleEntries' $name 'Added' 'Cmdlet' '' $cmdlet))
                    }
                }
            }
        }
    }

    # ---------------- Assignments (existence + scalar properties) ----------------
    if ($Category -contains 'Assignments') {
        $baseMap = Get-RBACByName $Baseline.Assignments
        $currMap = Get-RBACByName $Current.Assignments

        foreach ($name in $baseMap.Keys) {
            if (-not $currMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Assignments' $name 'Removed' '' 'Present' 'Absent'))
            }
        }
        foreach ($name in $currMap.Keys) {
            if (-not $baseMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Assignments' $name 'Added' '' 'Absent' 'Present'))
            }
        }
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseObj = $baseMap[$name]
                $currObj = $currMap[$name]
                $properties = @('Role', 'RoleAssignee', 'RoleAssigneeType', 'Enabled',
                    'RecipientReadScope', 'RecipientWriteScope', 'CustomRecipientReadScope', 'CustomRecipientWriteScope',
                    'ExclusiveRecipientWriteScope', 'CustomResourceScope', 'RecipientOrganizationalUnitScope',
                    'RecipientAdministrativeUnitScope', 'CustomConfigWriteScope', 'ConfigWriteScope', 'ConfigReadScope')
                foreach ($property in $properties) {
                    $baseValue = "$($baseObj.$property)"
                    $currValue = "$($currObj.$property)"
                    if (-not (Test-RBACValueEqual $baseValue $currValue)) {
                        $differences.Add((New-RBACDiffRow 'Assignments' $name 'Modified' $property $baseValue $currValue))
                    }
                }
            }
        }
    }

    # ---------------- Applications (service-principal RBAC) ----------------
    # A clean tenant has zero apps with Exchange RBAC, and the built-in reference
    # carries none, so any current app assignment shows as Added. This surfaces
    # "app for Exchange" grants without needing a captured tenant baseline.
    if ($Category -contains 'Applications') {
        $spFilter = { "$($_.RoleAssigneeType)" -match 'ServicePrincipal' }
        $baseMap = Get-RBACByName (@($Baseline.Assignments) | Where-Object $spFilter)
        $currMap = Get-RBACByName (@($Current.Assignments) | Where-Object $spFilter)

        foreach ($name in $baseMap.Keys) {
            if (-not $currMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Applications' $name 'Removed' '' 'Present' 'Absent'))
            }
        }
        foreach ($name in $currMap.Keys) {
            if (-not $baseMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Applications' $name 'Added' '' 'Absent' 'Present'))
            }
        }
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseObj = $baseMap[$name]
                $currObj = $currMap[$name]
                foreach ($property in @('Role', 'RoleAssignee', 'Enabled')) {
                    $baseValue = "$($baseObj.$property)"
                    $currValue = "$($currObj.$property)"
                    if (-not (Test-RBACValueEqual $baseValue $currValue)) {
                        $differences.Add((New-RBACDiffRow 'Applications' $name 'Modified' $property $baseValue $currValue))
                    }
                }
            }
        }
    }

    # ---------------- Scopes (existence + scalar properties) ----------------
    if ($Category -contains 'Scopes') {
        $baseMap = Get-RBACByName $Baseline.Scopes
        $currMap = Get-RBACByName $Current.Scopes

        foreach ($name in $baseMap.Keys) {
            if (-not $currMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Scopes' $name 'Removed' '' 'Present' 'Absent'))
            }
        }
        foreach ($name in $currMap.Keys) {
            if (-not $baseMap.ContainsKey($name)) {
                $differences.Add((New-RBACDiffRow 'Scopes' $name 'Added' '' 'Absent' 'Present'))
            }
        }
        foreach ($name in $baseMap.Keys) {
            if ($currMap.ContainsKey($name)) {
                $baseObj = $baseMap[$name]
                $currObj = $currMap[$name]
                $properties = @('ScopeRestrictionType', 'RecipientRoot', 'RecipientFilter', 'DatabaseRestrictionFilter', 'ServerRestrictionFilter', 'Exclusive', 'Default', 'Origin')
                foreach ($property in $properties) {
                    $baseValue = "$($baseObj.$property)"
                    $currValue = "$($currObj.$property)"
                    if (-not (Test-RBACValueEqual $baseValue $currValue)) {
                        $differences.Add((New-RBACDiffRow 'Scopes' $name 'Modified' $property $baseValue $currValue))
                    }
                }
            }
        }
    }

    return $differences
}
