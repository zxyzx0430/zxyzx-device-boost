<#
.SYNOPSIS
    zxyzx-device-boost v3.1 - Windows-Host No-Root Android ADB Whitelist Apply & Rollback Engine.
.DESCRIPTION
    Pure ASCII PowerShell 5.1+ mirror of android-apply.sh for AI Agents running on Windows.
    Reads references/android-protected-tiers.json to hard-block Tier-4 core/launcher/payment
    packages, saves pre-change values to rollback-manifest.json, runs a Private DNS ping
    watchdog with instant auto-rollback, and supports -Rollback <manifest.json>.
#>
[CmdletBinding()]
param(
    [switch]$ListActions,
    [string[]]$ActionIds = @(),
    [string[]]$Packages = @(),
    [string]$DnsMode = "",
    [string]$DnsHost = "",
    [string]$Serial = "",
    [string]$BackupDir = "",
    [switch]$DryRun,
    [string]$Rollback = ""
)

$ErrorActionPreference = "Stop"

$ActionCatalog = @(
    [ordered]@{ id = "AND-01"; title = "Set UI animation scales to 0.5x"; reversible = $true; touches_network = $false },
    [ordered]@{ id = "AND-02"; title = "Trim system app caches (1024M)"; reversible = $false; touches_network = $false },
    [ordered]@{ id = "AND-03"; title = "Compile ART speed-profile for user-approved packages"; reversible = $true; touches_network = $false },
    [ordered]@{ id = "AND-04"; title = "Disable user-approved non-core bloat packages (pm disable-user --user 0)"; reversible = $true; touches_network = $false },
    [ordered]@{ id = "AND-05"; title = "Configure Private DNS with automatic ping rollback watchdog"; reversible = $true; touches_network = $true }
)

if ($ListActions) {
    Write-Output (([ordered]@{ tool = "zxyzx-device-boost/android-apply"; version = "3.1.0"; actions = $ActionCatalog }) | ConvertTo-Json -Depth 6)
    exit 0
}

$adbCmd = Get-Command adb -ErrorAction SilentlyContinue
if (-not $adbCmd) {
    Write-Output (([ordered]@{ status = "error"; error = "adb not found in PATH" }) | ConvertTo-Json -Depth 4)
    exit 1
}

function Invoke-AdbShell {
    param([string[]]$ArgsList)
    $full = @()
    if ($Serial) { $full += @("-s", $Serial) }
    $full += @("shell") + $ArgsList
    $res = & adb @full 2>$null
    return (($res -join "`n").Trim())
}

function Resolve-SafePath {
    param([string]$P)
    $e = [Environment]::ExpandEnvironmentVariables($P)
    if (-not [System.IO.Path]::IsPathRooted($e)) { $e = Join-Path (Get-Location).Path $e }
    return $e
}

# Load shared 4-Tier protection ruleset
$tierFile = Join-Path (Split-Path -Parent $PSScriptRoot) "references\android-protected-tiers.json"
$blockedExact = @("android","com.android.systemui","com.android.phone","com.android.mms","com.android.settings","com.android.packageinstaller","com.google.android.gms","com.tencent.mm","com.eg.android.AlipayGphone")
$blockedPrefixes = @("com.android.providers.","com.android.server.")
if (Test-Path -LiteralPath $tierFile) {
    try {
        $tf = Get-Content -LiteralPath $tierFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($tf.tier4_hard_blocked_exact) { $blockedExact = @($tf.tier4_hard_blocked_exact) }
        if ($tf.tier4_hard_blocked_prefixes) { $blockedPrefixes = @($tf.tier4_hard_blocked_prefixes) }
    } catch {}
}

function Test-ProtectedPackage {
    param([string]$Pkg)
    if ($blockedExact -contains $Pkg) { return $true }
    foreach ($pre in $blockedPrefixes) {
        if ($Pkg.StartsWith($pre)) { return $true }
    }
    return $false
}

if ($Rollback) {
    $mfPath = Resolve-SafePath -P $Rollback
    if (-not (Test-Path -LiteralPath $mfPath)) {
        Write-Output (([ordered]@{ status = "error"; error = "Manifest not found: $mfPath" }) | ConvertTo-Json -Depth 4)
        exit 1
    }
    $mf = Get-Content -LiteralPath $mfPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $restored = New-Object System.Collections.Generic.List[object]
    if ($mf.settings_global_backup) {
        foreach ($prop in $mf.settings_global_backup.PSObject.Properties) {
            $k = $prop.Name
            $v = $prop.Value
            if ($null -eq $v -or $v -eq "" -or $v -eq "null") {
                Invoke-AdbShell -ArgsList @("settings", "delete", "global", $k) | Out-Null
            } else {
                Invoke-AdbShell -ArgsList @("settings", "put", "global", $k, [string]$v) | Out-Null
            }
            $restored.Add([ordered]@{ type = "settings_global"; key = $k; restored_to = $v })
        }
    }
    foreach ($pkg in @($mf.disabled_packages)) {
        if ($pkg) {
            Invoke-AdbShell -ArgsList @("pm", "enable", $pkg) | Out-Null
            $restored.Add([ordered]@{ type = "package"; package = $pkg; status = "re_enabled" })
        }
    }
    Write-Output (([ordered]@{ tool = "zxyzx-device-boost/android-apply"; mode = "rollback"; restored = $restored }) | ConvertTo-Json -Depth 6)
    exit 0
}

