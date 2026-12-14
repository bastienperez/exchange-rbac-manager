# Route table of the web API. Each handler only translates HTTP to the existing
# data and write functions. No Exchange logic lives here.

function Stop-RBACWebRoute {
    <#
    .SYNOPSIS
        Abort a route with an HTTP status and a message.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [int]$Status,
        [Parameter(Mandatory = $true)] [string]$Message,
        [Parameter()] [string]$Detail = ''
    )
    $ex = [System.InvalidOperationException]::new($Message)
    $ex.Data['RBACWebStatus'] = $Status
    $ex.Data['RBACWebDetail'] = $Detail
    throw $ex
}

function ConvertTo-RBACWebRow {
    <#
    .SYNOPSIS
        Flatten an object to JSON-friendly properties.
    .DESCRIPTION
        Drops properties starting with '_' and the *Details objects. Keeps strings,
        numbers, booleans and dates. Turns collections into string arrays and any
        other object into its string form.
    #>
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = $true)] $InputObject)
    process {
        if ($null -eq $InputObject) { return }
        # Some data functions return their array as one item: unroll it.
        if ($InputObject -is [System.Array]) { $InputObject | ConvertTo-RBACWebRow; return }
        $row = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) {
            if ($p.Name.StartsWith('_') -or $p.Name -like '*ScopeDetails') { continue }
            $v = $p.Value
            if ($null -eq $v) { $row[$p.Name] = $null }
            elseif ($v -is [string] -or $v -is [bool] -or $v -is [datetime] -or $v -is [int] -or $v -is [long] -or $v -is [double]) { $row[$p.Name] = $v }
            elseif ($v -is [System.Collections.IEnumerable]) { $row[$p.Name] = @($v | ForEach-Object { "$_" }) }
            else { $row[$p.Name] = "$v" }
        }
        [pscustomobject]$row
    }
}

function ConvertTo-RBACWebStep {
    <#
    .SYNOPSIS
        One write step result as { preview, executed, skipped, error }.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] $Step)
    $err = $null
    if ($Step.Error) {
        $msg = "$($Step.Error.Exception.Message)"
        if (-not $msg) { $msg = "$($Step.Error)" }
        $err = $msg
    }
    $skipped = $false
    if ($Step.PSObject.Properties.Match('Skipped').Count -gt 0) { $skipped = [bool]$Step.Skipped }
    return [ordered]@{ preview = "$($Step.Preview)"; executed = [bool]$Step.Executed; skipped = $skipped; error = $err }
}

function Complete-RBACWebWrite {
    <#
    .SYNOPSIS
        Shape write results for the API and pick the status code.
    .DESCRIPTION
        Any step error gives 409 with the error envelope plus the steps, so the
        front shows exactly which step failed. A dry-run returns the preview of
        every step. A live run reports executed only when every step ran.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]]$Steps,
        [Parameter(Mandatory = $true)] [bool]$DryRun
    )
    # Some write functions return their step array as one item: flatten it.
    $flat = foreach ($s in $Steps) { if ($s -is [System.Array]) { $s } else { $s } }
    $shaped = @($flat | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { ConvertTo-RBACWebStep -Step $_ })
    $failed = @($shaped | Where-Object { $_.error })
    $body = [ordered]@{
        dryRun   = $DryRun
        preview  = (@($shaped | ForEach-Object { $_.preview } | Where-Object { $_ }) -join "`n")
        steps    = $shaped
        executed = (-not $DryRun) -and ($shaped.Count -gt 0) -and (@($shaped | Where-Object { -not $_.executed }).Count -eq 0)
    }
    if ($failed.Count -gt 0) {
        $body.error = @{ message = "$($failed[0].error)"; detail = '' }
        return @{ Status = 409; Body = $body }
    }
    return @{ Status = 200; Body = $body }
}

function Get-RBACWebParam {
    <#
    .SYNOPSIS
        Read a required or optional string from a query or body hashtable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowNull()] $Source,
        [Parameter(Mandatory = $true)] [string]$Name,
        [Parameter()] [switch]$Required
    )
    $v = $null
    if ($Source -is [System.Collections.Specialized.NameValueCollection]) { $v = $Source[$Name] }
    elseif ($Source -is [System.Collections.IDictionary] -and $Source.Contains($Name)) { $v = $Source[$Name] }
    $s = if ($null -eq $v) { '' } else { "$v".Trim() }
    if ($Required -and -not $s) { Stop-RBACWebRoute -Status 400 -Message "Missing parameter '$Name'." }
    return $s
}

