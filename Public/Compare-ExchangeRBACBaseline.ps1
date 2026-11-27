function Compare-ExchangeRBACBaseline {
    <#
    .SYNOPSIS
        Compare the current Exchange RBAC state against a baseline JSON (drift report).
    .DESCRIPTION
        Reads a baseline file produced by Export-ExchangeRBACBaseline, collects the
        current RBAC state through the same collection code path, and returns one object
        per difference with the properties Category, Name, Change (Added | Modified |
        Removed), Property, Baseline and Current.

        Whole-object add/remove is reported under RoleGroups / Roles / Assignments /
        Scopes. Element-level deltas (role group Members, role RoleEntries/cmdlets) are
        reported for objects present in both snapshots.
    .PARAMETER BaselinePath
        Path of the baseline JSON file to read.
    .PARAMETER Category
        Restrict the comparison to one or more categories: RoleGroups, Roles,
        RoleEntries, Assignments, Members, Scopes. Default is all categories.
    .PARAMETER ExportToExcel
        Also write the differences to an Excel file (requires the ImportExcel module;
        falls back to CSV when it is not installed).
    .PARAMETER Path
        Target export path. When omitted, a timestamped file is created in the current
        location.
    .EXAMPLE
        Compare-ExchangeRBACBaseline -BaselinePath 'C:\RBAC\baseline.json'
    .EXAMPLE
        Compare-ExchangeRBACBaseline -BaselinePath 'C:\RBAC\baseline.json' -Category RoleGroups,Members
    .EXAMPLE
        Compare-ExchangeRBACBaseline -BaselinePath 'C:\RBAC\baseline.json' -ExportToExcel
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$BaselinePath,
        [Parameter()]
        [ValidateSet('RoleGroups', 'Roles', 'RoleEntries', 'Assignments', 'Members', 'Scopes')]
        [string[]]$Category,
        [Parameter()]                   [switch]$ExportToExcel,
        [Parameter()]                   [string]$Path
    )

    if (-not (Test-Path -Path $BaselinePath)) {
        throw "Baseline file not found: $BaselinePath"
    }

    try {
        $baseline = Get-Content -Path $BaselinePath -Raw | ConvertFrom-Json
    }
    catch {
        throw "Failed to read baseline JSON '$BaselinePath': $($_.Exception.Message)"
    }

    if ((-not $Category) -or (@($Category).Count -eq 0)) {
        $Category = @('RoleGroups', 'Roles', 'RoleEntries', 'Assignments', 'Members', 'Scopes')
    }

    Write-Host '[i] Collecting current RBAC state...' -ForegroundColor Cyan
    $current = Get-RBACBaselineState

    $differences = @(Compare-RBACState -Baseline $baseline -Current $current -Category $Category)

    $diffCount = if ($differences) { $differences.Count } else { 0 }

    if ($ExportToExcel) {
        if ($diffCount -gt 0) {
            $null = Export-RBACReport -Data $differences -Format 'Excel' -Path $Path -DefaultBaseName 'ExchangeRBAC-Drift'
        }
        else {
            Write-Host '[i] No differences found - nothing to export.' -ForegroundColor Yellow
        }
    }

    if ($diffCount -eq 0) {
        Write-Host '[OK] No RBAC drift detected against the baseline.' -ForegroundColor Green
    }
    else {
        Write-Host "[!] $diffCount difference(s) found against the baseline." -ForegroundColor Yellow
    }

    return $differences
}
