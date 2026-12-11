<#
.SYNOPSIS
    zxyzx-device-boost v3.2 - Deterministic Whitelist Apply & Rollback Engine (Windows 10/11).
.DESCRIPTION
    Executes ONLY user-approved, whitelisted, reversible optimization actions, records exact
    pre-change state to a timestamped rollback manifest, runs a connectivity/latency watchdog
    on network changes, and supports 100% lossless registry rollback.
    NEVER touches Windows Defender, Firewall, Windows Update, cookies, logins, or personal files.
#>
[CmdletBinding()]
param(
    [switch]$ListActions,
    [string[]]$ActionIds = @(),
    [string[]]$StartupNames = @(),
    [string[]]$TaskNames = @(),
    [string]$BackupDir = "",
    [switch]$DryRun,
    [string]$Rollback = "",
    [switch]$ResetBase,
    [switch]$SkipRestorePoint,
    [switch]$RequireAdmin
)

$ErrorActionPreference = "Stop"
$ScriptVersion = "3.2.0"

# Build localized DISM labels from code points so this file stays pure ASCII for PS 5.1.
$CjkReclaim = -join [char[]]@(0x53EF, 0x56DE, 0x6536, 0x7684, 0x7A0B, 0x5E8F, 0x5305, 0x6570)
$CjkRecommend = -join [char[]]@(0x63A8, 0x8350, 0x4F7F, 0x7528, 0x7EC4, 0x4EF6, 0x5B58, 0x50A8, 0x6E05, 0x7406)
$CjkNo = [string][char]0x5426
$CjkColon = [string][char]0xFF1A
$DismReclaimPattern = "(?:" + [regex]::Escape($CjkReclaim) + "|Reclaimable Packages)\s*[:" + $CjkColon + "]\s*(\d+)"
$DismRecommendPattern = "(?:" + [regex]::Escape($CjkRecommend) + "|Component Store Cleanup Recommended)\s*[:" + $CjkColon + "]\s*(.+)"
$DismNoPattern = "^(" + [regex]::Escape($CjkNo) + "|No)"

$ActionCatalog = @(
    [ordered]@{
        id = "WIN-01"
        title = "Clean user temp files older than 24h"
        risk = "low"
        requires_admin = $false
        reversible = $false
        irreversible = $true
        touches_network = $false
        reboot_required = $false
        expected_gain = "usually < 1 GB; depends on TEMP volume"
        notes = "Reparse-safe scan of %TEMP%; skips locked files and junction targets. Reports the actual volume affected."
    },
    [ordered]@{
        id = "WIN-02"
        title = "Disable Delivery Optimization P2P upload (DODownloadMode=0)"
        risk = "low"
        requires_admin = $true
        reversible = $true
        irreversible = $false
        touches_network = $true
        reboot_required = $false
        expected_gain = "upload bandwidth only; no disk space"
        notes = "Keeps Windows Update fully active. Connectivity and latency watchdog rolls back on failure."
    },
    [ordered]@{
        id = "WIN-03"
        title = "Flush DNS resolver cache and verify connectivity"
        risk = "low"
        requires_admin = $false
        reversible = $true
        irreversible = $false
        touches_network = $true
        reboot_required = $false
        expected_gain = "no measurable gain on cached resolvers"
        notes = "Clears stale DNS cache and checks ICMP + TCP connectivity."
    },
    [ordered]@{
        id = "WIN-04"
        title = "Clean closed Chrome/Edge GPU & Code caches"
        risk = "low"
        requires_admin = $false
        reversible = $false
        irreversible = $true
        touches_network = $false
        reboot_required = $false
        expected_gain = "usually tens to hundreds of MB"
        notes = "Enumerates all profiles; skips any running browser; never touches cookies, logins, bookmarks, or IndexedDB."
    },
    [ordered]@{
        id = "WIN-05"
        title = "Disable user-approved HKCU Run startup entries"
        risk = "medium"
        requires_admin = $false
        reversible = $true
        irreversible = $false
        touches_network = $false
        reboot_required = $false
        expected_gain = "faster logon; fewer background processes"
        notes = "Requires -StartupNames. Saves the exact original registry value into the rollback manifest."
    },
    [ordered]@{
        id = "WIN-06"
        title = "Analyze component store (read-only)"
        risk = "low"
        requires_admin = $true
        reversible = $true
        irreversible = $false
        touches_network = $false
        reboot_required = $false
        expected_gain = "0 (diagnostic only)"
        notes = "Runs DISM AnalyzeComponentStore and reports reclaimable packages before any cleanup."
    },
    [ordered]@{
        id = "WIN-07"
        title = "Clean component store (DISM, analyze-first)"
        risk = "medium"
        requires_admin = $true
        reversible = $false
        irreversible = $true
        touches_network = $false
        reboot_required = $false
        expected_gain = "0-5 GB, but only if analysis reports reclaimable packages"
        notes = "Runs AnalyzeComponentStore first and skips cleanup when 0 packages are reclaimable. -ResetBase is opt-in."
    },
    [ordered]@{
        id = "WIN-08"
        title = "Disable user-approved non-Microsoft scheduled tasks"
        risk = "medium"
        requires_admin = $true
        reversible = $true
        irreversible = $false
        touches_network = $false
        reboot_required = $false
        expected_gain = "fewer background tasks; depends on the task"
        notes = "Requires -TaskNames. Refuses Microsoft tasks and records the previous state for rollback."
    },
    [ordered]@{
        id = "WIN-09"
        title = "Clean known updater caches and old runtimes"
        risk = "low"
        requires_admin = $false
        reversible = $false
        irreversible = $true
        touches_network = $false
        reboot_required = $false
        expected_gain = "usually hundreds of MB to a few GB"
        notes = "Only known re-downloadable paths: ChatCut/Antigravity updater leftovers and Codex previous runtimes."
    }
)

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Resolve-SafePath {
    param([string]$PathStr)
    $expanded = [Environment]::ExpandEnvironmentVariables($PathStr)
    if (-not [System.IO.Path]::IsPathRooted($expanded)) {
        $expanded = Join-Path (Get-Location).Path $expanded
    }
    return [System.IO.Path]::GetFullPath($expanded)
}

