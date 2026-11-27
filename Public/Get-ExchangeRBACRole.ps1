function Get-ExchangeRBACRole {
    <#
    .SYNOPSIS
        Get Exchange RBAC management roles from the CLI.
    .DESCRIPTION
        Returns the Exchange Online management roles, each tagged with an Origin
        (Built-in vs Custom). CLI equivalent of the GUI's Roles section; it calls the
        module's internal data layer.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACRole
    .EXAMPLE
        Get-ExchangeRBACRole -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $roles = @(Get-RBACRoles)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $roles -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-Roles'
    }

    return $roles
}
