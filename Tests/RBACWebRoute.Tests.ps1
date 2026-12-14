#Requires -Version 7.2
# Route table tests. Exchange is never contacted: the data and write layers are
# mocked, so these tests check the HTTP mapping, guards, dry-run default and JSON.

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    foreach ($f in 'Start-RBACWebServer', 'Invoke-RBACWebRoute', 'Get-ExchangeRBACData', 'Get-ExchangeRBACViewData', 'Set-ExchangeRBACWrite', 'RBACConnection', 'Get-RBACModuleVersion') {
        . (Join-Path $root "Private/$f.ps1")
    }
    # Exchange cmdlet stubs, so Pester can mock them without the EXO module.
    function Get-ManagementRoleAssignment { param($Identity, $Role, $RoleAssignee, $CustomRecipientWriteScope, [switch]$Delegating) }
    function Get-ManagementRole { param($Identity, $Cmdlet) }
    function Invoke-Route {
        param($Method, $Path, $Query = @{}, $Body = @{})
        Invoke-RBACWebRouteHandler -Method $Method -Path $Path -Query $Query -Body $Body -Server $script:Server
    }
}

Describe 'Route table' {
    BeforeEach {
        $script:Server = @{ Running = $true; Demo = $false; Cache = @{}; Token = 't' }
        Mock Test-RBACExchangeConnection { $true }
    }

    It 'lists the expected routes' {
        $keys = @((Get-RBACWebRouteTable).Keys)
        foreach ($k in 'GET /api/connection', 'POST /api/connect', 'POST /api/disconnect', 'GET /api/rolegroups', 'GET /api/roles',
            'GET /api/roles/entries', 'GET /api/assignments', 'GET /api/applications', 'GET /api/scopes', 'GET /api/scopes/members',
            'GET /api/related', 'GET /api/users/rights', 'GET /api/permissions', 'GET /api/commands/roles', 'GET /api/commands/suggest', 'GET /api/session-cmdlets',
            'GET /api/audit', 'GET /api/baseline/compare', 'GET /api/visualizer', 'POST /api/rolegroups', 'PATCH /api/rolegroups',
            'DELETE /api/rolegroups', 'POST /api/rolegroups/copy', 'POST /api/roles', 'PATCH /api/roles', 'DELETE /api/roles',
            'POST /api/roles/entries', 'DELETE /api/roles/entries', 'POST /api/assignments', 'PATCH /api/assignments',
            'DELETE /api/assignments', 'POST /api/scopes', 'PATCH /api/scopes', 'DELETE /api/scopes', 'POST /api/shutdown') {
            $keys | Should -Contain $k
        }
    }
    It 'returns 404 for an unknown route and 405 for a wrong method' {
        (Invoke-Route GET '/api/nope').Status | Should -Be 404
        (Invoke-Route PUT '/api/roles').Status | Should -Be 405
    }
    It 'returns 409 on reads when not connected' {
        Mock Test-RBACExchangeConnection { $false }
        $r = Invoke-Route GET '/api/rolegroups'
        $r.Status | Should -Be 409
        $r.Body.error.message | Should -Match 'Not connected'
    }
    It 'returns 400 when a required parameter is missing' {
        $r = Invoke-Route GET '/api/roles/entries'
        $r.Status | Should -Be 400
        $r.Body.error.message | Should -Match "'name'"
    }
    It 'turns unexpected failures into a 500 error envelope' {
        Mock Get-RBACRoleGroups { throw 'boom' }
        $r = Invoke-Route GET '/api/rolegroups'
        $r.Status | Should -Be 500
        $r.Body.error.detail | Should -Match 'boom'
    }
    It 'passes names with slash and backslash through the query string' {
        Mock Get-RBACClassifiedRoleEntries { @([pscustomobject]@{ Name = $Role }) }
        $r = Invoke-Route GET '/api/roles/entries' @{ name = 'Team A/B\C' }
        $r.Status | Should -Be 200
        $r.Body[0].Name | Should -Be 'Team A/B\C'
    }
    It 'flattens rows: drops _ and *ScopeDetails properties, arrays become strings' {
        Mock Get-RBACManagementScopes { , @([pscustomobject]@{ Name = 's'; _raw = 'x'; WriteScopeDetails = 'y'; Tags = @(1, 2) }) }
        $r = Invoke-Route GET '/api/scopes'
        $r.Body.Count | Should -Be 1
        $row = $r.Body[0]
        $row.PSObject.Properties.Name | Should -Not -Contain '_raw'
        $row.PSObject.Properties.Name | Should -Not -Contain 'WriteScopeDetails'
        $row.Tags | Should -Be @('1', '2')
    }
    It 'serialises dates as ISO 8601' {
        Mock Get-RBACRoleAssignments { @([pscustomobject]@{ Name = 'a'; WhenCreated = [datetime]'2026-01-02T03:04:05' }) }
        $json = ConvertTo-RBACWebJsonBytes -InputObject (Invoke-Route GET '/api/assignments').Body
        [System.Text.Encoding]::UTF8.GetString($json) | Should -Match '"WhenCreated":"2026-01-02T03:04:05'
    }
    It 'caps the audit query at 90 days and defaults to 500 results' {
        Mock Get-RBACAuditLog { @() }
        $null = Invoke-Route GET '/api/audit' @{ days = '400' }
        Should -Invoke Get-RBACAuditLog -ParameterFilter { $Days -eq 90 -and $ResultSize -eq '500' }
    }
}