function Normalize-List {
    param([string[]]$Values)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($v in @($Values)) {
        if ($null -eq $v) { continue }
        foreach ($part in ([string]$v -split ",")) {
            $t = $part.Trim()
            if ($t) { $out.Add($t) }
        }
    }
    return $out.ToArray()
}

function Test-PathUnder {
    param([string]$Path, [string]$Root)
    $p = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    $r = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    return $p.StartsWith($r + '\', [System.StringComparison]::OrdinalIgnoreCase) -or $p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-FilesReparseSafe {
    param(
        [string]$Path,
        [int]$MaxFiles = 50000,
        [int]$TimeBudgetMs = 60000
    )
    $result = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        if ($sw.ElapsedMilliseconds -gt $TimeBudgetMs) { break }
        $dir = $stack.Pop()
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
                try {
                    $fi = New-Object System.IO.FileInfo($f)
                    $result.Add($fi)
                } catch {}
                if ($result.Count -ge $MaxFiles) { break }
            }
        } catch {}
        if ($result.Count -ge $MaxFiles) { break }
        try {
            foreach ($sub in [System.IO.Directory]::EnumerateDirectories($dir)) {
                try {
                    $di = New-Object System.IO.DirectoryInfo($sub)
                    if (-not ($di.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                        $stack.Push($sub)
                    }
                } catch {}
            }
        } catch {}
    }
    return $result.ToArray()
}

function Get-PathSizeMB {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer) {
        return [Math]::Round($item.Length / 1MB, 2)
    }
    $files = @(Get-FilesReparseSafe -Path $Path -MaxFiles 50000 -TimeBudgetMs 30000)
    $sum = ($files | Measure-Object Length -Sum).Sum
    if ($null -eq $sum) { $sum = 0 }
    return [Math]::Round(([double]$sum) / 1MB, 2)
}

function Test-NetConnectivity {
    foreach ($t in @("223.5.5.5", "1.1.1.1")) {
        $pinger = $null
        try {
            $pinger = New-Object System.Net.NetworkInformation.Ping
            $reply = $pinger.Send($t, 2000)
            if ($reply -and $reply.Status -eq "Success") { return $true }
        } catch {} finally { if ($pinger) { $pinger.Dispose() } }
    }
    foreach ($t in @(@("223.5.5.5", 443), @("1.1.1.1", 443))) {
        $client = $null
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $task = $client.ConnectAsync($t[0], [int]$t[1])
            if ($task.Wait(2000) -and $client.Connected) { return $true }
        } catch {} finally { if ($client) { $client.Dispose() } }
    }
    return $false
}