function Get-RBACWebList {
    <#
    .SYNOPSIS
        Read a string array from a JSON body (null when absent).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [System.Collections.IDictionary]$Body, [Parameter(Mandatory = $true)] [string]$Name)
    if (-not $Body.Contains($Name) -or $null -eq $Body[$Name]) { return $null }
    return , [string[]]@($Body[$Name] | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
}

function Test-RBACWebDryRun {
    <#
    .SYNOPSIS
        Read the dryRun flag. Defaults to $true so a missing flag never writes.
    #>
    [CmdletBinding()]
    param([Parameter()] $Body, [Parameter()] $Query)
    $v = $null
    if ($Body -is [System.Collections.IDictionary] -and $Body.Contains('dryRun')) { $v = $Body['dryRun'] }
    elseif ($Query -and $Query['dryRun']) { $v = $Query['dryRun'] }
    if ($null -eq $v) { return $true }
    if ($v -is [bool]) { return $v }
    return -not ("$v" -match '^(false|0|no)$')
}

function Assert-RBACWebConnected {
    <#
    .SYNOPSIS
        409 when no Exchange Online session exists.
    #>
    [CmdletBinding()]
    param()
    if (-not (Test-RBACExchangeConnection)) { Stop-RBACWebRoute -Status 409 -Message 'Not connected. Connect to Exchange Online first.' }
}

function Assert-RBACWebWritable {
    <#
    .SYNOPSIS
        409 when the target is a built-in role group, built-in role or implicit scope.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Kind, [Parameter(Mandatory = $true)] [string]$Name)
    $reason = Test-RBACProtectedObject -Kind $Kind -Name $Name
    if ($reason) { Stop-RBACWebRoute -Status 409 -Message $reason }
}

function Get-RBACWebAssignments {
    <#
    .SYNOPSIS
        Role assignments, cached on the server between calls.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [hashtable]$Server, [Parameter()] [switch]$Refresh)
    if ($Refresh -or -not $Server.Cache.ContainsKey('Assignments')) { $Server.Cache['Assignments'] = @(Get-RBACRoleAssignments) }
    return $Server.Cache['Assignments']
}

