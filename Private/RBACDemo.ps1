# Demo mode: fake Exchange Online cmdlets fed by Data/DemoData.json and the
# built-in reference, so the web UI and the data layer run with no tenant.
# Every name is a contoso.com placeholder. Writes are accepted and do nothing.

function New-RBACDemoState {
    <#
    .SYNOPSIS
        Build the in-memory demo tenant from Data/DemoData.json and Data/BuiltInBaseline.json.
    .DESCRIPTION
        Built-in role groups and roles (with their cmdlets) come from the shipped
        reference. Custom objects, users, scopes, assignments and audit entries come
        from DemoData.json. Returns a hashtable used by the fake cmdlets.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ModuleRoot)

    $demo = Get-Content -LiteralPath (Join-Path $ModuleRoot 'Data/DemoData.json') -Raw | ConvertFrom-Json
    $ref = Get-Content -LiteralPath (Join-Path $ModuleRoot 'Data/BuiltInBaseline.json') -Raw | ConvertFrom-Json
    $created = (Get-Date).Date.AddDays(-400)

    $roles = [System.Collections.Generic.List[object]]::new()
    foreach ($r in @($ref.Roles)) {
        $roles.Add([pscustomobject]@{
                Name = "$($r.Name)"; RoleType = "$($r.RoleType)"; Parent = "$($r.Parent)"
                Description = "Microsoft built-in role ($($r.RoleType))."
                IsRootRole = [string]::IsNullOrEmpty("$($r.Parent)"); IsEndUserRole = ("$($r.RoleType)" -like 'My*')
                Cmdlets = @($r.Cmdlets)
                ImplicitRecipientReadScope = 'Organization'; ImplicitRecipientWriteScope = 'Organization'
                ImplicitConfigReadScope = 'OrganizationConfig'; ImplicitConfigWriteScope = 'OrganizationConfig'
            })
    }
    foreach ($r in @($demo.CustomRoles)) {
        $parent = $roles | Where-Object { $_.Name -eq $r.Parent } | Select-Object -First 1
        $roles.Add([pscustomobject]@{
                Name = "$($r.Name)"; RoleType = if ($parent) { $parent.RoleType } else { 'Custom' }; Parent = "$($r.Parent)"
                Description = "$($r.Description)"; IsRootRole = $false; IsEndUserRole = $false; Cmdlets = @($r.Cmdlets)
                ImplicitRecipientReadScope = 'Organization'; ImplicitRecipientWriteScope = 'Organization'
                ImplicitConfigReadScope = 'OrganizationConfig'; ImplicitConfigWriteScope = 'OrganizationConfig'
            })
    }

    $members = @{}
    foreach ($p in $demo.Members.PSObject.Properties) { $members[$p.Name] = @($p.Value) }
    $groups = [System.Collections.Generic.List[object]]::new()
    foreach ($g in @($ref.RoleGroups)) {
        $groups.Add([pscustomobject]@{
                Name = "$($g.Name)"; DisplayName = "$($g.Name)"; Description = "Microsoft built-in role group."
                Roles = @($g.Roles); Members = @($members["$($g.Name)"] | Where-Object { $_ }); Scope = ''
                ManagedBy = @(); WhenCreated = $created
            })
    }
    foreach ($g in @($demo.CustomRoleGroups)) {
        $groups.Add([pscustomobject]@{
                Name = "$($g.Name)"; DisplayName = "$($g.Name)"; Description = "$($g.Description)"
                Roles = @($g.Roles); Members = @($g.Members); Scope = "$($g.Scope)"
                ManagedBy = @('Organization Management'); WhenCreated = (Get-Date).Date.AddDays(-90)
            })
    }

    $scopes = @($demo.Scopes | ForEach-Object {
            [pscustomobject]@{
                Name = "$($_.Name)"; ScopeRestrictionType = "$($_.ScopeRestrictionType)"; RecipientRoot = "$($_.RecipientRoot)"
                RecipientFilter = "$($_.RecipientFilter)"; DatabaseRestrictionFilter = ''; ServerRestrictionFilter = ''
                Exclusive = [bool]$_.Exclusive; Default = $false
            }
        })

    $newAssignment = {
        param($Name, $Role, $Assignee, $Type, $Scope, $Enabled, $When)
        $scopeObj = $scopes | Where-Object { $_.Name -eq $Scope } | Select-Object -First 1
        [pscustomobject]@{
            Name = $Name; Role = $Role; RoleAssigneeName = $Assignee; RoleAssigneeType = $Type; Enabled = [bool]$Enabled
            DelegationType = 'Regular'
            WhenCreated = $When
            RecipientReadScope = 'Organization'
            RecipientWriteScope = if ($Scope) { 'CustomRecipientScope' } else { 'Organization' }
            CustomRecipientReadScope = $null
            CustomRecipientWriteScope = if ($Scope) { $Scope } else { $null }
            ExclusiveRecipientWriteScope = $null; CustomResourceScope = $null; RecipientOrganizationalUnitScope = $null
            RecipientAdministrativeUnitScope = $null; CustomConfigWriteScope = $null; ConfigWriteScope = 'OrganizationConfig'; ConfigReadScope = 'OrganizationConfig'
            ReadScopeDetails = $null
            WriteScopeDetails = if ($scopeObj) { [pscustomobject]@{ Name = $scopeObj.Name; RecipientFilter = $scopeObj.RecipientFilter } } else { $null }
        }
    }
    $assignments = [System.Collections.Generic.List[object]]::new()
    $i = 0
    foreach ($g in $groups) {
        foreach ($role in @($g.Roles)) {
            $i++
            $assignments.Add((& $newAssignment "$role-$($g.Name)" "$role" $g.Name 'RoleGroup' $g.Scope $true $created.AddHours($i)))
        }
    }
    foreach ($g in $groups) {
        $names = @($assignments | Where-Object { $_.RoleAssigneeName -eq $g.Name } | ForEach-Object Name)
        $g | Add-Member -NotePropertyName RoleAssignments -NotePropertyValue $names
    }
    foreach ($a in @($demo.DirectAssignments)) {
        $assignments.Add((& $newAssignment "$($a.Name)" "$($a.Role)" "$($a.Assignee)" "$($a.Type)" "$($a.Scope)" ([bool]$a.Enabled) (Get-Date).Date.AddDays(-30)))
    }
    foreach ($a in @($demo.Applications)) {
        $assignments.Add((& $newAssignment "$($a.Name)" "$($a.Role)" "$($a.Assignee)" 'ServicePrincipal' "$($a.Scope)" $true (Get-Date).Date.AddDays(-12)))
    }

    $recipients = @($demo.Users | ForEach-Object {
            [pscustomobject]@{
                Name = "$($_.Name)"; PrimarySmtpAddress = "$($_.Upn)"; Department = "$($_.Department)"
                RecipientTypeDetails = "$($_.Type)"; OrganizationalUnit = 'contoso.onmicrosoft.com'
            }
        })
    $audit = @($demo.Audit | ForEach-Object {
            $params = @($_.Parameters.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = "$($_.Value)" } })
            [pscustomobject]@{
                RunDate = (Get-Date).AddHours(-[int]$_.HoursAgo); Caller = "$($_.Caller)"; CmdletName = "$($_.Cmdlet)"
                ObjectModified = "$($_.Object)"; CmdletParameters = $params; Succeeded = $true
            }
        })

    $allCmdlets = @($roles | ForEach-Object { $_.Cmdlets } | Where-Object { $_ -match '^[A-Za-z]+-[A-Za-z0-9]+$' } | Sort-Object -Unique)
    return @{
        Organization = "$($demo.Organization)"; Admin = "$($demo.Admin)"
        Roles = $roles; Groups = $groups; Scopes = $scopes; Assignments = $assignments
        Recipients = $recipients; Audit = $audit; Cmdlets = $allCmdlets
    }
}

