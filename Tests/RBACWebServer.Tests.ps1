#Requires -Version 7.2
# Unit tests for the web server security layer. No network, no Exchange.

BeforeAll {
    $root = Split-Path -Path $PSScriptRoot -Parent
    . (Join-Path $root 'Private/Start-RBACWebServer.ps1')
    $script:WebRoot = Join-Path $root 'Web'
    $script:Hosts = @('127.0.0.1:50000')
    $script:Token = New-RBACWebToken
    function Test-Req {
        param($Method = 'GET', $Path = '/api/ping', $HostHeader = '127.0.0.1:50000', $Origin = '', $Token = $script:Token, $ContentType = '')
        Test-RBACWebRequest -Method $Method -Path $Path -HostHeader $HostHeader -Origin $Origin -Token $Token `
            -ContentType $ContentType -AllowedHosts $script:Hosts -ExpectedToken $script:Token
    }
}

Describe 'Token' {
    It 'is 43 URL-safe characters (32 bytes)' {
        $t = New-RBACWebToken
        $t.Length | Should -Be 43
        $t | Should -Match '^[A-Za-z0-9_-]+$'
        (New-RBACWebToken) | Should -Not -Be $t
    }
    It 'compares exactly' {
        Test-RBACWebToken -Expected 'abc' -Presented 'abc' | Should -BeTrue
        Test-RBACWebToken -Expected 'abc' -Presented 'abd' | Should -BeFalse
        Test-RBACWebToken -Expected 'abc' -Presented 'ab' | Should -BeFalse
        Test-RBACWebToken -Expected 'abc' -Presented '' | Should -BeFalse
    }
}

Describe 'Request checks' {
    It 'accepts a GET with the token' { (Test-Req).Allowed | Should -BeTrue }
    It 'rejects an API call without token with 401' { (Test-Req -Token '').Status | Should -Be 401 }
    It 'rejects an API call with a wrong token with 401' { (Test-Req -Token 'nope').Status | Should -Be 401 }
    It 'rejects a foreign Host with 403 (DNS rebinding)' { (Test-Req -HostHeader 'evil.example:50000').Status | Should -Be 403 }
    It 'rejects localhost when only 127.0.0.1 is bound' { (Test-Req -HostHeader 'localhost:50000').Status | Should -Be 403 }
    It 'rejects a missing Host with 403' { (Test-Req -HostHeader '').Status | Should -Be 403 }
    It 'rejects a write without Origin with 403' { (Test-Req -Method POST -ContentType 'application/json').Status | Should -Be 403 }
    It 'rejects a write from a foreign Origin with 403' {
        (Test-Req -Method DELETE -Origin 'http://evil.example').Status | Should -Be 403
    }
    It 'rejects a foreign Origin even on GET' { (Test-Req -Origin 'http://evil.example').Status | Should -Be 403 }
    It 'accepts a write from the server Origin' {
        (Test-Req -Method POST -Origin 'http://127.0.0.1:50000' -ContentType 'application/json').Allowed | Should -BeTrue
    }
    It 'rejects a POST body that is not JSON with 400' {
        (Test-Req -Method POST -Origin 'http://127.0.0.1:50000' -ContentType 'text/plain').Status | Should -Be 400
    }
    It 'serves static files without token' { (Test-Req -Path '/app.js' -Token '').Allowed | Should -BeTrue }
    It 'refuses non-GET on static paths' { (Test-Req -Method POST -Path '/index.html' -Origin 'http://127.0.0.1:50000').Status | Should -Be 405 }
    It 'lets POST /api/session through without token but still checks Origin' {
        (Test-Req -Method POST -Path '/api/session' -Token '' -Origin 'http://127.0.0.1:50000' -ContentType 'application/json').Allowed | Should -BeTrue
        (Test-Req -Method POST -Path '/api/session' -Token '' -ContentType 'application/json').Status | Should -Be 403
        (Test-Req -Method GET -Path '/api/session' -Token '').Status | Should -Be 401
    }
}

Describe 'Static path resolution' {
    It 'maps / to index.html' { Resolve-RBACWebStaticPath -Root $script:WebRoot -RequestPath '/' | Should -Match 'index\.html$' }
    It 'refuses <p>' -ForEach @(
        @{ p = '/../ExchangeRBACManager.psd1' }, @{ p = '/%2e%2e/ExchangeRBACManager.psd1' },
        @{ p = '/..%2fExchangeRBACManager.psd1' }, @{ p = '/..%5cExchangeRBACManager.psd1' },
        @{ p = '/components/../../ExchangeRBACManager.psd1' }, @{ p = '/.git/config' },
        @{ p = '/index.html%00.js' }, @{ p = '/C:/Windows/win.ini' }, @{ p = '//etc/passwd' },
        @{ p = '/missing.js' }
    ) { Resolve-RBACWebStaticPath -Root $script:WebRoot -RequestPath $p | Should -BeNullOrEmpty }
    It 'refuses unknown extensions' {
        $tmp = Join-Path $script:WebRoot 'zz-test.ps1'
        Set-Content -LiteralPath $tmp -Value 'x'
        try { Resolve-RBACWebStaticPath -Root $script:WebRoot -RequestPath '/zz-test.ps1' | Should -BeNullOrEmpty }
        finally { Remove-Item -LiteralPath $tmp }
    }
    It 'returns content types' {
        Get-RBACWebContentType -Path 'a.js' | Should -Match 'javascript'
        Get-RBACWebContentType -Path 'a.css' | Should -Match 'text/css'
        Get-RBACWebContentType -Path 'a.exe' | Should -BeNullOrEmpty
    }
}

Describe 'Bootstrap code and session exchange' {
    BeforeEach {
        $script:Server = @{ Token = $null }
        $script:Code = New-RBACWebBootstrapCode -Server $script:Server
        $script:Binder = New-RBACWebBinder -Server $script:Server -Code $script:Code
    }
    It 'has no token before the exchange' {
        $script:Server.Token | Should -BeNullOrEmpty
        (Test-RBACWebRequest -Method GET -Path '/api/ping' -HostHeader '127.0.0.1:50000' -AllowedHosts @('127.0.0.1:50000') -ExpectedToken $script:Server.Token -Token '').Status | Should -Be 401
    }
    It 'mints the token at the exchange' {
        $r = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder
        $r.Status | Should -Be 200
        $r.Body.token | Should -Match '^[A-Za-z0-9_-]{43}$'
        $script:Server.Token | Should -Be $r.Body.token
        $script:Server.BootCode | Should -BeNullOrEmpty
        $script:Server.Binder | Should -BeNullOrEmpty
    }
    It 'refuses a reused code with 401 and a console warning' {
        $null = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder
        $first = $script:Server.Token
        $r = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder -WarningVariable w -WarningAction SilentlyContinue
        $r.Status | Should -Be 401
        $r.Body.ContainsKey('token') | Should -BeFalse
        "$w" | Should -Match 'Refused'
        $script:Server.Token | Should -Be $first
    }
    It 'refuses any attempt after a success, even with other values' {
        $null = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder
        $r = Invoke-RBACWebSessionExchange -Server $script:Server -Code 'other' -Binder 'other' -WarningVariable w -WarningAction SilentlyContinue
        $r.Status | Should -Be 401
        "$w" | Should -Match 'already used'
    }
    It 'refuses an expired code with 401' {
        $script:Server.BootExpires = [DateTime]::UtcNow.AddSeconds(-1)
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder -WarningAction SilentlyContinue).Status | Should -Be 401
        $script:Server.BootCode | Should -BeNullOrEmpty
        $script:Server.Token | Should -BeNullOrEmpty
    }
    It 'refuses a wrong code with 401' {
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code 'wrong' -Binder $script:Binder -WarningAction SilentlyContinue).Status | Should -Be 401
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code '' -Binder $script:Binder -WarningAction SilentlyContinue).Status | Should -Be 401
        $script:Server.Token | Should -BeNullOrEmpty
    }
    It 'refuses a valid code without the binder cookie (code read from ps, page not loaded)' {
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder '' -WarningAction SilentlyContinue).Status | Should -Be 401
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder 'forged' -WarningAction SilentlyContinue).Status | Should -Be 401
        $script:Server.Token | Should -BeNullOrEmpty
    }
    It 'issues the binder only once, and only for the valid code' {
        New-RBACWebBinder -Server $script:Server -Code $script:Code | Should -BeNullOrEmpty
        $s2 = @{ Token = $null }
        $c2 = New-RBACWebBootstrapCode -Server $s2
        New-RBACWebBinder -Server $s2 -Code 'wrong' | Should -BeNullOrEmpty
        New-RBACWebBinder -Server $s2 -Code $c2 | Should -Not -BeNullOrEmpty
    }
    It 'issues no binder for an expired code' {
        $s2 = @{ Token = $null }
        $c2 = New-RBACWebBootstrapCode -Server $s2
        $s2.BootExpires = [DateTime]::UtcNow.AddSeconds(-1)
        New-RBACWebBinder -Server $s2 -Code $c2 | Should -BeNullOrEmpty
    }
    It 'expires after 60 seconds by default' {
        ($script:Server.BootExpires - [DateTime]::UtcNow).TotalSeconds | Should -BeGreaterThan 55
        ($script:Server.BootExpires - [DateTime]::UtcNow).TotalSeconds | Should -BeLessOrEqual 60
    }
    It 'invalidates the previous code and binder when a new code is issued' {
        $null = New-RBACWebBootstrapCode -Server $script:Server
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code -Binder $script:Binder -WarningAction SilentlyContinue).Status | Should -Be 401
    }
    It 'reads the binder from a Cookie header' {
        Get-RBACWebCookie -Header 'a=1; rbac_binder=xyz; b=2' -Name 'rbac_binder' | Should -Be 'xyz'
        Get-RBACWebCookie -Header '' -Name 'rbac_binder' | Should -Be ''
        Get-RBACWebCookie -Header 'rbac_binderx=1' -Name 'rbac_binder' | Should -Be ''
    }
}

Describe 'Body reader caps' {
    BeforeAll {
        function New-FakeRequest {
            param([string]$Text = '', [long]$ContentLength = -2, [string]$TransferEncoding = '')
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
            $headers = [System.Collections.Specialized.NameValueCollection]::new()
            if ($TransferEncoding) { $headers.Add('Transfer-Encoding', $TransferEncoding) }
            [pscustomobject]@{
                HasEntityBody  = ($bytes.Length -gt 0 -or $TransferEncoding)
                ContentLength64 = if ($ContentLength -eq -2) { [long]$bytes.Length } else { $ContentLength }
                Headers        = $headers
                InputStream    = [System.IO.MemoryStream]::new($bytes)
            }
        }
        function Get-ReadStatus { param($Request, $Max)
            try { $null = Read-RBACWebBody -Request $Request -MaxBytes $Max; return 200 }
            catch { return [int]$_.Exception.Data['RBACWebStatus'] }
        }
    }
    It 'parses a small JSON body' {
        (Read-RBACWebBody -Request (New-FakeRequest -Text '{"code":"abc"}') -MaxBytes 1KB)['code'] | Should -Be 'abc'
    }
    It 'returns an empty hashtable without body' {
        (Read-RBACWebBody -Request (New-FakeRequest) -MaxBytes 1KB).Count | Should -Be 0
    }
    It 'refuses chunked bodies with 411' { Get-ReadStatus (New-FakeRequest -Text '{}' -TransferEncoding 'chunked') 1KB | Should -Be 411 }
    It 'refuses a missing Content-Length with 411' { Get-ReadStatus (New-FakeRequest -Text '{}' -ContentLength -1) 1KB | Should -Be 411 }
    It 'refuses a declared length above the cap with 413 before reading' {
        $req = New-FakeRequest -Text ('{"a":"' + ('x' * 2000) + '"}')
        Get-ReadStatus $req 1KB | Should -Be 413
        $req.InputStream.Position | Should -Be 0
    }
    It 'aborts while reading when the stream is larger than the cap, whatever the header says' {
        $req = New-FakeRequest -Text ('{"a":"' + ('x' * 50000) + '"}') -ContentLength 10
        Get-ReadStatus $req 1KB | Should -Be 413
        $req.InputStream.Position | Should -BeLessOrEqual 1025
    }
    It 'accepts exactly the cap' {
        $text = '{"a":"' + ('x' * (1024 - 8)) + '"}'
        [System.Text.Encoding]::UTF8.GetByteCount($text) | Should -Be 1024
        Get-ReadStatus (New-FakeRequest -Text $text) 1KB | Should -Be 200
    }
    It 'refuses invalid JSON with 400' { Get-ReadStatus (New-FakeRequest -Text '{nope') 1KB | Should -Be 400 }
    It 'applies the 1 MB cap on other routes while reading' {
        $req = New-FakeRequest -Text ('x' * (1MB + 10)) -ContentLength 5
        Get-ReadStatus $req 1MB | Should -Be 413
    }
}

Describe 'Security headers' {
    It 'sends a strict CSP and nosniff' {
        $h = Get-RBACWebSecurityHeaders
        $h['Content-Security-Policy'] | Should -Match "default-src 'self'"
        $h['Content-Security-Policy'] | Should -Not -Match 'unsafe-inline|unsafe-eval|https?:'
        $h['X-Content-Type-Options'] | Should -Be 'nosniff'
    }
}
