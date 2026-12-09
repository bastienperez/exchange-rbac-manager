function Invoke-ExchangeRBACManager {
    <#
    .SYNOPSIS
        Launches the Exchange RBAC Manager interface: the desktop window (WPF) or the
        local web UI in the default browser.
    .DESCRIPTION
        Browse and manage Exchange Online RBAC objects: role groups, roles, role
        assignments, application assignments, management scopes, user rights, command
        lookup, the session cmdlets, the RBAC Visualizer, drift against the built-in
        reference and the admin audit log.

        Every change (create, edit, copy, delete) is shown first as the exact Exchange
        Online cmdlet, and runs only after you confirm it.

        Which interface opens:
        - -Web: the web UI, served on http://127.0.0.1 with a random port. Needs
          PowerShell 7.2 or later. Works on Windows, macOS and Linux.
        - No switch: the WPF window on Windows (Windows PowerShell 5.1 or PowerShell 7),
          the web UI on macOS and Linux.

        The web UI listens on 127.0.0.1 only. Each start creates a new session secret.
        Press Ctrl+C in the console, or Quit in the page, to stop it. The Exchange
        Online session is disconnected when it stops.
    .PARAMETER Web
        Open the local web UI instead of the WPF window.
    .PARAMETER Demo
        Web UI with fictitious contoso.com data. No tenant is contacted and writes do
        nothing. Implies -Web.
    .PARAMETER NoBrowser
        Web UI only: do not open the browser. Press L in the console to open it later.
    .EXAMPLE
        Invoke-ExchangeRBACManager
    .EXAMPLE
        Invoke-ExchangeRBACManager -Web
    .EXAMPLE
        Invoke-ExchangeRBACManager -Demo
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [switch]$Web,
        [Parameter()] [switch]$Demo,
        [Parameter()] [switch]$NoBrowser
    )

    $onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    $useWeb = $Web -or $Demo -or $NoBrowser -or (-not $onWindows)

    if ($useWeb) {
        if ($PSVersionTable.PSVersion -lt [version]'7.2') {
            Write-Error -Message ("The web UI needs PowerShell 7.2 or later. This is PowerShell $($PSVersionTable.PSVersion). " +
                'Install PowerShell 7 from https://aka.ms/powershell, then run pwsh and Invoke-ExchangeRBACManager -Web. ' +
                'On Windows PowerShell 5.1, run Invoke-ExchangeRBACManager without -Web to open the desktop window.')
            return
        }
        if (-not $Demo -and -not (Get-Command -Name Connect-ExchangeOnline -ErrorAction SilentlyContinue)) {
            try {
                Import-Module -Name 'ExchangeOnlineManagement' -ErrorAction Stop
            }
            catch {
                Write-Error 'ExchangeOnlineManagement module is not available. Install it with: Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser'
                return
            }
        }
        if (-not $onWindows -and -not $Demo) {
            Write-Host '[i] macOS or Linux: sign-in opens in the browser. If it does not finish, tick "Device code sign-in" in the page and connect again.' -ForegroundColor Cyan
        }
        Start-RBACWebServer -Demo:$Demo -NoBrowser:$NoBrowser
        return
    }

    $modVer = Get-RBACModuleVersion
    $verStr = if ($modVer) { "v$($modVer.ToString())" } else { '' }

    $splash = Show-RBACSplash -InitialMessage 'Initializing…' -Version $verStr
    try {
        # ExchangeOnlineManagement is declared in RequiredModules (ExchangeRBACManager.psd1)
        # so PowerShell auto-imports it when this module loads. We only need a lazy fallback
        # if the command surface is missing - Get-Module -ListAvailable is slow (scans every
        # PSModulePath) and Import-Module -Force triggers a needless reload, so skip them.
        if (-not (Get-Command -Name Connect-ExchangeOnline -ErrorAction SilentlyContinue)) {
            $splash.Update('Loading ExchangeOnlineManagement…')
            try {
                Import-Module -Name 'ExchangeOnlineManagement' -ErrorAction Stop
            }
            catch {
                $splash.Close()
                Write-Error "ExchangeOnlineManagement module is not available. Install it with: Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser"
                return
            }
        }

        $splash.Update('Building interface…')
        Invoke-ExchangeGUI -Splash $splash
    }
    finally {
        if ($splash) { $splash.Close() }
    }
}
