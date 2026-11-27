function Get-ExchangeRBACManagementScope {
    <#
    .SYNOPSIS
        Get Exchange RBAC management scopes from the CLI.
    .DESCRIPTION
        Returns the Exchange Online management scopes with their restriction type,
        recipient root, filter and Origin (Built-in vs Custom). CLI equivalent of the
        GUI's Scopes section; it calls the module's internal data layer.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACManagementScope
    .EXAMPLE
        Get-ExchangeRBACManagementScope -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $scopes = @(Get-RBACManagementScopes)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $scopes -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-ManagementScopes'
    }

    return $scopes
}