function Measure-NetLatency {
    $rtts = [System.Collections.Generic.List[double]]::new()
    $pinger = $null
    try {
        $pinger = New-Object System.Net.NetworkInformation.Ping
        for ($i = 0; $i -lt 5; $i++) {
            try {
                $reply = $pinger.Send("223.5.5.5", 1500)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                    $rtts.Add([double]$reply.RoundtripTime)
                }
            } catch {}
        }
    } finally {
        if ($pinger) { $pinger.Dispose() }
    }
    if ($rtts.Count -eq 0) { return $null }
    $sorted = @($rtts | Sort-Object)
    return [double]$sorted[[int][Math]::Floor($sorted.Count / 2)]
}

function Get-NetSnapshot {
    return [ordered]@{
        ok = (Test-NetConnectivity)
        latency_ms = (Measure-NetLatency)
    }
}

function Write-Manifest {
    param($Manifest, [string]$Directory, [string]$Timestamp)
    $unique = Join-Path $Directory ("rollback-manifest-" + $Timestamp + ".json")
    $Manifest['manifest_path'] = $unique
    $json = $Manifest | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($unique, $json, [System.Text.UTF8Encoding]::new($false))
    $latest = Join-Path $Directory "latest-rollback-manifest.json"
    [System.IO.File]::WriteAllText($latest, $json, [System.Text.UTF8Encoding]::new($false))
    $legacy = Join-Path $Directory "rollback-manifest.json"
    if (-not (Test-Path -LiteralPath $legacy)) {
        [System.IO.File]::WriteAllText($legacy, $json, [System.Text.UTF8Encoding]::new($false))
    }
    return $unique
}

if ($ListActions) {
    $out = [ordered]@{
        tool = "zxyzx-device-boost/win-apply"
        version = $ScriptVersion
        schema_version = "3.2"
        is_admin = (Test-IsAdmin)
        actions = $ActionCatalog
    }
    Write-Output ($out | ConvertTo-Json -Depth 8)
    exit 0
}

$ActionIds = @(Normalize-List -Values $ActionIds)
$StartupNames = @(Normalize-List -Values $StartupNames)
$TaskNames = @(Normalize-List -Values $TaskNames)

# Rollback mode
if ($Rollback) {
    $mfPath = Resolve-SafePath -PathStr $Rollback
    if (-not (Test-Path -LiteralPath $mfPath)) {
        Write-Output (([ordered]@{ status = "error"; error = "Manifest not found: $mfPath" }) | ConvertTo-Json -Depth 4)
        exit 1
    }
    $mf = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $restored = [System.Collections.Generic.List[object]]::new()

    foreach ($rec in @($mf.registry_backups)) {
        if (-not $rec) { continue }
        try {
            if ($rec.existed) {
                if (-not (Test-Path -LiteralPath $rec.path)) {
                    New-Item -Path $rec.path -Force | Out-Null
                }
                Set-ItemProperty -Path $rec.path -Name $rec.name -Value $rec.value -ErrorAction Stop
                $restored.Add([ordered]@{ type = "registry"; path = $rec.path; name = $rec.name; status = "restored" })
            } else {
                if (Test-Path -LiteralPath $rec.path) {
                    Remove-ItemProperty -Path $rec.path -Name $rec.name -ErrorAction SilentlyContinue
                }
                $restored.Add([ordered]@{ type = "registry"; path = $rec.path; name = $rec.name; status = "removed_added_key" })
            }
        } catch {
            $restored.Add([ordered]@{ type = "registry"; path = $rec.path; name = $rec.name; status = "error"; error = $_.Exception.Message })
        }
    }

    foreach ($task in @($mf.scheduled_task_backups)) {
        if (-not $task) { continue }
        try {
            $existing = Get-ScheduledTask -TaskName $task.task_name -TaskPath $task.task_path -ErrorAction Stop
            if ($existing) {
                if ($task.previous_state -eq "Disabled") {
                    Disable-ScheduledTask -TaskName $task.task_name -TaskPath $task.task_path -ErrorAction Stop | Out-Null
                } else {
                    Enable-ScheduledTask -TaskName $task.task_name -TaskPath $task.task_path -ErrorAction Stop | Out-Null
                }
                $restored.Add([ordered]@{ type = "scheduled_task"; path = $task.task_path; name = $task.task_name; status = "restored" })
            }
        } catch {
            $restored.Add([ordered]@{ type = "scheduled_task"; path = $task.task_path; name = $task.task_name; status = "error"; error = $_.Exception.Message })
        }
    }

    $deleted = @($mf.deleted_files | Where-Object { $_ })
    Write-Output (([ordered]@{
        tool = "zxyzx-device-boost/win-apply"
        version = $ScriptVersion
        mode = "rollback"
        manifest = $mfPath
        restored = $restored
        deleted_files_not_restorable = $deleted.Count
    }) | ConvertTo-Json -Depth 8)
    exit 0
}

