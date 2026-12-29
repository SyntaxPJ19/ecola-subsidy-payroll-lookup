<#
.SYNOPSIS
    Lightweight local static web server for the ECOLA & SUBSIDY PAYROLL LOOKUP portal.
    Serves ONLY the public/ directory over HTTP using .NET TcpListener (no HTTP.sys/admin required).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [int]$Port = 8080,

    [Parameter(Mandatory = $false)]
    [string]$RootDir = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RootDir)) {
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
    $RootDir = Join-Path (Split-Path -Parent $scriptDir) "public"
}

$fullRoot = [System.IO.Path]::GetFullPath($RootDir)
if (-not (Test-Path -LiteralPath $fullRoot)) {
    throw "Public directory not found: $fullRoot"
}

$mimeTypes = @{
    ".html" = "text/html; charset=utf-8"
    ".htm"  = "text/html; charset=utf-8"
    ".css"  = "text/css; charset=utf-8"
    ".js"   = "application/javascript; charset=utf-8"
    ".json" = "application/json; charset=utf-8"
    ".svg"  = "image/svg+xml"
    ".png"  = "image/png"
    ".jpg"  = "image/jpeg"
    ".jpeg" = "image/jpeg"
    ".ico"  = "image/x-icon"
    ".webp" = "image/webp"
    ".txt"  = "text/plain; charset=utf-8"
}

function Send-HttpResponse {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [string]$Reason,
        [string]$ContentType,
        [byte[]]$Body,
        [bool]$SendBody,
        [string[]]$ExtraHeaders = @(),
        [string]$CorpPolicy = "same-origin"
    )
    $headerLines = @(
        "HTTP/1.1 $StatusCode $Reason",
        "Content-Type: $ContentType",
        "Content-Length: $($Body.Length)",
        "Connection: close",
        "X-Content-Type-Options: nosniff",
        "X-Frame-Options: DENY",
        "Referrer-Policy: no-referrer",
        "Cross-Origin-Opener-Policy: same-origin",
        "Cross-Origin-Resource-Policy: $CorpPolicy",
        "Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=()",
        "Content-Security-Policy: default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
    ) + $ExtraHeaders
    $headerText = ($headerLines -join "`r`n") + "`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($headerText)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($SendBody -and $Body.Length -gt 0) {
        $Stream.Write($Body, 0, $Body.Length)
    }
    $Stream.Flush()
}

$listener = $null
$boundPort = $Port
$candidates = @($Port..($Port + 25)) + @(0)

foreach ($candidatePort in $candidates) {
    $tryListener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $candidatePort)
    try {
        $tryListener.Start()
        $listener = $tryListener
        $boundPort = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
        break
    } catch {
        try { $tryListener.Stop() } catch {}
        $isSocketErr = ($_.Exception -is [System.Net.Sockets.SocketException]) -or
                       ($_.Exception.InnerException -is [System.Net.Sockets.SocketException])
        if (-not $isSocketErr) {
            throw
        }
    }
}

if (-not $listener) {
    throw "Could not bind to an available local port starting at $Port."
}

if ($boundPort -ne $Port) {
    Write-Warning "Port $Port is already in use. Using available port $boundPort instead."
}

Write-Host "ECOLA & SUBSIDY PAYROLL LOOKUP serving '$fullRoot'"
Write-Host "Open: http://127.0.0.1:$boundPort/"
Write-Host "Press Ctrl+C to stop."

