function Get-RBACWebContentType {
    <#
    .SYNOPSIS
        Return the Content-Type for a static file served by the web UI.
    .DESCRIPTION
        Maps a file extension to a MIME type. Unknown extensions return $null so the
        caller refuses to serve them.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    switch ([System.IO.Path]::GetExtension($Path).ToLowerInvariant()) {
        '.html' { return 'text/html; charset=utf-8' }
        '.js'   { return 'text/javascript; charset=utf-8' }
        '.mjs'  { return 'text/javascript; charset=utf-8' }
        '.css'  { return 'text/css; charset=utf-8' }
        '.json' { return 'application/json; charset=utf-8' }
        '.svg'  { return 'image/svg+xml' }
        '.png'  { return 'image/png' }
        '.ico'  { return 'image/x-icon' }
        '.woff2' { return 'font/woff2' }
        default { return $null }
    }
}

function Resolve-RBACWebStaticPath {
    <#
    .SYNOPSIS
        Map a request path to a file under the Web folder, or $null.
    .DESCRIPTION
        Refuses anything that could leave the root: encoded or plain '..', backslashes,
        drive letters, NUL characters, hidden segments. The final full path must stay
        under the root folder. '/' maps to index.html.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Root,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$RequestPath
    )

    $path = $RequestPath
    try { $path = [System.Uri]::UnescapeDataString($path) } catch { return $null }
    if ([string]::IsNullOrEmpty($path) -or $path -eq '/') { $path = '/index.html' }
    if ($path -match '[\\:\x00]') { return $null }
    $segments = @($path.TrimStart('/') -split '/')
    foreach ($segment in $segments) {
        if ($segment -eq '' -or $segment -eq '.' -or $segment -eq '..' -or $segment.StartsWith('.')) { return $null }
    }

    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd([System.IO.Path]::DirectorySeparatorChar)
    $candidate = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine([string[]](@($rootFull) + $segments)))
    $comparison = if ($IsWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    if (-not $candidate.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, $comparison)) { return $null }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $null }
    if (-not (Get-RBACWebContentType -Path $candidate)) { return $null }
    return $candidate
}

