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

Describe 'Bootstrap code' {
    BeforeEach {
        $script:Server = @{ Token = 'the-session-token' }
        $script:Code = New-RBACWebBootstrapCode -Server $script:Server
    }
    It 'swaps a valid code for the token once' {
        $r = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code
        $r.Status | Should -Be 200
        $r.Body.token | Should -Be 'the-session-token'
    }
    It 'refuses a reused code with 401' {
        $null = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code
        $r = Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code
        $r.Status | Should -Be 401
        $r.Body.ContainsKey('token') | Should -BeFalse
    }
    It 'refuses an expired code with 401' {
        $script:Server.BootExpires = [DateTime]::UtcNow.AddSeconds(-1)
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code).Status | Should -Be 401
        $script:Server.BootCode | Should -BeNullOrEmpty
    }
    It 'refuses a wrong code with 401' {
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code 'wrong').Status | Should -Be 401
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code '').Status | Should -Be 401
    }
    It 'expires after 60 seconds by default' {
        ($script:Server.BootExpires - [DateTime]::UtcNow).TotalSeconds | Should -BeGreaterThan 55
        ($script:Server.BootExpires - [DateTime]::UtcNow).TotalSeconds | Should -BeLessOrEqual 60
    }
    It 'invalidates the previous code when a new one is issued' {
        $null = New-RBACWebBootstrapCode -Server $script:Server
        (Invoke-RBACWebSessionExchange -Server $script:Server -Code $script:Code).Status | Should -Be 401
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
