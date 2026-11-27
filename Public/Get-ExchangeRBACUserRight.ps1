function Get-ExchangeRBACUserRight {
    <#
    .SYNOPSIS
        Resolve a user's effective Exchange RBAC rights from the CLI.
    .DESCRIPTION
        Returns the effective role assignments that reach a user, either directly
        (named assignee) or through membership of an assigned role group, with the path
        (Via) and the read/write scopes. CLI equivalent of the GUI's User Rights
        section; it calls the module's internal data layer.
    .PARAMETER User
        UPN, alias or any fragment identifying the user to resolve.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACUserRight -User 'john@contoso.com'
    .EXAMPLE
        Get-ExchangeRBACUserRight -User 'john' -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$User,
        [Parameter()]                   [switch]$ExportToCsv,
        [Parameter()]                   [string]$Path
    )

    $rights = @(Get-RBACUserEffectiveRoles -User $User)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $rights -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-UserRights'
    }

    return $rights
}
