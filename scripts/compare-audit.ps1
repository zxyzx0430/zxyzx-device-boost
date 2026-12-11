<#
.SYNOPSIS
    zxyzx-device-boost v3.2 - Native PowerShell Before/After Benchmark Comparator (Zero Python Dependency).
.DESCRIPTION
    Reads before.json and after.json produced by win-audit.ps1 (schema 3.x, with fallbacks for
    2.x) and outputs an exact Markdown comparison table or JSON with -AsJson.
    100% pure ASCII for PS 5.1 safety.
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

function Get-Disk {
    param($Hw, [string]$Letter)
    foreach ($d in @($Hw.logical_disks)) {
        if ($d -and ([string]$d.drive).ToUpper().StartsWith($Letter.ToUpper())) { return $d }
    }
    return $null
}

function Get-Number {
    param($Value)
    if ($null -eq $Value) { return $null }
    try { return [double]$Value } catch { return $null }
}

function Sum-BrowserCache {
    param($Br)
    if ($null -eq $Br) { return $null }
    $sum = 0.0
    $found = $false
    foreach ($key in @("chrome", "edge")) {
        $entry = $Br.$key
        if ($entry -and $entry.caches_mb) {
            foreach ($p in $entry.caches_mb.PSObject.Properties) {
                $sum += [double]$p.Value
                $found = $true
            }
        }
    }
    if ($found) { return [Math]::Round($sum, 1) }
    return $null
}

function Sum-BrowserWs {
    param($Br)
    if ($null -eq $Br) { return $null }
    $sum = 0.0
    $found = $false
    foreach ($key in @("chrome", "edge")) {
        $entry = $Br.$key
        if ($entry -and $null -ne $entry.total_ws_mb) {
            $sum += [double]$entry.total_ws_mb
            $found = $true
        }
    }
    if ($found) { return [Math]::Round($sum, 1) }
    return $null
}

function Get-WebView2Ws {
    param($Br)
    if ($Br -and $Br.webview2 -and $null -ne $Br.webview2.total_ws_mb) { return [double]$Br.webview2.total_ws_mb }
    return $null
}

function Count-RunItems {
    param($St)
    if ($null -eq $St) { return $null }
    if ($null -ne $St.registry_run_count) { return [int]$St.registry_run_count }
    if ($null -ne $St.registry_run_items) { return @($St.registry_run_items).Count }
    if ($null -ne $St.run_keys) { return @($St.run_keys).Count }
    return $null
}

function Count-StartupFolders {
    param($St)
    if ($null -eq $St) { return $null }
    if ($null -ne $St.startup_folder_count) { return [int]$St.startup_folder_count }
    if ($null -ne $St.startup_folders) { return @($St.startup_folders).Count }
    return $null
}

function Count-ThirdPartyTasks {
    param($St)
    if ($null -eq $St) { return $null }
    if ($null -ne $St.third_party_tasks_count) { return [int]$St.third_party_tasks_count }
    if ($null -ne $St.third_party_tasks) { return @($St.third_party_tasks).Count }
    if ($null -ne $St.non_ms_tasks) { return @($St.non_ms_tasks).Count }
    return $null
}

function Get-Pagefile {
    param($Sp, [string]$Letter)
    foreach ($p in @($Sp.pagefiles)) {
        if ($p -and ([string]$p.name).ToUpper().StartsWith($Letter.ToUpper())) { return $p }
    }
    return $null
}

function Get-DnsMedian {
    param($Net)
    if ($null -eq $Net -or $null -eq $Net.dns_latency_ms) { return $null }
    if ($null -ne $Net.dns_latency_ms.median_ms) { return $Net.dns_latency_ms.median_ms }
    if ($null -ne $Net.dns_latency_ms.median) { return $Net.dns_latency_ms.median }
    return $null
}

function Get-OsEol {
    param($Hw)
    if ($Hw.os_support -and $Hw.os_support.status -eq "eol") { return 1 }
    return 0
}