function New-RBACWebToken {
    <#
    .SYNOPSIS
        Generate a random session token (32 bytes, URL-safe base64).
    #>
    [CmdletBinding()]
    param()

    $bytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return ([Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_'))
}

function Test-RBACWebToken {
    <#
    .SYNOPSIS
        Compare a presented token with the session token in constant time.
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Expected,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Presented
    )

    # No token exists before the first session exchange: nothing matches.
    if ([string]::IsNullOrEmpty($Expected) -or [string]::IsNullOrEmpty($Presented)) { return $false }
    $a = [System.Text.Encoding]::UTF8.GetBytes($Expected)
    $b = [System.Text.Encoding]::UTF8.GetBytes($Presented)
    if ($a.Length -ne $b.Length) { return $false }
    return [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($a, $b)
}

function Test-RBACWebRequest {
    <#
    .SYNOPSIS
        Decide whether a request may be served.
    .DESCRIPTION
        Pure function used by the request loop and by the tests. Checks, in order:
        - Host header is exactly one of the allowed hosts (blocks DNS rebinding).
        - Origin, when present, is the server origin. It is required on any request
          that writes (POST, PATCH, PUT, DELETE).
        - API requests carry the session token in X-RBAC-Token, except
          POST /api/session which swaps the one-time bootstrap code for it.
        - API requests with a body are application/json (forces a CORS preflight
          from any other origin).
        Returns @{ Allowed; Status; Message }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Method,
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$HostHeader,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Origin,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Token,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$ContentType,
        [Parameter(Mandatory = $true)] [string[]]$AllowedHosts,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$ExpectedToken
    )

    $deny = { param($status, $message) @{ Allowed = $false; Status = $status; Message = $message } }

    if ([string]::IsNullOrEmpty($HostHeader) -or ($AllowedHosts -notcontains $HostHeader.ToLowerInvariant())) {
        return (& $deny 403 'Host not allowed.')
    }

    $writes = @('POST', 'PATCH', 'PUT', 'DELETE') -contains $Method.ToUpperInvariant()
    $allowedOrigins = @($AllowedHosts | ForEach-Object { "http://$_" })
    if (-not [string]::IsNullOrEmpty($Origin)) {
        if ($allowedOrigins -notcontains $Origin.ToLowerInvariant()) { return (& $deny 403 'Origin not allowed.') }
    }
    elseif ($writes) {
        return (& $deny 403 'Origin header required.')
    }

    if ($Path.StartsWith('/api/', [System.StringComparison]::Ordinal) -or $Path -eq '/api') {
        # POST /api/session swaps the one-time bootstrap code for the token, so it is
        # the only API route without a token. Host, Origin and JSON are still enforced.
        $isSession = ($Path -eq '/api/session' -and $Method.ToUpperInvariant() -eq 'POST')
        if (-not $isSession -and -not (Test-RBACWebToken -Expected $ExpectedToken -Presented $Token)) {
            return (& $deny 401 'Missing or invalid token.')
        }
        if (@('POST', 'PATCH', 'PUT') -contains $Method.ToUpperInvariant()) {
            if ([string]::IsNullOrEmpty($ContentType) -or -not $ContentType.ToLowerInvariant().StartsWith('application/json')) {
                return (& $deny 400 'Content-Type must be application/json.')
            }
        }
    }
    elseif ($Method.ToUpperInvariant() -ne 'GET' -and $Method.ToUpperInvariant() -ne 'HEAD') {
        return (& $deny 405 'Method not allowed.')
    }

    return @{ Allowed = $true; Status = 200; Message = '' }
}

function Get-RBACWebSecurityHeaders {
    <#
    .SYNOPSIS
        Security headers sent on every response.
    .DESCRIPTION
        Strict CSP with default-src 'self'. Images also allow data: and blob: so the
        browser can turn the visualizer SVG into a PNG for download. No inline script,
        no inline style element, no CDN.
    #>
    [CmdletBinding()]
    param()

    return [ordered]@{
        'Content-Security-Policy' = "default-src 'self'; img-src 'self' data: blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
        'X-Content-Type-Options'  = 'nosniff'
        'Referrer-Policy'         = 'no-referrer'
        'X-Frame-Options'         = 'DENY'
        'Cross-Origin-Opener-Policy'   = 'same-origin'
        'Cross-Origin-Resource-Policy' = 'same-origin'
    }
}

function Send-RBACWebResponse {
    <#
    .SYNOPSIS
        Write a response with the security headers and close it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Response,
        [Parameter(Mandatory = $true)] [int]$Status,
        [Parameter(Mandatory = $true)] [string]$ContentType,
        [Parameter()] [byte[]]$Body = [byte[]]::new(0),
        [Parameter()] [switch]$NoStore
    )

    try {
        $Response.StatusCode = $Status
        $Response.ContentType = $ContentType
        foreach ($h in (Get-RBACWebSecurityHeaders).GetEnumerator()) { $Response.Headers[$h.Key] = $h.Value }
        $Response.Headers['Cache-Control'] = if ($NoStore) { 'no-store' } else { 'no-cache' }
        $Response.ContentLength64 = $Body.Length
        if ($Body.Length -gt 0) { $Response.OutputStream.Write($Body, 0, $Body.Length) }
    }
    finally {
        try { $Response.OutputStream.Close() } catch { }
        try { $Response.Close() } catch { }
    }
}

function ConvertTo-RBACWebJsonBytes {
    <#
    .SYNOPSIS
        Serialise an object to UTF-8 JSON bytes (dates in ISO 8601).
    #>
    [CmdletBinding()]
    param([Parameter()] [AllowNull()] $InputObject)

    $json = if ($null -eq $InputObject) { 'null' } else { ConvertTo-Json -InputObject $InputObject -Depth 12 -Compress }
    return [System.Text.Encoding]::UTF8.GetBytes($json)
}

function Send-RBACWebJson {
    <#
    .SYNOPSIS
        Send a JSON body with Cache-Control no-store.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Response,
        [Parameter()] [int]$Status = 200,
        [Parameter()] [AllowNull()] $Data
    )
    Send-RBACWebResponse -Response $Response -Status $Status -ContentType 'application/json; charset=utf-8' -Body (ConvertTo-RBACWebJsonBytes -InputObject $Data) -NoStore
}

function Send-RBACWebError {
    <#
    .SYNOPSIS
        Send { "error": { "message": "...", "detail": "..." } }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Response,
        [Parameter(Mandatory = $true)] [int]$Status,
        [Parameter(Mandatory = $true)] [string]$Message,
        [Parameter()] [string]$Detail = ''
    )
    Send-RBACWebJson -Response $Response -Status $Status -Data @{ error = @{ message = $Message; detail = $Detail } }
}

