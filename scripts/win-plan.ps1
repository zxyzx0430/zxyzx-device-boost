<#
.SYNOPSIS
    zxyzx-device-boost v3.2 - Read-only action planner.
.DESCRIPTION
    Reads a win-audit JSON file and proposes whitelisted actions with reasons and expected gain.
    Never changes system state. Actions that require explicit user choice (startup items,
    scheduled tasks) are returned as candidates, not auto-selected.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Audit,
    [switch]$AsJson
)

$ErrorActionPreference = "Stop"
$ScriptVersion = "3.2.0"

function Resolve-SafePath {
    param([string]$P)
    $e = [Environment]::ExpandEnvironmentVariables($P)
    if (-not [System.IO.Path]::IsPathRooted($e)) { $e = Join-Path (Get-Location).Path $e }
    return [System.IO.Path]::GetFullPath($e)
}

function Get-DirSizeMB {
    param([string]$Path, [int]$TimeBudgetMs = 15000)
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer) { return [Math]::Round($item.Length / 1MB, 2) }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $sum = 0.0
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0 -and $sw.ElapsedMilliseconds -lt $TimeBudgetMs) {
        $dir = $stack.Pop()
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
                try { $sum += (New-Object System.IO.FileInfo($f)).Length } catch {}
            }
        } catch {}
        try {
            foreach ($sub in [System.IO.Directory]::EnumerateDirectories($dir)) {
                try {
                    $di = New-Object System.IO.DirectoryInfo($sub)
                    if (-not ($di.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { $stack.Push($sub) }
                } catch {}
            }
        } catch {}
    }
    return [Math]::Round($sum / 1MB, 2)
}

$auditPath = Resolve-SafePath -P $Audit
if (-not (Test-Path -LiteralPath $auditPath)) {
    Write-Output (([ordered]@{ status = "error"; error = "Audit file not found: $auditPath" }) | ConvertTo-Json -Depth 4)
    exit 1
}
$a = Get-Content -LiteralPath $auditPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($a.meta.tool -ne "zxyzx-device-boost/win-audit") {
    Write-Output (([ordered]@{ status = "error"; error = "Not a win-audit JSON file." }) | ConvertTo-Json -Depth 4)
    exit 2
}

$root = if ($a.probes) { $a.probes } else { $a }
$hw = $root.hardware_storage.data
$net = $root.network.data
$br = $root.browsers.data
$st = $root.startup_tasks.data
$dsk = $root.storage_pagefile.data

function Sum-BrowserCache {
    param($Br)
    if ($null -eq $Br) { return 0.0 }
    $sum = 0.0
    foreach ($key in @("chrome", "edge")) {
        $entry = $Br.$key
        if ($entry -and $entry.caches_mb) {
            foreach ($p in $entry.caches_mb.PSObject.Properties) { $sum += [double]$p.Value }
        }
    }
    return [Math]::Round($sum, 2)
}

function Get-KnownCacheMB {
    $local = $env:LOCALAPPDATA
    $paths = @(
        (Join-Path $local "chatcut-desktop-updater\installer.exe"),
        (Join-Path $local "chatcut-desktop-updater\pending"),
        (Join-Path $local "antigravity-updater\installer.exe"),
        (Join-Path $local "antigravity-updater\pending")
    )
    $sum = 0.0
    foreach ($p in $paths) { $sum += (Get-DirSizeMB -Path $p) }
    $codexRoot = Join-Path $env:USERPROFILE ".cache\codex-runtimes"
    if (Test-Path -LiteralPath $codexRoot) {
        $cutoff = (Get-Date).AddHours(-24)
        foreach ($d in @(Get-ChildItem -LiteralPath $codexRoot -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*.previous-*" -and $_.LastWriteTime -lt $cutoff })) {
            $sum += (Get-DirSizeMB -Path $d.FullName)
        }
    }
    return [Math]::Round($sum, 2)
}

$cDisk = $null
foreach ($d in @($hw.logical_disks)) { if ($d.drive -eq "C:") { $cDisk = $d } }
$commit = $hw.commit
$reclaimTemp = [double]($dsk.user_temp_reclaimable_mb)
$browserCache = Sum-BrowserCache $br
$knownCache = Get-KnownCacheMB
$isAdmin = $false
try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}

$recommended = [System.Collections.Generic.List[object]]::new()
$seen = @{}
function Add-Recommendation {
    param([string]$Id, [string]$Reason, [string]$Gain, [bool]$RequiresAdmin, [string]$Risk)
    if ($seen.ContainsKey($Id)) { return }
    $seen[$Id] = $true
    $recommended.Add([ordered]@{
        id = $Id
        reason = $Reason
        expected_gain = $Gain
        requires_admin = $RequiresAdmin
        risk = $Risk
    })
}

