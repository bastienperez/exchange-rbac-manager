function Get-ExchangeRBACApplicationAssignment {
    <#
    .SYNOPSIS
        Get Exchange RBAC role assignments held by applications (service principals).
    .DESCRIPTION
        Collects the role assignments and roles, then keeps the assignments whose
        assignee is a service principal, adding where each applies (Reach / Scope) and
        where its role comes from (RoleOrigin). CLI equivalent of the GUI's Applications
        section; it calls the module's internal data layer.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACApplicationAssignment
    .EXAMPLE
        Get-ExchangeRBACApplicationAssignment -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $assignments = @(Get-RBACRoleAssignments)
    $roles = @(Get-RBACRoles)
    $applications = @(Get-RBACApplicationAssignments -Assignments $assignments -Roles $roles)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $applications -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-ApplicationAssignments'
    }

    return $applications
}