function Format-Delta {
    param($bv, $av, [string]$unit, [bool]$lowerBetter)
    if ($null -eq $bv -or $null -eq $av) { return "-" }
    try {
        $bn = [double]$bv
        $an = [double]$av
    } catch { return "-" }
    $diff = [Math]::Round($an - $bn, 2)
    if ([Math]::Abs($diff) -lt 0.0001) { return "unchanged" }
    $sign = if ($diff -gt 0) { "+" } else { "" }
    $pct = if ($bn -ne 0) { " ($sign$([Math]::Round(($diff / $bn) * 100, 1))%)" } else { "" }
    $verdict = if (($diff -lt 0 -and $lowerBetter) -or ($diff -gt 0 -and -not $lowerBetter)) { "improved" } else { "regressed" }
    $u = if ($unit) { " $unit" } else { "" }
    return "$sign$diff$u$pct | $verdict"
}

$bhw = $b.hardware_storage.data
$ahw = $a.hardware_storage.data
$bnet = $b.network.data
$anet = $a.network.data
$bbr = $b.browsers.data
$abr = $a.browsers.data
$bst = $b.startup_tasks.data
$ast = $a.startup_tasks.data
$bsp = $b.storage_pagefile.data
$asp = $a.storage_pagefile.data
$bC = Get-Disk -Hw $bhw -Letter "C:"
$aC = Get-Disk -Hw $ahw -Letter "C:"
$bD = Get-Disk -Hw $bhw -Letter "D:"
$aD = Get-Disk -Hw $ahw -Letter "D:"
$bPfD = Get-Pagefile -Sp $bsp -Letter "D:"
$aPfD = Get-Pagefile -Sp $asp -Letter "D:"