Describe 'Writes' {
    BeforeEach {
        $script:Server = @{ Running = $true; Demo = $false; Cache = @{}; Token = 't' }
        Mock Test-RBACExchangeConnection { $true }
        Mock Test-RBACProtectedObject { $null }
        Mock Invoke-RBACWrite { [pscustomobject]@{ Preview = "$Cmdlet"; Result = $null; Executed = (-not $DryRun); Error = $null } }
    }
    It 'defaults to dry-run when dryRun is absent' {
        $r = Invoke-Route POST '/api/scopes' -Body @{ name = 's'; recipientRestrictionFilter = "Department -eq 'IT'" }
        $r.Status | Should -Be 200
        $r.Body.dryRun | Should -BeTrue
        $r.Body.executed | Should -BeFalse
        $r.Body.preview | Should -Be 'New-ManagementScope'
    }
    It 'executes only with dryRun false' {
        $r = Invoke-Route POST '/api/scopes' -Body @{ name = 's'; recipientRoot = 'contoso.com/Sales'; dryRun = $false }
        $r.Body.executed | Should -BeTrue
    }
    It 'refuses protected objects with 409 before any write' {
        Mock Test-RBACProtectedObject { "Built-in role 'X' cannot be edited or deleted." }
        foreach ($call in @(
                @{ M = 'PATCH'; P = '/api/roles'; B = @{ name = 'X'; description = 'd' }; Q = @{} },
                @{ M = 'DELETE'; P = '/api/roles'; B = @{}; Q = @{ name = 'X' } },
                @{ M = 'PATCH'; P = '/api/rolegroups'; B = @{ name = 'X'; description = 'd' }; Q = @{} },
                @{ M = 'DELETE'; P = '/api/rolegroups'; B = @{}; Q = @{ name = 'X' } },
                @{ M = 'PATCH'; P = '/api/scopes'; B = @{ name = 'X'; recipientRoot = 'r' }; Q = @{} },
                @{ M = 'DELETE'; P = '/api/scopes'; B = @{}; Q = @{ name = 'X' } },
                @{ M = 'POST'; P = '/api/roles/entries'; B = @{ role = 'X'; cmdlet = 'Get-Mailbox' }; Q = @{} })) {
            $r = Invoke-Route $call.M $call.P $call.Q $call.B
            $r.Status | Should -Be 409 -Because "$($call.M) $($call.P)"
        }
        Should -Invoke Invoke-RBACWrite -Times 0
    }
    It 'reports a failed step with 409 and the steps' {
        Mock Invoke-RBACWrite { [pscustomobject]@{ Preview = "$Cmdlet"; Result = $null; Executed = $false; Error = [System.Management.Automation.ErrorRecord]::new([Exception]::new('denied'), 'x', 'NotSpecified', $null) } }
        $r = Invoke-Route DELETE '/api/assignments' @{ name = 'a'; dryRun = 'false' }
        $r.Status | Should -Be 409
        $r.Body.error.message | Should -Be 'denied'
        $r.Body.steps[0].error | Should -Be 'denied'
    }
    It 'adds and removes roles on a role group with one step per cmdlet' {
        Mock Get-ManagementRoleAssignment { @([pscustomobject]@{ Name = 'Old Role-Team' }) }
        $r = Invoke-Route PATCH '/api/rolegroups' -Body @{ name = 'Team'; addRoles = @('New Role'); removeRoles = @('Old Role') }
        $r.Status | Should -Be 200
        @($r.Body.steps).Count | Should -Be 2
        Should -Invoke Invoke-RBACWrite -ParameterFilter { $Cmdlet -eq 'New-ManagementRoleAssignment' -and $Parameters.SecurityGroup -eq 'Team' -and $Parameters.Role -eq 'New Role' -and $DryRun }
        Should -Invoke Invoke-RBACWrite -ParameterFilter { $Cmdlet -eq 'Remove-ManagementRoleAssignment' -and $Parameters.Identity -eq 'Old Role-Team' -and $DryRun }
    }
    It 'refuses to remove a role the group does not hold' {
        Mock Get-ManagementRoleAssignment { @() }
        $r = Invoke-Route PATCH '/api/rolegroups' -Body @{ name = 'Team'; removeRoles = @('Ghost') }
        $r.Status | Should -Be 409
        $r.Body.error.message | Should -Match 'no regular assignment'
    }
    It 'edits a role as a diff and stops at the first failed step' {
        Mock Get-ManagementRole { [pscustomobject]@{ Description = 'old' } }
        Mock Get-RBACRoleEntries { @('R\Get-A', 'R\Get-B') }
        Mock Invoke-RBACWrite {
            $err = if ($Cmdlet -eq 'Add-ManagementRoleEntry') { [System.Management.Automation.ErrorRecord]::new([Exception]::new('no'), 'x', 'NotSpecified', $null) } else { $null }
            [pscustomobject]@{ Preview = "$Cmdlet $($Parameters.Identity)"; Result = $null; Executed = (-not $err); Error = $err }
        }
        $r = Invoke-Route PATCH '/api/roles' -Body @{ name = 'R'; description = 'new'; cmdlets = @('Get-A', 'Get-C'); dryRun = $false }
        $r.Status | Should -Be 409
        $r.Body.added | Should -Be @('Get-C')
        $r.Body.removed | Should -Be @('Get-B')
        $r.Body.steps.Count | Should -Be 3
        $r.Body.steps[2].skipped | Should -BeTrue
        $r.Body.executed | Should -BeFalse
        Should -Invoke Invoke-RBACWrite -Times 2
    }
    It 'validates the assignment write scope modes' {
        (Invoke-Route PATCH '/api/assignments' -Body @{ name = 'a'; mode = 'relative'; value = 'Anything' }).Status | Should -Be 400
        (Invoke-Route PATCH '/api/assignments' -Body @{ name = 'a'; mode = 'weird' }).Status | Should -Be 400
        (Invoke-Route PATCH '/api/assignments' -Body @{ name = 'a' }).Status | Should -Be 400
        $r = Invoke-Route PATCH '/api/assignments' -Body @{ name = 'a'; mode = 'clear' }
        $r.Status | Should -Be 200
        Should -Invoke Invoke-RBACWrite -ParameterFilter { $Parameters.ContainsKey('CustomRecipientWriteScope') -and $Parameters.CustomRecipientWriteScope -eq '' }
    }
    It 'refuses an OU scope and a custom scope together on a new assignment' {
        $r = Invoke-Route POST '/api/assignments' -Body @{ name = 'a'; role = 'r'; assigneeKind = 'User'; assignee = 'lee.gu@contoso.com'; recipientOrganizationalUnitScope = 'ou'; customRecipientWriteScope = 's' }
        $r.Status | Should -Be 400
    }
    It 'returns the copy refusal as 409 with its reason' {
        Mock Copy-RBACRoleGroup { [pscustomobject]@{ Preview = ''; Result = $null; Executed = $false; Error = [System.Management.Automation.ErrorRecord]::new([Exception]::new('Cannot copy: assignments use different recipient scopes.'), 'x', 'NotSpecified', $null) } }
        $r = Invoke-Route POST '/api/rolegroups/copy' -Body @{ sourceName = 'A'; newName = 'B' }
        $r.Status | Should -Be 409
        $r.Body.error.message | Should -Match 'different recipient scopes'
    }
}

Describe 'Protection guard' {
    It 'flags built-in role groups, built-in roles and implicit scopes' {
        Mock Get-RBACRoleGroups { @([pscustomobject]@{ Name = 'Help Desk'; Origin = 'Built-in' }, [pscustomobject]@{ Name = 'Mine'; Origin = 'Custom' }) }
        Mock Get-RBACRoles { @([pscustomobject]@{ Name = 'Mail Recipients'; Origin = 'Built-in' }) }
        Mock Get-RBACManagementScopes { , @([pscustomobject]@{ Name = 'Imp'; ScopeRestrictionType = 'ImplicitRecipient' }) }
        Test-RBACProtectedObject -Kind RoleGroup -Name 'Help Desk' | Should -Match 'Built-in'
        Test-RBACProtectedObject -Kind RoleGroup -Name 'Mine' | Should -BeNullOrEmpty
        Test-RBACProtectedObject -Kind Role -Name 'Mail Recipients' | Should -Match 'Built-in'
        Test-RBACProtectedObject -Kind Scope -Name 'Imp' | Should -Match 'Implicit'
        Test-RBACProtectedObject -Kind Scope -Name 'Unknown' | Should -BeNullOrEmpty
    }
}
