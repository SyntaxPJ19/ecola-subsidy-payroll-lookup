<#
.SYNOPSIS
    Updates the canonical HTTPS site URL and absolute Open Graph / Twitter image URLs
    inside public/index.html before deploying to a custom domain or final host URL.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\set-site-url.ps1 -SiteUrl "https://your-domain.gov.ph"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SiteUrl
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$cleanUrl = $SiteUrl.Trim().TrimEnd('/')
if ($cleanUrl -notmatch '^https://[a-zA-Z0-9.-]+(:\d+)?(/.*)?$') {
    throw "SiteUrl must be a valid absolute HTTPS URL (e.g. https://ecola-payroll.pages.dev)."
}

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$indexPath = Join-Path (Split-Path -Parent $scriptDir) "public\index.html"
if (-not (Test-Path -LiteralPath $indexPath)) {
    throw "Could not find $indexPath"
}

$html = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
$pageUrl = "$cleanUrl/"
$ogImgUrl = "$cleanUrl/assets/og-ecola-payroll-christmas.jpg"

$html = [regex]::Replace($html, '(<link\s+rel="canonical"\s+href=")[^"]+(")', "`${1}$pageUrl`$2")
$html = [regex]::Replace($html, '(<meta\s+property="og:url"\s+content=")[^"]+(")', "`${1}$pageUrl`$2")
$html = [regex]::Replace($html, '(<meta\s+property="og:image"\s+content=")[^"]+(")', "`${1}$ogImgUrl`$2")
$html = [regex]::Replace($html, '(<meta\s+property="og:image:secure_url"\s+content=")[^"]+(")', "`${1}$ogImgUrl`$2")
$html = [regex]::Replace($html, '(<meta\s+name="twitter:image"\s+content=")[^"]+(")', "`${1}$ogImgUrl`$2")

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($indexPath, $html, $utf8NoBom)

Write-Host "Updated canonical & social preview URLs in $indexPath:"
Write-Host "  Canonical / og:url : $pageUrl"
Write-Host "  OG / Twitter image : $ogImgUrl"