function Get-RBACWebRouteTable {
    <#
    .SYNOPSIS
        The API routes: 'METHOD /path' to a handler scriptblock.
    .DESCRIPTION
        Handlers get ($Query, $Body, $Server) and return @{ Status; Body } or a plain
        object (sent with 200). Names travel in the query string or the JSON body,
        never in the path, because Exchange names can hold '/' and '\'.
    #>
    [CmdletBinding()]
    param()

    $ok = { param($data) @{ Status = 200; Body = $data } }

    return [ordered]@{
        # ---------------- Session ----------------
        'GET /api/ping'       = { param($Query, $Body, $Server) @{ ok = $true } }
        'POST /api/shutdown'  = { param($Query, $Body, $Server) $Server.Running = $false; @{ ok = $true } }
        'GET /api/connection' = {
            param($Query, $Body, $Server)
            $state = Get-RBACConnectionState
            $state.demo = [bool]$Server.Demo
            $state
        }
        'POST /api/connect' = {
            param($Query, $Body, $Server)
            $args2 = @{}
            if ($Body['disableWam'] -eq $true) { $args2.DisableWAM = $true }
            if ($Body['device'] -eq $true) { $args2.Device = $true }
            if ($args2.Device) { Write-Host 'Device code sign-in: follow the instructions printed below.' }
            try { $null = Connect-RBACExchangeOnline @args2 }
            catch { Stop-RBACWebRoute -Status 500 -Message 'Connect failed.' -Detail "$($_.Exception.Message)" }
            $Server.Cache = @{}
            Clear-RBACViewCache
            $state = Get-RBACConnectionState
            $state.demo = [bool]$Server.Demo
            $state
        }
        'POST /api/disconnect' = {
            param($Query, $Body, $Server)
            if (Test-RBACExchangeConnection) {
                try { $null = Disconnect-RBACExchange }
                catch { Stop-RBACWebRoute -Status 500 -Message 'Disconnect failed.' -Detail "$($_.Exception.Message)" }
            }
            $Server.Cache = @{}
            Clear-RBACViewCache
            $state = Get-RBACConnectionState
            $state.demo = [bool]$Server.Demo
            $state
        }

        # ---------------- Reads ----------------
        'GET /api/rolegroups' = { param($Query, $Body, $Server) Assert-RBACWebConnected; , @(Get-RBACRoleGroups | ConvertTo-RBACWebRow) }
        'GET /api/rolegroups/detail' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            $assignments = Get-RBACWebAssignments -Server $Server
            $roles = if ($Server.Cache.ContainsKey('Roles')) { $Server.Cache['Roles'] } else { $null }
            try {
                $skip = (Get-RBACWebParam -Source $Query -Name 'cmdlets') -eq '0'
                $d = Get-RBACRoleGroupDetail -Name $name -Assignments $assignments -Roles $roles -SkipCmdlets:$skip
            }
            catch [System.Management.Automation.ItemNotFoundException] { Stop-RBACWebRoute -Status 404 -Message "$($_.Exception.Message)" }
            catch { Stop-RBACWebRoute -Status 404 -Message "Could not read role group '$name'." -Detail "$($_.Exception.Message)" }
            [ordered]@{
                Name = $d.Name; Description = $d.Description; Origin = $d.Origin; ManagedBy = @($d.ManagedBy)
                WhenCreated = $d.WhenCreated; MemberCount = $d.MemberCount; MembersShown = $d.MembersShown
                Members = @($d.Members | ConvertTo-RBACWebRow)
                Roles = @($d.Roles | ForEach-Object { [ordered]@{ Name = $_.Name; Origin = $_.Origin; Parent = $_.Parent; Cmdlets = @($_.Cmdlets) } })
                Assignments = @($d.Assignments | ConvertTo-RBACWebRow); WriteScopes = @($d.WriteScopes); CmdletCount = $d.CmdletCount
            }
        }
        'GET /api/roles' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $roles = @(Get-RBACRoles)
            $Server.Cache['Roles'] = $roles
            , @($roles | ForEach-Object {
                    [pscustomobject][ordered]@{ Name = "$($_.Name)"; RoleType = "$($_.RoleType)"; Origin = "$($_.Origin)"; Parent = "$($_.Parent)"; Description = "$($_.Description)" }
                })
        }
        'GET /api/roles/entries' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            try { , @(Get-RBACClassifiedRoleEntries -Role $name) }
            catch { Stop-RBACWebRoute -Status 404 -Message "Could not read the cmdlets of role '$name'." -Detail "$($_.Exception.Message)" }
        }
        'GET /api/assignments' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            , @(Get-RBACWebAssignments -Server $Server -Refresh | ConvertTo-RBACWebRow)
        }
        'GET /api/applications' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $assignments = Get-RBACWebAssignments -Server $Server -Refresh:($Query['refresh'] -eq '1')
            , @(Get-RBACApplicationAssignments -Assignments $assignments -Roles (Get-RBACRoles) | ConvertTo-RBACWebRow)
        }
        'GET /api/scopes' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            # How many assignments name each scope (read, write, exclusive or config), from the cached assignments.
            $assignments = Get-RBACWebAssignments -Server $Server -Refresh:($Query['refresh'] -eq '1')
            # The bulk read often leaves the custom scope fields empty, so the per-scope
            # write map (Get-ManagementRoleAssignment -CustomRecipientWriteScope) is merged in.
            $pairs = @{}
            foreach ($a in @($assignments)) {
                foreach ($n in @($a.CustomRecipientReadScope, $a.CustomRecipientWriteScope, $a.ExclusiveRecipientWriteScope, $a.CustomResourceScope, $a.CustomConfigWriteScope) | Where-Object { $_ }) {
                    $pairs["$("$($a.Name)".ToLowerInvariant())|$n"] = "$n"
                }
            }
            if ($Query['refresh'] -eq '1') { $script:RBACWriteScopeMap = $null }
            $writeMap = Get-RBACWriteScopeMap
            foreach ($k in @($writeMap.Keys)) { $pairs["$k|$($writeMap[$k])"] = "$($writeMap[$k])" }
            $used = @{}
            foreach ($n in $pairs.Values) { $used[$n] = 1 + [int]$used[$n] }
            , @(Get-RBACManagementScopes | ForEach-Object {
                    $_ | Add-Member -NotePropertyName UsedBy -NotePropertyValue ([int]$used["$($_.Name)"]) -Force -PassThru
                } | ConvertTo-RBACWebRow)
        }
        'GET /api/scopes/members' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            $cap = 500
            if ($Query['cap'] -match '^\d+$') { $cap = [Math]::Min(5000, [Math]::Max(1, [int]$Query['cap'])) }
            try { Get-RBACScopeMembers -Name $name -Cap $cap }
            catch { Stop-RBACWebRoute -Status 404 -Message "Could not preview scope '$name'." -Detail "$($_.Exception.Message)" }
        }
        'GET /api/related' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $kind = Get-RBACWebParam -Source $Query -Name 'kind' -Required
            if (@('Role', 'RoleGroup', 'Scope') -notcontains $kind) { Stop-RBACWebRoute -Status 400 -Message "kind must be Role, RoleGroup or Scope." }
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            $assignments = Get-RBACWebAssignments -Server $Server -Refresh:($Query['refresh'] -eq '1')
            , @(Get-RBACRelatedAssignments -Kind $kind -Name $name -Assignments $assignments | ConvertTo-RBACWebRow)
        }
        'GET /api/permissions' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $refresh = $Query['refresh'] -eq '1'
            if ($refresh -or -not $Server.Cache.ContainsKey('Permissions')) {
                $assignments = Get-RBACWebAssignments -Server $Server -Refresh:$refresh
                $Server.Cache['Permissions'] = @(Get-RBACPermissions -Assignments $assignments)
            }
            , @($Server.Cache['Permissions'] | ConvertTo-RBACWebRow)
        }
        'GET /api/users/rights' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $user = Get-RBACWebParam -Source $Query -Name 'user' -Required
            $assignments = Get-RBACWebAssignments -Server $Server -Refresh:($Query['refresh'] -eq '1')
            , @(Get-RBACUserEffectiveRoles -User $user -Assignments $assignments | ConvertTo-RBACWebRow)
        }
        'GET /api/commands/roles' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $cmdlet = Get-RBACWebParam -Source $Query -Name 'cmdlet' -Required
            try { , @(Get-RBACCommandRoles -Cmdlet $cmdlet | ConvertTo-RBACWebRow) }
            catch { Stop-RBACWebRoute -Status 404 -Message "Command lookup failed for '$cmdlet'." -Detail "$($_.Exception.Message)" }
        }
        'GET /api/commands/suggest' = {
            param($Query, $Body, $Server)
            if (-not (Test-RBACExchangeConnection)) { return , @() }
            , @(Get-RBACCommandSuggestions -Query (Get-RBACWebParam -Source $Query -Name 'q'))
        }
        'GET /api/session-cmdlets' = { param($Query, $Body, $Server) Assert-RBACWebConnected; , @(Get-RBACSessionCmdlets | ConvertTo-RBACWebRow) }
        'GET /api/audit' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $days = 7
            if ($Query['days'] -match '^\d+$') { $days = [Math]::Min(90, [Math]::Max(1, [int]$Query['days'])) }
            $size = '500'
            if ($Query['resultSize'] -match '^(\d+|Unlimited)$') { $size = $Query['resultSize'] }
            try { , @(Get-RBACAuditLog -Days $days -ResultSize $size | ConvertTo-RBACWebRow) }
            catch { Stop-RBACWebRoute -Status 500 -Message 'Audit log query failed.' -Detail "$($_.Exception.Message)" }
        }
        'GET /api/baseline/compare' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            , @(Compare-ExchangeRBACBaseline | ConvertTo-RBACWebRow)
        }
        'GET /api/visualizer' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $kind = Get-RBACWebParam -Source $Query -Name 'kind' -Required
            if (@('Assignment', 'User', 'Role', 'Application', 'RoleGroup') -notcontains $kind) { Stop-RBACWebRoute -Status 400 -Message 'kind must be Assignment, User, Role, Application or RoleGroup.' }
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            $assignments = Get-RBACWebAssignments -Server $Server
            try { Get-RBACVisualizerModel -Kind $kind -Name $name -Assignments $assignments }
            catch [System.Management.Automation.ItemNotFoundException] { Stop-RBACWebRoute -Status 404 -Message "$($_.Exception.Message)" }
        }

        # ---------------- Role group writes ----------------
        'POST /api/rolegroups' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $p = @{ Name = (Get-RBACWebParam -Source $Body -Name 'name' -Required); Description = (Get-RBACWebParam -Source $Body -Name 'description') }
            $roles = Get-RBACWebList -Body $Body -Name 'roles'; if ($roles) { $p.Roles = $roles }
            $members = Get-RBACWebList -Body $Body -Name 'members'; if ($members) { $p.Members = $members }
            Complete-RBACWebWrite -Steps @(New-RBACRoleGroup @p -DryRun:$dry) -DryRun $dry
        }
        'PATCH /api/rolegroups' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $name = Get-RBACWebParam -Source $Body -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'RoleGroup' -Name $name
            $p = @{ Identity = $name }
            if ($Body.Contains('description')) { $p.Description = Get-RBACWebParam -Source $Body -Name 'description' }
            $members = Get-RBACWebList -Body $Body -Name 'members'; if ($null -ne $members) { $p.Members = $members }
            $add = Get-RBACWebList -Body $Body -Name 'addRoles'; if ($add) { $p.AddRoles = $add }
            $remove = Get-RBACWebList -Body $Body -Name 'removeRoles'; if ($remove) { $p.RemoveRoles = $remove }
            if ($p.Count -le 1) { Stop-RBACWebRoute -Status 400 -Message 'Nothing to update.' }
            Complete-RBACWebWrite -Steps @(Set-RBACRoleGroup @p -DryRun:$dry) -DryRun $dry
        }
        'DELETE /api/rolegroups' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Query $Query
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'RoleGroup' -Name $name
            Complete-RBACWebWrite -Steps @(Remove-RBACRoleGroup -Identity $name -DryRun:$dry) -DryRun $dry
        }
        'POST /api/rolegroups/copy' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $p = @{
                SourceName     = (Get-RBACWebParam -Source $Body -Name 'sourceName' -Required)
                NewName        = (Get-RBACWebParam -Source $Body -Name 'newName' -Required)
                NewDescription = (Get-RBACWebParam -Source $Body -Name 'newDescription')
                IncludeMembers = ($Body['includeMembers'] -eq $true)
            }
            Complete-RBACWebWrite -Steps @(Copy-RBACRoleGroup @p -DryRun:$dry) -DryRun $dry
        }

        # ---------------- Role writes ----------------
        'POST /api/roles' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $p = @{
                Name        = (Get-RBACWebParam -Source $Body -Name 'name' -Required)
                Parent      = (Get-RBACWebParam -Source $Body -Name 'parent' -Required)
                Description = (Get-RBACWebParam -Source $Body -Name 'description')
            }
            Complete-RBACWebWrite -Steps @(New-RBACRole @p -DryRun:$dry) -DryRun $dry
        }
        'PATCH /api/roles' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $name = Get-RBACWebParam -Source $Body -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'Role' -Name $name
            $p = @{ Identity = $name }
            if ($Body.Contains('description')) { $p.Description = Get-RBACWebParam -Source $Body -Name 'description' }
            $cmdlets = Get-RBACWebList -Body $Body -Name 'cmdlets'; if ($null -ne $cmdlets) { $p.Cmdlets = $cmdlets }
            $r = Update-RBACRole @p -DryRun:$dry
            if (-not $r.Changed) { Stop-RBACWebRoute -Status 400 -Message 'Nothing to update.' }
            $out = Complete-RBACWebWrite -Steps @($r.Steps) -DryRun $dry
            $out.Body.added = @($r.Added); $out.Body.removed = @($r.Removed)
            $out
        }
        'DELETE /api/roles' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Query $Query
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'Role' -Name $name
            Complete-RBACWebWrite -Steps @(Remove-RBACRole -Identity $name -DryRun:$dry) -DryRun $dry
        }
        'POST /api/roles/entries' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $role = Get-RBACWebParam -Source $Body -Name 'role' -Required
            $cmdlet = Get-RBACWebParam -Source $Body -Name 'cmdlet' -Required
            Assert-RBACWebWritable -Kind 'Role' -Name $role
            Complete-RBACWebWrite -Steps @(Add-RBACRoleEntry -Identity "$role\$cmdlet" -DryRun:$dry) -DryRun $dry
        }
        'DELETE /api/roles/entries' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Query $Query
            $role = Get-RBACWebParam -Source $Query -Name 'role' -Required
            $cmdlet = Get-RBACWebParam -Source $Query -Name 'cmdlet' -Required
            Assert-RBACWebWritable -Kind 'Role' -Name $role
            Complete-RBACWebWrite -Steps @(Remove-RBACRoleEntry -Identity "$role\$cmdlet" -DryRun:$dry) -DryRun $dry
        }

        # ---------------- Assignment writes ----------------
        'POST /api/assignments' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $kind = Get-RBACWebParam -Source $Body -Name 'assigneeKind' -Required
            if (@('SecurityGroup', 'User', 'Computer', 'Policy', 'App') -notcontains $kind) { Stop-RBACWebRoute -Status 400 -Message 'Unknown assignee kind.' }
            $ou = Get-RBACWebParam -Source $Body -Name 'recipientOrganizationalUnitScope'
            $custom = Get-RBACWebParam -Source $Body -Name 'customRecipientWriteScope'
            if ($ou -and $custom) { Stop-RBACWebRoute -Status 400 -Message 'Use an OU scope or a custom write scope, not both.' }
            $p = @{
                Name         = (Get-RBACWebParam -Source $Body -Name 'name' -Required)
                Role         = (Get-RBACWebParam -Source $Body -Name 'role' -Required)
                AssigneeKind = $kind
                Assignee     = (Get-RBACWebParam -Source $Body -Name 'assignee' -Required)
            }
            if ($ou) { $p.RecipientOrganizationalUnitScope = $ou }
            if ($custom) { $p.CustomRecipientWriteScope = $custom }
            $out = Complete-RBACWebWrite -Steps @(New-RBACAssignment @p -DryRun:$dry) -DryRun $dry
            if (-not $dry -and $out.Status -eq 200) { $Server.Cache.Remove('Assignments') }
            $out
        }
        'PATCH /api/assignments' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $p = @{ Identity = (Get-RBACWebParam -Source $Body -Name 'name' -Required) }
            if ($Body.Contains('enabled') -and $Body['enabled'] -is [bool]) { $p.Enabled = [bool]$Body['enabled'] }
            $mode = Get-RBACWebParam -Source $Body -Name 'mode'
            $value = Get-RBACWebParam -Source $Body -Name 'value'
            switch ($mode) {
                'relative' {
                    if (@('Organization', 'Self', 'MyGAL', 'MyDirectReports', 'MyDistributionGroups', 'NotApplicable') -notcontains $value) { Stop-RBACWebRoute -Status 400 -Message 'Pick a predefined scope value.' }
                    $p.RecipientRelativeWriteScope = $value
                }
                'custom' { if (-not $value) { Stop-RBACWebRoute -Status 400 -Message 'Pick or type a scope name.' }; $p.CustomRecipientWriteScope = $value }
                'ou' { if (-not $value) { Stop-RBACWebRoute -Status 400 -Message 'Enter the OU distinguished name.' }; $p.RecipientOrganizationalUnitScope = $value }
                'clear' { $p.CustomRecipientWriteScope = '' }
                { $_ -in @('', 'keep') } { }
                default { Stop-RBACWebRoute -Status 400 -Message "Unknown write scope mode '$mode'." }
            }
            if ($p.Count -le 1) { Stop-RBACWebRoute -Status 400 -Message 'Nothing to update.' }
            $out = Complete-RBACWebWrite -Steps @(Set-RBACAssignment @p -DryRun:$dry) -DryRun $dry
            if (-not $dry -and $out.Status -eq 200) { $Server.Cache.Remove('Assignments') }
            $out
        }
        'DELETE /api/assignments' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Query $Query
            $out = Complete-RBACWebWrite -Steps @(Remove-RBACAssignment -Identity (Get-RBACWebParam -Source $Query -Name 'name' -Required) -DryRun:$dry) -DryRun $dry
            if (-not $dry -and $out.Status -eq 200) { $Server.Cache.Remove('Assignments') }
            $out
        }

        # ---------------- Scope writes ----------------
        'POST /api/scopes' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $p = @{ Name = (Get-RBACWebParam -Source $Body -Name 'name' -Required) }
            $root = Get-RBACWebParam -Source $Body -Name 'recipientRoot'; if ($root) { $p.RecipientRoot = $root }
            $filter = Get-RBACWebParam -Source $Body -Name 'recipientRestrictionFilter'; if ($filter) { $p.RecipientRestrictionFilter = $filter }
            if (-not $root -and -not $filter) { Stop-RBACWebRoute -Status 400 -Message 'Provide a recipient root, a filter, or both.' }
            Complete-RBACWebWrite -Steps @(New-RBACScope @p -DryRun:$dry) -DryRun $dry
        }
        'PATCH /api/scopes' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Body $Body
            $name = Get-RBACWebParam -Source $Body -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'Scope' -Name $name
            $p = @{ Identity = $name }
            $newName = Get-RBACWebParam -Source $Body -Name 'newName'; if ($newName -and $newName -ne $name) { $p.NewName = $newName }
            if ($Body.Contains('recipientRoot')) { $p.RecipientRoot = Get-RBACWebParam -Source $Body -Name 'recipientRoot' }
            if ($Body.Contains('recipientRestrictionFilter')) { $p.RecipientRestrictionFilter = Get-RBACWebParam -Source $Body -Name 'recipientRestrictionFilter' }
            if ($p.Count -le 1) { Stop-RBACWebRoute -Status 400 -Message 'Nothing to update.' }
            Complete-RBACWebWrite -Steps @(Set-RBACScope @p -DryRun:$dry) -DryRun $dry
        }
        'DELETE /api/scopes' = {
            param($Query, $Body, $Server)
            Assert-RBACWebConnected
            $dry = Test-RBACWebDryRun -Query $Query
            $name = Get-RBACWebParam -Source $Query -Name 'name' -Required
            Assert-RBACWebWritable -Kind 'Scope' -Name $name
            Complete-RBACWebWrite -Steps @(Remove-RBACScope -Identity $name -DryRun:$dry) -DryRun $dry
        }
    }
}

