<#
.SYNOPSIS
    Comprehensive QA suite for ECOLA & SUBSIDY PAYROLL LOOKUP:
    1. 100% Excel-to-JSON fidelity check across every row.
    2. Privacy, security, and static-code audit.
    3. Embedded HTTP server check (200 OK, security headers, traversal rejection).
    4. Live headless Chrome E2E functional tests via Chrome DevTools Protocol.
    5. Mocked edge-case tests (duplicate names, blank/incomplete rows, HTTP 500 + retry).
    6. Multi-viewport responsive checks & screenshot captures.
#>
[CmdletBinding()]
param(
    [string]$ExcelPath = "",
    [string]$ScreenshotDir = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Net.Http

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$projectRoot = Split-Path -Parent $scriptDir
$publicDir = Join-Path $projectRoot "public"
$jsonPath = Join-Path $publicDir "data\payroll-data.json"

if ([string]::IsNullOrWhiteSpace($ScreenshotDir)) {
    $ScreenshotDir = Join-Path $projectRoot ".qa-screenshots"
}

if (-not (Test-Path -LiteralPath $ScreenshotDir)) {
    New-Item -ItemType Directory -Path $ScreenshotDir -Force | Out-Null
}

$passed = 0
$failed = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:passed++
        Write-Host "  [PASS] $Message" -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
    }
}

# =============================================================================
# 1. Payroll JSON Integrity & Optional Excel-to-JSON Fidelity Audit
# =============================================================================
Write-Host "`n=== 1. Data Integrity & Excel Fidelity Audit ==="
$jsonRaw = [System.IO.File]::ReadAllText($jsonPath, [System.Text.Encoding]::UTF8)
$jsonObj = $jsonRaw | ConvertFrom-Json

Assert-True ($jsonObj.recordCount -eq 1176) "JSON recordCount metadata is 1176 (got $($jsonObj.recordCount))"
Assert-True ($jsonObj.records.Count -eq 1176) "JSON records array has 1176 entries"

