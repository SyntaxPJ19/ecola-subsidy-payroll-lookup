<#
.SYNOPSIS
    Extracts employee payroll lookup records from an Excel (.xlsx) workbook
    into a sanitized JSON dataset containing ONLY name, cluster, and payrollNumber.

.DESCRIPTION
    Opens the source .xlsx workbook read-only without modifying it, locates Sheet1
    (or the first worksheet), dynamically detects the header row containing NAME,
    PAYROLL CLUSTER, and PAYROLL NUMBER, trims outer whitespace while preserving
    original spelling and characters, deduplicates exact duplicate triples, and
    writes UTF-8 JSON (without BOM) to the output path.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ExcelPath,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = "",

    [Parameter(Mandatory = $false)]
    [string]$SheetName = "Sheet1"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
    $OutputPath = Join-Path (Split-Path -Parent $scriptDir) "public\data\payroll-data.json"
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Escape-JsonString {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '""' }
    $sb = New-Object System.Text.StringBuilder ($Value.Length + 2)
    [void]$sb.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        switch ($ch) {
            '"'  { [void]$sb.Append('\"') }
            '\'  { [void]$sb.Append('\\') }
            "`b" { [void]$sb.Append('\b') }
            "`f" { [void]$sb.Append('\f') }
            "`n" { [void]$sb.Append('\n') }
            "`r" { [void]$sb.Append('\r') }
            "`t" { [void]$sb.Append('\t') }
            default {
                $code = [int][char]$ch
                if ($code -lt 0x20) {
                    [void]$sb.AppendFormat('\u{0:x4}', $code)
                } else {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Read-ZipXml {
    param(
        [System.IO.Compression.ZipArchive]$Zip,
        [string]$EntryPath
    )
    $normalized = $EntryPath.TrimStart('/') -replace '\\', '/'
    $entry = $Zip.GetEntry($normalized)
    if (-not $entry) {
        # Fallback case-insensitive lookup
        $entry = $Zip.Entries | Where-Object { $_.FullName -ieq $normalized } | Select-Object -First 1
    }
    if (-not $entry) { return $null }
    $stream = $entry.Open()
    try {
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        try {
            $xml = New-Object System.Xml.XmlDocument
            $xml.PreserveWhitespace = $true
            $xml.LoadXml($reader.ReadToEnd())
            return $xml
        } finally {
            $reader.Close()
        }
    } finally {
        $stream.Close()
    }
}

function Get-ColumnIndexFromRef {
    param([string]$CellRef)
    $letters = ($CellRef -replace '[0-9]', '').ToUpperInvariant()
    $index = 0
    foreach ($c in $letters.ToCharArray()) {
        $index = ($index * 26) + ([int][char]$c - [int][char]'A' + 1)
    }
    return $index
}

function Get-ColumnLetters {
    param([string]$CellRef)
    return ($CellRef -replace '[0-9]', '').ToUpperInvariant()
}

function Normalize-Header {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    return (($Text.Trim() -replace '\s+', ' ').ToUpperInvariant())
}

function Get-CellValue {
    param(
        [System.Xml.XmlElement]$Cell,
        [System.Xml.XmlNamespaceManager]$Ns,
        [string[]]$SharedStrings
    )
    $cellType = $Cell.GetAttribute("t")
    if ($cellType -eq "s") {
        $vNode = $Cell.SelectSingleNode("s:v", $Ns)
        if ($vNode -and $vNode.InnerText -ne "") {
            $idx = [int]$vNode.InnerText
            if ($idx -ge 0 -and $idx -lt $SharedStrings.Count) {
                return $SharedStrings[$idx]
            }
        }
        return ""
    } elseif ($cellType -eq "inlineStr") {
        $isNode = $Cell.SelectSingleNode("s:is", $Ns)
        if ($isNode) {
            $tNodes = $isNode.SelectNodes(".//s:t", $Ns)
            return (($tNodes | ForEach-Object { $_.InnerText }) -join "")
        }
        return ""
    } elseif ($cellType -eq "b") {
        $vNode = $Cell.SelectSingleNode("s:v", $Ns)
        if ($vNode) { return $(if ($vNode.InnerText -eq "1") { "TRUE" } else { "FALSE" }) }
        return ""
    } else {
        $vNode = $Cell.SelectSingleNode("s:v", $Ns)
        if ($vNode) { return $vNode.InnerText }
        return ""
    }
}

if (-not (Test-Path -LiteralPath $ExcelPath)) {
    throw "Source Excel file not found: $ExcelPath"
}

Write-Host "Opening workbook (read-only): $ExcelPath"
$fileStream = [System.IO.File]::Open($ExcelPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
try {
    $zip = New-Object System.IO.Compression.ZipArchive($fileStream, [System.IO.Compression.ZipArchiveMode]::Read)
    try {
        # 1. Locate worksheet via workbook.xml + workbook.xml.rels
        $workbookXml = Read-ZipXml -Zip $zip -EntryPath "xl/workbook.xml"
        if (-not $workbookXml) { throw "Missing xl/workbook.xml in workbook." }

        $relsXml = Read-ZipXml -Zip $zip -EntryPath "xl/_rels/workbook.xml.rels"
        if (-not $relsXml) { throw "Missing xl/_rels/workbook.xml.rels in workbook." }

        $wbNs = New-Object System.Xml.XmlNamespaceManager($workbookXml.NameTable)
        $wbNs.AddNamespace("s", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")
        $wbNs.AddNamespace("r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships")

        $sheetNodes = $workbookXml.SelectNodes("//s:sheets/s:sheet", $wbNs)
        if (-not $sheetNodes -or $sheetNodes.Count -eq 0) {
            throw "No worksheets found in workbook."
        }

        $targetSheet = $sheetNodes | Where-Object { $_.GetAttribute("name") -ieq $SheetName } | Select-Object -First 1
        if (-not $targetSheet) {
            $targetSheet = $sheetNodes[0]
            Write-Warning "Sheet '$SheetName' not found; using first worksheet '$($targetSheet.GetAttribute('name'))'."
        }

        $relId = $targetSheet.GetAttribute("id", "http://schemas.openxmlformats.org/officeDocument/2006/relationships")
        $relNs = New-Object System.Xml.XmlNamespaceManager($relsXml.NameTable)
        $relNs.AddNamespace("rel", "http://schemas.openxmlformats.org/package/2006/relationships")
        $relNode = $relsXml.SelectSingleNode("//rel:Relationship[@Id='$relId']", $relNs)
        if (-not $relNode) { throw "Relationship '$relId' not found for worksheet." }

        $targetPath = $relNode.GetAttribute("Target")
        if (-not $targetPath.StartsWith("/")) {
            if (-not $targetPath.StartsWith("xl/")) {
                $targetPath = "xl/" + $targetPath.TrimStart("./")
            }
        }
        $sheetLabel = $targetSheet.GetAttribute("name")
        Write-Host "Reading worksheet '$sheetLabel' ($targetPath)"

        # 2. Load shared strings (supports rich text runs <r><t>)
        $sharedStrings = @()
        $ssXml = Read-ZipXml -Zip $zip -EntryPath "xl/sharedStrings.xml"
        if ($ssXml) {
            $ssNs = New-Object System.Xml.XmlNamespaceManager($ssXml.NameTable)
            $ssNs.AddNamespace("s", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")
            $siNodes = $ssXml.SelectNodes("//s:si", $ssNs)
            $sharedList = New-Object System.Collections.Generic.List[string] ($siNodes.Count)
            foreach ($si in $siNodes) {
                $tNodes = $si.SelectNodes(".//s:t", $ssNs)
                $combined = ($tNodes | ForEach-Object { $_.InnerText }) -join ""
                $sharedList.Add($combined)
            }
            $sharedStrings = $sharedList.ToArray()
        }

        # 3. Parse worksheet rows
        $sheetXml = Read-ZipXml -Zip $zip -EntryPath $targetPath
        if (-not $sheetXml) { throw "Could not read worksheet XML: $targetPath" }

        $shNs = New-Object System.Xml.XmlNamespaceManager($sheetXml.NameTable)
        $shNs.AddNamespace("s", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")
        $rowNodes = $sheetXml.SelectNodes("//s:sheetData/s:row", $shNs)

        # 4. Dynamically detect header row within first 10 rows
        $headerRowNum = -1
        $nameCol = $null
        $clusterCol = $null
        $numberCol = $null

        foreach ($row in $rowNodes) {
            $rNum = [int]$row.GetAttribute("r")
            if ($rNum -gt 10) { break }

            $candName = $null
            $candCluster = $null
            $candNumber = $null

            foreach ($cell in $row.SelectNodes("s:c", $shNs)) {
                $val = Normalize-Header (Get-CellValue -Cell $cell -Ns $shNs -SharedStrings $sharedStrings)
                $col = Get-ColumnLetters $cell.GetAttribute("r")
                if ($val -eq "NAME") { $candName = $col }
                elseif ($val -eq "PAYROLL CLUSTER") { $candCluster = $col }
                elseif ($val -eq "PAYROLL NUMBER") { $candNumber = $col }
            }

            if ($candName -and $candCluster -and $candNumber) {
                $headerRowNum = $rNum
                $nameCol = $candName
                $clusterCol = $candCluster
                $numberCol = $candNumber
                break
            }
        }

        if ($headerRowNum -lt 1) {
            throw "Could not detect header row containing NAME, PAYROLL CLUSTER, and PAYROLL NUMBER in the first 10 rows."
        }

        Write-Host "Detected headers on row $headerRowNum -> NAME=$nameCol, PAYROLL CLUSTER=$clusterCol, PAYROLL NUMBER=$numberCol"

        # 5. Extract ONLY the 3 required columns
        $records = New-Object System.Collections.Generic.List[object]
        $seenExact = New-Object System.Collections.Generic.HashSet[string]
        $nameCounts = @{}
        $skippedBlank = 0
        $incompleteCount = 0
        $dedupedExact = 0

        foreach ($row in $rowNodes) {
            $rNum = [int]$row.GetAttribute("r")
            if ($rNum -le $headerRowNum) { continue }

            $rawName = ""
            $rawCluster = ""
            $rawNumber = ""

            foreach ($cell in $row.SelectNodes("s:c", $shNs)) {
                $col = Get-ColumnLetters $cell.GetAttribute("r")
                if ($col -eq $nameCol) {
                    $rawName = Get-CellValue -Cell $cell -Ns $shNs -SharedStrings $sharedStrings
                } elseif ($col -eq $clusterCol) {
                    $rawCluster = Get-CellValue -Cell $cell -Ns $shNs -SharedStrings $sharedStrings
                } elseif ($col -eq $numberCol) {
                    $rawNumber = Get-CellValue -Cell $cell -Ns $shNs -SharedStrings $sharedStrings
                }
            }

            $name = if ($null -ne $rawName) { $rawName.Trim() } else { "" }
            $cluster = if ($null -ne $rawCluster) { $rawCluster.Trim() } else { "" }
            $payrollNumber = if ($null -ne $rawNumber) { $rawNumber.Trim() } else { "" }

            # Skip completely blank rows
            if ($name -eq "" -and $cluster -eq "" -and $payrollNumber -eq "") {
                $skippedBlank++
                continue
            }

            # Skip rows missing employee name (cannot be searched)
            if ($name -eq "") {
                $incompleteCount++
                Write-Warning "Row $rNum skipped: missing employee name."
                continue
            }

            if ($cluster -eq "" -or $payrollNumber -eq "") {
                $incompleteCount++
                Write-Warning "Row $rNum has incomplete payroll fields for '$name' (cluster='$cluster', number='$payrollNumber')."
            }

            # Deduplicate exact identical (canonicalName, cluster, payrollNumber) triples only
            $canonName = ($name -replace '\s+', ' ').ToUpperInvariant()
            $exactKey = "$canonName|$($cluster.ToUpperInvariant())|$($payrollNumber.ToUpperInvariant())"
            if (-not $seenExact.Add($exactKey)) {
                $dedupedExact++
                continue
            }

            if ($nameCounts.ContainsKey($canonName)) {
                $nameCounts[$canonName] = $nameCounts[$canonName] + 1
            } else {
                $nameCounts[$canonName] = 1
            }

            $records.Add([PSCustomObject]@{
                name = $name
                cluster = $cluster
                payrollNumber = $payrollNumber
            })
        }

        $duplicateNameGroups = @($nameCounts.GetEnumerator() | Where-Object { $_.Value -gt 1 }).Count

        # 6. Serialize strictly to sanitized UTF-8 JSON without BOM
        $outDir = Split-Path -Parent $OutputPath
        if (-not (Test-Path -LiteralPath $outDir)) {
            New-Item -ItemType Directory -Path $outDir -Force | Out-Null
        }

        $generatedAt = (Get-Date).ToString("yyyy-MM-dd")
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine("{")
        [void]$sb.AppendLine("  `"generatedAt`": $(Escape-JsonString $generatedAt),")
        [void]$sb.AppendLine("  `"recordCount`": $($records.Count),")
        [void]$sb.AppendLine("  `"records`": [")
        for ($i = 0; $i -lt $records.Count; $i++) {
            $rec = $records[$i]
            $comma = if ($i -lt ($records.Count - 1)) { "," } else { "" }
            $line = "    {`"name`": $(Escape-JsonString $rec.name), `"cluster`": $(Escape-JsonString $rec.cluster), `"payrollNumber`": $(Escape-JsonString $rec.payrollNumber)}$comma"
            [void]$sb.AppendLine($line)
        }
        [void]$sb.AppendLine("  ]")
        [void]$sb.AppendLine("}")

        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($OutputPath, $sb.ToString(), $utf8NoBom)

        Write-Host ""
        Write-Host "=== Extraction Summary ==="
        Write-Host "Output file          : $OutputPath"
        Write-Host "Total records written: $($records.Count)"
        Write-Host "Blank rows skipped   : $skippedBlank"
        Write-Host "Incomplete rows      : $incompleteCount"
        Write-Host "Exact duplicates rm  : $dedupedExact"
        Write-Host "Duplicate name groups: $duplicateNameGroups"
        Write-Host ""
        Write-Host "=== Cluster Breakdown ==="
        $records | Group-Object cluster | Sort-Object Name | ForEach-Object {
            Write-Host ("  {0,-16} : {1}" -f $_.Name, $_.Count)
        }
    } finally {
        $zip.Dispose()
    }
} finally {
    $fileStream.Close()
}
