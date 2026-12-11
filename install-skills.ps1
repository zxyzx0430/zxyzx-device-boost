<#
.SYNOPSIS
    One-command cross-IDE Skill installer for zxyzx-device-boost on Windows (pure ASCII).
#>
[CmdletBinding()]
param(
    [ValidateSet("claude", "agents", "gemini", "cursor", "all")]
    [string]$Target = "all",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$repoRoot = $PSScriptRoot
$dirs = switch ($Target) {
    "claude" { @((Join-Path $env:USERPROFILE ".claude\skills")) }
    "agents" { @((Join-Path $env:USERPROFILE ".agents\skills")) }
    "gemini" { @((Join-Path $env:USERPROFILE ".gemini\skills")) }
    "cursor" { @((Join-Path $env:USERPROFILE ".cursor\skills")) }
    "all"    { @(
        (Join-Path $env:USERPROFILE ".claude\skills"),
        (Join-Path $env:USERPROFILE ".agents\skills"),
        (Join-Path $env:USERPROFILE ".gemini\skills")
    ) }
}

foreach ($dest in $dirs) {
    foreach ($sk in @("win-boost", "android-boost", "mac-boost")) {
        $src = Join-Path $repoRoot ("skills\" + $sk)
        $dst = Join-Path $dest $sk
        if ($DryRun) {
            Write-Output "[DRY-RUN] install $src -> $dst"
        } else {
            if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
            if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
            Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
            Write-Output "[INSTALLED] $sk -> $dst"
        }
    }
}