function New-RBACWebHttpError {
    <#
    .SYNOPSIS
        Build an exception that carries an HTTP status for the request handler.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [int]$Status, [Parameter(Mandatory = $true)] [string]$Message)
    $ex = [System.ArgumentException]::new($Message)
    $ex.Data['RBACWebStatus'] = $Status
    return $ex
}

function Read-RBACWebBody {
    <#
    .SYNOPSIS
        Read a JSON request body into a hashtable, with a hard size cap while reading.
    .DESCRIPTION
        Chunked bodies and bodies without Content-Length are refused (411). A
        declared length above -MaxBytes is refused before reading (413). The stream
        is then read through a fixed buffer and the read aborts as soon as more than
        -MaxBytes arrived (413), whatever the header said. Errors carry their HTTP
        status in Exception.Data['RBACWebStatus'].
    .PARAMETER MaxBytes
        Body cap. 1 MB for the API, 1 KB for POST /api/session.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Request,
        [Parameter()] [int]$MaxBytes = 1MB
    )

    if (-not $Request.HasEntityBody) { return @{} }
    $te = "$($Request.Headers['Transfer-Encoding'])"
    if ($te -match 'chunked') { throw (New-RBACWebHttpError -Status 411 -Message 'Chunked request bodies are not accepted.') }
    if ($Request.ContentLength64 -lt 0) { throw (New-RBACWebHttpError -Status 411 -Message 'Content-Length is required.') }
    if ($Request.ContentLength64 -gt $MaxBytes) { throw (New-RBACWebHttpError -Status 413 -Message 'Request body too large.') }

    $buffer = [byte[]]::new(4096)
    $store = [System.IO.MemoryStream]::new()
    try {
        $total = 0
        while ($true) {
            $want = [Math]::Min($buffer.Length, $MaxBytes + 1 - $total)
            if ($want -le 0) { throw (New-RBACWebHttpError -Status 413 -Message 'Request body too large.') }
            $n = $Request.InputStream.Read($buffer, 0, $want)
            if ($n -le 0) { break }
            $total += $n
            if ($total -gt $MaxBytes) { throw (New-RBACWebHttpError -Status 413 -Message 'Request body too large.') }
            $store.Write($buffer, 0, $n)
        }
        $text = [System.Text.Encoding]::UTF8.GetString($store.ToArray())
    }
    finally { $store.Dispose() }
    if ([string]::IsNullOrWhiteSpace($text)) { return @{} }
    try { return (ConvertFrom-Json -InputObject $text -AsHashtable -ErrorAction Stop) }
    catch { throw (New-RBACWebHttpError -Status 400 -Message 'Request body is not valid JSON.') }
}

function Open-RBACWebBrowser {
    <#
    .SYNOPSIS
        Open the default browser on a URL (Windows, macOS, Linux).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Url)

    try {
        if ($IsMacOS) { Start-Process -FilePath 'open' -ArgumentList $Url }
        elseif ($IsLinux) { Start-Process -FilePath 'xdg-open' -ArgumentList $Url }
        else { Start-Process -FilePath $Url }
    }
    catch {
        Write-Warning "Could not open the browser. Open this address yourself: $Url"
    }
}

function Start-RBACWebListener {
    <#
    .SYNOPSIS
        Start an HttpListener on a random free loopback port.
    .DESCRIPTION
        Tries random ports in the dynamic range. Binds to http://127.0.0.1:<port>/
        only. On Windows, if http.sys refuses that prefix for a standard user, it
        falls back to http://localhost:<port>/ (still loopback only, no URL
        reservation needed). Returns @{ Listener; Port; Hosts; BaseUrl }.
    #>
    [CmdletBinding()]
    param([Parameter()] [int]$Port = 0)

    $lastError = $null
    for ($i = 0; $i -lt 25; $i++) {
        $candidate = if ($Port -gt 0) { $Port } else { Get-Random -Minimum 49152 -Maximum 65535 }
        foreach ($hostName in @('127.0.0.1', 'localhost')) {
            $listener = [System.Net.HttpListener]::new()
            $listener.Prefixes.Add("http://${hostName}:$candidate/")
            try {
                $listener.Start()
                return @{
                    Listener = $listener
                    Port     = $candidate
                    Hosts    = @("${hostName}:$candidate")
                    BaseUrl  = "http://${hostName}:$candidate/"
                }
            }
            catch {
                $lastError = $_
                try { $listener.Close() } catch { }
                # Only fall back to 'localhost' on an access error (http.sys URL ACL).
                if ("$($_.Exception.Message)" -notmatch 'denied|refus') { break }
            }
        }
        if ($Port -gt 0) { break }
    }
    throw "Could not start the local web server: $($lastError.Exception.Message)"
}

