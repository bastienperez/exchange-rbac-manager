function Get-ExchangeRBACRoleGroup {
    <#
    .SYNOPSIS
        Get Exchange RBAC role groups from the CLI.
    .DESCRIPTION
        Returns the Exchange Online RBAC role groups, each tagged with an Origin
        (Built-in vs Custom), member count and role count. This is the CLI equivalent
        of the GUI's Role Groups section; it calls the module's internal data layer.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACRoleGroup
    .EXAMPLE
        Get-ExchangeRBACRoleGroup -ExportToCsv -Path 'C:\temp\role-groups.csv'
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $roleGroups = @(Get-RBACRoleGroups)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $roleGroups -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-RoleGroups'
    }

    return $roleGroups
}