try {
    while ($true) {
        if (-not $listener.Pending()) {
            Start-Sleep -Milliseconds 15
            continue
        }
        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 5000
            $client.SendTimeout = 5000
            $stream = $client.GetStream()
            $buf = New-Object byte[] 8192
            $read = $stream.Read($buf, 0, $buf.Length)
            if ($read -le 0) { continue }

            $reqText = [System.Text.Encoding]::ASCII.GetString($buf, 0, $read)
            $firstLine = ($reqText -split "`r`n")[0]
            $parts = $firstLine -split ' '
            if ($parts.Length -lt 2) {
                Send-HttpResponse -Stream $stream -StatusCode 400 -Reason "Bad Request" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Bad Request")) -SendBody $true
                continue
            }

            $method = $parts[0].ToUpperInvariant()
            $target = $parts[1]
            $sendBody = ($method -eq "GET")

            if ($method -ne "GET" -and $method -ne "HEAD") {
                Send-HttpResponse -Stream $stream -StatusCode 405 -Reason "Method Not Allowed" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Method Not Allowed")) -SendBody $true
                continue
            }

            $pathOnly = ($target -split '\?')[0]
            $rawPath = [System.Uri]::UnescapeDataString($pathOnly)
            if ($rawPath -match '\.\.' -or $rawPath -match '\\' -or $rawPath -match '\x00') {
                Send-HttpResponse -Stream $stream -StatusCode 403 -Reason "Forbidden" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Forbidden")) -SendBody $sendBody
                continue
            }

            $relPath = $rawPath.TrimStart('/')
            if ([string]::IsNullOrWhiteSpace($relPath)) { $relPath = "index.html" }

            $candidate = [System.IO.Path]::GetFullPath((Join-Path $fullRoot ($relPath -replace '/', '\')))
            if (-not $candidate.StartsWith($fullRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
                Send-HttpResponse -Stream $stream -StatusCode 403 -Reason "Forbidden" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Forbidden")) -SendBody $sendBody
                continue
            }

            $ext = [System.IO.Path]::GetExtension($candidate).ToLowerInvariant()
            if ([System.IO.Path]::GetFileName($candidate) -eq "_headers" -or $ext -in @(".xlsx", ".xls", ".csv", ".xlsm")) {
                Send-HttpResponse -Stream $stream -StatusCode 403 -Reason "Forbidden" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Forbidden")) -SendBody $sendBody
                continue
            }

            if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                $notFoundPage = Join-Path $fullRoot "404.html"
                if (Test-Path -LiteralPath $notFoundPage -PathType Leaf) {
                    $nfBytes = [System.IO.File]::ReadAllBytes($notFoundPage)
                    Send-HttpResponse -Stream $stream -StatusCode 404 -Reason "Not Found" -ContentType "text/html; charset=utf-8" -Body $nfBytes -SendBody $sendBody
                } else {
                    Send-HttpResponse -Stream $stream -StatusCode 404 -Reason "Not Found" -ContentType "text/plain; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes("Not Found")) -SendBody $sendBody
                }
                continue
            }

            $contentType = if ($mimeTypes.ContainsKey($ext)) { $mimeTypes[$ext] } else { "application/octet-stream" }
            $extra = @()
            $corp = "same-origin"
            if ($relPath -ieq "data/payroll-data.json") {
                $extra += "Cache-Control: no-cache, must-revalidate"
                $extra += "X-Robots-Tag: noindex, nofollow"
            } elseif ($relPath -ieq "index.html") {
                $extra += "Cache-Control: no-cache, must-revalidate"
            } elseif ($relPath -ieq "assets/og-ecola-payroll-christmas.jpg") {
                $extra += "Cache-Control: public, max-age=604800, immutable"
                $corp = "cross-origin"
            } elseif ($relPath -like "assets/*") {
                $extra += "Cache-Control: public, max-age=604800, immutable"
            } elseif ($ext -in @(".css", ".js")) {
                $extra += "Cache-Control: public, max-age=86400, stale-while-revalidate=604800"
            }
            $bytes = [System.IO.File]::ReadAllBytes($candidate)
            Send-HttpResponse -Stream $stream -StatusCode 200 -Reason "OK" -ContentType $contentType -Body $bytes -SendBody $sendBody -ExtraHeaders $extra -CorpPolicy $corp
        } catch {
            # Ignore client disconnects
        } finally {
            $client.Close()
        }
    }
} finally {
    $listener.Stop()
}