function New-RBACWebBootstrapCode {
    <#
    .SYNOPSIS
        Issue a new one-time bootstrap code for the launch URL.
    .DESCRIPTION
        The browser is opened on /?code=<code>, never on the token: a command line
        is readable by other local users. The code is random (32 bytes), single use
        and expires after -Lifetime seconds. Issuing a new code replaces the old one
        and its binder. The current session token, if any, stays valid until the new
        code is exchanged.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [hashtable]$Server,
        [Parameter()] [int]$Lifetime = 60
    )
    $Server.BootCode = New-RBACWebToken
    $Server.BootExpires = [DateTime]::UtcNow.AddSeconds($Lifetime)
    $Server.Binder = $null
    return $Server.BootCode
}

function Test-RBACWebBootCodeLive {
    <#
    .SYNOPSIS
        True when a bootstrap code is pending and not expired.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [hashtable]$Server)
    return (-not [string]::IsNullOrEmpty($Server.BootCode)) -and ([DateTime]::UtcNow -le $Server.BootExpires)
}

function New-RBACWebBinder {
    <#
    .SYNOPSIS
        Issue the browser binder cookie value when the page loads with a valid code.
    .DESCRIPTION
        GET /?code=<code> with the pending, unexpired code gets a random binder in
        an HttpOnly SameSite=Strict cookie. Only the first page load gets one. The
        binder is required by POST /api/session, so the exchange only succeeds for
        the client that loaded the page first.
        This does not protect against code theft from the process list. A local
        process of another user that reads the code within 60 seconds and loads the
        page before the browser does wins the race and gets the session. The real
        page then fails its exchange and the console warns on that second
        exchange. This is the accepted residual risk for a tool bound to 127.0.0.1.
        Returns the binder, or $null when none is issued.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [hashtable]$Server,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Code
    )
    if (-not (Test-RBACWebBootCodeLive -Server $Server)) { return $null }
    if (-not [string]::IsNullOrEmpty($Server.Binder)) { return $null }
    if (-not (Test-RBACWebToken -Expected $Server.BootCode -Presented $Code)) { return $null }
    $Server.Binder = New-RBACWebToken
    return $Server.Binder
}

function Get-RBACWebCookie {
    <#
    .SYNOPSIS
        Read one cookie value from a raw Cookie header.
    #>
    [CmdletBinding()]
    param([Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Header, [Parameter(Mandatory = $true)] [string]$Name)
    if ([string]::IsNullOrEmpty($Header)) { return '' }
    foreach ($part in $Header -split ';') {
        $kv = $part.Trim() -split '=', 2
        if ($kv.Count -eq 2 -and $kv[0] -eq $Name) { return $kv[1] }
    }
    return ''
}

function Invoke-RBACWebSessionExchange {
    <#
    .SYNOPSIS
        Swap the bootstrap code and binder for a newly minted session token, once.
    .DESCRIPTION
        No token exists before this call: it is minted here. Requires the pending
        unexpired code and the binder cookie set by the page load, both compared in
        constant time. On success the code and binder are invalidated. Any other
        attempt, including every attempt after a success, gets 401 and a console
        warning. Returns @{ Status; Body }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [hashtable]$Server,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Code,
        [Parameter()] [AllowNull()] [AllowEmptyString()] [string]$Binder
    )
    $deny = {
        param($reason)
        Write-Warning "Refused a web UI session request: $reason"
        @{ Status = 401; Body = @{ error = @{ message = 'Invalid or expired code. Press L in the PowerShell console to open a new session.'; detail = '' } } }
    }
    if ([string]::IsNullOrEmpty($Server.BootCode)) { return (& $deny 'no code is pending (already used or never issued).') }
    if ([DateTime]::UtcNow -gt $Server.BootExpires) {
        $Server.BootCode = $null; $Server.Binder = $null
        return (& $deny 'the code expired.')
    }
    if ([string]::IsNullOrEmpty($Server.Binder) -or -not (Test-RBACWebToken -Expected $Server.Binder -Presented $Binder)) {
        return (& $deny 'missing or wrong browser binder cookie.')
    }
    if (-not (Test-RBACWebToken -Expected $Server.BootCode -Presented $Code)) { return (& $deny 'wrong code.') }
    $Server.BootCode = $null
    $Server.Binder = $null
    $Server.Token = New-RBACWebToken
    return @{ Status = 200; Body = @{ token = $Server.Token } }
}

