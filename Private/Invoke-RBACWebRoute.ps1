function Invoke-RBACWebRoute {
    <#
    .SYNOPSIS
        Route one API request to its handler.
    .DESCRIPTION
        Returns @{ Status; Body }. The HTTP layer has already checked Host, Origin
        and the token.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Request,
        [Parameter(Mandatory = $true)] [hashtable]$Server
    )

    $key = "$($Request.HttpMethod.ToUpperInvariant()) $($Request.Url.AbsolutePath)"
    switch ($key) {
        'GET /api/ping' { return @{ Status = 200; Body = @{ ok = $true } } }
        'POST /api/shutdown' {
            $Server.Running = $false
            return @{ Status = 200; Body = @{ ok = $true } }
        }
    }
    return @{ Status = 404; Body = @{ error = @{ message = 'Unknown route.'; detail = $key } } }
}
