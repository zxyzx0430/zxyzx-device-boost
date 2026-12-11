<#
.SYNOPSIS
    zxyzx-device-boost v3.2 - Skill-local launcher.
.DESCRIPTION
    Resolves the scripts directory relative to this file (works both in the source repo and
    after installation), then dispatches to the requested command. Read-only by default.
#>
[CmdletBinding()]
param(
    [ValidateSet("audit", "plan", "apply", "rollback", "verify", "compare", "report", "list")]
    [string]$Command = "audit",

    [ValidateSet("balanced", "office", "gaming")]
    [string]$Scenario = "balanced",
    [string]$OutFile = "",
    [switch]$SkipNetwork,
    [switch]$SkipBufferbloat,
    [switch]$SkipDpc,
    [switch]$SkipStorageScan,

    [string]$Audit = "",
    [string[]]$ActionIds = @(),
    [string[]]$StartupNames = @(),
    [string[]]$TaskNames = @(),
    [string]$BackupDir = "",
    [switch]$DryRun,
    [switch]$ResetBase,
    [switch]$SkipRestorePoint,

    [string]$Before = "",
    [string]$After = "",
    [string]$Manifest = "",
    [ValidateSet("applied", "rollback")]
    [string]$Mode = "applied",
    [string]$Out = "",
    [switch]$AsJson
)

$ErrorActionPreference = "Stop"

$scriptDir = $null
foreach ($cand in @(
    (Join-Path $PSScriptRoot "scripts"),
    (Join-Path $PSScriptRoot "..\..\scripts"),
    (Join-Path $PSScriptRoot "..\scripts")
)) {
    if (Test-Path -LiteralPath (Join-Path $cand "win-audit.ps1")) {
        $scriptDir = (Resolve-Path -LiteralPath $cand).Path
        break
    }
}
if (-not $scriptDir) {
    throw "Cannot locate the scripts directory. Reinstall the skill or run from the source repository."
}

switch ($Command) {
    "audit" {
        $p = @{ Scenario = $Scenario }
        if ($OutFile) { $p.OutFile = $OutFile }
        if ($SkipNetwork) { $p.SkipNetwork = $true }
        if ($SkipBufferbloat) { $p.SkipBufferbloat = $true }
        if ($SkipDpc) { $p.SkipDpc = $true }
        if ($SkipStorageScan) { $p.SkipStorageScan = $true }
        & (Join-Path $scriptDir "win-audit.ps1") @p
    }
    "plan" {
        $p = @{ Audit = $Audit }
        if ($AsJson) { $p.AsJson = $true }
        & (Join-Path $scriptDir "win-plan.ps1") @p
    }
    "apply" {
        $p = @{ ActionIds = $ActionIds }
        if ($StartupNames.Count -gt 0) { $p.StartupNames = $StartupNames }
        if ($TaskNames.Count -gt 0) { $p.TaskNames = $TaskNames }
        if ($BackupDir) { $p.BackupDir = $BackupDir }
        if ($DryRun) { $p.DryRun = $true }
        if ($ResetBase) { $p.ResetBase = $true }
        if ($SkipRestorePoint) { $p.SkipRestorePoint = $true }
        & (Join-Path $scriptDir "win-apply.ps1") @p
    }
    "rollback" {
        & (Join-Path $scriptDir "win-apply.ps1") -Rollback $Manifest
    }
    "verify" {
        $p = @{ Manifest = $Manifest; Mode = $Mode }
        if ($AsJson) { $p.AsJson = $true }
        & (Join-Path $scriptDir "win-verify.ps1") @p
    }
    "compare" {
        $p = @{ Before = $Before; After = $After }
        if ($AsJson) { $p.AsJson = $true }
        & (Join-Path $scriptDir "compare-audit.ps1") @p
    }
    "report" {
        $py = Get-Command python -ErrorAction SilentlyContinue
        if (-not $py) { throw "Python is required for HTML reports." }
        $argsList = @((Join-Path $scriptDir "render-report.py"), $Before)
        if ($After) { $argsList += $After }
        $argsList += @("--out", $Out)
        & $py.Source @argsList
    }
    "list" {
        & (Join-Path $scriptDir "win-apply.ps1") -ListActions
    }
}

exit $LASTEXITCODE