function Invoke-RBACWebRequest {
    <#
    .SYNOPSIS
        Handle one HttpListener context: checks, static files or API, logging.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Context,
        [Parameter(Mandatory = $true)] [hashtable]$Server
    )

    $request = $Context.Request
    $response = $Context.Response
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $path = $request.Url.AbsolutePath
    $status = 500
    try {
        $check = Test-RBACWebRequest -Method $request.HttpMethod -Path $path `
            -HostHeader $request.Headers['Host'] -Origin $request.Headers['Origin'] `
            -Token $request.Headers['X-RBAC-Token'] -ContentType $request.ContentType `
            -AllowedHosts $Server.Hosts -ExpectedToken $Server.Token
        if (-not $check.Allowed) {
            $status = $check.Status
            Send-RBACWebError -Response $response -Status $status -Message $check.Message
            return
        }

        if ($path -eq '/api/session' -and $request.HttpMethod -eq 'POST') {
            try { $body = Read-RBACWebBody -Request $request -MaxBytes 1KB }
            catch {
                $status = if ($_.Exception.Data.Contains('RBACWebStatus')) { [int]$_.Exception.Data['RBACWebStatus'] } else { 400 }
                Write-Warning "Refused a web UI session request: $($_.Exception.Message)"
                Send-RBACWebError -Response $response -Status $status -Message $_.Exception.Message
                return
            }
            $binder = Get-RBACWebCookie -Header $request.Headers['Cookie'] -Name 'rbac_binder'
            $result = Invoke-RBACWebSessionExchange -Server $Server -Code ([string]$body['code']) -Binder $binder
            # Clear the binder cookie whatever the outcome.
            $response.AppendHeader('Set-Cookie', 'rbac_binder=; Path=/api/session; HttpOnly; SameSite=Strict; Max-Age=0')
            $status = $result.Status
            Send-RBACWebJson -Response $response -Status $status -Data $result.Body
            return
        }
        if ($path.StartsWith('/api/', [System.StringComparison]::Ordinal)) {
            $result = Invoke-RBACWebRoute -Request $request -Server $Server
            $status = $result.Status
            Send-RBACWebJson -Response $response -Status $status -Data $result.Body
            return
        }

        $file = Resolve-RBACWebStaticPath -Root $Server.WebRoot -RequestPath $path
        if (-not $file) {
            $status = 404
            Send-RBACWebError -Response $response -Status 404 -Message 'Not found.'
            return
        }
        $code = $request.QueryString['code']
        if ($code -and [System.IO.Path]::GetFileName($file) -eq 'index.html') {
            $binder = New-RBACWebBinder -Server $Server -Code $code
            if ($binder) { $response.AppendHeader('Set-Cookie', "rbac_binder=$binder; Path=/api/session; HttpOnly; SameSite=Strict") }
        }
        $status = 200
        $bytes = if ($request.HttpMethod -eq 'HEAD') { [byte[]]::new(0) } else { [System.IO.File]::ReadAllBytes($file) }
        Send-RBACWebResponse -Response $response -Status 200 -ContentType (Get-RBACWebContentType -Path $file) -Body $bytes
    }
    catch {
        $status = 500
        try { Send-RBACWebError -Response $response -Status 500 -Message 'Internal server error.' -Detail "$($_.Exception.Message)" } catch { }
    }
    finally {
        $watch.Stop()
        # Never log the query string: the first page load carries the bootstrap code.
        Write-Host ('{0} {1,-6} {2} {3} ({4} ms)' -f (Get-Date -Format 'HH:mm:ss'), $request.HttpMethod, $path, $status, $watch.ElapsedMilliseconds)
    }
}

function Start-RBACWebServer {
    <#
    .SYNOPSIS
        Run the local web UI server until shutdown or Ctrl+C.
    .DESCRIPTION
        Binds an HttpListener to a random loopback port, generates a session token and
        opens the default browser on http://127.0.0.1:<port>/?code=<code>. The code is
        single use, valid 60 seconds, and the page swaps it for the token through
        POST /api/session. The token never appears on a command line, in the address
        bar history or in the logs. Requests
        run one at a time in this runspace, so the Exchange Online session created by
        Connect-ExchangeOnline stays usable. Static files come from the module's Web
        folder. Stops on POST /api/shutdown or Ctrl+C, then closes the listener and
        disconnects Exchange Online.
    .PARAMETER Port
        Fixed port. Default is a random free port.
    .PARAMETER NoBrowser
        Do not open the browser (tests and headless use).
    .PARAMETER InfoFile
        Write { port, code, url } to this file once listening (tests only). The token
        is never written.
    .PARAMETER Demo
        Serve fictitious data from Data/DemoData.json. No tenant connection.
    #>
    [CmdletBinding()]
    param(
        [Parameter()] [int]$Port = 0,
        [Parameter()] [switch]$NoBrowser,
        [Parameter()] [string]$InfoFile,
        [Parameter()] [switch]$Demo
    )

    $moduleRoot = Split-Path -Path $PSScriptRoot -Parent
    $bound = Start-RBACWebListener -Port $Port
    $server = @{
        Listener  = $bound.Listener
        Port      = $bound.Port
        Hosts     = $bound.Hosts
        BaseUrl   = $bound.BaseUrl
        Token     = $null
        WebRoot   = Join-Path -Path $moduleRoot -ChildPath 'Web'
        Running   = $true
        Demo      = [bool]$Demo
        Cache     = @{}
    }
    $script:RBACWebServer = $server

    try {
        if ($Demo -and (Get-Command -Name Enable-RBACDemoMode -ErrorAction SilentlyContinue)) {
            Enable-RBACDemoMode -ModuleRoot $moduleRoot
        }
        $writeInfo = {
            param([string]$Code, [string]$Url)
            if (-not $InfoFile) { return }
            # The info file carries the one-time code, never the token.
            $info = @{ port = $server.Port; code = $Code; url = $Url } | ConvertTo-Json -Compress
            [System.IO.File]::WriteAllText($InfoFile, $info, [System.Text.UTF8Encoding]::new($false))
            if (-not $IsWindows) { try { & chmod 600 $InfoFile } catch { } }
        }
        $code = New-RBACWebBootstrapCode -Server $server
        $launchUrl = "$($server.BaseUrl)?code=$code"
        & $writeInfo $code $launchUrl
        Write-Host "Exchange RBAC Manager web UI listening on $($server.BaseUrl)$(if ($Demo) { ' (demo mode)' })"
        Write-Host 'Press Ctrl+C here, or use Quit in the page, to stop. Press L here to open a new browser session.'
        if (-not $NoBrowser) { Open-RBACWebBrowser -Url $launchUrl }

        while ($server.Running -and $server.Listener.IsListening) {
            $task = $server.Listener.GetContextAsync()
            # Short waits keep Ctrl+C responsive: the pipeline stops between statements.
            while (-not $task.AsyncWaitHandle.WaitOne(250)) {
                # L opens a fresh one-time link (after a page reload lost the token).
                $key = $null
                try { if ([Console]::KeyAvailable) { $key = [Console]::ReadKey($true) } } catch { }
                if ($key -and "$($key.KeyChar)" -match '^[lL]$') {
                    $fresh = New-RBACWebBootstrapCode -Server $server
                    $freshUrl = "$($server.BaseUrl)?code=$fresh"
                    # With -NoBrowser the new link goes to the info file only (a driven browser reads it there).
                    & $writeInfo $fresh $freshUrl
                    if ($NoBrowser) {
                        Write-Host 'New one-time link written (valid 60 seconds).'
                    }
                    else {
                        Open-RBACWebBrowser -Url $freshUrl
                        Write-Host 'Opened a new browser session (one-time link, valid 60 seconds).'
                    }
                }
            }
            if ($task.IsFaulted) { continue }
            Invoke-RBACWebRequest -Context $task.Result -Server $server
        }
    }
    finally {
        try { $server.Listener.Stop() } catch { }
        try { $server.Listener.Close() } catch { }
        if ($server.Demo) {
            if (Get-Command -Name Disable-RBACDemoMode -ErrorAction SilentlyContinue) { Disable-RBACDemoMode }
        }
        elseif (Test-RBACExchangeConnection) {
            try { $null = Disconnect-RBACExchange; Write-Host 'Disconnected from Exchange Online.' } catch { }
        }
        if ($InfoFile -and (Test-Path -LiteralPath $InfoFile)) { Remove-Item -LiteralPath $InfoFile -Force -ErrorAction SilentlyContinue }
        $script:RBACWebServer = $null
        Write-Host 'Web UI stopped.'
    }
}
