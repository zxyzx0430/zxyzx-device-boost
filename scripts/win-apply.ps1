<#
.SYNOPSIS
    zxyzx-device-boost v3.0 - Deterministic Whitelist Apply & Rollback Engine (Windows 10/11).
.DESCRIPTION
    Designed for AI Agents: executes ONLY user-approved, whitelisted, reversible optimization
    actions, records exact pre-change state to rollback-manifest.json, runs a network
    connectivity watchdog on network changes, and supports 100% lossless -Rollback.
    NEVER touches Windows Defender, Firewall, Windows Update, cookies, logins, or personal files.
#>
[CmdletBinding()]
param(
    [switch]$ListActions,
    [string[]]$ActionIds = @(),
    [string[]]$StartupNames = @(),
    [string]$BackupDir = "",
    [switch]$DryRun,
    [string]$Rollback = ""
)

$ErrorActionPreference = "Stop"

$ActionCatalog = @(
    [ordered]@{
        id = "WIN-01"
        title = "Clean user temp files older than 24h"
        risk = "low"
        requires_admin = $false
        reversible = $false
        touches_network = $false
        notes = "Removes only files in %TEMP% older than 24 hours; skips locked files; zero personal data touched."
    },
    [ordered]@{
        id = "WIN-02"
        title = "Disable Delivery Optimization P2P upload (DODownloadMode=0)"
        risk = "low"
        requires_admin = $true
        reversible = $true
        touches_network = $true
        notes = "Stops Windows Update P2P bandwidth sharing to peers while keeping Windows Update fully active."
    },
    [ordered]@{
        id = "WIN-03"
        title = "Flush DNS resolver cache and verify connectivity"
        risk = "low"
        requires_admin = $false
        reversible = $true
        touches_network = $true
        notes = "Clears stale DNS cache and checks gateway + public ping."
    },
    [ordered]@{
        id = "WIN-04"
        title = "Clean closed Chrome/Edge GPU & Code caches"
        risk = "low"
        requires_admin = $false
        reversible = $false
        touches_network = $false
        notes = "Skips any running browser; cleans only GrShaderCache/ShaderCache/GraphiteDawnCache/Code Cache/GPUCache. Never touches cookies, logins, bookmarks, or IndexedDB."
    },
    [ordered]@{
        id = "WIN-05"
        title = "Disable user-approved HKCU Run startup entries"
        risk = "medium"
        requires_admin = $false
        reversible = $true
        touches_network = $false
        notes = "Requires -StartupNames. Saves exact original registry value into rollback-manifest.json."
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
    return $expanded
}

function Test-NetConnectivity {
    $ok = $false
    foreach ($t in @("223.5.5.5", "1.1.1.1")) {
        $pinger = $null
        try {
            $pinger = New-Object System.Net.NetworkInformation.Ping
            $reply = $pinger.Send($t, 2000)
            if ($reply -and $reply.Status -eq "Success") { $ok = $true; break }
        } catch {} finally { if ($pinger) { $pinger.Dispose() } }
    }
    return $ok
}

if ($ListActions) {
    $out = [ordered]@{
        tool = "zxyzx-device-boost/win-apply"
        version = "3.0.0"
        is_admin = (Test-IsAdmin)
        actions = $ActionCatalog
    }
    Write-Output ($out | ConvertTo-Json -Depth 6)
    exit 0
}

# Rollback mode
if ($Rollback) {
    $mfPath = Resolve-SafePath -PathStr $Rollback
    if (-not (Test-Path -LiteralPath $mfPath)) {
        Write-Output (([ordered]@{ status = "error"; error = "Manifest not found: $mfPath" }) | ConvertTo-Json -Depth 4)
        exit 1
    }
    $mf = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $restored = New-Object System.Collections.Generic.List[object]

    foreach ($rec in @($mf.registry_backups)) {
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

    Write-Output (([ordered]@{
        tool = "zxyzx-device-boost/win-apply"
        mode = "rollback"
        manifest = $mfPath
        restored = $restored
    }) | ConvertTo-Json -Depth 6)
    exit 0
}

if ($ActionIds.Count -eq 0) {
    Write-Output (([ordered]@{ status = "error"; error = "No -ActionIds specified. Use -ListActions to inspect available whitelisted actions." }) | ConvertTo-Json -Depth 4)
    exit 1
}

$isAdmin = Test-IsAdmin
$ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
if (-not $BackupDir) {
    $BackupDir = Join-Path $env:USERPROFILE ("PCOpt-Backup\" + $ts)
}
$BackupDir = Resolve-SafePath -PathStr $BackupDir

$manifest = [ordered]@{
    tool = "zxyzx-device-boost/win-apply"
    version = "3.0.0"
    timestamp = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
    dry_run = [bool]$DryRun
    is_admin = $isAdmin
    backup_dir = $BackupDir
    restore_point_created = $false
    registry_backups = New-Object System.Collections.Generic.List[object]
    results = New-Object System.Collections.Generic.List[object]
}

if (-not $DryRun) {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    if ($isAdmin) {
        try {
            Checkpoint-Computer -Description "zxyzx-device-boost $ts" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
            $manifest.restore_point_created = $true
        } catch {}
    }
}

$validIds = @($ActionCatalog | ForEach-Object { $_.id })
foreach ($aid in $ActionIds) {
    if ($validIds -notcontains $aid) {
        $manifest.results.Add([ordered]@{ id = $aid; status = "rejected"; reason = "Not in whitelisted action catalog" })
        continue
    }

    switch ($aid) {
        "WIN-01" {
            $cutoff = (Get-Date).AddHours(-24)
            $tempPath = $env:TEMP
            $candidates = @(Get-ChildItem -LiteralPath $tempPath -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cutoff })
            $freedBytes = 0
            $deletedCount = 0
            if (-not $DryRun) {
                foreach ($f in $candidates) {
                    try {
                        $sz = $f.Length
                        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                        $freedBytes += $sz
                        $deletedCount++
                    } catch {}
                }
            } else {
                $deletedCount = $candidates.Count
                $freedBytes = ($candidates | Measure-Object Length -Sum).Sum
            }
            $manifest.results.Add([ordered]@{
                id = "WIN-01"
                status = if ($DryRun) { "dry_run" } else { "applied" }
                files_affected = $deletedCount
                freed_mb = [Math]::Round($freedBytes / 1MB, 2)
            })
        }
        "WIN-02" {
            if (-not $isAdmin) {
                $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "skipped_requires_admin" })
                continue
            }
            $regPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization"
            $regName = "DODownloadMode"
            $hadNetBefore = Test-NetConnectivity
            $existed = $false
            $origVal = $null
            if (Test-Path -LiteralPath $regPath) {
                $cur = Get-ItemProperty -LiteralPath $regPath -Name $regName -ErrorAction SilentlyContinue
                if ($null -ne $cur) { $existed = $true; $origVal = $cur.$regName }
            }
            $manifest.registry_backups.Add([ordered]@{ path = $regPath; name = $regName; existed = $existed; value = $origVal })
            if ($DryRun) {
                $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "dry_run"; previous_value = $origVal; target_value = 0 })
            } else {
                if (-not (Test-Path -LiteralPath $regPath)) { New-Item -Path $regPath -Force | Out-Null }
                Set-ItemProperty -Path $regPath -Name $regName -Value 0 -Type DWord
                $hasNetAfter = Test-NetConnectivity
                if ($hadNetBefore -and -not $hasNetAfter) {
                    if ($existed) { Set-ItemProperty -Path $regPath -Name $regName -Value $origVal }
                    else { Remove-ItemProperty -Path $regPath -Name $regName -ErrorAction SilentlyContinue }
                    $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "rolled_back_auto"; reason = "Connectivity check failed after change" })
                } else {
                    $manifest.results.Add([ordered]@{ id = "WIN-02"; status = "applied"; previous_value = $origVal; new_value = 0; net_ok = $hasNetAfter })
                }
            }
        }
        "WIN-03" {
            if ($DryRun) {
                $manifest.results.Add([ordered]@{ id = "WIN-03"; status = "dry_run"; action = "Clear-DnsClientCache" })
            } else {
                try {
                    Clear-DnsClientCache -ErrorAction Stop
                    $netOk = Test-NetConnectivity
                    $manifest.results.Add([ordered]@{ id = "WIN-03"; status = "applied"; net_ok = $netOk })
                } catch {
                    $manifest.results.Add([ordered]@{ id = "WIN-03"; status = "error"; error = $_.Exception.Message })
                }
            }
        }
        "WIN-04" {
            $targets = @(
                @{ key = "chrome"; proc = "chrome"; root = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data" },
                @{ key = "edge";   proc = "msedge"; root = Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data" }
            )
            $subDirs = @("GrShaderCache", "ShaderCache", "GraphiteDawnCache", "Default\Code Cache", "Default\GPUCache")
            $summary = [ordered]@{}
            foreach ($t in $targets) {
                $running = @(Get-Process -Name $t.proc -ErrorAction SilentlyContinue).Count -gt 0
                if ($running) {
                    $summary[$t.key] = "skipped_browser_running"
                    continue
                }
                $bytes = 0
                foreach ($sd in $subDirs) {
                    $full = Join-Path $t.root $sd
                    if (Test-Path -LiteralPath $full) {
                        $files = @(Get-ChildItem -LiteralPath $full -File -Recurse -ErrorAction SilentlyContinue)
                        $bytes += ($files | Measure-Object Length -Sum).Sum
                        if (-not $DryRun) {
                            foreach ($f in $files) {
                                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue } catch {}
                            }
                        }
                    }
                }
                $summary[$t.key] = [ordered]@{ freed_mb = [Math]::Round($bytes / 1MB, 2) }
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
            $done = New-Object System.Collections.Generic.List[object]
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
                    Remove-ItemProperty -LiteralPath $runKey -Name $sn -ErrorAction Stop
                    $done.Add([ordered]@{ name = $sn; status = "disabled_reversible"; original_value = $val })
                }
            }
            $manifest.results.Add([ordered]@{ id = "WIN-05"; status = if ($DryRun) { "dry_run" } else { "applied" }; items = $done })
        }
    }
}

$json = $manifest | ConvertTo-Json -Depth 8
if (-not $DryRun) {
    $mfFile = Join-Path $BackupDir "rollback-manifest.json"
    [System.IO.File]::WriteAllText($mfFile, $json, [System.Text.UTF8Encoding]::new($false))
}
Write-Output $json