function Enable-RBACDemoMode {
    <#
    .SYNOPSIS
        Load the fake Exchange Online session used by -Demo.
    .DESCRIPTION
        Imports a dynamic module named tmpEXO_demo holding fake Get-RoleGroup,
        Get-ManagementRole, Get-ManagementRoleAssignment, Get-ManagementScope,
        Get-ManagementRoleEntry, Get-Recipient, Search-AdminAuditLog,
        Get-ConnectionInformation, Connect-ExchangeOnline and Disconnect-ExchangeOnline,
        plus no-op write cmdlets and one stub per cmdlet of the built-in roles (for
        Command Lookup and My Cmdlets). The real data and write layers run unchanged
        on top of it. Marks the session as connected.
    .PARAMETER ModuleRoot
        Module folder holding Data/.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ModuleRoot)

    $state = New-RBACDemoState -ModuleRoot $ModuleRoot
    $existing = @{}
    foreach ($c in $state.Cmdlets) { if (Get-Command -Name $c -ErrorAction SilentlyContinue) { $existing[$c] = $true } }

    $module = New-Module -Name 'tmpEXO_demo' -ArgumentList $state, $existing -ScriptBlock {
        param($State, $Existing)
        $script:State = $State
        $script:Connected = $true

        function Test-DemoMatch([string]$Value, $Identity) {
            if ($null -eq $Identity -or "$Identity" -eq '') { return $true }
            return "$Value" -eq "$Identity"
        }
        function Get-RoleGroup { param($Identity, $ResultSize, $Filter)
            @($script:State.Groups | Where-Object { Test-DemoMatch $_.Name $Identity })
        }
        function Get-ManagementRole { param($Identity, $Cmdlet, $RoleType)
            $r = @($script:State.Roles | Where-Object { Test-DemoMatch $_.Name $Identity })
            if ($Cmdlet) { $r = @($r | Where-Object { $_.Cmdlets -contains "$Cmdlet" }) }
            if ($Identity -and $r.Count -eq 0) { throw "The operation couldn't be performed because object '$Identity' couldn't be found." }
            $r
        }
        function Get-ManagementRoleEntry { param($Identity)
            $roleName, $entry = "$Identity" -split '\\', 2
            $role = $script:State.Roles | Where-Object { $_.Name -eq $roleName } | Select-Object -First 1
            if (-not $role) { throw "The operation couldn't be performed because object '$roleName' couldn't be found." }
            @($role.Cmdlets | Where-Object { $entry -eq '*' -or $_ -like $entry } | ForEach-Object { [pscustomobject]@{ Name = $_; Role = $role.Name } })
        }
        function Get-ManagementRoleAssignment { param($Identity, $Role, $RoleAssignee, $CustomRecipientWriteScope, $Delegating, $GetEffectiveUsers)
            $a = @($script:State.Assignments)
            if ($Identity) { $a = @($a | Where-Object { $_.Name -eq "$Identity" }) }
            if ($Role) { $a = @($a | Where-Object { $_.Role -eq "$Role" }) }
            if ($RoleAssignee) { $a = @($a | Where-Object { $_.RoleAssigneeName -eq "$RoleAssignee" }) }
            if ($CustomRecipientWriteScope) { $a = @($a | Where-Object { $_.CustomRecipientWriteScope -eq "$CustomRecipientWriteScope" }) }
            $a
        }
        function Get-ManagementScope { param($Identity)
            $s = @($script:State.Scopes | Where-Object { Test-DemoMatch $_.Name $Identity })
            if ($Identity -and $s.Count -eq 0) { throw "The operation couldn't be performed because object '$Identity' couldn't be found." }
            $s
        }
        function Get-Recipient { param($Identity, $RecipientPreviewFilter, $OrganizationalUnit, $ResultSize)
            $r = @($script:State.Recipients)
            if ($RecipientPreviewFilter) {
                $m = [regex]::Match("$RecipientPreviewFilter", "(\w+)\s+-eq\s+'([^']*)'")
                if ($m.Success) { $prop = $m.Groups[1].Value; $val = $m.Groups[2].Value; $r = @($r | Where-Object { "$($_.$prop)" -eq $val }) }
            }
            if ($Identity) { $r = @($r | Where-Object { $_.Name -eq "$Identity" -or $_.PrimarySmtpAddress -eq "$Identity" }) }
            if ($ResultSize -and "$ResultSize" -match '^\d+$') { $r = @($r | Select-Object -First ([int]$ResultSize)) }
            $r
        }
        function Search-AdminAuditLog { param($StartDate, $EndDate, $ResultSize, $Cmdlets)
            $r = @($script:State.Audit | Where-Object { (-not $StartDate -or $_.RunDate -ge $StartDate) -and (-not $EndDate -or $_.RunDate -le $EndDate) })
            if ($ResultSize -and "$ResultSize" -match '^\d+$') { $r = @($r | Select-Object -First ([int]$ResultSize)) }
            $r
        }
        function Get-ConnectionInformation {
            if (-not $script:Connected) { return }
            [pscustomobject]@{
                Organization = $script:State.Organization; UserPrincipalName = $script:State.Admin; TenantId = '00000000-0000-0000-0000-000000000000'
                ModuleName = 'tmpEXO_demo'; State = 'Connected'; TokenStatus = 'Active'; ConnectionUri = 'https://outlook.office365.com'
            }
        }
        function Connect-ExchangeOnline { $script:Connected = $true }
        function Disconnect-ExchangeOnline { $script:Connected = $false }

        # Writes: accepted, nothing changes. Demo data stays the same.
        foreach ($w in 'New-RoleGroup', 'Set-RoleGroup', 'Remove-RoleGroup', 'Update-RoleGroupMember', 'Add-RoleGroupMember', 'Remove-RoleGroupMember',
            'New-ManagementRole', 'Set-ManagementRole', 'Remove-ManagementRole', 'Add-ManagementRoleEntry', 'Remove-ManagementRoleEntry', 'Set-ManagementRoleEntry',
            'New-ManagementRoleAssignment', 'Set-ManagementRoleAssignment', 'Remove-ManagementRoleAssignment',
            'New-ManagementScope', 'Set-ManagementScope', 'Remove-ManagementScope') {
            Set-Item -Path "function:script:$w" -Value { $null = $args }
        }
        # One stub per cmdlet granted by the built-in roles, so the session lists them.
        foreach ($c in $State.Cmdlets) {
            if ($Existing.ContainsKey($c)) { continue }
            if (Test-Path -LiteralPath "function:script:$c") { continue }
            Set-Item -Path "function:script:$c" -Value { [CmdletBinding()] param($Identity) Write-Warning 'Demo mode: this cmdlet does nothing.' }
        }
        Export-ModuleMember -Function @(Get-ChildItem -Path 'function:' | Where-Object { $_.ModuleName -eq 'tmpEXO_demo' -and $_.Name -ne 'Test-DemoMatch' } | ForEach-Object Name)
    }
    $module | Import-Module -Global -Force -DisableNameChecking
    $Global:RBACExchangeConnectionType = 'Exchange Online (demo)'
    Write-Host '[i] Demo mode: fictitious contoso.com data. No tenant is contacted. Writes do nothing.' -ForegroundColor Cyan
}

function Disable-RBACDemoMode {
    <#
    .SYNOPSIS
        Remove the fake Exchange session loaded by Enable-RBACDemoMode.
    .DESCRIPTION
        Removes the tmpEXO_demo module and clears the connection state.
    #>
    [CmdletBinding()]
    param()
    Remove-Module -Name 'tmpEXO_demo' -Force -ErrorAction SilentlyContinue
    $Global:RBACExchangeConnectionType = $null
}