if ($cDisk -and [double]$cDisk.free_pct -lt 15) {
    Add-Recommendation -Id "WIN-06" -Reason ("C: free space is {0}% ({1} GB); analyze the component store before deciding on cleanup." -f $cDisk.free_pct, $cDisk.free_gb) -Gain "0 (diagnostic)" -RequiresAdmin $true -Risk "low"
}
if ($reclaimTemp -ge 200) {
    Add-Recommendation -Id "WIN-01" -Reason ("{0} MB of user temp files are older than 24h." -f $reclaimTemp) -Gain ("up to {0} MB on {1}" -f $reclaimTemp, $env:TEMP) -RequiresAdmin $false -Risk "low"
}
if ($browserCache -ge 300) {
    Add-Recommendation -Id "WIN-04" -Reason ("Chrome/Edge caches total {0} MB." -f $browserCache) -Gain ("up to {0} MB" -f $browserCache) -RequiresAdmin $false -Risk "low"
}
if ($knownCache -ge 100) {
    Add-Recommendation -Id "WIN-09" -Reason ("Known updater/old-runtime caches total {0} MB." -f $knownCache) -Gain ("up to {0} MB" -f $knownCache) -RequiresAdmin $false -Risk "low"
}
if ($hw.delivery_optimization -and $null -ne $hw.delivery_optimization.value -and [int]$hw.delivery_optimization.value -ne 0) {
    Add-Recommendation -Id "WIN-02" -Reason ("Delivery Optimization download mode is {0}; P2P upload may consume bandwidth." -f $hw.delivery_optimization.value) -Gain "upload bandwidth only" -RequiresAdmin $true -Risk "low"
}
$dnsMedian = $null
if ($net -and $net.dns_latency_ms) {
    if ($null -ne $net.dns_latency_ms.median_ms) { $dnsMedian = $net.dns_latency_ms.median_ms }
    elseif ($null -ne $net.dns_latency_ms.median) { $dnsMedian = $net.dns_latency_ms.median }
}
if ($null -ne $dnsMedian -and [double]$dnsMedian -gt 50) {
    Add-Recommendation -Id "WIN-03" -Reason ("DNS resolve median is {0} ms; the resolver cache may be stale." -f $dnsMedian) -Gain "no disk space; may reduce first-visit latency" -RequiresAdmin $false -Risk "low"
}

$manual = [System.Collections.Generic.List[object]]::new()
$manualSeen = @{}
function Add-Manual {
    param([string]$Code, [string]$Message, [string]$Level = "info")
    if ($manualSeen.ContainsKey($Code)) { return }
    $manualSeen[$Code] = $true
    $manual.Add([ordered]@{ code = $Code; level = $Level; message = $Message })
}

if ($commit -and [double]$commit.free_pct -lt 10) {
    Add-Manual -Code "commit_exhaustion" -Level "warning" -Message ("Commit charge has only {0} GB free ({1}%). Close unused agents/browsers and reboot; confirm the pagefile change took effect." -f $commit.free_gb, $commit.free_pct)
}
if ($dsk.pagefile_reboot_required) {
    Add-Manual -Code "pagefile_reboot" -Level "warning" -Message "A pagefile is configured larger than its current allocation. Reboot to apply it."
}
if ($hw.os_support -and $hw.os_support.status -eq "eol") {
    Add-Manual -Code "os_eol" -Level "warning" -Message ([string]$hw.os_support.note)
}
if ($cDisk -and [double]$cDisk.free_pct -lt 10) {
    Add-Manual -Code "c_drive_low" -Level "warning" -Message ("C: has only {0} GB free ({1}%). Migrate large user files and uninstall unused apps; whitelisted cleanup alone cannot recover enough." -f $cDisk.free_gb, $cDisk.free_pct)
}
if ($net -and $net.wifi -and $net.wifi.band -eq "2.4GHz") {
    Add-Manual -Code "wifi_2g" -Level "info" -Message "Wi-Fi is on 2.4GHz. Prefer 5GHz when available to reduce latency and jitter."
}

$startupCandidates = [System.Collections.Generic.List[object]]::new()
foreach ($item in @($st.registry_run_items)) {
    if ($item) {
        $startupCandidates.Add([ordered]@{ name = $item.name; command = $item.command; source = "registry_run" })
    }
}
foreach ($item in @($st.startup_folders)) {
    if ($item) {
        $startupCandidates.Add([ordered]@{ name = $item.name; command = $item.path; source = "startup_folder" })
    }
}

$taskCandidates = [System.Collections.Generic.List[object]]::new()
foreach ($t in @($st.third_party_tasks)) {
    if ($t) {
        $taskCandidates.Add([ordered]@{ name = $t.name; path = $t.path; state = $t.state })
    }
}

$out = [ordered]@{
    tool = "zxyzx-device-boost/win-plan"
    version = $ScriptVersion
    schema_version = "3.2"
    audit = $auditPath
    scenario = $a.meta.scenario
    is_admin = $isAdmin
    recommended = @($recommended)
    manual = @($manual)
    startup_candidates = @($startupCandidates)
    scheduled_task_candidates = @($taskCandidates)
    note = "No changes were made. Pass only the action IDs and item names you approve to win-apply.ps1."
}

if ($AsJson) {
    Write-Output ($out | ConvertTo-Json -Depth 8)
    exit 0
}

Write-Output "# zxyzx-device-boost plan"
Write-Output ""
Write-Output ("Audit: {0}" -f $auditPath)
Write-Output ("Admin: {0}" -f $isAdmin)
Write-Output ""
Write-Output "## Recommended actions"
if ($recommended.Count -eq 0) { Write-Output "- None" }
foreach ($r in $recommended) {
    Write-Output ("- {0} | {1} | gain: {2} | admin: {3} | risk: {4}" -f $r.id, $r.reason, $r.expected_gain, $r.requires_admin, $r.risk)
}
Write-Output ""
Write-Output "## Manual items"
if ($manual.Count -eq 0) { Write-Output "- None" }
foreach ($m in $manual) { Write-Output ("- [{0}] {1}" -f $m.level, $m.message) }
Write-Output ""
Write-Output "## Startup candidates (require explicit -StartupNames)"
if ($startupCandidates.Count -eq 0) { Write-Output "- None" }
foreach ($s in $startupCandidates) { Write-Output ("- {0} | {1}" -f $s.name, $s.command) }
Write-Output ""
Write-Output "## Scheduled task candidates (require explicit -TaskNames)"
if ($taskCandidates.Count -eq 0) { Write-Output "- None" }
foreach ($t in $taskCandidates) { Write-Output ("- {0}{1} | state: {2}" -f $t.path, $t.name, $t.state) }
