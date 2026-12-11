<#
.SYNOPSIS
    zxyzx-device-boost v3.2 - Post-apply verification against a rollback manifest.
.DESCRIPTION
    Reads a rollback manifest produced by win-apply.ps1 and verifies that recorded registry
    values, scheduled task states, and deleted paths match the declared outcome.
    Read-only. Exit code 0 when every check passes, 1 when any check fails.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Manifest,
    [ValidateSet("applied", "rollback")]
    [string]$Mode = "applied",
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

$manifestPath = Resolve-SafePath -P $Manifest
if (-not (Test-Path -LiteralPath $manifestPath)) {
    Write-Output (([ordered]@{ status = "error"; error = "Manifest not found: $manifestPath" }) | ConvertTo-Json -Depth 4)
    exit 2
}
$mf = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

$checks = [System.Collections.Generic.List[object]]::new()
$counts = [ordered]@{ ok = 0; mismatch = 0; missing = 0; unexpected_present = 0; still_present = 0; skipped = 0 }

function Add-Check {
    param([string]$Type, [string]$Target, [string]$Status, [string]$Detail = "")
    $checks.Add([ordered]@{ type = $Type; target = $Target; status = $Status; detail = $Detail })
    if ($counts.Contains($Status)) { $counts[$Status]++ }
}

foreach ($rec in @($mf.registry_backups)) {
    if ($Mode -ne "rollback") { break }
    if (-not $rec -or -not $rec.path -or -not $rec.name) { continue }
    try {
        $current = $null
        $found = $false
        if (Test-Path -LiteralPath $rec.path) {
            $item = Get-ItemProperty -LiteralPath $rec.path -Name $rec.name -ErrorAction SilentlyContinue
            if ($null -ne $item -and $item.PSObject.Properties.Name -contains $rec.name) {
                $current = $item.($rec.name)
                $found = $true
            }
        }
        if ($rec.existed) {
            if (-not $found) {
                Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "missing" -Detail "Original value is absent."
            } elseif ([string]$current -eq [string]$rec.value) {
                Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "ok" -Detail ("current={0}" -f $current)
            } else {
                Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "mismatch" -Detail ("expected={0} current={1}" -f $rec.value, $current)
            }
        } else {
            if ($found) {
                Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "unexpected_present" -Detail ("current={0}" -f $current)
            } else {
                Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "ok" -Detail "Value absent as expected."
            }
        }
    } catch {
        Add-Check -Type "registry" -Target ("{0}\{1}" -f $rec.path, $rec.name) -Status "missing" -Detail $_.Exception.Message
    }
}

foreach ($task in @($mf.scheduled_task_backups)) {
    if ($Mode -ne "rollback") { break }
    if (-not $task -or -not $task.task_name) { continue }
    try {
        $t = Get-ScheduledTask -TaskName $task.task_name -TaskPath $task.task_path -ErrorAction Stop
        if (-not $t) { throw "Task not found" }
        $state = [string]$t.State
        if ($task.previous_state -eq "Disabled") {
            if ($state -eq "Disabled") { Add-Check -Type "scheduled_task" -Target ("{0}{1}" -f $task.task_path, $task.task_name) -Status "ok" -Detail "Still disabled." }
            else { Add-Check -Type "scheduled_task" -Target ("{0}{1}" -f $task.task_path, $task.task_name) -Status "mismatch" -Detail ("expected=Disabled current={0}" -f $state) }
        } else {
            if ($state -eq "Disabled") { Add-Check -Type "scheduled_task" -Target ("{0}{1}" -f $task.task_path, $task.task_name) -Status "mismatch" -Detail ("expected={0} current=Disabled" -f $task.previous_state) }
            else { Add-Check -Type "scheduled_task" -Target ("{0}{1}" -f $task.task_path, $task.task_name) -Status "ok" -Detail ("current={0}" -f $state) }
        }
    } catch {
        Add-Check -Type "scheduled_task" -Target ("{0}{1}" -f $task.task_path, $task.task_name) -Status "missing" -Detail $_.Exception.Message
    }
}