if ($ActionIds.Count -eq 0) {
    Write-Output (([ordered]@{ status = "error"; error = "No -ActionIds specified. Use -ListActions to inspect available whitelisted actions." }) | ConvertTo-Json -Depth 4)
    exit 1
}

$isAdmin = Test-IsAdmin
if ($RequireAdmin -and -not $isAdmin) {
    Write-Output (([ordered]@{ status = "error"; error = "Administrator rights required (-RequireAdmin)." }) | ConvertTo-Json -Depth 4)
    exit 3
}

$ts = (Get-Date).ToString("yyyyMMdd-HHmmss-fff")
if (-not $BackupDir) {
    $BackupDir = Join-Path $env:USERPROFILE ("PCOpt-Backup\" + $ts)
}
$BackupDir = Resolve-SafePath -PathStr $BackupDir

$tempFull = [System.IO.Path]::GetFullPath($env:TEMP)
$browserRoots = @(
    (Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data"),
    (Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data")
)
$badBackupRoot = $null
foreach ($root in @($tempFull) + $browserRoots) {
    if ($root -and (Test-PathUnder -Path $BackupDir -Root $root)) { $badBackupRoot = $root; break }
}
if ($badBackupRoot) {
    Write-Output (([ordered]@{ status = "error"; error = "BackupDir must not be inside %TEMP% or a browser profile directory." }) | ConvertTo-Json -Depth 4)
    exit 1
}

$manifest = [ordered]@{
    tool = "zxyzx-device-boost/win-apply"
    version = $ScriptVersion
    schema_version = "3.2"
    timestamp = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
    dry_run = [bool]$DryRun
    is_admin = $isAdmin
    backup_dir = $BackupDir
    restore_point_created = $false
    restore_point_error = $null
    actions_requested = @($ActionIds)
    registry_backups = [System.Collections.Generic.List[object]]::new()
    scheduled_task_backups = [System.Collections.Generic.List[object]]::new()
    deleted_files = [System.Collections.Generic.List[object]]::new()
    results = [System.Collections.Generic.List[object]]::new()
}

$validIds = @($ActionCatalog | ForEach-Object { $_.id })
$mutatingRequested = @($ActionIds | Where-Object { $validIds -contains $_ -and $_ -ne "WIN-06" })

if (-not $DryRun) {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    if ($isAdmin -and $mutatingRequested.Count -gt 0 -and -not $SkipRestorePoint) {
        try {
            Checkpoint-Computer -Description "zxyzx-device-boost $ts" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
            $manifest.restore_point_created = $true
        } catch {
            $manifest.restore_point_error = $_.Exception.Message
        }
    }
}

$manifestPath = $null

try {
    foreach ($aid in $ActionIds) {
        if ($validIds -notcontains $aid) {
            $manifest.results.Add([ordered]@{ id = $aid; status = "rejected"; reason = "Not in whitelisted action catalog" })
            continue
        }

        try {
            switch ($aid) {
                "WIN-01" {
                    $cutoff = (Get-Date).AddHours(-24)
                    $tempPath = [System.IO.Path]::GetFullPath($env:TEMP)
                    $all = @(Get-FilesReparseSafe -Path $tempPath -MaxFiles 50000 -TimeBudgetMs 60000)
                    $candidates = @($all | Where-Object { $_.LastWriteTime -lt $cutoff })
                    $freedBytes = 0
                    $deletedCount = 0
                    $failedCount = 0
                    if (-not $DryRun) {
                        foreach ($f in $candidates) {
                            try {
                                $sz = $f.Length
                                Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                                $deletedCount++
                                $freedBytes += $sz
                                if ($manifest.deleted_files.Count -lt 200) {
                                    $manifest.deleted_files.Add([ordered]@{ path = $f.FullName; size_mb = [Math]::Round($sz / 1MB, 3) })
                                }
                            } catch {
                                $failedCount++
                            }
                        }
                    } else {
                        $deletedCount = $candidates.Count
                        $sum = ($candidates | Measure-Object Length -Sum).Sum
                        if ($null -eq $sum) { $sum = 0 }
                        $freedBytes = [double]$sum
                    }
                    $manifest.results.Add([ordered]@{
                        id = "WIN-01"
                        status = if ($DryRun) { "dry_run" } else { "applied" }
                        files_candidate = $candidates.Count
                        files_deleted = $deletedCount
                        files_failed = $failedCount
                        freed_mb = [Math]::Round($freedBytes / 1MB, 2)
                        freed_on_volume = [System.IO.Path]::GetPathRoot($tempPath)
                    })
                }
                "WIN-02" {
                    if (-not $isAdmin) {
                        $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "skipped_requires_admin" })
                        continue
                    }
                    $regPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization"
                    $regName = "DODownloadMode"
                    $before = Get-NetSnapshot
                    $existed = $false
                    $origVal = $null
                    if (Test-Path -LiteralPath $regPath) {
                        $cur = Get-ItemProperty -LiteralPath $regPath -Name $regName -ErrorAction SilentlyContinue
                        if ($null -ne $cur) { $existed = $true; $origVal = $cur.$regName }
                    }
                    $manifest.registry_backups.Add([ordered]@{ path = $regPath; name = $regName; existed = $existed; value = $origVal })
                    if ($DryRun) {
                        $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "dry_run"; previous_value = $origVal; target_value = 0; changed = ($origVal -ne 0) })
                    } elseif ($existed -and [int]$origVal -eq 0) {
                        $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "unchanged"; previous_value = 0; new_value = 0; changed = $false; net_ok = $before.ok })
                    } else {
                        if (-not (Test-Path -LiteralPath $regPath)) { New-Item -Path $regPath -Force | Out-Null }
                        Set-ItemProperty -Path $regPath -Name $regName -Value 0 -Type DWord
                        $after = Get-NetSnapshot
                        $latencyBad = ($before.latency_ms -ne $null -and $after.latency_ms -ne $null -and ($after.latency_ms -gt ($before.latency_ms + 50) -or $after.latency_ms -gt ($before.latency_ms * 2)))
                        if (($before.ok -and -not $after.ok) -or $latencyBad) {
                            if ($existed) { Set-ItemProperty -Path $regPath -Name $regName -Value $origVal }
                            else { Remove-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue }
                            $manifest.results.Add([ordered]@{
                                id = "WIN-02"
                                status = "rolled_back_auto"
                                reason = if (-not $after.ok) { "Connectivity check failed after change" } else { "Latency degraded after change" }
                                before_latency_ms = $before.latency_ms
                                after_latency_ms = $after.latency_ms
                            })
                        } else {
                            $manifest.results.Add([ordered]@{
                                id = "WIN-02"
                                status = "applied"
                                previous_value = $origVal
                                new_value = 0
                                changed = $true
                                net_ok = $after.ok
                                before_latency_ms = $before.latency_ms
                                after_latency_ms = $after.latency_ms
                            })
                        }
                    }
                }
                "WIN-03" {
                    if ($DryRun) {
                        $manifest.results.Add([ordered]@{ id = "WIN-03"; status = "dry_run"; action = "Clear-DnsClientCache" })
                    } else {
                        Clear-DnsClientCache -ErrorAction Stop
                        $snap = Get-NetSnapshot
                        $manifest.results.Add([ordered]@{ id = "WIN-03"; status = "applied"; net_ok = $snap.ok; latency_ms = $snap.latency_ms })
                    }
                }
                "WIN-04" {
                    $targets = @(
                        @{ key = "chrome"; proc = "chrome"; root = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data" },
                        @{ key = "edge";   proc = "msedge"; root = Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data" }
                    )
                    $summary = [ordered]@{}
                    foreach ($t in $targets) {
                        $running = @(Get-Process -Name $t.proc -ErrorAction SilentlyContinue).Count -gt 0
                        if ($t.key -eq "edge") {
                            $running = $running -or (@(Get-Process -Name "msedgewebview2" -ErrorAction SilentlyContinue).Count -gt 0)
                        }
                        if ($running) {
                            $summary[$t.key] = "skipped_browser_running"
                            continue
                        }
                        if (-not (Test-Path -LiteralPath $t.root)) {
                            $summary[$t.key] = "not_installed"
                            continue
                        }
                        $profiles = @(Get-ChildItem -LiteralPath $t.root -Directory -Force -ErrorAction SilentlyContinue |
                            Where-Object { $_.Name -eq "Default" -or $_.Name -like "Profile *" } |
                            Select-Object -ExpandProperty Name)
                        if ($profiles.Count -eq 0) { $profiles = @("Default") }
                        $cacheDirs = [System.Collections.Generic.List[string]]::new()
                        foreach ($rel in @("GrShaderCache", "ShaderCache", "GraphiteDawnCache")) {
                            $cacheDirs.Add((Join-Path $t.root $rel))
                        }
                        foreach ($prof in $profiles) {
                            foreach ($rel in @("Cache", "Code Cache", "GPUCache")) {
                                $cacheDirs.Add((Join-Path $t.root (Join-Path $prof $rel)))
                            }
                        }
                        $candidateBytes = 0
                        $deletedBytes = 0
                        $failedBytes = 0
                        $candidateCount = 0
                        $deletedCount = 0
                        $failedCount = 0
                        foreach ($dir in $cacheDirs) {
                            if (-not (Test-Path -LiteralPath $dir)) { continue }
                            $files = @(Get-FilesReparseSafe -Path $dir -MaxFiles 50000 -TimeBudgetMs 30000)
                            foreach ($f in $files) {
                                $candidateCount++
                                $candidateBytes += $f.Length
                                if ($DryRun) {
                                    $deletedCount++
                                    $deletedBytes += $f.Length
                                    continue
                                }
                                try {
                                    $sz = $f.Length
                                    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                                    $deletedCount++
                                    $deletedBytes += $sz
                                    if ($manifest.deleted_files.Count -lt 200) {
                                        $manifest.deleted_files.Add([ordered]@{ path = $f.FullName; size_mb = [Math]::Round($sz / 1MB, 3) })
                                    }
                                } catch {
                                    $failedCount++
                                    $failedBytes += $f.Length
                                }
                            }
                        }
                        $summary[$t.key] = [ordered]@{
                            profiles = $profiles
                            candidate_mb = [Math]::Round($candidateBytes / 1MB, 2)
                            deleted_mb = [Math]::Round($deletedBytes / 1MB, 2)
                            failed_mb = [Math]::Round($failedBytes / 1MB, 2)
                            candidate_files = $candidateCount
                            deleted_files = $deletedCount
                            failed_files = $failedCount
                        }
                    }
                    $manifest.results.Add([ordered]@{ id = "WIN-04"; status = if ($DryRun) { "dry_run" } else { "applied" }; browsers = $summary })
                }
                "WIN-05" {
                    if ($StartupNames.Count -eq 0) {
                        $manifest.results.Add([ordered]@{ id = "WIN-05"; status = "skipped"; reason = "No -StartupNames provided" })
                        continue
                    }
                    $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
                    $curObj = Get-ItemProperty -LiteralPath $runKey -ErrorAction SilentlyContinue
                    $done = [System.Collections.Generic.List[object]]::new()
                    foreach ($sn in $StartupNames) {
                        $val = if ($curObj -and ($curObj.PSObject.Properties.Name -contains $sn)) { $curObj.$sn } else { $null }
                        if ($null -eq $val) {
                            $done.Add([ordered]@{ name = $sn; status = "not_found" })
                            continue
                        }
                        $manifest.registry_backups.Add([ordered]@{ path = $runKey; name = $sn; existed = $true; value = $val })
                        if ($DryRun) {
                            $done.Add([ordered]@{ name = $sn; status = "dry_run"; original_value = $val })
                        } else {
                            try {
                                Remove-ItemProperty -LiteralPath $runKey -Name $sn -ErrorAction Stop
                                $done.Add([ordered]@{ name = $sn; status = "disabled_reversible"; original_value = $val })
                            } catch {
                                $done.Add([ordered]@{ name = $sn; status = "error"; error = $_.Exception.Message })
                            }
                        }
                    }
                    $manifest.results.Add([ordered]@{ id = "WIN-05"; status = if ($DryRun) { "dry_run" } else { "applied" }; items = $done })
                }
                "WIN-06" {
                    if (-not $isAdmin) {
                        $manifest.results.Add([ordered]@{ id = "WIN-06"; status = "skipped_requires_admin" })
                        continue
                    }
                    $dismOut = @(& Dism.exe /Online /Cleanup-Image /AnalyzeComponentStore 2>&1 | ForEach-Object { [string]$_ })
                    $exit = $LASTEXITCODE
                    $joined = ($dismOut -join "`n")
                    $reclaim = $null
                    if ($joined -match $DismReclaimPattern) { $reclaim = [int]$matches[1] }
                    $recommend = $null
                    if ($joined -match $DismRecommendPattern) {
                        $recommend = ($matches[1].Trim() -notmatch $DismNoPattern)
                    }
                    $manifest.results.Add([ordered]@{
                        id = "WIN-06"
                        status = if ($exit -eq 0) { "analyzed" } else { "error" }
                        exit_code = $exit
                        reclaimable_packages = $reclaim
                        cleanup_recommended = $recommend
                        output_tail = @($dismOut | Select-Object -Last 12)
                    })
                }
                "WIN-07" {
                    if (-not $isAdmin) {
                        $manifest.results.Add([ordered]@{ id = "WIN-07"; status = "skipped_requires_admin" })
                        continue
                    }
                    $freeBefore = [Math]::Round((Get-PSDrive C).Free / 1GB, 2)
                    $analyzeOut = @(& Dism.exe /Online /Cleanup-Image /AnalyzeComponentStore 2>&1 | ForEach-Object { [string]$_ })
                    $analyzeExit = $LASTEXITCODE
                    $joined = ($analyzeOut -join "`n")
                    $reclaim = $null
                    if ($joined -match $DismReclaimPattern) { $reclaim = [int]$matches[1] }
                    $recommend = $null
                    if ($joined -match $DismRecommendPattern) {
                        $recommend = ($matches[1].Trim() -notmatch $DismNoPattern)
                    }
                    if ($analyzeExit -ne 0 -or ($null -eq $reclaim -and $null -eq $recommend)) {
                        $manifest.results.Add([ordered]@{
                            id = "WIN-07"
                            status = "skipped_analyze_unavailable"
                            analyze_exit = $analyzeExit
                            reclaimable_packages = $reclaim
                            cleanup_recommended = $recommend
                            output_tail = @($analyzeOut | Select-Object -Last 8)
                        })
                        continue
                    }
                    if (($null -ne $reclaim -and $reclaim -eq 0) -or $recommend -eq $false) {
                        $manifest.results.Add([ordered]@{
                            id = "WIN-07"
                            status = "skipped_no_reclaimable"
                            reclaimable_packages = $reclaim
                            cleanup_recommended = $recommend
                            analyze_exit = $analyzeExit
                        })
                        continue
                    }
                    if ($DryRun) {
                        $manifest.results.Add([ordered]@{
                            id = "WIN-07"
                            status = "dry_run"
                            reclaimable_packages = $reclaim
                            cleanup_recommended = $recommend
                            reset_base = [bool]$ResetBase
                        })
                        continue
                    }
                    $dismArgs = @("/Online", "/Cleanup-Image", "/StartComponentCleanup")
                    if ($ResetBase) { $dismArgs += "/ResetBase" }
                    $cleanOut = @(& Dism.exe @dismArgs 2>&1 | ForEach-Object { [string]$_ })
                    $cleanExit = $LASTEXITCODE
                    $freeAfter = [Math]::Round((Get-PSDrive C).Free / 1GB, 2)
                    $manifest.results.Add([ordered]@{
                        id = "WIN-07"
                        status = if ($cleanExit -eq 0) { "applied" } else { "error" }
                        exit_code = $cleanExit
                        reclaimable_packages = $reclaim
                        cleanup_recommended = $recommend
                        reset_base = [bool]$ResetBase
                        free_c_before_gb = $freeBefore
                        free_c_after_gb = $freeAfter
                        output_tail = @($cleanOut | Select-Object -Last 12)
                    })
                }
                "WIN-08" {
                    if ($TaskNames.Count -eq 0) {
                        $manifest.results.Add([ordered]@{ id = "WIN-08"; status = "skipped"; reason = "No -TaskNames provided" })
                        continue
                    }
                    if (-not $isAdmin) {
                        $manifest.results.Add([ordered]@{ id = "WIN-08"; status = "skipped_requires_admin" })
                        continue
                    }
                    $done = [System.Collections.Generic.List[object]]::new()
                    foreach ($tn in $TaskNames) {
                        $taskPath = "\"
                        $taskName = $tn
                        if ($tn.Contains("\")) {
                            $idx = $tn.LastIndexOf("\")
                            $taskPath = $tn.Substring(0, $idx + 1)
                            $taskName = $tn.Substring($idx + 1)
                        }
                        try {
                            $task = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop
                            if (-not $task) { throw "Task not found" }
                            if ($task.TaskPath -like "\Microsoft\*") {
                                $done.Add([ordered]@{ name = $taskName; path = $taskPath; status = "rejected_microsoft_task" })
                                continue
                            }
                            $previousState = [string]$task.State
                            $manifest.scheduled_task_backups.Add([ordered]@{
                                task_path = $task.TaskPath
                                task_name = $task.TaskName
                                previous_state = $previousState
                            })
                            if ($DryRun) {
                                $done.Add([ordered]@{ name = $taskName; path = $taskPath; status = "dry_run"; previous_state = $previousState })
                            } elseif ($previousState -eq "Disabled") {
                                $done.Add([ordered]@{ name = $taskName; path = $taskPath; status = "unchanged"; previous_state = $previousState })
                            } else {
                                Disable-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop | Out-Null
                                $done.Add([ordered]@{ name = $taskName; path = $taskPath; status = "disabled_reversible"; previous_state = $previousState })
                            }
                        } catch {
                            $done.Add([ordered]@{ name = $taskName; path = $taskPath; status = "error"; error = $_.Exception.Message })
                        }
                    }
                    $manifest.results.Add([ordered]@{ id = "WIN-08"; status = if ($DryRun) { "dry_run" } else { "applied" }; items = $done })
                }
                "WIN-09" {
                    $local = $env:LOCALAPPDATA
                    $targets = @(
                        @{ path = (Join-Path $local "chatcut-desktop-updater\installer.exe"); app = "ChatCut"; kind = "file" },
                        @{ path = (Join-Path $local "chatcut-desktop-updater\pending"); app = "ChatCut"; kind = "dir" },
                        @{ path = (Join-Path $local "antigravity-updater\installer.exe"); app = "Antigravity"; kind = "file" },
                        @{ path = (Join-Path $local "antigravity-updater\pending"); app = "Antigravity"; kind = "dir" }
                    )
                    $done = [System.Collections.Generic.List[object]]::new()
                    foreach ($t in $targets) {
                        if (-not (Test-Path -LiteralPath $t.path)) {
                            $done.Add([ordered]@{ path = $t.path; status = "not_found" })
                            continue
                        }
                        $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $t.app }).Count -gt 0
                        if ($running -and $t.kind -eq "dir") {
                            $done.Add([ordered]@{ path = $t.path; status = "skipped_app_running"; app = $t.app })
                            continue
                        }
                        $mb = Get-PathSizeMB -Path $t.path
                        if ($DryRun) {
                            $done.Add([ordered]@{ path = $t.path; status = "dry_run"; size_mb = $mb })
                            continue
                        }
                        try {
                            if ($t.kind -eq "file") {
                                $manifest.deleted_files.Add([ordered]@{ path = $t.path; size_mb = $mb })
                            } else {
                                foreach ($f in @(Get-FilesReparseSafe -Path $t.path -MaxFiles 20000 -TimeBudgetMs 30000)) {
                                    if ($manifest.deleted_files.Count -lt 200) {
                                        $manifest.deleted_files.Add([ordered]@{ path = $f.FullName; size_mb = [Math]::Round($f.Length / 1MB, 3) })
                                    }
                                }
                            }
                            Remove-Item -LiteralPath $t.path -Recurse -Force -ErrorAction Stop
                            $done.Add([ordered]@{ path = $t.path; status = "deleted"; size_mb = $mb })
                        } catch {
                            $done.Add([ordered]@{ path = $t.path; status = "error"; error = $_.Exception.Message })
                        }
                    }
                    $codexRoot = Join-Path $env:USERPROFILE ".cache\codex-runtimes"
                    if (Test-Path -LiteralPath $codexRoot) {
                        $previousCutoff = (Get-Date).AddHours(-24)
                        foreach ($d in @(Get-ChildItem -LiteralPath $codexRoot -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*.previous-*" })) {
                            if ($d.LastWriteTime -ge $previousCutoff) {
                                $done.Add([ordered]@{ path = $d.FullName; status = "skipped_too_recent"; modified = $d.LastWriteTime.ToString("s") })
                                continue
                            }
                            $mb = Get-PathSizeMB -Path $d.FullName
                            if ($DryRun) {
                                $done.Add([ordered]@{ path = $d.FullName; status = "dry_run"; size_mb = $mb })
                                continue
                            }
                            try {
                                foreach ($f in @(Get-FilesReparseSafe -Path $d.FullName -MaxFiles 20000 -TimeBudgetMs 30000)) {
                                    if ($manifest.deleted_files.Count -lt 200) {
                                        $manifest.deleted_files.Add([ordered]@{ path = $f.FullName; size_mb = [Math]::Round($f.Length / 1MB, 3) })
                                    }
                                }
                                Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop
                                $done.Add([ordered]@{ path = $d.FullName; status = "deleted"; size_mb = $mb })
                            } catch {
                                $done.Add([ordered]@{ path = $d.FullName; status = "error"; error = $_.Exception.Message })
                            }
                        }
                    }
                    $manifest.results.Add([ordered]@{ id = "WIN-09"; status = if ($DryRun) { "dry_run" } else { "applied" }; items = $done })
                }
            }
        } catch {
            $manifest.results.Add([ordered]@{ id = $aid; status = "error"; error = $_.Exception.Message })
        }
    }
} finally {
    if (-not $DryRun) {
        $manifestPath = Write-Manifest -Manifest $manifest -Directory $BackupDir -Timestamp $ts
    }
}

$json = $manifest | ConvertTo-Json -Depth 10
Write-Output $json
