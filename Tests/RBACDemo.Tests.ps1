#Requires -Version 7.2
# Demo mode and end-to-end HTTP tests. No tenant: the fake tmpEXO_demo session
# answers every Exchange cmdlet with contoso.com data.

BeforeAll {
    $script:Root = Split-Path -Path $PSScriptRoot -Parent
    Get-ChildItem -Path (Join-Path $script:Root 'Private/*.ps1'), (Join-Path $script:Root 'Public/*.ps1') | ForEach-Object { . $_.FullName }
}

Describe 'Demo data' {
    BeforeAll {
        Enable-RBACDemoMode -ModuleRoot $script:Root 6>$null
        $script:Server = @{ Running = $true; Demo = $true; Cache = @{}; Token = 't' }
        function Invoke-Route { param($Method, $Path, $Query = @{}, $Body = @{}) Invoke-RBACWebRouteHandler -Method $Method -Path $Path -Query $Query -Body $Body -Server $script:Server }
    }
    AfterAll { Disable-RBACDemoMode }

    It 'reports a demo connection on contoso' {
        $c = (Invoke-Route GET '/api/connection').Body
        $c.connected | Should -BeTrue
        $c.tenant | Should -Be 'contoso.onmicrosoft.com'
    }
    It 'answers every read route with rows' -ForEach @(
        @{ P = '/api/rolegroups' }, @{ P = '/api/roles' }, @{ P = '/api/assignments' }, @{ P = '/api/applications' },
        @{ P = '/api/scopes' }, @{ P = '/api/session-cmdlets' }, @{ P = '/api/baseline/compare' },
        @{ P = '/api/audit'; Q = @{ days = '90' } }, @{ P = '/api/users/rights'; Q = @{ user = 'isaiah.langer@contoso.com' } },
        @{ P = '/api/commands/roles'; Q = @{ cmdlet = 'Set-Mailbox' } }, @{ P = '/api/roles/entries'; Q = @{ name = 'Mail Recipients' } },
        @{ P = '/api/related'; Q = @{ kind = 'Scope'; name = 'Sales recipients' } }
    ) {
        $q = if ($Q) { $Q } else { @{} }
        $r = Invoke-Route GET $P $q
        $r.Status | Should -Be 200
        @($r.Body).Count | Should -BeGreaterThan 0
    }
    It 'previews scope members and draws the three visualizer subjects' {
        (Invoke-Route GET '/api/scopes/members' @{ name = 'Sales recipients' }).Body.Recipients.Count | Should -Be 8
        foreach ($v in @(@{ kind = 'Assignment'; name = 'Contoso Mail Recipients Limited-Contoso Sales Helpdesk' }, @{ kind = 'User'; name = 'isaiah.langer@contoso.com' }, @{ kind = 'Role'; name = 'Contoso Calendar Viewer' })) {
            $m = (Invoke-Route GET '/api/visualizer' $v).Body
            $m.nodes.Count | Should -BeGreaterThan 1
        }
    }
    It 'uses contoso.com placeholders only' {
        $json = (Get-Content -LiteralPath (Join-Path $script:Root 'Data/DemoData.json') -Raw)
        $domains = [regex]::Matches($json, '@([A-Za-z0-9.-]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $domains | Should -Be @('contoso.com')
    }
    It 'previews and runs a write without changing the data' {
        $before = @((Invoke-Route GET '/api/scopes').Body).Count
        $r = Invoke-Route POST '/api/scopes' -Body @{ name = 'New'; recipientRestrictionFilter = "Department -eq 'IT'"; dryRun = $false }
        $r.Status | Should -Be 200
        $r.Body.executed | Should -BeTrue
        @((Invoke-Route GET '/api/scopes').Body).Count | Should -Be $before
    }
    It 'refuses to delete a built-in role group' {
        (Invoke-Route DELETE '/api/rolegroups' @{ name = 'Organization Management'; dryRun = 'true' }).Status | Should -Be 409
    }
}

Describe 'Entry point' {
    BeforeEach {
        Mock Start-RBACWebServer { "web demo=$Demo nobrowser=$NoBrowser" }
        Mock Invoke-ExchangeGUI { 'wpf' }
        Mock Show-RBACSplash { [pscustomobject]@{} | Add-Member -MemberType ScriptMethod -Name Update -Value { } -PassThru | Add-Member -MemberType ScriptMethod -Name Close -Value { } -PassThru }
    }
    It 'opens the demo web UI with -Demo' {
        Invoke-ExchangeRBACManager -Demo | Should -Be 'web demo=True nobrowser=False'
    }
    It 'passes -NoBrowser' {
        Invoke-ExchangeRBACManager -Demo -NoBrowser | Should -Be 'web demo=True nobrowser=True'
    }
    It 'defaults to the web UI outside Windows' -Skip:($IsWindows) {
        Mock Get-Command { $true } -ParameterFilter { $Name -eq 'Connect-ExchangeOnline' }
        Invoke-ExchangeRBACManager | Should -Be 'web demo=False nobrowser=False'
    }
    It 'defaults to the WPF window on Windows' -Skip:(-not $IsWindows) {
        Mock Get-Command { $true } -ParameterFilter { $Name -eq 'Connect-ExchangeOnline' }
        Invoke-ExchangeRBACManager | Should -Be 'wpf'
    }
}

Describe 'Live server over HTTP' {
    BeforeAll {
        $script:Info = Join-Path ([System.IO.Path]::GetTempPath()) "rbac-pester-$PID.json"
        Remove-Item -LiteralPath $script:Info -ErrorAction SilentlyContinue
        $launcher = "Get-ChildItem '$script:Root/Private/*.ps1','$script:Root/Public/*.ps1' | ForEach-Object { . `$_.FullName }; Start-RBACWebServer -NoBrowser -Demo -InfoFile '$script:Info'"
        $script:Proc = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-Command', $launcher -PassThru -RedirectStandardOutput (Join-Path ([System.IO.Path]::GetTempPath()) "rbac-pester-$PID.out")
        for ($i = 0; $i -lt 120 -and -not (Test-Path -LiteralPath $script:Info); $i++) { Start-Sleep -Milliseconds 250 }
        Start-Sleep -Milliseconds 300
        $info = Get-Content -LiteralPath $script:Info -Raw | ConvertFrom-Json
        $script:Base = "http://127.0.0.1:$($info.port)"
        $script:Code = $info.code
        $script:Cookies = [System.Net.CookieContainer]::new()
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.CookieContainer = $script:Cookies
        $handler.UseCookies = $true
        $script:Http = [System.Net.Http.HttpClient]::new($handler)

        function Send-Req {
            param($Method = 'GET', $Path, $Body, $Headers = @{}, $HostHeader)
            $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), "$script:Base$Path")
            foreach ($k in $Headers.Keys) { $null = $req.Headers.TryAddWithoutValidation($k, $Headers[$k]) }
            if ($HostHeader) { $req.Headers.Host = $HostHeader }
            if ($null -ne $Body) { $req.Content = [System.Net.Http.StringContent]::new($Body, [System.Text.Encoding]::UTF8, 'application/json') }
            $res = $script:Http.SendAsync($req).GetAwaiter().GetResult()
            [pscustomobject]@{ Status = [int]$res.StatusCode; Text = $res.Content.ReadAsStringAsync().GetAwaiter().GetResult(); Headers = $res.Headers; ContentHeaders = $res.Content.Headers }
        }
        $script:Origin = @{ Origin = $script:Base }
    }
    AfterAll {
        if ($script:Token) { try { $null = Send-Req POST '/api/shutdown' '{}' (@{ Origin = $script:Base; 'X-RBAC-Token' = $script:Token }) } catch { } }
        Start-Sleep -Milliseconds 500
        if ($script:Proc -and -not $script:Proc.HasExited) { Stop-Process -Id $script:Proc.Id -Force }
        Remove-Item -LiteralPath $script:Info -ErrorAction SilentlyContinue
    }

    It 'refuses the API before any session (no token exists)' {
        (Send-Req GET '/api/ping').Status | Should -Be 401
    }
    It 'refuses the exchange without the page cookie' {
        (Send-Req POST '/api/session' "{`"code`":`"$script:Code`"}" $script:Origin).Status | Should -Be 401
    }
    It 'serves the page with strict headers and sets the binder cookie' {
        $r = Send-Req GET "/?code=$script:Code"
        $r.Status | Should -Be 200
        ($r.Headers.GetValues('Content-Security-Policy') -join '') | Should -Match "default-src 'self'"
        ($r.Headers.GetValues('X-Content-Type-Options') -join '') | Should -Be 'nosniff'
        "$($r.ContentHeaders.ContentType)" | Should -Match 'text/html'
        $script:Cookies.GetCookies([uri]$script:Base).Count | Should -Be 0 -Because 'the cookie path is /api/session only'
        $script:Cookies.GetCookies([uri]"$script:Base/api/session")['rbac_binder'] | Should -Not -BeNullOrEmpty
    }
    It 'swaps the code for a token once' {
        $r = Send-Req POST '/api/session' "{`"code`":`"$script:Code`"}" $script:Origin
        $r.Status | Should -Be 200
        $script:Token = ($r.Text | ConvertFrom-Json).token
        $script:Token | Should -Match '^[A-Za-z0-9_-]{43}$'
        (Send-Req POST '/api/session' "{`"code`":`"$script:Code`"}" $script:Origin).Status | Should -Be 401
    }
    It 'answers JSON with no-store on the API' {
        $r = Send-Req GET '/api/rolegroups' $null @{ 'X-RBAC-Token' = $script:Token }
        $r.Status | Should -Be 200
        "$($r.ContentHeaders.ContentType)" | Should -Match 'application/json'
        ($r.Headers.CacheControl.ToString()) | Should -Match 'no-store'
        @($r.Text | ConvertFrom-Json).Count | Should -BeGreaterThan 10
    }
    It 'rejects a wrong token, a foreign Origin and a write without Origin' {
        (Send-Req GET '/api/rolegroups' $null @{ 'X-RBAC-Token' = 'wrong' }).Status | Should -Be 401
        (Send-Req POST '/api/scopes' '{}' @{ 'X-RBAC-Token' = $script:Token; Origin = 'http://evil.example' }).Status | Should -Be 403
        (Send-Req POST '/api/scopes' '{}' @{ 'X-RBAC-Token' = $script:Token }).Status | Should -Be 403
    }
    It 'returns the error envelope' {
        $r = Send-Req GET '/api/roles/entries' $null @{ 'X-RBAC-Token' = $script:Token }
        $r.Status | Should -Be 400
        ($r.Text | ConvertFrom-Json).error.message | Should -Match 'name'
    }
    It 'does not serve files outside Web/' -ForEach @(
        @{ P = '/../ExchangeRBACManager.psd1' }, @{ P = '/%2e%2e/ExchangeRBACManager.psd1' }, @{ P = '/..%2fExchangeRBACManager.psd1' },
        @{ P = '/components/..%2f..%2fData/DemoData.json' }, @{ P = '/.git/config' }
    ) {
        (Send-Req GET $P).Status | Should -BeIn @(400, 404)
    }
    It 'serves modules with a JavaScript content type' {
        "$((Send-Req GET '/app.js').ContentHeaders.ContentType)" | Should -Match 'javascript'
    }
}