$rows = @(
    [ordered]@{ metric = "C: Free (GB)"; before = $(if ($bC) { $bC.free_gb } else { $null }); after = $(if ($aC) { $aC.free_gb } else { $null }); unit = "GB"; lower = $false },
    [ordered]@{ metric = "C: Free (%)"; before = $(if ($bC) { $bC.free_pct } else { $null }); after = $(if ($aC) { $aC.free_pct } else { $null }); unit = "%"; lower = $false },
    [ordered]@{ metric = "D: Free (GB)"; before = $(if ($bD) { $bD.free_gb } else { $null }); after = $(if ($aD) { $aD.free_gb } else { $null }); unit = "GB"; lower = $false },
    [ordered]@{ metric = "RAM Used (%)"; before = $bhw.ram_used_pct; after = $ahw.ram_used_pct; unit = "%"; lower = $true },
    [ordered]@{ metric = "RAM Free (GB)"; before = $bhw.ram_free_gb; after = $ahw.ram_free_gb; unit = "GB"; lower = $false },
    [ordered]@{ metric = "Commit Free (GB)"; before = $(if ($bhw.commit) { $bhw.commit.free_gb } else { $null }); after = $(if ($ahw.commit) { $ahw.commit.free_gb } else { $null }); unit = "GB"; lower = $false },
    [ordered]@{ metric = "Commit Free (%)"; before = $(if ($bhw.commit) { $bhw.commit.free_pct } else { $null }); after = $(if ($ahw.commit) { $ahw.commit.free_pct } else { $null }); unit = "%"; lower = $false },
    [ordered]@{ metric = "Process Count"; before = $bhw.process_count; after = $ahw.process_count; unit = ""; lower = $true },
    [ordered]@{ metric = "HKCU/HKLM Run Items"; before = (Count-RunItems $bst); after = (Count-RunItems $ast); unit = ""; lower = $true },
    [ordered]@{ metric = "Startup Folder Items"; before = (Count-StartupFolders $bst); after = (Count-StartupFolders $ast); unit = ""; lower = $true },
    [ordered]@{ metric = "Non-Microsoft Tasks"; before = (Count-ThirdPartyTasks $bst); after = (Count-ThirdPartyTasks $ast); unit = ""; lower = $true },
    [ordered]@{ metric = "User Temp Total"; before = $bsp.user_temp_mb; after = $asp.user_temp_mb; unit = "MB"; lower = $true },
    [ordered]@{ metric = "User Temp Reclaimable"; before = $bsp.user_temp_reclaimable_mb; after = $asp.user_temp_reclaimable_mb; unit = "MB"; lower = $true },
    [ordered]@{ metric = "Browser Cache"; before = (Sum-BrowserCache $bbr); after = (Sum-BrowserCache $abr); unit = "MB"; lower = $true },
    [ordered]@{ metric = "Chrome/Edge WS"; before = (Sum-BrowserWs $bbr); after = (Sum-BrowserWs $abr); unit = "MB"; lower = $true },
    [ordered]@{ metric = "WebView2 WS"; before = (Get-WebView2Ws $bbr); after = (Get-WebView2Ws $abr); unit = "MB"; lower = $true },
    [ordered]@{ metric = "Gateway Ping Median"; before = $bnet.ping_gateway.median_ms; after = $anet.ping_gateway.median_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "Public Ping Median"; before = $bnet.ping_public.median_ms; after = $anet.ping_public.median_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "DNS Resolve Median"; before = (Get-DnsMedian $bnet); after = (Get-DnsMedian $anet); unit = "ms"; lower = $true },
    [ordered]@{ metric = "Bufferbloat Delta"; before = $bnet.bufferbloat.delta_public_ms; after = $anet.bufferbloat.delta_public_ms; unit = "ms"; lower = $true },
    [ordered]@{ metric = "Wi-Fi Signal"; before = $bnet.wifi.signal_pct; after = $anet.wifi.signal_pct; unit = "%"; lower = $false },
    [ordered]@{ metric = "Wi-Fi Link (RX)"; before = $bnet.wifi.rx_mbps; after = $anet.wifi.rx_mbps; unit = "Mbps"; lower = $false },
    [ordered]@{ metric = "D: Pagefile Allocated"; before = $(if ($bPfD) { $bPfD.allocated_base_mb } else { $null }); after = $(if ($aPfD) { $aPfD.allocated_base_mb } else { $null }); unit = "MB"; lower = $false },
    [ordered]@{ metric = "D: Pagefile Used"; before = $(if ($bPfD) { $bPfD.current_usage_mb } else { $null }); after = $(if ($aPfD) { $aPfD.current_usage_mb } else { $null }); unit = "MB"; lower = $true },
    [ordered]@{ metric = "GPU Driver Errors (7d)"; before = $bhw.gpu_error_events_7d; after = $ahw.gpu_error_events_7d; unit = ""; lower = $true },
    [ordered]@{ metric = "Battery Wear (%)"; before = $(if ($bhw.battery_health) { $bhw.battery_health.wear_pct } else { $null }); after = $(if ($ahw.battery_health) { $ahw.battery_health.wear_pct } else { $null }); unit = "%"; lower = $true }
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

$warnings = New-Object System.Collections.Generic.List[string]
if ($b.meta.scenario -ne $a.meta.scenario) { $warnings.Add("Scenario mismatch: before=$($b.meta.scenario) after=$($a.meta.scenario)") }
if ($b.safety_stop.triggered -or $a.safety_stop.triggered) { $warnings.Add("Safety Stop was triggered in one of the runs.") }
foreach ($alert in @($b.risk_alerts) + @($a.risk_alerts)) {
    if ($alert -and $alert.level -eq "warning") {
        $msg = "[$($alert.code)] $($alert.message)"
        if (-not $warnings.Contains($msg)) { $warnings.Add($msg) }
    }
}
if ($b.network.data.bufferbloat -and $b.network.data.bufferbloat.confidence -eq "low") {
    $warnings.Add("Bufferbloat sample used low-confidence settings; treat the delta as directional only.")
}

if ($AsJson) {
    Write-Output (([ordered]@{
        tool = $b.meta.tool
        schema_version = $b.meta.schema_version
        warnings = @($warnings)
        metrics = $outRows
    }) | ConvertTo-Json -Depth 6)
    exit 0
}

Write-Output "### Before vs After Benchmark (win-audit $($b.meta.schema_version))"
Write-Output ""
foreach ($w in $warnings) { Write-Output "> [!] $w"; Write-Output "" }
Write-Output "| Metric | Before | After | Delta |"
Write-Output "| :--- | :--- | :--- | :--- |"
foreach ($r in $outRows) {
    $bvStr = if ($null -ne $r.before) { "$($r.before) $($r.unit)".Trim() } else { "N/A" }
    $avStr = if ($null -ne $r.after) { "$($r.after) $($r.unit)".Trim() } else { "N/A" }
    Write-Output "| $($r.metric) | $bvStr | $avStr | $($r.delta) |"
}
