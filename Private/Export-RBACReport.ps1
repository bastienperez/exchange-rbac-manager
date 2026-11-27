# Neutralise a cell that a spreadsheet would read as a formula: a string value
# starting with = + - @ tab or CR is prefixed with a single quote. RBAC names,
# descriptions and recipient filters are tenant-controlled, so they are untrusted.
function ConvertTo-RBACSafeCell {
    param($Value)
    if ($null -eq $Value) { return $Value }
    # Stringify first (arrays joined), so a formula-looking value never slips
    # through as a non-string or inside a collection.
    if (($Value -is [System.Collections.IEnumerable]) -and ($Value -isnot [string])) {
        $text = (@($Value) | ForEach-Object { "$_" }) -join '; '
    }
    else {
        $text = "$Value"
    }
    if ($text.Length -eq 0) { return $text }
    # Test the first non-whitespace character against the formula triggers.
    $trimmed = $text.TrimStart()
    if ($trimmed.Length -gt 0) {
        $first = $trimmed[0]
        if (($first -eq '=') -or ($first -eq '+') -or ($first -eq '-') -or ($first -eq '@') -or ($first -eq '|') -or ($first -eq '%') -or ($first -eq "`t") -or ($first -eq "`r") -or ($first -eq "`n")) {
            return "'$text"
        }
    }
    return $text
}

function Export-RBACReport {
    <#
    .SYNOPSIS
        Write a set of RBAC objects to a CSV or Excel file.
    .DESCRIPTION
        Shared export helper for the public CLI functions. CSV uses the same pattern as
        the GUI (Export-Csv -NoTypeInformation -Encoding UTF8, excluding internal _raw).
        Excel uses the ImportExcel module when it is available; when it is not, it warns
        and falls back to a CSV file with the same base name.

        When no Path is supplied, a timestamped file is created in the current location
        using the given DefaultBaseName.
    .PARAMETER Data
        The objects to export.
    .PARAMETER Format
        'Csv' or 'Excel'.
    .PARAMETER Path
        Target file path. Optional; a timestamped default is used when omitted.
    .PARAMETER DefaultBaseName
        Base file name used to build the default path and the Excel worksheet name.
    .EXAMPLE
        Export-RBACReport -Data $rows -Format 'Csv' -DefaultBaseName 'ExchangeRBAC-RoleGroups'
    #>
    [CmdletBinding()]
    param(
        [Parameter()]                   [AllowNull()] $Data,
        [Parameter(Mandatory = $true)]  [ValidateSet('Csv', 'Excel')] [string]$Format,
        [Parameter()]                   [string]$Path,
        [Parameter(Mandatory = $true)]  [string]$DefaultBaseName
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        $extension = if ($Format -eq 'Excel') { 'xlsx' } else { 'csv' }
        $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $fileName = "$DefaultBaseName-$timestamp.$extension"
        $Path = Join-Path -Path (Get-Location).Path -ChildPath $fileName
    }

    $rows = @($Data) | Where-Object { $null -ne $_ } | Select-Object -Property * -ExcludeProperty '_raw'
    # Sanitise every cell against spreadsheet formula injection before writing.
    [System.Collections.Generic.List[PSCustomObject]]$safeRows = @()
    foreach ($row in $rows) {
        $ordered = [ordered]@{}
        foreach ($property in $row.PSObject.Properties) {
            $ordered[$property.Name] = ConvertTo-RBACSafeCell -Value $property.Value
        }
        $safeRows.Add([PSCustomObject]$ordered)
    }

    if ($Format -eq 'Excel') {
        if (Get-Command -Name 'Export-Excel' -ErrorAction SilentlyContinue) {
            try {
                $worksheetName = $DefaultBaseName
                if ($worksheetName.Length -gt 31) { $worksheetName = $worksheetName.Substring(0, 31) }
                $excelParams = @{
                    Path          = $Path
                    WorksheetName = $worksheetName
                    AutoSize      = $true
                    FreezeTopRow  = $true
                    BoldTopRow    = $true
                    ClearSheet    = $true
                }
                $safeRows | Export-Excel @excelParams
            }
            catch {
                throw "Failed to export to Excel '$Path': $($_.Exception.Message)"
            }
        }
        else {
            Write-Host '[!] ImportExcel module not found - exporting to CSV instead. Install it with: Install-Module ImportExcel -Scope CurrentUser' -ForegroundColor Yellow
            $Path = [System.IO.Path]::ChangeExtension($Path, 'csv')
            $csvParams = @{
                Path              = $Path
                NoTypeInformation = $true
                Encoding          = 'UTF8'
            }
            $safeRows | Export-Csv @csvParams
        }
    }
    else {
        try {
            $csvParams = @{
                Path              = $Path
                NoTypeInformation = $true
                Encoding          = 'UTF8'
            }
            $safeRows | Export-Csv @csvParams
        }
        catch {
            throw "Failed to export to CSV '$Path': $($_.Exception.Message)"
        }
    }

    Write-Host "[OK] Exported to $Path" -ForegroundColor Green
    return $Path
}