$deleted = @($mf.deleted_files | Where-Object { $_ })
foreach ($d in $deleted) {
    if ($Mode -ne "applied") { break }
    if (-not $d -or -not $d.path) { continue }
    if (Test-Path -LiteralPath $d.path) {
        Add-Check -Type "deleted_file" -Target $d.path -Status "still_present" -Detail ("size_mb={0}" -f $d.size_mb)
    } else {
        Add-Check -Type "deleted_file" -Target $d.path -Status "ok" -Detail "Absent."
    }
}

foreach ($r in @($mf.results)) {
    if ($Mode -ne "applied") { break }
    if (-not $r -or -not $r.id) { continue }
    if ($r.id -eq "WIN-02" -and $r.status -eq "applied") {
        try {
            $cur = (Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" -Name "DODownloadMode" -ErrorAction Stop).DODownloadMode
            if ([int]$cur -eq 0) { Add-Check -Type "action_state" -Target "WIN-02" -Status "ok" -Detail "DODownloadMode=0" }
            else { Add-Check -Type "action_state" -Target "WIN-02" -Status "mismatch" -Detail ("DODownloadMode={0}" -f $cur) }
        } catch {
            Add-Check -Type "action_state" -Target "WIN-02" -Status "missing" -Detail $_.Exception.Message
        }
    }
    if ($r.id -eq "WIN-05" -and $r.items) {
        foreach ($item in @($r.items)) {
            if ($item.status -ne "disabled_reversible") { continue }
            $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
            try {
                $v = Get-ItemProperty -LiteralPath $runKey -Name $item.name -ErrorAction SilentlyContinue
                if ($null -ne $v -and $v.PSObject.Properties.Name -contains $item.name) {
                    Add-Check -Type "action_state" -Target ("WIN-05:{0}" -f $item.name) -Status "mismatch" -Detail "Run value still present."
                } else {
                    Add-Check -Type "action_state" -Target ("WIN-05:{0}" -f $item.name) -Status "ok" -Detail "Run value absent."
                }
            } catch {
                Add-Check -Type "action_state" -Target ("WIN-05:{0}" -f $item.name) -Status "missing" -Detail $_.Exception.Message
            }
        }
    }
    if ($r.id -eq "WIN-08" -and $r.items) {
        foreach ($item in @($r.items)) {
            if ($item.status -ne "disabled_reversible") { continue }
            try {
                $t = Get-ScheduledTask -TaskName $item.name -TaskPath $item.path -ErrorAction Stop
                if ([string]$t.State -eq "Disabled") { Add-Check -Type "action_state" -Target ("WIN-08:{0}{1}" -f $item.path, $item.name) -Status "ok" -Detail "Disabled." }
                else { Add-Check -Type "action_state" -Target ("WIN-08:{0}{1}" -f $item.path, $item.name) -Status "mismatch" -Detail ("state={0}" -f $t.State) }
            } catch {
                Add-Check -Type "action_state" -Target ("WIN-08:{0}{1}" -f $item.path, $item.name) -Status "missing" -Detail $_.Exception.Message
            }
        }
    }
}

$failed = $counts.mismatch + $counts.missing + $counts.unexpected_present + $counts.still_present
$out = [ordered]@{
    tool = "zxyzx-device-boost/win-verify"
    version = $ScriptVersion
    manifest = $manifestPath
    mode = $Mode
    summary = [ordered]@{
        total = $checks.Count
        ok = $counts.ok
        failed = $failed
        mismatch = $counts.mismatch
        missing = $counts.missing
        unexpected_present = $counts.unexpected_present
        still_present = $counts.still_present
    }
    note = if ($deleted.Count -ge 200) { "Deleted-file verification is limited to the first 200 recorded files." } elseif ($deleted.Count -gt 0) { "Verified all recorded deleted files." } else { "No deleted files recorded." }
    checks = @($checks)
}

if ($AsJson) {
    Write-Output ($out | ConvertTo-Json -Depth 8)
} else {
    Write-Output ("# win-verify: {0}" -f $manifestPath)
    Write-Output ("OK: {0} / Failed: {1} / Total: {2}" -f $counts.ok, $failed, $checks.Count)
    foreach ($c in $checks) {
        if ($c.status -ne "ok") { Write-Output ("- [{0}] {1} | {2} | {3}" -f $c.status, $c.type, $c.target, $c.detail) }
    }
}

if ($failed -gt 0) { exit 1 }
exit 0