if (-not [string]::IsNullOrWhiteSpace($ExcelPath) -and (Test-Path -LiteralPath $ExcelPath)) {
    # Independently read Excel
    $fs = [System.IO.File]::Open($ExcelPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Read)

    function Read-ZipXmlDoc($z, $p) {
        $e = $z.GetEntry($p)
        if (-not $e) { return $null }
        $sr = New-Object System.IO.StreamReader($e.Open(), [System.Text.Encoding]::UTF8)
        $doc = New-Object System.Xml.XmlDocument
        $doc.PreserveWhitespace = $true
        $doc.LoadXml($sr.ReadToEnd())
        $sr.Close()
        return $doc
    }

    $ssDoc = Read-ZipXmlDoc $zip "xl/sharedStrings.xml"
    $shared = @()
    if ($ssDoc) {
        $ssNs = New-Object System.Xml.XmlNamespaceManager($ssDoc.NameTable)
        $ssNs.AddNamespace("s", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")
        $list = New-Object System.Collections.Generic.List[string]
        foreach ($si in $ssDoc.SelectNodes("//s:si", $ssNs)) {
            $list.Add((($si.SelectNodes(".//s:t", $ssNs) | ForEach-Object { $_.InnerText }) -join ""))
        }
        $shared = $list.ToArray()
    }
    $shDoc = Read-ZipXmlDoc $zip "xl/worksheets/sheet1.xml"
    $zip.Dispose()
    $fs.Close()

    $shNs = New-Object System.Xml.XmlNamespaceManager($shDoc.NameTable)
    $shNs.AddNamespace("s", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")
    $excelRows = @()
    foreach ($r in $shDoc.SelectNodes("//s:sheetData/s:row", $shNs)) {
        $rn = [int]$r.GetAttribute("r")
        if ($rn -eq 1) { continue }
        $cols = @{ A = ""; B = ""; C = "" }
        foreach ($c in $r.SelectNodes("s:c", $shNs)) {
            $col = ($c.GetAttribute("r") -replace '[0-9]', '').ToUpperInvariant()
            if ($cols.ContainsKey($col)) {
                $t = $c.GetAttribute("t")
                $v = $c.SelectSingleNode("s:v", $shNs)
                if ($t -eq "s" -and $v) { $cols[$col] = $shared[[int]$v.InnerText] }
                elseif ($v) { $cols[$col] = $v.InnerText }
            }
        }
        $excelRows += [PSCustomObject]@{
            name = $cols.A.Trim()
            cluster = $cols.B.Trim()
            payrollNumber = $cols.C.Trim()
        }
    }

    Assert-True ($jsonObj.records.Count -eq $excelRows.Count) "JSON records count matches Excel row count ($($excelRows.Count))"

    $mismatchCount = 0
    for ($i = 0; $i -lt [Math]::Min($excelRows.Count, $jsonObj.records.Count); $i++) {
        $e = $excelRows[$i]
        $j = $jsonObj.records[$i]
        if ($e.name -cne $j.name -or $e.cluster -cne $j.cluster -or $e.payrollNumber -cne $j.payrollNumber) {
            if ($mismatchCount -lt 5) {
                Write-Host "    Mismatch row $($i+2): Excel=($($e.name)|$($e.cluster)|$($e.payrollNumber)) vs JSON=($($j.name)|$($j.cluster)|$($j.payrollNumber))" -ForegroundColor Yellow
            }
            $mismatchCount++
        }
    }
    Assert-True ($mismatchCount -eq 0) "All 1,176 records match Excel source verbatim (mismatches: $mismatchCount)"
} else {
    Write-Host "  [INFO] -ExcelPath not supplied; validating packaged JSON cluster counts directly." -ForegroundColor Cyan
    $grp = @{}
    foreach ($g in ($jsonObj.records | Group-Object cluster)) { $grp[$g.Name] = $g.Count }
    Assert-True ($grp["District I"] -eq 209 -and $grp["District II"] -eq 236 -and $grp["Kindergarten"] -eq 24 -and $grp["Newly Hired"] -eq 162 -and $grp["Non-Teaching"] -eq 122 -and $grp["Secondary"] -eq 423) "Cluster counts match audited totals"
}

# =============================================================================
# 2. Privacy, Security & Static-Code Audit
# =============================================================================
Write-Host "`n=== 2. Privacy & Security Audit ==="
$badSchema = 0
foreach ($rec in $jsonObj.records) {
    $keys = @($rec.PSObject.Properties.Name | Sort-Object)
    if (($keys -join ",") -ne "cluster,name,payrollNumber") {
        $badSchema++
    }
}
Assert-True ($badSchema -eq 0) "Every JSON record contains ONLY name, cluster, payrollNumber"

$forbiddenFiles = @(Get-ChildItem -Path $publicDir -Recurse -File | Where-Object { $_.Extension -in @(".xlsx", ".xls", ".csv", ".xlsm") })
Assert-True ($forbiddenFiles.Count -eq 0) "No spreadsheet files (.xlsx/.xls/.csv) inside public/"

$appJs = [System.IO.File]::ReadAllText((Join-Path $publicDir "app.js"), [System.Text.Encoding]::UTF8)
Assert-True ($appJs -notmatch '\bconsole\.(log|info|warn|debug)\b') "app.js has no console logging of queries or names"
Assert-True ($appJs -notmatch '\.innerHTML\b') "app.js uses safe DOM APIs (zero innerHTML)"

$xmasJs = [System.IO.File]::ReadAllText((Join-Path $publicDir "christmas.js"), [System.Text.Encoding]::UTF8)
Assert-True ($xmasJs -notmatch '\bconsole\.(log|info|warn|debug)\b') "christmas.js has no console logging"
Assert-True ($xmasJs -notmatch '\.innerHTML\b') "christmas.js uses safe DOM APIs (zero innerHTML)"

$indexHtml = [System.IO.File]::ReadAllText((Join-Path $publicDir "index.html"), [System.Text.Encoding]::UTF8)
Assert-True ($indexHtml -notmatch '\bstyle\s*=') "index.html has no inline style attributes (CSP-clean)"
Assert-True ($indexHtml -notmatch '\bon(click|input|change|keydown|load)\s*=') "index.html has no inline event handlers (CSP-clean)"
Assert-True ($indexHtml -notmatch 'https?://cdn|fonts\.googleapis') "index.html has zero external CDN dependencies"

# Static Open Graph & Twitter/X Metadata Verification (present without JS)
Add-Type -AssemblyName System.Drawing
$ogFilePath = Join-Path $publicDir "assets\og-ecola-payroll-christmas.jpg"
Assert-True (Test-Path -LiteralPath $ogFilePath) "OG image asset exists at public/assets/og-ecola-payroll-christmas.jpg"
$ogImg = [System.Drawing.Image]::FromFile($ogFilePath)
Assert-True (($ogImg.Width -eq 1200) -and ($ogImg.Height -eq 630)) "OG image exact dimensions are 1200x630 (got $($ogImg.Width)x$($ogImg.Height))"
$ogImg.Dispose()

$requiredMeta = @(
    'property="og:type" content="website"',
    'property="og:site_name" content="Schools Division of Escalante City – Personnel Section"',
    'property="og:title" content="ECOLA &amp; SUBSIDY PAYROLL LOOKUP – 4th Quarter of 2026"',
    'property="og:description" content="Schools Division of Escalante City – Personnel Section. Search and view your ECOLA and Subsidy payroll assignment."',
    'property="og:url" content="https://',
    'property="og:image" content="https://',
    'property="og:image:width" content="1200"',
    'property="og:image:height" content="630"',
    'property="og:image:alt" content="ECOLA &amp; Subsidy Payroll Lookup – Christmas Edition"',
    'name="twitter:card" content="summary_large_image"',
    'name="twitter:title" content="ECOLA &amp; SUBSIDY PAYROLL LOOKUP – 4th Quarter of 2026"',
    'name="twitter:description" content="Schools Division of Escalante City – Personnel Section. Employee payroll assignment lookup portal."',
    'name="twitter:image" content="https://'
)
$missingMeta = @($requiredMeta | Where-Object { -not $indexHtml.Contains($_) })
Assert-True ($missingMeta.Count -eq 0) "All required static OG & Twitter meta tags present in HTML (missing: $($missingMeta.Count))"

$bodySplit = $indexHtml -split '<body', 2
$bodyHtml = if ($bodySplit.Length -eq 2) { $bodySplit[1] } else { "" }
Assert-True ($bodyHtml -notmatch 'og-ecola-payroll-christmas\.jpg') "OG image is NOT rendered visibly inside <body>"

$robotsTxt = [System.IO.File]::ReadAllText((Join-Path $publicDir "robots.txt"), [System.Text.Encoding]::UTF8)
Assert-True (($robotsTxt -match 'Allow:\s*/assets/og-ecola-payroll-christmas\.jpg') -and ($robotsTxt -match 'Disallow:\s*/data/')) "robots.txt allows OG image and disallows /data/"

$headersTxt = [System.IO.File]::ReadAllText((Join-Path $publicDir "_headers"), [System.Text.Encoding]::UTF8)
Assert-True ($headersTxt -match '!\s*Cross-Origin-Resource-Policy') "_headers detaches CORP cleanly before cross-origin override"

# Repo-wide scan for hardcoded local machine paths
$repoTextFiles = Get-ChildItem -Path $projectRoot -Recurse -File | Where-Object {
    $_.Extension -in @(".html", ".css", ".js", ".json", ".ps1", ".md", ".txt") -or $_.Name -in @("_headers", ".gitignore")
}
$localPathRegex = "C:\\\\Use" + "rs\\\\|\\.gem" + "ini\\\\antigravity\\\\bra" + "in|med" + "ia_179855"
$localPathHits = @()
foreach ($rf in $repoTextFiles) {
    $txt = [System.IO.File]::ReadAllText($rf.FullName, [System.Text.Encoding]::UTF8)
    if ($txt -match $localPathRegex) {
        $localPathHits += $rf.Name
    }
}
Assert-True ($localPathHits.Count -eq 0) "Zero hardcoded developer paths anywhere in repo (hits: $($localPathHits -join ', '))"

# Verify BOM-free UTF-8 on payroll-data.json
$rawBytes = [System.IO.File]::ReadAllBytes($jsonPath)
$hasBom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
Assert-True (-not $hasBom) "payroll-data.json is UTF-8 without BOM"

# =============================================================================
# 3. Start Embedded Static Server (Background Runspace)
# =============================================================================
Write-Host "`n=== 3. Starting Local Server & HTTP Checks ==="
$port = 18765
$serverScript = {
    param($RootDir, $Port)
    $mime = @{
        ".html" = "text/html; charset=utf-8"
        ".css"  = "text/css; charset=utf-8"
        ".js"   = "application/javascript; charset=utf-8"
        ".json" = "application/json; charset=utf-8"
        ".svg"  = "image/svg+xml"
        ".png"  = "image/png"
        ".jpg"  = "image/jpeg"
        ".txt"  = "text/plain; charset=utf-8"
    }
    function Send-Resp($stream, $code, $reason, $ctype, [byte[]]$body, $extra = @(), $corp = "same-origin") {
        $lines = @(
            "HTTP/1.1 $code $reason",
            "Content-Type: $ctype",
            "Content-Length: $($body.Length)",
            "Connection: close",
            "X-Content-Type-Options: nosniff",
            "X-Frame-Options: DENY",
            "Referrer-Policy: no-referrer",
            "Cross-Origin-Opener-Policy: same-origin",
            "Cross-Origin-Resource-Policy: $corp",
            "Content-Security-Policy: default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'"
        ) + $extra
        $hb = [System.Text.Encoding]::ASCII.GetBytes((($lines -join "`r`n") + "`r`n`r`n"))
        $stream.Write($hb, 0, $hb.Length)
        if ($body.Length -gt 0) { $stream.Write($body, 0, $body.Length) }
        $stream.Flush()
    }
    $rootFull = [System.IO.Path]::GetFullPath($RootDir)
    $tcp = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $tcp.Start()
    try {
        while ($true) {
            try {
                if (-not $tcp.Pending()) {
                    Start-Sleep -Milliseconds 10
                    continue
                }
                $client = $tcp.AcceptTcpClient()
            } catch {
                break
            }
            try {
                $client.ReceiveTimeout = 5000
                $client.SendTimeout = 5000
                $stream = $client.GetStream()
                $buf = New-Object byte[] 8192
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -le 0) { continue }
                $first = (([System.Text.Encoding]::ASCII.GetString($buf, 0, $n)) -split "`r`n")[0]
                $parts = $first -split ' '
                if ($parts.Length -lt 2) { continue }
                $target = ($parts[1] -split '\?')[0]
                $rawPath = [System.Uri]::UnescapeDataString($target)
                if ($rawPath -match '\.\.' -or $rawPath -match '\\' -or $rawPath -match '\x00') {
                    Send-Resp $stream 403 "Forbidden" "text/plain" ([System.Text.Encoding]::UTF8.GetBytes("Forbidden"))
                    continue
                }
                $rel = $rawPath.TrimStart('/')
                if ([string]::IsNullOrWhiteSpace($rel)) { $rel = "index.html" }
                $full = [System.IO.Path]::GetFullPath((Join-Path $rootFull ($rel -replace '/', '\')))
                $ext = [System.IO.Path]::GetExtension($full).ToLowerInvariant()
                if (-not $full.StartsWith($rootFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -or
                    [System.IO.Path]::GetFileName($full) -eq "_headers" -or $ext -in @(".xlsx", ".xls", ".csv", ".xlsm")) {
                    Send-Resp $stream 403 "Forbidden" "text/plain" ([System.Text.Encoding]::UTF8.GetBytes("Forbidden"))
                    continue
                }
                if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
                    $nf = Join-Path $rootFull "404.html"
                    if (Test-Path -LiteralPath $nf -PathType Leaf) {
                        Send-Resp $stream 404 "Not Found" "text/html; charset=utf-8" ([System.IO.File]::ReadAllBytes($nf))
                    } else {
                        Send-Resp $stream 404 "Not Found" "text/plain" ([System.Text.Encoding]::UTF8.GetBytes("Not Found"))
                    }
                    continue
                }
                $ctype = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { "application/octet-stream" }
                $extra = @()
                $corp = "same-origin"
                if ($rel -ieq "data/payroll-data.json") {
                    $extra = @("Cache-Control: no-cache, must-revalidate", "X-Robots-Tag: noindex, nofollow")
                } elseif ($rel -ieq "index.html") {
                    $extra = @("Cache-Control: no-cache, must-revalidate")
                } elseif ($rel -ieq "assets/og-ecola-payroll-christmas.jpg") {
                    $extra = @("Cache-Control: public, max-age=604800, immutable")
                    $corp = "cross-origin"
                } elseif ($rel -like "assets/*") {
                    $extra = @("Cache-Control: public, max-age=604800, immutable")
                } elseif ($ext -in @(".css", ".js")) {
                    $extra = @("Cache-Control: public, max-age=86400, stale-while-revalidate=604800")
                }
                Send-Resp $stream 200 "OK" $ctype ([System.IO.File]::ReadAllBytes($full)) $extra $corp
            } catch {
            } finally {
                $client.Close()
            }
        }
    } finally {
        try { $tcp.Stop() } catch {}
    }
}

$runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
$runspace.Open()
$psServer = [System.Management.Automation.PowerShell]::Create()
$psServer.Runspace = $runspace
[void]$psServer.AddScript($serverScript).AddArgument($publicDir).AddArgument($port)
$serverAsync = $psServer.BeginInvoke()

$chromeProc = $null
$tempProfile = Join-Path $env:TEMP ("ecola-qa-profile-" + [Guid]::NewGuid().ToString("N"))

try {
    Start-Sleep -Milliseconds 500
    $baseUrl = "http://127.0.0.1:$port"
    $httpClient = New-Object System.Net.Http.HttpClient

    foreach ($asset in @("/", "/styles.css", "/christmas.css", "/app.js", "/christmas.js", "/data/payroll-data.json", "/assets/sdo-escalante-logo.png", "/assets/personnel-section-logo.png", "/assets/og-ecola-payroll-christmas.jpg", "/robots.txt", "/404.html")) {
        $resp = $httpClient.GetAsync($baseUrl + $asset).GetAwaiter().GetResult()
        Assert-True ([int]$resp.StatusCode -eq 200) "HTTP 200 OK for $asset"
        if ($asset -eq "/assets/og-ecola-payroll-christmas.jpg") {
            Assert-True ($resp.Content.Headers.ContentType.MediaType -eq "image/jpeg") "OG image Content-Type is image/jpeg"
            $corpVal = ($resp.Headers.GetValues("Cross-Origin-Resource-Policy") | Select-Object -First 1)
            Assert-True ($corpVal -eq "cross-origin") "OG image serves Cross-Origin-Resource-Policy: cross-origin"
        }
    }
    $nfResp = $httpClient.GetAsync($baseUrl + "/nested/missing/route").GetAwaiter().GetResult()
    $nfBody = $nfResp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    Assert-True (([int]$nfResp.StatusCode -eq 404) -and ($nfBody -match "Page Not Found") -and ($nfBody -match 'href="/styles\.css"') -and ($nfBody -match 'href="/"')) "Nested HTTP 404 serves branded 404.html with root-relative paths"
    foreach ($logoName in @("sdo-escalante-logo.png", "personnel-section-logo.png")) {
        $logoPath = Join-Path $publicDir "assets\$logoName"
        $logoFi = Get-Item -LiteralPath $logoPath
        $logoImg = [System.Drawing.Image]::FromFile($logoPath)
        $is256 = ($logoImg.Width -eq 256 -and $logoImg.Height -eq 256)
        $hasAlpha = ($logoImg.PixelFormat -eq [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $logoImg.Dispose()
        $sizeOk = $logoFi.Length -lt 153600
        Assert-True ($is256 -and $hasAlpha -and $sizeOk) "Optimized logo $logoName is 256x256 ARGB PNG under 150KB ($([Math]::Round($logoFi.Length / 1KB, 1)) KB)"
    }
    $headersResp = $httpClient.GetAsync($baseUrl + "/_headers").GetAwaiter().GetResult()
    Assert-True ([int]$headersResp.StatusCode -in @(403, 404)) "HTTP rejects /_headers ($($headersResp.StatusCode))"
    $travResp = $httpClient.GetAsync($baseUrl + "/%2e%2e/README.md").GetAwaiter().GetResult()
    Assert-True ([int]$travResp.StatusCode -in @(403, 404)) "HTTP rejects path traversal ($($travResp.StatusCode))"
    $httpClient.Dispose()

    # =========================================================================
    # 4. Headless Chrome CDP E2E Tests & Screenshot Captures
    # =========================================================================
    Write-Host "`n=== 4. Headless Chrome E2E Functional & Visual Tests ==="
    $chromeExe = "C:\Program Files\Google\Chrome\Application\chrome.exe"
    if (-not (Test-Path $chromeExe)) {
        $chromeExe = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
    }
    New-Item -ItemType Directory -Path $tempProfile -Force | Out-Null
    $debugPort = 9244
    $chromeArgs = @(
        "--headless=new",
        "--no-sandbox",
        "--disable-gpu",
        "--disable-dev-shm-usage",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-extensions",
        "--disable-sync",
        "--remote-debugging-port=$debugPort",
        "--user-data-dir=$tempProfile",
        "--window-size=1440,900",
        "about:blank"
    )
    $chromeProc = Start-Process -FilePath $chromeExe -ArgumentList $chromeArgs -PassThru
    Write-Host "  [INFO] Chrome started (PID $($chromeProc.Id)), waiting for CDP..."

    # Wait for CDP /json/list
    $wsUrl = $null
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        Start-Sleep -Milliseconds 250
        try {
            $targets = Invoke-RestMethod -Uri "http://127.0.0.1:$debugPort/json/list" -TimeoutSec 2
            $pageTarget = $targets | Where-Object { $_.type -eq "page" -and $_.url -eq "about:blank" } | Select-Object -First 1
            if (-not $pageTarget) {
                $pageTarget = $targets | Where-Object { $_.type -eq "page" } | Select-Object -First 1
            }
            if ($pageTarget -and $pageTarget.webSocketDebuggerUrl) {
                $wsUrl = $pageTarget.webSocketDebuggerUrl
                break
            }
        } catch {}
    }
    if (-not $wsUrl) {
        throw "Could not connect to Chrome DevTools endpoint on port $debugPort."
    }
    Write-Host "  [INFO] Connected to CDP: $wsUrl"

    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $ct = [System.Threading.CancellationToken]::None
    [void]$ws.ConnectAsync([Uri]$wsUrl, $ct).GetAwaiter().GetResult()

    $script:cdpId = 0
    $script:consoleErrors = New-Object System.Collections.Generic.List[string]
    $script:exceptions = New-Object System.Collections.Generic.List[string]
    $script:networkFailures = New-Object System.Collections.Generic.List[string]
    $script:trackNetwork = $true
    $script:pendingFetchMode = $null # $null | "mock-data" | "fail-500"
    $script:mockBodyBase64 = ""

    function Send-CdpRaw {
        param([string]$Method, [hashtable]$Params = @{})
        $script:cdpId++
        $id = $script:cdpId
        $payload = @{ id = $id; method = $Method; params = $Params } | ConvertTo-Json -Depth 10 -Compress
        $buf = [System.Text.Encoding]::UTF8.GetBytes($payload)
        $seg = New-Object System.ArraySegment[byte]($buf, 0, $buf.Length)
        [void]$ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $ct).GetAwaiter().GetResult()
        return $id
    }

    function Read-CdpMessage {
        $ms = New-Object System.IO.MemoryStream
        $recvBuf = New-Object byte[] 65536
        $cts = New-Object System.Threading.CancellationTokenSource(15000)
        try {
            do {
                $seg = New-Object System.ArraySegment[byte]($recvBuf, 0, $recvBuf.Length)
                $res = $ws.ReceiveAsync($seg, $cts.Token).GetAwaiter().GetResult()
                $ms.Write($recvBuf, 0, $res.Count)
            } while (-not $res.EndOfMessage)
            $text = [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
            return ($text | ConvertFrom-Json)
        } finally {
            $cts.Dispose()
            $ms.Dispose()
        }
    }

    function Handle-CdpEvent {
        param($Msg)
        if (-not $Msg.PSObject.Properties["method"]) { return }
        switch ($Msg.method) {
            "Runtime.consoleAPICalled" {
                if ($Msg.params.type -eq "error") {
                    $txt = ($Msg.params.args | ForEach-Object { if ($_.value) { $_.value } elseif ($_.description) { $_.description } else { $_.type } }) -join " "
                    $script:consoleErrors.Add($txt)
                }
            }
            "Network.responseReceived" {
                if ($script:trackNetwork -and [int]$Msg.params.response.status -ge 400) {
                    $script:networkFailures.Add("$($Msg.params.response.status) $($Msg.params.response.url)")
                }
            }
            "Runtime.exceptionThrown" {
                $desc = $Msg.params.exceptionDetails.text
                if ($Msg.params.exceptionDetails.exception -and $Msg.params.exceptionDetails.exception.description) {
                    $desc += " | " + $Msg.params.exceptionDetails.exception.description
                }
                $script:exceptions.Add($desc)
            }
            "Fetch.requestPaused" {
                $reqId = $Msg.params.requestId
                $url = $Msg.params.request.url
                if ($url -like "*payroll-data.json*" -and $script:pendingFetchMode -eq "mock-data") {
                    [void](Send-CdpRaw "Fetch.fulfillRequest" @{
                        requestId = $reqId
                        responseCode = 200
                        responseHeaders = @(
                            @{ name = "Content-Type"; value = "application/json; charset=utf-8" }
                        )
                        body = $script:mockBodyBase64
                    })
                } elseif ($url -like "*payroll-data.json*" -and $script:pendingFetchMode -eq "fail-500") {
                    $errBytes = [System.Text.Encoding]::UTF8.GetBytes("Server Error")
                    [void](Send-CdpRaw "Fetch.fulfillRequest" @{
                        requestId = $reqId
                        responseCode = 500
                        responseHeaders = @(
                            @{ name = "Content-Type"; value = "text/plain" }
                        )
                        body = [Convert]::ToBase64String($errBytes)
                    })
                } else {
                    [void](Send-CdpRaw "Fetch.continueRequest" @{ requestId = $reqId })
                }
            }
        }
    }

    function Invoke-Cdp {
        param([string]$Method, [hashtable]$Params = @{})
        $targetId = Send-CdpRaw -Method $Method -Params $Params
        while ($true) {
            $msg = Read-CdpMessage
            if ($msg.PSObject.Properties["id"] -and [int]$msg.id -eq $targetId) {
                if ($msg.PSObject.Properties["error"]) {
                    throw "CDP error in $Method : $($msg.error.message)"
                }
                return $msg.result
            }
            Handle-CdpEvent $msg
        }
    }

    function Eval-Js {
        param([string]$Expression)
        $res = Invoke-Cdp "Runtime.evaluate" @{
            expression = $Expression
            returnByValue = $true
            awaitPromise = $true
        }
        if ($res.PSObject.Properties["exceptionDetails"]) {
            throw "JS error: $($res.exceptionDetails.text)"
        }
        if ($res.result.PSObject.Properties["value"]) {
            return $res.result.value
        }
        return $null
    }

    function Save-Screenshot {
        param([string]$FileName)
        Start-Sleep -Milliseconds 350
        $cap = Invoke-Cdp "Page.captureScreenshot" @{ format = "png" }
        $bytes = [Convert]::FromBase64String($cap.data)
        $out = Join-Path $ScreenshotDir $FileName
        [System.IO.File]::WriteAllBytes($out, $bytes)
        Write-Host "  [SHOT] $out ($($bytes.Length) bytes)" -ForegroundColor Cyan
    }

    function Set-SearchText {
        param([string]$Text)
        $jsonText = $Text | ConvertTo-Json -Compress
        [void](Eval-Js @"
(function(){
  const el = document.getElementById('employee-search');
  el.focus();
  el.value = $jsonText;
  el.dispatchEvent(new Event('input', { bubbles: true }));
})();
"@)
        Start-Sleep -Milliseconds 120
    }

    function Click-Suggestion {
        param([string]$ExactName)
        $jsonName = $ExactName | ConvertTo-Json -Compress
        return (Eval-Js @"
(function(){
  const items = Array.from(document.querySelectorAll('.suggestion-item'));
  const target = items.find(li => li.querySelector('.suggestion-name').textContent.trim() === $jsonName);
  if (!target) return false;
  target.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
  return true;
})();
"@)
    }

    [void](Invoke-Cdp "Page.enable")
    [void](Invoke-Cdp "Runtime.enable")
    [void](Invoke-Cdp "Network.enable")
    [void](Invoke-Cdp "Emulation.setDeviceMetricsOverride" @{ width = 1440; height = 900; deviceScaleFactor = 1; mobile = $false })

    [void](Invoke-Cdp "Page.navigate" @{ url = "$baseUrl/" })
    Start-Sleep -Milliseconds 1000

    # Ensure data loaded
    $ready = $false
    for ($i = 0; $i -lt 20; $i++) {
        $errHidden = Eval-Js "document.getElementById('load-error').hidden"
        if ($errHidden -eq $true) { $ready = $true; break }
        Start-Sleep -Milliseconds 200
    }
    Assert-True $ready "Portal loaded cleanly without error banner"
    Assert-True ((Eval-Js "document.getElementById('result-card').hidden") -eq $true) "Result card is hidden before selection"

    # Header logo, alignment, aspect-ratio, title & subtitle checks
    $hdrCheck = Eval-Js @'
(function(){
  const imgs = Array.from(document.querySelectorAll('.portal-header img.header-logo'));
  const agency = document.querySelector('.header-agency').getBoundingClientRect();
  const titleEl = document.querySelector('.portal-title');
  const subEl = document.querySelector('.portal-subtitle');
  if (imgs.length !== 2) return { ok: false, reason: 'count=' + imgs.length };
  const l = imgs[0].getBoundingClientRect();
  const r = imgs[1].getBoundingClientRect();
  const loaded = imgs.every(i => i.complete && i.naturalWidth > 0 && i.naturalHeight > 0);
  const ratioOk = Math.abs(l.width - l.height) <= 1 && Math.abs(r.width - r.height) <= 1;
  const orderOk = (l.right <= agency.left + 1) && (agency.right <= r.left + 1);
  const normTitle = titleEl.textContent.replace(/\s+/g, ' ').trim();
  const normSub = subEl.textContent.replace(/\s+/g, ' ').trim();
  return { ok: true, loaded, ratioOk, orderOk, normTitle, normSub, lw: l.width, lh: l.height, rw: r.width, rh: r.height };
})();
'@
    Assert-True ($hdrCheck.ok -and $hdrCheck.loaded) "Both header logo images loaded cleanly"
    Assert-True ($hdrCheck.ratioOk) "Both header logos preserve exact 1:1 aspect ratio ($($hdrCheck.lw)x$($hdrCheck.lh), $($hdrCheck.rw)x$($hdrCheck.rh))"
    Assert-True ($hdrCheck.orderOk) "Header logos are positioned cleanly left and right of centered branding"
    Assert-True ($hdrCheck.normTitle -ceq "ECOLA & SUBSIDY PAYROLL LOOKUP") "Header main title exact match: '$($hdrCheck.normTitle)'"
    Assert-True ($hdrCheck.normSub -ceq "4th Quarter of 2026") "Header subtitle exact match: '$($hdrCheck.normSub)'"

    # Christmas decorative layer checks
    $xmasCheck = Eval-Js @'
(function(){
  const required = ['#xmas-snow-canvas', '.xmas-santa', '.xmas-snowman', '.xmas-lights', '.xmas-ornament', '.xmas-bells', '.xmas-tree', '.xmas-gifts', '.xmas-wreath', '#xmas-greeting-text'];
  const missing = required.filter(sel => !document.querySelector(sel));
  const nonBlockSelectors = ['.xmas-layer', '#xmas-snow-canvas', '.xmas-garland-bar', '.xmas-sky-stage', '.xmas-ground-stage', '.xmas-card-wreath', '.xmas-snow-cap'];
  const blocked = nonBlockSelectors.filter(sel => {
    const el = document.querySelector(sel);
    return !el || getComputedStyle(el).pointerEvents !== 'none';
  });
  const greeting = document.getElementById('xmas-greeting-text').textContent.trim();
  return { missing, blocked, greeting };
})();
'@
    Assert-True ($xmasCheck.missing.Count -eq 0) "All Christmas decorative components present (missing: $($xmasCheck.missing -join ','))"
    Assert-True ($xmasCheck.blocked.Count -eq 0) "All Christmas animation layers have pointer-events: none"
    Assert-True ($xmasCheck.greeting.Length -gt 10) "Christmas greeting rendered: '$($xmasCheck.greeting)'"

    # Santa's Thank-You Banner checks
    $bannerCheck = Eval-Js @'
(function(){
  const santa = document.querySelector('.xmas-santa');
  const banner = document.querySelector('.xmas-santa-banner');
  const ropes = document.querySelector('.xmas-banner-ropes');
  const sleigh = document.querySelector('.xmas-santa-svg');
  const textEl = document.querySelector('.xmas-banner-text');
  if (!santa || !banner || !ropes || !sleigh || !textEl) return { ok: false };
  const b = banner.getBoundingClientRect();
  const s = sleigh.getBoundingClientRect();
  return {
    ok: true,
    inSanta: santa.contains(banner) && santa.contains(ropes) && santa.contains(sleigh),
    text: textEl.textContent.trim(),
    pointerNone: getComputedStyle(banner).pointerEvents === 'none',
    orderOk: b.right <= s.left + 40
  };
})();
'@
    Assert-True ($bannerCheck.ok -and $bannerCheck.inSanta) "Santa thank-you banner & ropes nested inside .xmas-santa train"
    Assert-True ($bannerCheck.text -ceq "Thank You LGU of Escalante City!") "Santa banner exact message: '$($bannerCheck.text)'"
    Assert-True ($bannerCheck.pointerNone -eq $true) "Santa banner has pointer-events: none"
    Assert-True ($bannerCheck.orderOk -eq $true) "Banner trails cleanly behind Santa's sleigh"

    # Capture mid-flight banner screenshot at 1440x900
    [void](Eval-Js @'
(function(){
  const s = document.querySelector('.xmas-santa');
  s.classList.remove('is-flying');
  s.style.opacity = '1';
  s.style.transform = 'translate3d(120px, 2px, 0)';
})();
'@)
    Save-Screenshot "audit-santa-banner.png"
    [void](Eval-Js @'
(function(){
  const s = document.querySelector('.xmas-santa');
  s.style.opacity = '';
  s.style.transform = '';
  s.classList.add('is-flying');
})();
'@)
    $ariaOk = Eval-Js "(function(){ const id = document.getElementById('employee-search').getAttribute('aria-controls'); const el = document.getElementById(id); return id === 'suggestions-listbox' && el && el.getAttribute('role') === 'listbox'; })()"
    Assert-True ($ariaOk -eq $true) "WAI-ARIA combobox aria-controls points to role='listbox'"
    Assert-True ($script:networkFailures.Count -eq 0) "Zero HTTP 4xx/5xx network errors on initial load (including favicon)"

    # Desktop home screenshot
    Save-Screenshot "desktop-home.png"

    # First name search
    Set-SearchText "elizabeth"
    $firstList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True ($firstList -contains "AGUIRRE, ELIZABETH R.") "First-name search 'elizabeth' finds 'AGUIRRE, ELIZABETH R.'"
    # Verify NO payroll cluster/number leaked in dropdown items for unique names
    $hasBadge = Eval-Js "document.querySelectorAll('.suggestion-disambiguator').length"
    Assert-True ($hasBadge -eq 0) "Unique-name autocomplete items show NO cluster/number before selection"
    Save-Screenshot "desktop-autocomplete.png"

    Assert-True (Click-Suggestion "AGUIRRE, ELIZABETH R.") "Clicked 'AGUIRRE, ELIZABETH R.' from autocomplete"
    Start-Sleep -Milliseconds 500
    Assert-True ((Eval-Js "document.getElementById('result-card').hidden") -eq $false) "Result card visible after selection"
    Assert-True ((Eval-Js "document.getElementById('result-name').textContent") -ceq "AGUIRRE, ELIZABETH R.") "Displayed name matches 'AGUIRRE, ELIZABETH R.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent") -ceq "District I") "Displayed cluster matches 'District I'"
    Assert-True ((Eval-Js "document.getElementById('result-number').textContent") -ceq "1") "Displayed payroll number matches '1'"
    $clearBtnInView = Eval-Js "(function(){ const r = document.getElementById('clear-search-btn').getBoundingClientRect(); return r.bottom <= window.innerHeight && r.top >= 0; })()"
    Assert-True ($clearBtnInView -eq $true) "Clear Search button fits above the fold on 1440x900 desktop"
    Save-Screenshot "desktop-result.png"

    # Clear Search button test
    [void](Eval-Js "document.getElementById('clear-search-btn').click()")
    Start-Sleep -Milliseconds 150
    Assert-True ((Eval-Js "document.getElementById('employee-search').value") -eq "") "Clear Search resets input field"
    Assert-True ((Eval-Js "document.getElementById('result-card').hidden") -eq $true) "Clear Search hides result card"
    Assert-True ((Eval-Js "document.activeElement.id") -eq "employee-search") "Clear Search returns focus to search input"

    # Middle name searches
    Set-SearchText "siang"
    Assert-True (Click-Suggestion "BABERA, DAISY SIANG C.") "Middle-name search 'siang' finds 'BABERA, DAISY SIANG C.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Kindergarten|6") "Verified BABERA, DAISY SIANG C. -> Kindergarten | 6"

    Set-SearchText "jumalon"
    Assert-True (Click-Suggestion "SEGARA, JENIFER JUMALON") "Middle-name search 'jumalon' finds 'SEGARA, JENIFER JUMALON'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Kindergarten|21") "Verified SEGARA, JENIFER JUMALON -> Kindergarten | 21"

    # Middle initial search
    Set-SearchText "aguirre r"
    $midInitList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True ($midInitList -contains "AGUIRRE, ELIZABETH R.") "Middle-initial search 'aguirre r' finds 'AGUIRRE, ELIZABETH R.'"

    # Last name searches
    Set-SearchText "villacastin"
    $vcList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True (($vcList -contains "VILLACASTIN, DANILO B.") -and ($vcList -contains "VILLACASTIN, ROY C")) "Last-name search 'villacastin' returns both Danilo B. and Roy C"
    Assert-True (Click-Suggestion "VILLACASTIN, DANILO B.") "Selected 'VILLACASTIN, DANILO B.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Newly Hired|162") "Verified VILLACASTIN, DANILO B. -> Newly Hired | 162"

    Set-SearchText "alpay"
    Assert-True (Click-Suggestion "ALPAY, JASON R.") "Last-name search 'alpay' finds 'ALPAY, JASON R.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Non-Teaching|1") "Verified ALPAY, JASON R. -> Non-Teaching | 1"

    # Partial name searches
    Set-SearchText "mahil"
    Assert-True ((Eval-Js "document.querySelectorAll('.suggestion-item').length") -gt 5) "Partial search 'mahil' returns multiple matches"
    Set-SearchText "delos"
    $delosList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True (($delosList -contains "DELOS REYES, LORELA E.") -and ($delosList -contains "DE LOS SANTOS, MYLA J.")) "Compact/partial search 'delos' finds both DELOS and DE LOS"

    # Diacritic-insensitive searches (Ñ, Ń, Ň)
    Set-SearchText "canete"
    $caneteList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True ($caneteList -contains "CANETE, HANNAH O") "Diacritic search 'canete' finds ASCII 'CANETE, HANNAH O'"
    Assert-True ($caneteList -contains "CA$([char]0x0143)ETE, MITCH FRASER L.") "Diacritic search 'canete' finds Ń-variant 'CAŃETE, MITCH FRASER L.'"
    Assert-True (Click-Suggestion "CA$([char]0x0143)ETE, MITCH FRASER L.") "Selected CAŃETE, MITCH FRASER L."
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Newly Hired|43") "Verified CAŃETE, MITCH FRASER L. -> Newly Hired | 43"

    Set-SearchText "senoron"
    Assert-True (Click-Suggestion "SE$([char]0x0147)ORON, APRIL M.") "Diacritic search 'senoron' finds Ň-variant 'SEŇORON, APRIL M.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Secondary|356") "Verified SEŇORON, APRIL M. -> Secondary | 356"

    Set-SearchText "mana"
    Assert-True (Click-Suggestion "MA$([char]0x0147)A, MELODY") "Diacritic search 'mana' finds Ň-variant 'MAŇA, MELODY'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Newly Hired|100") "Verified MAŇA, MELODY -> Newly Hired | 100"

    Set-SearchText "dela pena"
    $dpList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True (($dpList -contains "DELA PE$([char]0x00D1)A, FLORABELLE C.") -and ($dpList -contains "DELA PENA, JOVEL M.")) "Search 'dela pena' finds both Ñ and N variants"

    # Mixed capitalization, extra spaces, reversed order
    Set-SearchText "  eLiZaBeTh   aGuIrRe  "
    $revList = Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)"
    Assert-True ($revList -contains "AGUIRRE, ELIZABETH R.") "Reversed/mixed-case/extra-space query finds 'AGUIRRE, ELIZABETH R.'"

    # Punctuation & spacing quirks
    Set-SearchText "bloron arlene"
    Assert-True ((Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)") -contains "BLORON. ARLENE MAE M") "Quirk search 'bloron arlene' finds 'BLORON. ARLENE MAE M'"

    Set-SearchText "carambacan mylen"
    Assert-True ((Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)") -contains "CARAMBACAN,MYLEN") "Quirk search 'carambacan mylen' finds 'CARAMBACAN,MYLEN'"

    Set-SearchText "sabalde juvy"
    Assert-True ((Eval-Js "Array.from(document.querySelectorAll('.suggestion-name')).map(e => e.textContent)") -contains "SABALDE JUVY L.") "Quirk search 'sabalde juvy' finds 'SABALDE JUVY L.'"

    Set-SearchText "joeann"
    Assert-True (Click-Suggestion "EVA, J OE-ANN M.") "Compact quirk search 'joeann' finds 'EVA, J OE-ANN M.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "District I|86") "Verified EVA, J OE-ANN M. -> District I | 86"

    # Keyboard navigation test (ArrowDown + Enter)
    Set-SearchText "abibas"
    [void](Eval-Js @"
(function(){
  const el = document.getElementById('employee-search');
  el.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }));
  el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
})();
"@)
    Start-Sleep -Milliseconds 150
    Assert-True ((Eval-Js "document.getElementById('result-name').textContent") -ceq "ABIBAS, EUNILYN M.") "Keyboard ArrowDown+Enter selects 'ABIBAS, EUNILYN M.'"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "District II|1") "Verified ABIBAS, EUNILYN M. -> District II | 1"

    # Nonexistent employee test
    Set-SearchText "ZZZNONEXISTENT999"
    Assert-True ((Eval-Js "document.getElementById('no-results-box').hidden") -eq $false) "Nonexistent query displays friendly no-results message"
    Assert-True ((Eval-Js "document.getElementById('result-card').hidden") -eq $true) "Result card stays hidden on nonexistent query"

    # Responsive viewport overflow checks + Mobile screenshots
    # Focus-reopen test: close on outside click + blur, reopen on focus
    Set-SearchText "aguirre"
    [void](Eval-Js "document.getElementById('employee-search').blur(); document.querySelector('.portal-title').click();")
    Start-Sleep -Milliseconds 100
    Assert-True ((Eval-Js "document.getElementById('suggestions-panel').hidden") -eq $true) "Outside click closes autocomplete dropdown"
    $reopenDbg = Eval-Js "(function(){ const el = document.getElementById('employee-search'); el.focus(); el.dispatchEvent(new FocusEvent('focus')); return { hidden: document.getElementById('suggestions-panel').hidden, val: el.value, opts: document.querySelectorAll('.suggestion-item').length }; })()"
    Assert-True ($reopenDbg.hidden -eq $false -and $reopenDbg.opts -gt 0) "Focusing non-empty search input reopens autocomplete (val='$($reopenDbg.val)', opts=$($reopenDbg.opts))"

    # Full 9-Viewport Responsive & Overlap Audit
    Write-Host "`n=== 4b. 9-Viewport Responsive & Overlap Audit ==="
    $auditVps = @(
        @{name="1920x1080"; w=1920; h=1080; m=$false; shot="audit-1920x1080.png"},
        @{name="1366x768";  w=1366; h=768;  m=$false; shot="audit-1366x768.png"},
        @{name="1280x800";  w=1280; h=800;  m=$false; shot=$null},
        @{name="1024x768";  w=1024; h=768;  m=$false; shot=$null},
        @{name="768x1024";  w=768;  h=1024; m=$false; shot="audit-768x1024.png"},
        @{name="430x932";   w=430;  h=932;  m=$true;  shot=$null},
        @{name="390x844";   w=390;  h=844;  m=$true;  shot="audit-390x844.png"},
        @{name="360x800";   w=360;  h=800;  m=$true;  shot=$null},
        @{name="320x568";   w=320;  h=568;  m=$true;  shot="audit-320x568.png"}
    )
    foreach ($vp in $auditVps) {
        [void](Invoke-Cdp "Emulation.setDeviceMetricsOverride" @{ width = $vp.w; height = $vp.h; deviceScaleFactor = $(if ($vp.m) { 2 } else { 1 }); mobile = $vp.m })
        Start-Sleep -Milliseconds 180
        $vpRes = Eval-Js @'
(function(){
  const inp = document.getElementById('employee-search');
  inp.value = 'elizabeth';
  inp.dispatchEvent(new Event('input', {bubbles:true}));
  const dd = document.getElementById('suggestions-panel').getBoundingClientRect();
  const opt = document.querySelector('.suggestion-item');
  const optRect = opt ? opt.getBoundingClientRect() : null;
  if (opt) opt.dispatchEvent(new MouseEvent('mousedown', {button:0, bubbles:true, cancelable:true}));

  const W = window.innerWidth;
  const ov = (a,b) => !(a.right <= b.left+1 || a.left >= b.right-1 || a.bottom <= b.top+1 || a.top >= b.bottom-1);
  const imgs = Array.from(document.querySelectorAll('.portal-header img.header-logo'));
  const l = imgs[0].getBoundingClientRect();
  const r = imgs[1].getBoundingClientRect();
  const ag = document.querySelector('.header-agency').getBoundingClientRect();
  const title = document.querySelector('.portal-title').getBoundingClientRect();
  const sub = document.querySelector('.portal-subtitle').getBoundingClientRect();
  const sc = document.querySelector('.search-card').getBoundingClientRect();
  const rc = document.getElementById('result-card').getBoundingClientRect();
  const clr = document.getElementById('clear-search-btn').getBoundingClientRect();
  const cap = document.querySelector('.xmas-snow-cap').getBoundingClientRect();
  const garland = document.querySelector('.xmas-garland-bar').getBoundingClientRect();
  const edges = Array.from(document.querySelectorAll('.xmas-edge-decor')).filter(e => getComputedStyle(e).display !== 'none').map(e => e.getBoundingClientRect());

  const issues = [];
  if (document.documentElement.scrollWidth > W) issues.push('H_OVERFLOW=' + (document.documentElement.scrollWidth - W));
  if (l.left < 0 || r.right > W + 1) issues.push('LOGO_CLIP');
  if (Math.abs(l.width - l.height) > 1 || Math.abs(r.width - r.height) > 1) issues.push('LOGO_DISTORT');
  if (ov(l, ag) || ov(r, ag)) issues.push('LOGO_OVERLAPS_AGENCY');
  if (ov(l, title) || ov(r, title)) issues.push('LOGO_OVERLAPS_TITLE');
  if (ov(ag, title) || ov(title, sub)) issues.push('HEADER_TEXT_OVERLAP');
  if (ov(garland, l) || ov(garland, ag)) issues.push('GARLAND_OVERLAPS_HEADER');
  for (const ed of edges) {
    if (ov(ed, l) || ov(ed, r) || ov(ed, ag) || ov(ed, title)) issues.push('EDGE_OVERLAPS_HEADER');
  }
  if (sc.left < 0 || sc.right > W + 1 || rc.left < 0 || rc.right > W + 1) issues.push('CARD_CLIP');
  if (cap.left < sc.left - 1 || cap.right > sc.right + 1) issues.push('SNOWCAP_OVERHANG');
  if (dd.left < 0 || dd.right > W + 1) issues.push('DROPDOWN_CLIP');
  const rTag = document.querySelector('.result-tag').getBoundingClientRect();
  if (rTag.right > rc.right + 1 || rTag.left < rc.left - 1) issues.push('RESULT_TAG_CLIP');
  if (optRect && optRect.height < 44) issues.push('OPT_TOUCH_SMALL');
  if (clr.height < 44) issues.push('CLR_TOUCH_SMALL');
  return { issues };
})();
'@
        Assert-True ($vpRes.issues.Count -eq 0) "Viewport $($vp.name) clean ($($vpRes.issues -join ', '))"
        if ($vp.shot) {
            Save-Screenshot $vp.shot
        }
    }

    # Page refresh persistence test & Reduced-Motion check
    Write-Host "`n=== 4c. Refresh & Accessibility Checks ==="
    [void](Invoke-Cdp "Emulation.setDeviceMetricsOverride" @{ width = 1440; height = 900; deviceScaleFactor = 1; mobile = $false })
    [void](Invoke-Cdp "Page.reload")
    Start-Sleep -Milliseconds 800
    Set-SearchText "aguirre elizabeth"
    Assert-True (Click-Suggestion "AGUIRRE, ELIZABETH R.") "Lookup works immediately after full page reload"

    [void](Invoke-Cdp "Emulation.setEmulatedMedia" @{ features = @(@{ name = "prefers-reduced-motion"; value = "reduce" }) })
    Start-Sleep -Milliseconds 200
    $rmHidden = Eval-Js "getComputedStyle(document.querySelector('.xmas-santa')).display === 'none' && getComputedStyle(document.querySelector('.xmas-snowman')).display === 'none'"
    Assert-True ($rmHidden -eq $true) "prefers-reduced-motion hides flying Santa and running Snowman"
    [void](Invoke-Cdp "Emulation.setEmulatedMedia" @{ features = @(@{ name = "prefers-reduced-motion"; value = "no-preference" }) })

    # Disable network 4xx tracking before intentional HTTP 500 simulation
    $script:trackNetwork = $false

    # =========================================================================
    # 5. Edge-Case Tests via CDP Request Interception (Duplicate, Blank, 500)
    # =========================================================================
    Write-Host "`n=== 5. Edge-Case Tests (Mocked Data & Error Handling) ==="
    [void](Invoke-Cdp "Emulation.setDeviceMetricsOverride" @{ width = 1440; height = 900; deviceScaleFactor = 1; mobile = $false })
    [void](Invoke-Cdp "Fetch.enable" @{ patterns = @(@{ urlPattern = "*payroll-data.json*"; requestStage = "Request" }) })

    # 5a. Duplicate identical names + blank row + incomplete row
    $mockPayload = @{
        generatedAt = "2026-12-29"
        recordCount = 4
        records = @(
            @{ name = "   "; cluster = "District I"; payrollNumber = "99" },
            @{ name = "TEST, MARIA A."; cluster = "District I"; payrollNumber = "10" },
            @{ name = "TEST, MARIA A."; cluster = "Secondary"; payrollNumber = "20" },
            @{ name = "INCOMPLETE, JOSE"; cluster = ""; payrollNumber = "" }
        )
    } | ConvertTo-Json -Depth 5
    $script:mockBodyBase64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($mockPayload))
    $script:pendingFetchMode = "mock-data"
    [void](Invoke-Cdp "Page.navigate" @{ url = "$baseUrl/" })
    Start-Sleep -Milliseconds 800

    Set-SearchText "test maria"
    $dupCount = Eval-Js "document.querySelectorAll('.suggestion-item').length"
    Assert-True ($dupCount -eq 2) "Duplicate identical names both appear in autocomplete (count=$dupCount)"
    $dupBadges = Eval-Js "Array.from(document.querySelectorAll('.suggestion-disambiguator')).map(e => e.textContent)"
    Assert-True (($dupBadges -contains "District I") -and ($dupBadges -contains "Secondary")) "Duplicate names display distinguishing cluster badges"

    # Verify selecting the second identical-name record yields Secondary | 20
    [void](Eval-Js "document.querySelectorAll('.suggestion-item')[1].dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))")
    Start-Sleep -Milliseconds 200
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Secondary|20") "Selecting second duplicate yields its exact cluster & number (Secondary | 20)"

    # Verify incomplete record gets safe fallback without crashing
    Set-SearchText "incomplete jose"
    Assert-True (Click-Suggestion "INCOMPLETE, JOSE") "Incomplete record appears cleanly"
    Assert-True ((Eval-Js "document.getElementById('result-cluster').textContent + '|' + document.getElementById('result-number').textContent") -ceq "Not Specified|Not Assigned") "Incomplete record renders safe fallbacks"

    # 5b. HTTP 500 error handling + Retry recovery
    $script:pendingFetchMode = "fail-500"
    [void](Invoke-Cdp "Page.navigate" @{ url = "$baseUrl/" })
    $errShown = $false
    for ($wait = 0; $wait -lt 25; $wait++) {
        $isHidden = Eval-Js "document.getElementById('load-error').hidden"
        if ($isHidden -eq $false) { $errShown = $true; break }
        Start-Sleep -Milliseconds 150
    }
    Assert-True $errShown "HTTP 500 displays friendly error banner"

    $script:pendingFetchMode = $null # let Retry hit real server
    [void](Eval-Js "document.getElementById('retry-load-btn').click()")
    $recovered = $false
    for ($wait = 0; $wait -lt 25; $wait++) {
        $isHidden = Eval-Js "document.getElementById('load-error').hidden"
        if ($isHidden -eq $true) { $recovered = $true; break }
        Start-Sleep -Milliseconds 150
    }
    Assert-True $recovered "Retry button recovers from HTTP 500 and hides error banner"
    Set-SearchText "aguirre elizabeth"
    Assert-True (Click-Suggestion "AGUIRRE, ELIZABETH R.") "Lookup works immediately after Retry recovery"

    [void](Invoke-Cdp "Fetch.disable")

    # Note: one intentional console error from the simulated HTTP 500 test is expected
    $nonMockConsoleErrors = @($script:consoleErrors | Where-Object { $_ -notmatch "500" -and $_ -notmatch "Failed to load resource" })
    Assert-True ($nonMockConsoleErrors.Count -eq 0) "Zero unexpected console errors (got $($nonMockConsoleErrors.Count))"
    Assert-True ($script:exceptions.Count -eq 0) "Zero uncaught JS exceptions (got $($script:exceptions.Count))"

    $ws.Dispose()
} finally {
    if ($chromeProc -and -not $chromeProc.HasExited) {
        try { $chromeProc.Kill() } catch {}
    }
    Start-Sleep -Milliseconds 300
    if (Test-Path -LiteralPath $tempProfile) {
        Remove-Item -LiteralPath $tempProfile -Recurse -Force -ErrorAction SilentlyContinue
    }
    # Stop embedded server cleanly
    try {
        $psServer.Stop()
    } catch {}
    try {
        $runspace.Close()
        $runspace.Dispose()
    } catch {}
}

Write-Host "`n========================================="
Write-Host "QA SUMMARY: $passed passed, $failed failed"
Write-Host "========================================="
if ($failed -gt 0) {
    exit 1
}
