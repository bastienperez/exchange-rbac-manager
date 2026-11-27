function Get-ExchangeRBACRoleAssignment {
    <#
    .SYNOPSIS
        Get Exchange RBAC role assignments from the CLI.
    .DESCRIPTION
        Returns the Exchange Online management role assignments with their assignee,
        type, enabled state and read/write scopes. CLI equivalent of the GUI's Role
        Assignments section; it calls the module's internal data layer.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACRoleAssignment
    .EXAMPLE
        Get-ExchangeRBACRoleAssignment -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $assignments = @(Get-RBACRoleAssignments)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $assignments -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-RoleAssignments'
    }

    return $assignments
}