if ($ActionIds.Count -eq 0) {
    Write-Output (([ordered]@{ status = "error"; error = "No -ActionIds specified. Use -ListActions first." }) | ConvertTo-Json -Depth 4)
    exit 1
}

$ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
if (-not $BackupDir) { $BackupDir = Join-Path $env:USERPROFILE ("AndroidOpt-Backup\" + $ts) }
$BackupDir = Resolve-SafePath -P $BackupDir
if (-not $DryRun -and -not (Test-Path -LiteralPath $BackupDir)) {
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
}

$settingsBackup = [ordered]@{}
$disabledPkgs = New-Object System.Collections.Generic.List[string]
$results = New-Object System.Collections.Generic.List[object]

foreach ($act in $ActionIds) {
    switch ($act) {
        "AND-01" {
            foreach ($k in @("window_animation_scale", "transition_animation_scale", "animator_duration_scale")) {
                $settingsBackup[$k] = Invoke-AdbShell -ArgsList @("settings", "get", "global", $k)
                if (-not $DryRun) { Invoke-AdbShell -ArgsList @("settings", "put", "global", $k, "0.5") | Out-Null }
            }
            $results.Add([ordered]@{ id = "AND-01"; status = if ($DryRun) { "dry_run" } else { "applied" } })
        }
        "AND-02" {
            if (-not $DryRun) { Invoke-AdbShell -ArgsList @("pm", "trim-caches", "1024M") | Out-Null }
            $results.Add([ordered]@{ id = "AND-02"; status = if ($DryRun) { "dry_run" } else { "applied" } })
        }
        "AND-03" {
            foreach ($pkg in $Packages) {
                if (-not $pkg) { continue }
                if (-not $DryRun) { Invoke-AdbShell -ArgsList @("cmd", "package", "compile", "-m", "speed-profile", "-f", $pkg) | Out-Null }
                $results.Add([ordered]@{ id = "AND-03"; package = $pkg; status = if ($DryRun) { "dry_run" } else { "applied" } })
            }
        }
        "AND-04" {
            foreach ($pkg in $Packages) {
                if (-not $pkg) { continue }
                if (Test-ProtectedPackage -Pkg $pkg) {
                    $results.Add([ordered]@{ id = "AND-04"; package = $pkg; status = "blocked_core_package" })
                    continue
                }
                if (-not $DryRun) {
                    Invoke-AdbShell -ArgsList @("pm", "disable-user", "--user", "0", $pkg) | Out-Null
                    $disabledPkgs.Add($pkg)
                }
                $results.Add([ordered]@{ id = "AND-04"; package = $pkg; status = if ($DryRun) { "dry_run" } else { "applied" } })
            }
        }
        "AND-05" {
            if (-not $DnsMode) {
                $results.Add([ordered]@{ id = "AND-05"; status = "skipped"; reason = "-DnsMode required" })
                continue
            }
            $origMode = Invoke-AdbShell -ArgsList @("settings", "get", "global", "private_dns_mode")
            $origSpec = Invoke-AdbShell -ArgsList @("settings", "get", "global", "private_dns_specifier")
            $settingsBackup["private_dns_mode"] = $origMode
            $settingsBackup["private_dns_specifier"] = $origSpec
            if ($DryRun) {
                $results.Add([ordered]@{ id = "AND-05"; status = "dry_run" })
            } else {
                Invoke-AdbShell -ArgsList @("settings", "put", "global", "private_dns_mode", $DnsMode) | Out-Null
                if ($DnsHost) { Invoke-AdbShell -ArgsList @("settings", "put", "global", "private_dns_specifier", $DnsHost) | Out-Null }
                $pingOut = Invoke-AdbShell -ArgsList @("ping", "-c", "2", "-W", "2", "223.5.5.5")
                if ($pingOut -match "ttl=") {
                    $results.Add([ordered]@{ id = "AND-05"; status = "applied" })
                } else {
                    if ($origMode -and $origMode -ne "null") { Invoke-AdbShell -ArgsList @("settings", "put", "global", "private_dns_mode", $origMode) | Out-Null }
                    else { Invoke-AdbShell -ArgsList @("settings", "delete", "global", "private_dns_mode") | Out-Null }
                    if ($origSpec -and $origSpec -ne "null") { Invoke-AdbShell -ArgsList @("settings", "put", "global", "private_dns_specifier", $origSpec) | Out-Null }
                    else { Invoke-AdbShell -ArgsList @("settings", "delete", "global", "private_dns_specifier") | Out-Null }
                    $results.Add([ordered]@{ id = "AND-05"; status = "rolled_back_auto" })
                }
            }
        }
        default {
            $results.Add([ordered]@{ id = $act; status = "rejected" })
        }
    }
}

$manifest = [ordered]@{
    tool = "zxyzx-device-boost/android-apply"
    version = "3.1.0"
    timestamp = $ts
    dry_run = [bool]$DryRun
    backup_dir = $BackupDir
    settings_global_backup = $settingsBackup
    disabled_packages = $disabledPkgs
    results = $results
}
$json = $manifest | ConvertTo-Json -Depth 8
if (-not $DryRun) {
    [System.IO.File]::WriteAllText((Join-Path $BackupDir "rollback-manifest.json"), $json, [System.Text.UTF8Encoding]::new($false))
}
Write-Output $json
