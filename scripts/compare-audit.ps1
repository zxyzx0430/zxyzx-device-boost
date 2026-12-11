<#
.SYNOPSIS
    zxyzx-device-boost v3.0 - Native PowerShell Before/After Benchmark Comparator (Zero Python Dependency).
.DESCRIPTION
    Reads before.json and after.json produced by win-audit.ps1 and outputs an exact
    Markdown Before/After comparison table (or JSON with -AsJson). 100% pure ASCII for PS 5.1 safety.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Before,
    [Parameter(Mandatory = $true)][string]$After,
    [switch]$AsJson
)

$ErrorActionPreference = "Stop"

function Resolve-SafePath {
    param([string]$P)
    $e = [Environment]::ExpandEnvironmentVariables($P)
    if (-not [System.IO.Path]::IsPathRooted($e)) {
        $e = Join-Path (Get-Location).Path $e
    }
    return $e
}

$bPath = Resolve-SafePath -P $Before
$aPath = Resolve-SafePath -P $After
$b = Get-Content -LiteralPath $bPath -Raw -Encoding UTF8 | ConvertFrom-Json
$a = Get-Content -LiteralPath $aPath -Raw -Encoding UTF8 | ConvertFrom-Json

if ($b.meta.tool -ne "zxyzx-device-boost/win-audit" -or $a.meta.tool -ne "zxyzx-device-boost/win-audit") {
    Write-Error "Platform mismatch or invalid win-audit JSON."
    exit 2
}

function Sum-BrowserWs {
    param($brObj)
    if ($null -eq $brObj) { return $null }
    $sum = 0.0
    $found = $false
    foreach ($p in $brObj.PSObject.Properties) {
        if ($p.Value -and $null -ne $p.Value.total_ws_mb) {
            $sum += [double]$p.Value.total_ws_mb
            $found = $true
        }
    }
    if ($found) { return [Math]::Round($sum, 1) } else { return $null }
}

function Count-Startup {
    param($stObj)
    if ($null -eq $stObj) { return $null }
    $c = 0
    foreach ($k in @("run_keys", "startup_folders", "non_ms_tasks")) {
        if ($stObj.$k) { $c += @($stObj.$k).Count }
    }
    return $c
}

function Format-Delta {
    param($bv, $av, [string]$unit, [bool]$lowerBetter)
    if ($null -eq $bv -or $null -eq $av) { return "-" }
    try {
        $bn = [double]$bv
        $an = [double]$av
    } catch { return "-" }
    $diff = [Math]::Round($an - $bn, 2)
    $sign = if ($diff -gt 0) { "+" } else { "" }
    $pct = if ($bn -ne 0) { " ($sign$([Math]::Round(($diff / $bn) * 100, 1))%)" } else { "" }
    $verdict = if ([Math]::Abs($diff) -lt 0.0001) { "unchanged" }
               elseif (($diff -lt 0 -and $lowerBetter) -or ($diff -gt 0 -and -not $lowerBetter)) { "improved" }
               else { "regressed" }
    $u = if ($unit) { " $unit" } else { "" }
    return "$sign$diff$u$pct | $verdict"
}

$rows = @(
    [ordered]@{ metric = "RAM Used (%)"; before = $b.hardware_storage.data.ram_used_pct; after = $a.hardware_storage.data.ram_used_pct; unit = "%"; lower = $true },
    [ordered]@{ metric = "RAM Free (GB)"; before = $b.hardware_storage.data.ram_free_gb; after = $a.hardware_storage.data.ram_free_gb; unit = "GB"; lower = $false },
    [ordered]@{ metric = "Process Count"; before = $b.hardware_storage.data.process_count; after = $a.hardware_storage.data.process_count; unit = ""; lower = $true },
    [ordered]@{ metric = "Gateway Ping Median"; before = $b.network.data.ping_gateway.median_ms; after = $a.network.data.ping_gateway.median_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "Public Ping Median"; before = $b.network.data.ping_public.median_ms; after = $a.network.data.ping_public.median_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "DNS Latency Median"; before = $b.network.data.dns_latency_ms.median_ms; after = $a.network.data.dns_latency_ms.median_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "Bufferbloat Delta"; before = $b.network.data.bufferbloat.delta_public_ms; after = $a.network.data.bufferbloat.delta_public_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "Browser Total WS"; before = (Sum-BrowserWs $b.browsers.data); after = (Sum-BrowserWs $a.browsers.data); unit = "MB"; lower = $true },
    [ordered]@{ metric = "Startup & Non-MS Tasks"; before = (Count-Startup $b.startup_tasks.data); after = (Count-Startup $a.startup_tasks.data); unit = ""; lower = $true },
    [ordered]@{ metric = "User Temp Size"; before = $b.storage_pagefile.data.user_temp_mb; after = $a.storage_pagefile.data.user_temp_mb; unit = "MB"; lower = $true }
)

$outRows = @($rows | ForEach-Object {
    [ordered]@{
        metric = $_.metric
        before = $_.before
        after = $_.after
        unit = $_.unit
        delta = (Format-Delta -bv $_.before -av $_.after -unit $_.unit -lowerBetter $_.lower)
    }
})

if ($AsJson) {
    Write-Output (([ordered]@{ tool = $b.meta.tool; metrics = $outRows }) | ConvertTo-Json -Depth 6)
    exit 0
}

Write-Output "### Before vs After Benchmark (win-audit)"
Write-Output ""
Write-Output "| Metric | Before | After | Delta |"
Write-Output "| :--- | :--- | :--- | :--- |"
foreach ($r in $outRows) {
    $bvStr = if ($null -ne $r.before) { "$($r.before) $($r.unit)".Trim() } else { "N/A" }
    $avStr = if ($null -ne $r.after) { "$($r.after) $($r.unit)".Trim() } else { "N/A" }
    Write-Output "| $($r.metric) | $bvStr | $avStr | $($r.delta) |"
}
