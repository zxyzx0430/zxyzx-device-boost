<#
.SYNOPSIS
    One-command cross-IDE Skill installer for zxyzx-device-boost on Windows (pure ASCII).
.DESCRIPTION
    Installs each skill together with the shared scripts/ and references/ folders so that
    relative script paths inside SKILL.md still resolve after installation.
    Existing skill folders are moved to a timestamped backup before replacement.
#>
[CmdletBinding()]
param(
    [ValidateSet("claude", "agents", "gemini", "cursor", "all")]
    [string]$Target = "all",
    [string]$InstallRoot = $env:USERPROFILE,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$repoRoot = $PSScriptRoot
$ts = (Get-Date).ToString("yyyyMMdd-HHmmss")
$skills = @("win-boost", "android-boost", "mac-boost")
$sharedDirs = @("scripts", "references")

$dirs = switch ($Target) {
    "claude" { @((Join-Path $InstallRoot ".claude\skills")) }
    "agents" { @((Join-Path $InstallRoot ".agents\skills")) }
    "gemini" { @((Join-Path $InstallRoot ".gemini\skills")) }
    "cursor" { @((Join-Path $InstallRoot ".cursor\skills")) }
    "all"    { @(
        (Join-Path $InstallRoot ".claude\skills"),
        (Join-Path $InstallRoot ".agents\skills"),
        (Join-Path $InstallRoot ".gemini\skills"),
        (Join-Path $InstallRoot ".cursor\skills")
    ) }
}

$required = @{
    "win-boost"     = @("run.ps1", "scripts\win-audit.ps1", "scripts\win-apply.ps1", "scripts\win-plan.ps1", "scripts\win-verify.ps1")
    "android-boost" = @("scripts\android-audit.ps1", "scripts\android-apply.ps1")
    "mac-boost"     = @("scripts\mac-audit.sh", "scripts\mac-apply.sh")
}

foreach ($dest in $dirs) {
    foreach ($sk in $skills) {
        $src = Join-Path $repoRoot ("skills\" + $sk)
        $dst = Join-Path $dest $sk
        if (-not (Test-Path -LiteralPath $src)) {
            throw "Source skill folder is missing: $src"
        }
        if ($DryRun) {
            Write-Output "[DRY-RUN] install $src -> $dst"
            foreach ($d in $sharedDirs) {
                $sharedSrc = Join-Path $repoRoot $d
                if (Test-Path -LiteralPath $sharedSrc) { Write-Output "[DRY-RUN] copy $sharedSrc -> $(Join-Path $dst $d)" }
            }
            continue
        }

        if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
        if (Test-Path -LiteralPath $dst) {
            $backupRoot = Join-Path $dest "_backup"
            if (-not (Test-Path -LiteralPath $backupRoot)) { New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null }
            $backup = Join-Path $backupRoot ("{0}-{1}" -f $sk, $ts)
            Move-Item -LiteralPath $dst -Destination $backup -Force
            Write-Output "[BACKUP] $dst -> $backup"
        }

        Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        foreach ($d in $sharedDirs) {
            $sharedSrc = Join-Path $repoRoot $d
            if (-not (Test-Path -LiteralPath $sharedSrc)) { continue }
            Copy-Item -LiteralPath $sharedSrc -Destination (Join-Path $dst $d) -Recurse -Force
        }

        foreach ($rel in $required[$sk]) {
            $check = Join-Path $dst $rel
            if (-not (Test-Path -LiteralPath $check)) {
                throw "Post-install check failed: $check is missing"
            }
        }
        Write-Output "[INSTALLED] $sk -> $dst (scripts + references included)"
    }
}

Write-Output "[DONE] target=$Target install_root=$InstallRoot"