function Invoke-RBACWebRouteHandler {
    <#
    .SYNOPSIS
        Run a route by key with query and body hashtables. Used by the server and tests.
    .DESCRIPTION
        Returns @{ Status; Body }. Unknown routes give 404, known paths with another
        method give 405. Errors raised with Stop-RBACWebRoute keep their status.
        Anything else is a 500 with the error envelope.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Method,
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter()] $Query = @{},
        [Parameter()] [System.Collections.IDictionary]$Body = @{},
        [Parameter(Mandatory = $true)] [hashtable]$Server
    )

    $table = Get-RBACWebRouteTable
    $key = "$($Method.ToUpperInvariant()) $Path"
    if (-not $table.Contains($key)) {
        $pathKnown = @($table.Keys | Where-Object { ($_ -split ' ', 2)[1] -eq $Path }).Count -gt 0
        if ($pathKnown) { return @{ Status = 405; Body = @{ error = @{ message = 'Method not allowed.'; detail = $key } } } }
        return @{ Status = 404; Body = @{ error = @{ message = 'Unknown route.'; detail = $key } } }
    }
    try {
        $result = & $table[$key] $Query $Body $Server
        if ($result -is [hashtable] -and $result.ContainsKey('Status') -and $result.ContainsKey('Body')) { return $result }
        return @{ Status = 200; Body = $result }
    }
    catch {
        $ex = $_.Exception
        while ($ex -and -not $ex.Data.Contains('RBACWebStatus') -and $ex.InnerException) { $ex = $ex.InnerException }
        if ($ex -and $ex.Data.Contains('RBACWebStatus')) {
            return @{ Status = [int]$ex.Data['RBACWebStatus']; Body = @{ error = @{ message = $ex.Message; detail = "$($ex.Data['RBACWebDetail'])" } } }
        }
        return @{ Status = 500; Body = @{ error = @{ message = 'The request failed.'; detail = "$($_.Exception.Message)" } } }
    }
}

function Invoke-RBACWebRoute {
    <#
    .SYNOPSIS
        Route one HttpListener API request to its handler.
    .DESCRIPTION
        Reads the query string and the JSON body, then calls
        Invoke-RBACWebRouteHandler. The HTTP layer has already checked Host, Origin
        and the token. Returns @{ Status; Body }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Request,
        [Parameter(Mandatory = $true)] [hashtable]$Server
    )

    try { $body = Read-RBACWebBody -Request $Request -MaxBytes 1MB }
    catch {
        $code = if ($_.Exception.Data.Contains('RBACWebStatus')) { [int]$_.Exception.Data['RBACWebStatus'] } else { 400 }
        return @{ Status = $code; Body = @{ error = @{ message = "$($_.Exception.Message)"; detail = '' } } }
    }
    if ($body -isnot [System.Collections.IDictionary]) { return @{ Status = 400; Body = @{ error = @{ message = 'The JSON body must be an object.'; detail = '' } } } }
    return (Invoke-RBACWebRouteHandler -Method $Request.HttpMethod -Path $Request.Url.AbsolutePath -Query $Request.QueryString -Body $body -Server $Server)
}
