function Export-ExchangeRBACBaseline {
    <#
    .SYNOPSIS
        Capture the current Exchange RBAC state to a baseline JSON file.
    .DESCRIPTION
        Collects the current RBAC state (role groups with their members and roles; roles
        with their granted cmdlets; role assignments; management scopes) and writes it to
        a JSON file with ConvertTo-Json -Depth 10. The resulting file is the baseline
        format read back by Compare-ExchangeRBACBaseline.

        The JSON has: GeneratedOn, ModuleVersion, RoleGroups (Name, Description, Origin,
        Members, Roles), Roles (Name, Origin, Parent, RoleType, Cmdlets), Assignments
        (Name, Role, RoleAssignee, RoleAssigneeType, Enabled, RecipientReadScope,
        RecipientWriteScope) and Scopes (Name, ScopeRestrictionType, RecipientRoot,
        RecipientFilter, Exclusive, Default, Origin).
    .PARAMETER Path
        Path of the JSON file to write.
    .EXAMPLE
        Export-ExchangeRBACBaseline -Path 'C:\RBAC\baseline.json'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path
    )

    $state = Get-RBACBaselineState

    try {
        $json = $state | ConvertTo-Json -Depth 10
        $json | Out-File -FilePath $Path -Encoding UTF8
    }
    catch {
        throw "Failed to write baseline to '$Path': $($_.Exception.Message)"
    }

    Write-Host "[OK] Baseline written to $Path" -ForegroundColor Green
    return (Get-Item -Path $Path)
}
