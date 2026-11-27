function Get-ExchangeRBACCommandRole {
    <#
    .SYNOPSIS
        List the Exchange RBAC roles that grant a given cmdlet.
    .DESCRIPTION
        Returns every management role that grants the specified cmdlet, with its type,
        Origin (Built-in vs Custom) and description. CLI equivalent of the GUI's Command
        Lookup section; it calls the module's internal data layer.
    .PARAMETER Cmdlet
        The cmdlet to look up (for example 'Set-Mailbox' or 'New-MailboxExportRequest').
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACCommandRole -Cmdlet 'Set-Mailbox'
    .EXAMPLE
        Get-ExchangeRBACCommandRole -Cmdlet 'New-MailboxExportRequest' -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Cmdlet,
        [Parameter()]                   [switch]$ExportToCsv,
        [Parameter()]                   [string]$Path
    )

    $roles = @(Get-RBACCommandRoles -Cmdlet $Cmdlet)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $roles -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-CommandRoles'
    }

    return $roles
}
