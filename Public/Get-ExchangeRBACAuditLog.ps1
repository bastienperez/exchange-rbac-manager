function Get-ExchangeRBACAuditLog {
    <#
    .SYNOPSIS
        Query the Exchange admin audit log from the CLI.
    .DESCRIPTION
        Returns the admin audit log entries for the last N days, flattened to one row
        per entry (timestamp, caller, cmdlet, modified object, parameters, outcome). CLI
        equivalent of the GUI's Audit Log section; it calls the module's internal data
        layer.
    .PARAMETER Days
        Number of days back to query. Default is 7.
    .PARAMETER ExportToCsv
        Also write the result to a CSV file.
    .PARAMETER Path
        Target CSV path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Get-ExchangeRBACAuditLog
    .EXAMPLE
        Get-ExchangeRBACAuditLog -Days 30 -ExportToCsv
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Days = 7,
        [Parameter()] [switch]$ExportToCsv,
        [Parameter()] [string]$Path
    )

    $entries = @(Get-RBACAuditLog -Days $Days)

    if ($ExportToCsv) {
        $null = Export-RBACReport -Data $entries -Format 'Csv' -Path $Path -DefaultBaseName 'ExchangeRBAC-AuditLog'
    }

    return $entries
}
