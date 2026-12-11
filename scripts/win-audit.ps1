<#
.SYNOPSIS
    zxyzx-device-boost: Windows 10 / 11 Read-Only System Audit Script (Zero Modifications).
.DESCRIPTION
    Collects 6-domain diagnostic telemetry into deterministic UTF-8 JSON for AI analysis.
    Compatible with PowerShell 5.1+ and PowerShell 7+, Admin and Non-Admin, Chinese and English Windows.
    Strictly read-only: NEVER modifies registry, services, tasks, network, or files.
#>
[CmdletBinding()]
param(
    [ValidateSet("balanced", "office", "gaming")]
    [string]$Scenario = "balanced",

    [string]$OutFile = "",

    [switch]$SkipNetwork,
    [switch]$SkipBufferbloat,
    [switch]$SkipDpc,
    [switch]$SkipStorageScan,

    [int]$PingCount = 5,

    [int]$PingTimeoutMs = 1500,

    [int]$BufferbloatBytes = 16777216
)

$ErrorActionPreference = "SilentlyContinue"
$ProgressPreference = "SilentlyContinue"

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

# Localized Wi-Fi band label built from code points to keep this file pure ASCII.
$CjkBand = -join [char[]]@(0x9891, 0x6BB5)
$BandPattern = "(?:Band|" + [regex]::Escape($CjkBand) + ")\s*:\s*(.+)"

$swTotal = [System.Diagnostics.Stopwatch]::StartNew()

function Invoke-SafeProbe {
    param(
        [string]$Name,
        [scriptblock]$Block
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $data = & $Block
        $sw.Stop()
        return [ordered]@{
            status      = "ok"
            duration_ms = [int]$sw.ElapsedMilliseconds
            data        = $data
        }
    } catch {
        $sw.Stop()
        $msg = $_.Exception.Message
        $st = "error"
        if ($msg -match "Access.*denied|\u62d2\u7edd\u8bbf\u95ee|Unauthorized|privilege|\u6743\u9650") {
            $st = "restricted"
        }
        return [ordered]@{
            status      = $st
            duration_ms = [int]$sw.ElapsedMilliseconds
            reason      = $msg
            data        = $null
        }
    }
}

function Get-StatsFromNumbers {
    param([double[]]$Values)
    if (-not $Values -or $Values.Count -eq 0) {
        return [ordered]@{ count = 0; min = $null; median = $null; max = $null }
    }
    $sorted = $Values | Sort-Object
    $cnt = $sorted.Count
    $mid = [int][Math]::Floor($cnt / 2)
    if ($cnt % 2 -eq 1) {
        $med = $sorted[$mid]
    } else {
        $med = ($sorted[$mid - 1] + $sorted[$mid]) / 2.0
    }
    return [ordered]@{
        count  = $cnt
        min    = [Math]::Round($sorted[0], 2)
        median = [Math]::Round($med, 2)
        max    = [Math]::Round($sorted[$cnt - 1], 2)
    }
}

function Measure-PingHost {
    param(
        [string]$Target,
        [int]$Count = 5,
        [int]$TimeoutMs = 1500
    )
    $rtts = [System.Collections.Generic.List[double]]::new()
    $loss = 0
    $pinger = $null
    try {
        $pinger = New-Object System.Net.NetworkInformation.Ping
        for ($i = 0; $i -lt $Count; $i++) {
            try {
                $reply = $pinger.Send($Target, $TimeoutMs)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                    $rtts.Add([double]$reply.RoundtripTime)
                } else {
                    $loss++
                }
            } catch {
                $loss++
            }
        }
    } finally {
        if ($pinger) { $pinger.Dispose() }
    }
    $stats = Get-StatsFromNumbers -Values ($rtts.ToArray())
    $jitter = $null
    if ($rtts.Count -gt 1 -and $null -ne $stats.median) {
        $sq = 0.0
        foreach ($v in $rtts) { $sq += [Math]::Pow(($v - [double]$stats.median), 2) }
        $jitter = [Math]::Round([Math]::Sqrt($sq / $rtts.Count), 2)
    }
    return [ordered]@{
        target   = $Target
        sent     = $Count
        received = $rtts.Count
        loss_pct = [Math]::Round(($loss / [Math]::Max($Count, 1)) * 100, 1)
        min_ms   = $stats.min
        median_ms = $stats.median
        max_ms   = $stats.max
        jitter_ms = $jitter
    }
}

function Get-DirSizeMB {
    param([string]$Path, [int]$MaxFiles = 15000)
    $info = Get-DirSizeInfo -Path $Path -MaxFiles $MaxFiles
    if ($null -eq $info) { return $null }
    return $info.size_mb
}

function Get-DirSizeInfo {
    param(
        [string]$Path,
        [int]$MaxFiles = 15000,
        [int]$TimeBudgetMs = 20000
    )
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $sum = [int64]0
    $n = 0
    $truncated = $false
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        if ($sw.ElapsedMilliseconds -gt $TimeBudgetMs) { $truncated = $true; break }
        $dir = $stack.Pop()
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
                try {
                    $sum += (New-Object System.IO.FileInfo($f)).Length
                    $n++
                } catch {}
                if ($n -ge $MaxFiles) { $truncated = $true; break }
            }
        } catch {}
        if ($n -ge $MaxFiles) { break }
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
    return [ordered]@{
        size_mb   = [Math]::Round($sum / 1MB, 1)
        files     = $n
        truncated = $truncated
    }
}

function Get-TempReclaimableInfo {
    param([string]$Path, [int]$MaxFiles = 20000, [int]$TimeBudgetMs = 20000)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $cutoff = (Get-Date).AddHours(-24)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $total = [int64]0
    $old = [int64]0
    $oldCount = 0
    $n = 0
    $truncated = $false
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        if ($sw.ElapsedMilliseconds -gt $TimeBudgetMs) { $truncated = $true; break }
        $dir = $stack.Pop()
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles($dir)) {
                try {
                    $fi = New-Object System.IO.FileInfo($f)
                    $total += $fi.Length
                    if ($fi.LastWriteTime -lt $cutoff) {
                        $old += $fi.Length
                        $oldCount++
                    }
                    $n++
                } catch {}
                if ($n -ge $MaxFiles) { $truncated = $true; break }
            }
        } catch {}
        if ($n -ge $MaxFiles) { break }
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
    return [ordered]@{
        total_mb      = [Math]::Round($total / 1MB, 1)
        reclaimable_mb = [Math]::Round($old / 1MB, 1)
        reclaimable_files = $oldCount
        files         = $n
        truncated     = $truncated
    }
}

function Get-CommitInfo {
    try {
        $m = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
        $limit = [double]$m.CommitLimit
        $used = [double]$m.CommittedBytes
        if ($limit -le 0) { return $null }
        return [ordered]@{
            limit_gb  = [Math]::Round($limit / 1GB, 2)
            used_gb   = [Math]::Round($used / 1GB, 2)
            free_gb   = [Math]::Round(($limit - $used) / 1GB, 2)
            free_pct  = [Math]::Round((($limit - $used) / $limit) * 100, 1)
            peak_gb   = $null
        }
    } catch {
        return $null
    }
}

function Get-FastStartupEnabled {
    try {
        $v = (Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name HiberbootEnabled -ErrorAction Stop).HiberbootEnabled
        return ([int]$v -eq 1)
    } catch {
        return $null
    }
}

function Get-OsSupportStatus {
    param([string]$Caption, [string]$Build)
    $b = 0
    [void][int]::TryParse($Build, [ref]$b)
    if ($b -gt 0 -and $b -lt 22000) {
        return [ordered]@{ status = "eol"; note = "Windows 10 support ended 2025-10-14; plan upgrade or ESU." }
    }
    if ($b -ge 22000) {
        return [ordered]@{ status = "supported"; note = "Windows 11 is within support." }
    }
    return [ordered]@{ status = "unknown"; note = "" }
}

function Get-DeliveryOptimizationPolicy {
    try {
        $p = Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" -Name DODownloadMode -ErrorAction SilentlyContinue
        if ($null -ne $p) { return [ordered]@{ configured = $true; value = $p.DODownloadMode } }
    } catch {}
    return [ordered]@{ configured = $false; value = $null }
}

function Get-StartupApprovedMap {
    $map = @{}
    try {
        $p = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" -ErrorAction Stop
        foreach ($prop in $p.PSObject.Properties) {
            if ($prop.Name -match "^PS") { continue }
            $bytes = $prop.Value
            $enabled = $true
            if ($bytes -is [byte[]] -and $bytes.Length -gt 0) {
                $enabled = (($bytes[0] -band 1) -eq 0)
            }
            $map[$prop.Name] = $enabled
        }
    } catch {}
    return $map
}

function Get-StartupFolderItems {
    $items = [System.Collections.Generic.List[object]]::new()
    $roots = @(
        @{ scope = "HKCU"; path = (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Startup") },
        @{ scope = "HKLM"; path = (Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\StartUp") }
    )
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r.path)) { continue }
        try {
            Get-ChildItem -LiteralPath $r.path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "desktop.ini" } | ForEach-Object {
                $items.Add([ordered]@{
                    scope = $r.scope
                    name  = $_.Name
                    path  = $_.FullName
                })
            }
        } catch {}
    }
    return $items
}

function Get-BatteryHealth {
    try {
        $bat = @(Get-CimInstance Win32_Battery -ErrorAction Stop)
        if ($bat.Count -eq 0) { return $null }
        $design = $null
        $full = $null
        try {
            $static = Get-CimInstance -Namespace "root\wmi" -ClassName BatteryStaticData -ErrorAction Stop | Select-Object -First 1
            if ($static -and $static.DesignedCapacity) { $design = [double]$static.DesignedCapacity }
        } catch {}
        try {
            $fc = Get-CimInstance -Namespace "root\wmi" -ClassName BatteryFullChargedCapacity -ErrorAction Stop | Select-Object -First 1
            if ($fc -and $fc.FullChargedCapacity) { $full = [double]$fc.FullChargedCapacity }
        } catch {}
        $wear = $null
        if ($design -and $full -and $design -gt 0) {
            $wear = [Math]::Round((1 - ($full / $design)) * 100, 1)
        }
        return [ordered]@{
            present = $true
            design_mwh = $design
            full_charge_mwh = $full
            wear_pct = $wear
        }
    } catch {
        return $null
    }
}

function Get-DpcIsrSample {
    param([int]$Samples = 3, [int]$IntervalMs = 1000)
    $dpc = [System.Collections.Generic.List[double]]::new()
    $isr = [System.Collections.Generic.List[double]]::new()
    for ($i = 0; $i -lt $Samples; $i++) {
        try {
            $p = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
            $dpc.Add([double]$p.PercentDPCTime)
            $isr.Add([double]$p.PercentInterruptTime)
        } catch {}
        if ($i -lt ($Samples - 1)) { Start-Sleep -Milliseconds $IntervalMs }
    }
    if ($dpc.Count -eq 0) { return $null }
    return [ordered]@{
        dpc_pct_avg = [Math]::Round((($dpc | Measure-Object -Average).Average), 2)
        isr_pct_avg = [Math]::Round((($isr | Measure-Object -Average).Average), 2)
        samples = $dpc.Count
    }
}

function Get-CurrentCpuTop {
    param([int]$Top = 10)
    $rows = @()
    try {
        $rows = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop |
            Where-Object { $_.Name -notin @("_Total", "Idle") -and $_.PercentProcessorTime -gt 0 } |
            Sort-Object PercentProcessorTime -Descending |
            Select-Object -First $Top |
            ForEach-Object {
                [ordered]@{
                    name = $_.Name
                    pid = $_.IDProcess
                    cpu_pct = [int]$_.PercentProcessorTime
                    ws_mb = [Math]::Round(([double]$_.WorkingSet / 1MB), 1)
                }
            })
    } catch {}
    return $rows
}

function Protect-CommandLine {
    param([string]$CommandLine)
    if (-not $CommandLine) { return $CommandLine }
    $redacted = $CommandLine
    $patterns = @(
        @('(?i)(--?(?:token|api[-_]?key|apikey|password|passwd|pwd|secret|access[-_]?key|auth[-_]?token|client[-_]?secret|refresh[-_]?token)(?:\s*=\s*|\s+))("[^"]*"|''[^'']*''|\S+)', '$1<redacted>'),
        @('(?i)(Authorization\s*:\s*(?:Bearer|Basic)\s+)\S+', '$1<redacted>'),
        @('(?i)\b(Bearer\s+)[A-Za-z0-9\-\._~\+/]+=*', '$1<redacted>'),
        @('(?i)((?:"?(?:api[_-]?key|token|password|secret|authorization)"?\s*[:=]\s*))"[^"]*"', '$1"<redacted>"'),
        @('\b(?:sk-[A-Za-z0-9_\-]{8,}|gh[pousr]_[A-Za-z0-9]{8,}|xox[baprs]-[A-Za-z0-9\-]{8,}|AKIA[0-9A-Z]{12,}|AIza[0-9A-Za-z_\-]{20,})', '<redacted>')
    )
    foreach ($p in $patterns) {
        $redacted = [regex]::Replace($redacted, $p[0], $p[1])
    }
    if ($redacted.Length -gt 220) { $redacted = $redacted.Substring(0, 220) + "..." }
    return $redacted
}

function Get-ProcessCommandLines {
    param([int[]]$Pids)
    $map = @{}
    foreach ($pidValue in $Pids) {
        try {
            $p = Get-CimInstance Win32_Process -Filter ("ProcessId=" + $pidValue) -ErrorAction Stop
            if ($p) {
                $map[[string]$pidValue] = [ordered]@{
                    executable_path = [string]$p.ExecutablePath
                    command_line = (Protect-CommandLine -CommandLine ([string]$p.CommandLine))
                }
            }
        } catch {}
    }
    return $map
}

function Get-StorageReliability {
    param([string]$FriendlyName)
    try {
        $d = Get-PhysicalDisk -FriendlyName $FriendlyName -ErrorAction Stop | Select-Object -First 1
        if (-not $d) { return $null }
        $c = Get-StorageReliabilityCounter -PhysicalDisk $d -ErrorAction Stop
        return [ordered]@{
            temperature = $c.Temperature
            wear = $c.Wear
            read_errors_total = $c.ReadErrorsTotal
            power_on_hours = $c.PowerOnHours
        }
    } catch {
        return $null
    }
}

function Get-PnpErrorMeaning {
    param([int]$Code)
    switch ($Code) {
        1 { return "Device not configured correctly" }
        10 { return "Device cannot start" }
        12 { return "Not enough free resources" }
        18 { return "Reinstall drivers" }
        22 { return "Device disabled" }
        28 { return "Drivers not installed" }
        31 { return "Device cannot start (driver issue)" }
        43 { return "Driver reported failure" }
        default { return "ConfigManagerErrorCode $Code" }
    }
}

function Get-DefaultInterfaceInfo {
    try {
        $route = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction Stop | Sort-Object RouteMetric | Select-Object -First 1
        if (-not $route) { return $null }
        $ad = Get-NetAdapter -InterfaceIndex $route.ifIndex -ErrorAction SilentlyContinue | Select-Object -First 1
        return [ordered]@{
            alias = if ($ad) { $ad.Name } else { $null }
            description = if ($ad) { $ad.InterfaceDescription } else { $null }
            interface_index = $route.ifIndex
            gateway = $route.NextHop
            link_speed = if ($ad) { $ad.LinkSpeed } else { $null }
        }
    } catch {
        return $null
    }
}

function Get-WifiBandFromChannel {
    param($Channel, $RadioType)
    if ($Channel -eq $null) { return $null }
    $ch = [int]$Channel
    if ($ch -ge 1 -and $ch -le 14) { return "2.4GHz" }
    if ($ch -ge 32 -and $ch -le 177) { return "5GHz" }
    if ($ch -ge 1 -and $ch -le 233) { return "6GHz" }
    return $null
}

function Get-ShadowStorageInfo {
    try {
        $s = @(Get-CimInstance Win32_ShadowStorage -ErrorAction Stop)
        if ($s.Count -eq 0) { return @() }
        return @($s | ForEach-Object {
            [ordered]@{
                used_gb = [Math]::Round($_.UsedSpace / 1GB, 2)
                allocated_gb = [Math]::Round($_.AllocatedSpace / 1GB, 2)
                max_gb = [Math]::Round($_.MaxSpace / 1GB, 2)
            }
        })
    } catch {
        return $null
    }
}

function Get-KnownStorageConsumers {
    param([int]$TimeBudgetMs = 20000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $targets = [System.Collections.Generic.List[object]]::new()
    $add = {
        param([string]$Path, [string]$Category)
        if ($sw.ElapsedMilliseconds -gt $TimeBudgetMs) { return }
        if (-not (Test-Path -LiteralPath $Path)) { return }
        $info = Get-DirSizeInfo -Path $Path -MaxFiles 20000 -TimeBudgetMs 2500
        if ($info) {
            $targets.Add([ordered]@{
                path = $Path
                category = $Category
                size_mb = $info.size_mb
                truncated = $info.truncated
            })
        }
    }
    $add.Invoke("C:\Windows\WinSxS", "windows_component_store")
    $add.Invoke("C:\Windows\Installer", "windows_installer_cache")
    $add.Invoke("C:\Windows\SoftwareDistribution\Download", "windows_update_cache")
    $add.Invoke($env:TEMP, "user_temp")
    $add.Invoke("C:\Windows\Temp", "windows_temp")
    $add.Invoke((Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data"), "chrome_user_data")
    $add.Invoke((Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data"), "edge_user_data")
    $add.Invoke((Join-Path $env:USERPROFILE ".cache"), "user_cache")
    $add.Invoke((Join-Path $env:USERPROFILE ".android\avd"), "android_avd")
    $add.Invoke((Join-Path $env:USERPROFILE ".codex"), "codex_data")
    $add.Invoke((Join-Path $env:USERPROFILE ".claude"), "claude_data")
    $add.Invoke((Join-Path $env:USERPROFILE ".gemini"), "gemini_data")
    return @($targets | Sort-Object size_mb -Descending)
}

function Get-RootLargeFiles {
    $items = @()
    try {
        $items = @(Get-ChildItem -LiteralPath "C:\" -Force -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Length -gt 256MB } |
            Sort-Object Length -Descending |
            ForEach-Object {
                [ordered]@{ name = $_.Name; size_gb = [Math]::Round($_.Length / 1GB, 2) }
            })
    } catch {}
    return $items
}

$isAdmin = $false
try {
    $wp = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $isAdmin = $wp.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}

$safetyAlerts = [System.Collections.Generic.List[string]]::new()

# 1. Hardware, OS, Display & Storage Health
$probeHardware = Invoke-SafeProbe -Name "hardware_storage" -Block {
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $batteries = @(Get-CimInstance Win32_Battery)
    $formFactor = if ($batteries.Count -gt 0) { "laptop" } else { "desktop" }
    $commit = Get-CommitInfo
    $fastStartup = Get-FastStartupEnabled
    $osSupport = Get-OsSupportStatus -Caption $os.Caption -Build $os.BuildNumber
    $doPolicy = Get-DeliveryOptimizationPolicy
    $batteryHealth = Get-BatteryHealth

    $cpuName = [string]$cpu.Name
    $cpuGuardrail = "standard"
    if ($cpuName -match "X3D") {
        $cpuGuardrail = "amd_x3d_preserve_dynamic_scheduler"
    } elseif ($cpuName -match "1[2-5]\d{3}|Core\(TM\) Ultra|Ultra [579]") {
        $cpuGuardrail = "intel_hybrid_preserve_thread_director"
    }

    $ramTotalGB = [Math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $ramFreeGB  = [Math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $ramUsedPct = if ($ramTotalGB -gt 0) { [Math]::Round((($ramTotalGB - $ramFreeGB) / $ramTotalGB) * 100, 1) } else { $null }

    $lastBoot = $os.LastBootUpTime
    $uptimeHours = if ($lastBoot) { [Math]::Round(((Get-Date) - $lastBoot).TotalHours, 1) } else { $null }
    $fastStartupWarn = ($uptimeHours -ne $null -and $uptimeHours -ge 168)

    $gpus = @(Get-CimInstance Win32_VideoController | ForEach-Object {
        $curHz = $_.CurrentRefreshRate
        $maxHz = $_.MaxRefreshRate
        [ordered]@{
            name                = $_.Name
            driver_version      = $_.DriverVersion
            current_refresh_hz  = $curHz
            max_refresh_hz      = $maxHz
            stuck_at_60hz_warn  = ($curHz -eq 60 -and $maxHz -gt 60)
            resolution          = "$($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution)"
            is_virtual          = ($_.Name -match "Virtual|Oray|GameViewer|Idd|Remote|Basic Render|Parsec|Sunshine")
        }
    })

    $disks = @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
        $sizeGB = if ($_.Size) { [Math]::Round($_.Size / 1GB, 2) } else { 0 }
        $freeGB = if ($_.FreeSpace) { [Math]::Round($_.FreeSpace / 1GB, 2) } else { 0 }
        $freePct = if ($sizeGB -gt 0) { [Math]::Round(($freeGB / $sizeGB) * 100, 1) } else { 0 }
        if ($_.DeviceID -eq "C:" -and $freePct -lt 5) {
            $safetyAlerts.Add("C: drive critically low (${freePct}% free, ${freeGB} GB). Free space before any system changes.")
        }
        [ordered]@{
            drive             = $_.DeviceID
            size_gb           = $sizeGB
            free_gb           = $freeGB
            free_pct          = $freePct
            low_space_warning = ($freePct -lt 15)
        }
    })

    $physicalDisks = @()
    try {
        $physicalDisks = @(Get-PhysicalDisk | ForEach-Object {
            if ($_.HealthStatus -and $_.HealthStatus -ne "Healthy") {
                $safetyAlerts.Add("Physical disk '$($_.FriendlyName)' reports HealthStatus=$($_.HealthStatus). Back up data immediately.")
            }
            [ordered]@{
                name          = $_.FriendlyName
                media_type    = [string]$_.MediaType
                bus_type      = [string]$_.BusType
                health_status = [string]$_.HealthStatus
                size_gb       = [Math]::Round($_.Size / 1GB, 1)
                reliability   = (Get-StorageReliability -FriendlyName $_.FriendlyName)
            }
        })
    } catch {}

    $pnpErrors = @()
    try {
        $pnpErrors = @(Get-CimInstance Win32_PnPEntity -Filter "ConfigManagerErrorCode <> 0" | Select-Object -First 10 | ForEach-Object {
            [ordered]@{
                name       = $_.Name
                error_code = $_.ConfigManagerErrorCode
                meaning    = (Get-PnpErrorMeaning -Code ([int]$_.ConfigManagerErrorCode))
            }
        })
    } catch {}

    $gpuErrors7d = 0
    try {
        $since = (Get-Date).AddDays(-7)
        $evts = @(Get-WinEvent -FilterHashtable @{ LogName = "System"; StartTime = $since; Level = 1,2,3; ProviderName = @("nvlddmkm","amdkmdag","igfx","Display","dxgkrnl") } -MaxEvents 200 -ErrorAction Stop)
        $gpuErrors7d = $evts.Count
    } catch {
        if ($_.FullyQualifiedErrorId -match "NoMatchingEventsFound" -or $_.Exception.Message -match "No events were found|\u627e\u4e0d\u5230") {
            $gpuErrors7d = 0
        } else {
            $gpuErrors7d = "restricted"
        }
    }

    $powerPlan = $null
    try {
        $pp = (& powercfg /getactivescheme 2>$null) -join " "
        if ($pp) { $powerPlan = $pp.Trim() }
    } catch {}

    $procs = @(Get-Process)
    $topMem = @($procs | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 | ForEach-Object {
        [ordered]@{
            name       = $_.ProcessName
            pid        = $_.Id
            ws_mb      = [Math]::Round($_.WorkingSet64 / 1MB, 1)
            private_mb = [Math]::Round($_.PrivateMemorySize64 / 1MB, 1)
        }
    })
    $cmdMap = Get-ProcessCommandLines -Pids @($topMem | ForEach-Object { [int]$_.pid })
    foreach ($item in $topMem) {
        $details = $cmdMap[[string]$item.pid]
        if ($details) {
            $item['command_line'] = $details.command_line
            $item['executable_path'] = $details.executable_path
        }
    }
    $topCpu = @($procs | Sort-Object CPU -Descending | Select-Object -First 10 | ForEach-Object {
        [ordered]@{
            name    = $_.ProcessName
            pid     = $_.Id
            cpu_sec = if ($_.CPU) { [Math]::Round($_.CPU, 1) } else { 0 }
        }
    })
    $currentCpu = @(Get-CurrentCpuTop -Top 10)

    return [ordered]@{
        os_caption          = $os.Caption
        os_build            = $os.BuildNumber
        device_form_factor  = $formFactor
        manufacturer_model  = "$($cs.Manufacturer) $($cs.Model)".Trim()
        cpu_name            = $cpuName
        cpu_cores           = $cpu.NumberOfCores
        cpu_logical         = $cpu.NumberOfLogicalProcessors
        cpu_guardrail       = $cpuGuardrail
        ram_total_gb        = $ramTotalGB
        ram_free_gb         = $ramFreeGB
        ram_used_pct        = $ramUsedPct
        last_boot_time      = if ($lastBoot) { $lastBoot.ToString("yyyy-MM-dd HH:mm:ss") } else { $null }
        uptime_hours        = $uptimeHours
        fast_startup_warn   = $fastStartupWarn
        fast_startup_enabled = $fastStartup
        os_support          = $osSupport
        commit              = $commit
        battery_health      = $batteryHealth
        delivery_optimization = $doPolicy
        gpus_and_displays   = $gpus
        logical_disks       = $disks
        physical_disks      = $physicalDisks
        pnp_error_devices   = $pnpErrors
        active_power_plan   = $powerPlan
        gpu_error_events_7d = $gpuErrors7d
        process_count       = $procs.Count
        top_mem_processes   = $topMem
        top_cpu_processes   = $topCpu
        current_cpu_top     = $currentCpu
    }
}

# 2. Network, Wi-Fi, Ping, DNS & 100Mbps Trap
$probeNetwork = Invoke-SafeProbe -Name "network" -Block {
    $adapters = @()
    $fastEthernetTrap = $false
    try {
        $adapters = @(Get-NetAdapter | Where-Object { $_.Status -eq "Up" } | ForEach-Object {
            $speedMbps = if ($_.LinkSpeed -match "(\d+(?:\.\d+)?)\s*Gbps") { [double]$matches[1] * 1000 }
                         elseif ($_.LinkSpeed -match "(\d+(?:\.\d+)?)\s*Mbps") { [double]$matches[1] }
                         else { $null }
            $isWired = ($_.InterfaceDescription -notmatch "Wi-Fi|Wireless|WLAN|802\.11" -and $_.Name -notmatch "Wi-Fi|WLAN")
            if ($isWired -and $speedMbps -ne $null -and $speedMbps -le 100) {
                $fastEthernetTrap = $true
            }
            [ordered]@{
                name        = $_.Name
                description = $_.InterfaceDescription
                link_speed  = $_.LinkSpeed
                speed_mbps  = $speedMbps
                is_wired    = $isWired
                driver_ver  = $_.DriverVersion
            }
        })
    } catch {}

    $gateway = $null
    try {
        $route = Get-NetRoute -DestinationPrefix "0.0.0.0/0" | Sort-Object RouteMetric | Select-Object -First 1
        if ($route) { $gateway = $route.NextHop }
    } catch {}
    $defaultInterface = Get-DefaultInterfaceInfo

    $wifiInfo = $null
    try {
        $wlanRaw = & netsh wlan show interfaces 2>$null
        if ($wlanRaw) {
            $wlanText = ($wlanRaw -join "`n")
            $sig = if ($wlanText -match "(?:Signal|\u4fe1\u53f7)\s*:\s*(\d+)%") { [int]$matches[1] } else { $null }
            $chan = if ($wlanText -match "(?:Channel|\u4fe1\u9053)\s*:\s*(\d+)") { [int]$matches[1] } else { $null }
            $radio = if ($wlanText -match "(?:Radio type|\u65e0\u7ebf\u7535\u7c7b\u578b)\s*:\s*(.+)") { $matches[1].Trim() } else { $null }
            $rx = if ($wlanText -match "(?:Receive rate|\u63a5\u6536\u901f\u7387).*?:\s*([\d\.]+)") { [double]$matches[1] } else { $null }
            $tx = if ($wlanText -match "(?:Transmit rate|\u4f20\u8f93\u901f\u7387).*?:\s*([\d\.]+)") { [double]$matches[1] } else { $null }
            if ($sig -ne $null -or $chan -ne $null) {
                $bandRaw = if ($wlanText -match $BandPattern) { $matches[1].Trim() } else { $null }
                $band = if ($bandRaw) { $bandRaw } else { Get-WifiBandFromChannel -Channel $chan -RadioType $radio }
                $wifiInfo = [ordered]@{
                    signal_pct  = $sig
                    channel     = $chan
                    band        = $band
                    radio_type  = $radio
                    rx_mbps     = $rx
                    tx_mbps     = $tx
                }
            }
        }
    } catch {}

    $pingGateway = $null
    $pingPublic = $null
    $dnsStats = $null
    if (-not $SkipNetwork) {
        if ($gateway) {
            $pingGateway = Measure-PingHost -Target $gateway -Count $PingCount -TimeoutMs $PingTimeoutMs
        }
        $pingPublic = Measure-PingHost -Target "223.5.5.5" -Count $PingCount -TimeoutMs $PingTimeoutMs
        if ($pingPublic.received -eq 0) {
            $pingPublic = Measure-PingHost -Target "1.1.1.1" -Count $PingCount -TimeoutMs $PingTimeoutMs
        }

        $dnsTimes = [System.Collections.Generic.List[double]]::new()
        $hosts = @("www.baidu.com", "www.qq.com", "github.com", "www.microsoft.com", "www.cloudflare.com")
        foreach ($h in $hosts) {
            $swDns = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $task = [System.Net.Dns]::GetHostAddressesAsync($h)
                if ($task.Wait($PingTimeoutMs)) {
                    $swDns.Stop()
                    $dnsTimes.Add([double]$swDns.ElapsedMilliseconds)
                }
            } catch {}
        }
        $dnsStats = Get-StatsFromNumbers -Values ($dnsTimes.ToArray())
        if ($dnsStats) {
            $dnsStats['cache_note'] = "OS resolver cache may make this a cache-hit measurement."
        }
    }

    $vpnAdapters = @($adapters | Where-Object {
        $_.name -match "TUN|TAP|WireGuard|Clash|Mihomo|v2ray|VPN|Tailscale|ZeroTier|Wintun|Meta" -or
        $_.description -match "TUN|TAP|WireGuard|Wintun|VPN|Virtual|Cisco AnyConnect|OpenVPN"
    } | ForEach-Object { $_.name })

    $sysProxyEnabled = $false
    try {
        $inet = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue
        if ($inet -and $inet.ProxyEnable -eq 1) { $sysProxyEnabled = $true }
    } catch {}
    $vpnProxyDetected = ($vpnAdapters.Count -gt 0 -or $sysProxyEnabled)

    $bufferbloat = $null
    if (-not $SkipNetwork -and -not $SkipBufferbloat) {
        try {
            $probeUrl = "https://speed.cloudflare.com/__down?bytes=$BufferbloatBytes"
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add("User-Agent", "zxyzx-device-boost/3.2")
            $dlTask = $wc.DownloadDataTaskAsync($probeUrl)
            Start-Sleep -Milliseconds 100
            $loadedGw = if ($gateway) { Measure-PingHost -Target $gateway -Count 4 -TimeoutMs $PingTimeoutMs } else { $null }
            $loadedPub = Measure-PingHost -Target "223.5.5.5" -Count 4 -TimeoutMs $PingTimeoutMs
            if ($loadedPub.received -eq 0) {
                $loadedPub = Measure-PingHost -Target "1.1.1.1" -Count 4 -TimeoutMs $PingTimeoutMs
            }
            $completedDuringPing = $dlTask.IsCompleted
            if (-not $completedDuringPing) { $wc.CancelAsync() }
            $wc.Dispose()

            $deltaPub = $null
            if ($pingPublic -and $pingPublic.median_ms -ne $null -and $loadedPub -and $loadedPub.median_ms -ne $null) {
                $deltaPub = [Math]::Round($loadedPub.median_ms - $pingPublic.median_ms, 1)
            }
            $grade = "unknown"
            if ($deltaPub -ne $null) {
                if ($deltaPub -lt 15) { $grade = "A" }
                elseif ($deltaPub -lt 40) { $grade = "B" }
                elseif ($deltaPub -lt 100) { $grade = "C" }
                else { $grade = "D" }
            }
            $confidence = "high"
            if ($vpnProxyDetected) { $confidence = "low" }
            if ($completedDuringPing) { $confidence = "low" }
            $bbNote = "Loaded ping is measured while a $([Math]::Round($BufferbloatBytes / 1MB, 1)) MB download runs."
            if ($completedDuringPing) { $bbNote = $bbNote + " Download finished before the pings; result may understate bufferbloat." }
            if ($vpnProxyDetected) { $bbNote = $bbNote + " VPN/proxy detected; result is reference-only." }
            $bufferbloat = [ordered]@{
                loaded_ping_gateway = $loadedGw
                loaded_ping_public  = $loadedPub
                delta_public_ms     = $deltaPub
                grade               = $grade
                confidence          = $confidence
                payload_bytes       = $BufferbloatBytes
                download_completed_during_ping = $completedDuringPing
                note                = $bbNote
            }
        } catch {
            $bufferbloat = [ordered]@{ status = "unavailable"; error = $_.Exception.Message }
        }
    }

    return [ordered]@{
        active_adapters         = $adapters
        default_gateway         = $gateway
        default_interface       = $defaultInterface
        fast_ethernet_100m_trap = $fastEthernetTrap
        vpn_proxy_detected      = $vpnProxyDetected
        vpn_adapters            = $vpnAdapters
        system_proxy_enabled    = $sysProxyEnabled
        wifi                    = $wifiInfo
        network_tests_skipped   = [bool]$SkipNetwork
        ping_gateway            = $pingGateway
        ping_public             = $pingPublic
        dns_latency_ms          = $dnsStats
        bufferbloat             = $bufferbloat
    }
}

# 3. Browsers (Chrome & Edge) Memory & Cache Bloat
$probeBrowsers = Invoke-SafeProbe -Name "browsers" -Block {
    $result = [ordered]@{}
    $targets = @(
        @{ key = "chrome"; proc = "chrome"; userData = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data" },
        @{ key = "edge";   proc = "msedge"; userData = Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data" }
    )
    $knownAdblockIds = @(
        "cjpalhdlnbpafiamejdnhcphjbkeiagm",
        "gighmmpiobklfepjocnamgkkbiglidom",
        "cfhdojbkjhnklbpkdaibdccddilifddb",
        "flliilndjeohchalpbbcdekjklbdgfkk",
        "mlomiejdfkolichcflejclcbmpeaniij"
    )
    $resolveExtName = {
        param($manifestObj, $extId, $versionDir)
        $n = [string]$manifestObj.name
        if ($n -and $n -notmatch "^__MSG_") { return $n }
        $msgKey = $null
        if ($n -match "^__MSG_(.+)__$") { $msgKey = $matches[1] }
        $locales = [System.Collections.Generic.List[string]]::new()
        if ($manifestObj.default_locale) { $locales.Add([string]$manifestObj.default_locale) }
        foreach ($loc in @("en", "en_US", "zh_CN", "zh", "zh_TW")) { $locales.Add($loc) }
        foreach ($loc in $locales) {
            $mf = Join-Path $versionDir ("_locales\" + $loc + "\messages.json")
            if (-not (Test-Path -LiteralPath $mf)) { continue }
            try {
                $msgs = Get-Content -LiteralPath $mf -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($msgKey) {
                    $prop = $msgs.PSObject.Properties | Where-Object { $_.Name -eq $msgKey } | Select-Object -First 1
                    if ($prop -and $prop.Value.message) { return [string]$prop.Value.message }
                }
            } catch {}
        }
        return $extId
    }
    foreach ($t in $targets) {
        $ps = @(Get-Process -Name $t.proc -ErrorAction SilentlyContinue)
        $totalWsMB = [Math]::Round((($ps | Measure-Object WorkingSet64 -Sum).Sum) / 1MB, 1)
        $totalPrivMB = [Math]::Round((($ps | Measure-Object PrivateMemorySize64 -Sum).Sum) / 1MB, 1)

        $profiles = @()
        if (Test-Path -LiteralPath $t.userData) {
            $profiles = @(Get-ChildItem -LiteralPath $t.userData -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -eq "Default" -or $_.Name -like "Profile *" } |
                Select-Object -ExpandProperty Name)
        }
        if ($profiles.Count -eq 0) { $profiles = @("Default") }

        $caches = [ordered]@{}
        if (Test-Path -LiteralPath $t.userData) {
            foreach ($rel in @("GrShaderCache", "ShaderCache", "GraphiteDawnCache")) {
                $full = Join-Path $t.userData $rel
                if (Test-Path -LiteralPath $full) {
                    $caches[$rel] = Get-DirSizeMB -Path $full -MaxFiles 10000
                }
            }
            foreach ($prof in $profiles) {
                foreach ($cd in @(
                    @{ name = "Cache"; rel = "Cache" },
                    @{ name = "CodeCache"; rel = "Code Cache" },
                    @{ name = "GPUCache"; rel = "GPUCache" }
                )) {
                    $full = Join-Path $t.userData (Join-Path $prof $cd.rel)
                    if (Test-Path -LiteralPath $full) {
                        $caches[($prof + "_" + $cd.name)] = Get-DirSizeMB -Path $full -MaxFiles 10000
                    }
                }
            }
        }

        $procBreakdown = [ordered]@{ browser = 0; gpu_process = 0; renderer = 0; utility = 0; other = 0 }
        try {
            $cimProcs = @(Get-CimInstance Win32_Process -Filter ("Name='" + $t.proc + ".exe'") -ErrorAction SilentlyContinue)
            foreach ($cp in $cimProcs) {
                $cl = [string]$cp.CommandLine
                if ($cl -match "--type=gpu-process") { $procBreakdown.gpu_process++ }
                elseif ($cl -match "--type=renderer") { $procBreakdown.renderer++ }
                elseif ($cl -match "--type=utility") { $procBreakdown.utility++ }
                elseif (-not ($cl -match "--type=")) { $procBreakdown.browser++ }
                else { $procBreakdown.other++ }
            }
        } catch {}

        $extNames = [System.Collections.Generic.List[string]]::new()
        $extSizes = [System.Collections.Generic.List[object]]::new()
        $adblockMatches = [System.Collections.Generic.List[string]]::new()
        $seenIds = @{}
        foreach ($prof in $profiles) {
            $extRoot = Join-Path $t.userData (Join-Path $prof "Extensions")
            if (-not (Test-Path -LiteralPath $extRoot)) { continue }
            try {
                Get-ChildItem -LiteralPath $extRoot -Directory -ErrorAction SilentlyContinue | Select-Object -First 80 | ForEach-Object {
                    $extId = $_.Name
                    if ($seenIds.ContainsKey($extId)) { return }
                    $seenIds[$extId] = $true
                    $verDir = Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
                    if ($verDir) {
                        $mf = Join-Path $verDir.FullName "manifest.json"
                        if (Test-Path -LiteralPath $mf) {
                            try {
                                $mObj = Get-Content -LiteralPath $mf -Raw -Encoding UTF8 | ConvertFrom-Json
                                $n = & $resolveExtName $mObj $extId $verDir.FullName
                                $extNames.Add($n)
                                $sz = Get-DirSizeMB -Path $verDir.FullName -MaxFiles 5000
                                $extSizes.Add([ordered]@{ id = $extId; name = $n; profile = $prof; size_mb = $sz })
                                $isAdblock = ($knownAdblockIds -contains $extId) -or ($n -match "AdBlock|Adblock|uBlock|AdGuard|Ghostery|Privacy Badger")
                                if ($isAdblock) { $adblockMatches.Add($n) }
                            } catch {}
                        }
                    }
                }
            } catch {}
        }

        $result[$t.key] = [ordered]@{
            process_count          = $ps.Count
            process_breakdown      = $procBreakdown
            total_ws_mb            = $totalWsMB
            total_priv_mb          = $totalPrivMB
            profiles               = $profiles
            caches_mb              = $caches
            installed_extensions   = $extNames.Count
            extension_sample       = @($extNames | Select-Object -First 20)
            extension_sizes_mb     = @($extSizes | Sort-Object size_mb -Descending | Select-Object -First 15)
            adblockers_detected    = @($adblockMatches | Select-Object -Unique)
            duplicate_adblock_warn = ((@($adblockMatches | Select-Object -Unique)).Count -ge 2)
        }
    }
    $wv = @(Get-Process -Name "msedgewebview2" -ErrorAction SilentlyContinue)
    $result["webview2"] = [ordered]@{
        process_count = $wv.Count
        total_ws_mb = [Math]::Round((($wv | Measure-Object WorkingSet64 -Sum).Sum) / 1MB, 1)
        total_priv_mb = [Math]::Round((($wv | Measure-Object PrivateMemorySize64 -Sum).Sum) / 1MB, 1)
        note = "WebView2 / embedded Chromium processes; counted separately from Chrome and Edge."
    }
    return $result
}

# 4. Input Stutter, Overlays & Handle Leaks
$probeInput = Invoke-SafeProbe -Name "input_stutter" -Block {
    $suspectPattern = "Nahimic|ArmouryCrate|iCUE|Overwolf|RazerSynapse|LGHUB|GameBar|RTSS|MSIAfterburner|Wallpaper|DeskPins|ShareX"
    $suspects = @(Get-Process | Where-Object { $_.ProcessName -match $suspectPattern } | ForEach-Object {
        [ordered]@{
            name        = $_.ProcessName
            pid         = $_.Id
            handles     = $_.HandleCount
            ws_mb       = [Math]::Round($_.WorkingSet64 / 1MB, 1)
        }
    })
    $topHandles = @(Get-Process | Sort-Object HandleCount -Descending | Select-Object -First 8 | ForEach-Object {
        [ordered]@{
            name    = $_.ProcessName
            pid     = $_.Id
            handles = $_.HandleCount
            leak_warn = ($_.HandleCount -ge 10000)
        }
    })
    $dpcIsr = if (-not $SkipDpc) { Get-DpcIsrSample } else { $null }
    return [ordered]@{
        overlay_or_hook_suspects = $suspects
        top_handle_processes     = $topHandles
        dpc_isr                  = $dpcIsr
        note                     = "Overlay processes are heuristic suspects, not a direct measurement of input latency."
    }
}

# 5. Startup Items & Non-Microsoft Scheduled Tasks
$probeStartup = Invoke-SafeProbe -Name "startup_tasks" -Block {
    $approvedMap = Get-StartupApprovedMap
    $runItems = [System.Collections.Generic.List[object]]::new()
    $regPaths = @(
        @{ scope = "HKCU"; path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ scope = "HKLM"; path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run" }
    )
    foreach ($rp in $regPaths) {
        if (Test-Path -LiteralPath $rp.path) {
            $props = Get-ItemProperty -LiteralPath $rp.path
            foreach ($p in $props.PSObject.Properties) {
                if ($p.Name -notmatch "^PS(Path|ParentPath|ChildName|Drive|Provider)$") {
                    $approved = $null
                    if ($rp.scope -eq "HKCU" -and $approvedMap.ContainsKey($p.Name)) {
                        $approved = [bool]$approvedMap[$p.Name]
                    }
                    $runItems.Add([ordered]@{
                        scope    = $rp.scope
                        name     = $p.Name
                        command  = [string]$p.Value
                        approved = $approved
                    })
                }
            }
        }
    }

    $startupFolders = @(Get-StartupFolderItems)

    $tasks = @()
    $msTasks = @()
    $truncated = $false
    try {
        $allTasks = @(Get-ScheduledTask -ErrorAction Stop)
        $msTasks = @($allTasks | Where-Object { $_.TaskPath -like "\Microsoft\*" })
        $nonMs = @($allTasks | Where-Object { $_.TaskPath -notlike "\Microsoft\*" })
        if ($nonMs.Count -gt 100) { $truncated = $true }
        $tasks = @($nonMs | Select-Object -First 100 | ForEach-Object {
            [ordered]@{
                path     = $_.TaskPath
                name     = $_.TaskName
                author   = $_.Author
                state    = [string]$_.State
                enabled  = ($_.State -ne "Disabled")
                triggers = @($_.Triggers | ForEach-Object {
                    ([string]$_.CimClass.CimClassName) -replace "^MSFT_Task", ""
                } | Select-Object -Unique)
            }
        })
    } catch {}

    $disabledCount = @($runItems | Where-Object { $_.approved -eq $false }).Count
    return [ordered]@{
        registry_run_count        = $runItems.Count
        registry_run_items        = $runItems
        startup_folder_count      = $startupFolders.Count
        startup_folders           = $startupFolders
        third_party_tasks_count   = $tasks.Count
        third_party_tasks         = $tasks
        microsoft_tasks_count     = $msTasks.Count
        tasks_truncated           = $truncated
        disabled_run_items_count  = $disabledCount
    }
}

# 6. Pagefile, Reclaimable Temp Storage, and Space Consumers
$probeStorage = Invoke-SafeProbe -Name "storage_pagefile" -Block {
    $pagefileUsage = @(Get-CimInstance Win32_PageFileUsage | ForEach-Object {
        [ordered]@{
            name              = $_.Name
            allocated_base_mb = $_.AllocatedBaseSize
            current_usage_mb  = $_.CurrentUsage
            peak_usage_mb     = $_.PeakUsage
        }
    })
    $pagefileSettings = @(Get-CimInstance Win32_PageFileSetting | ForEach-Object {
        [ordered]@{
            name         = $_.Name
            initial_mb   = $_.InitialSize
            maximum_mb   = $_.MaximumSize
        }
    })
    $rebootRequired = $false
    $mismatches = [System.Collections.Generic.List[object]]::new()
    foreach ($s in $pagefileSettings) {
        $drive = ([string]$s.name).Substring(0, 2).ToUpper()
        $u = $pagefileUsage | Where-Object { ([string]$_.name).ToUpper().StartsWith($drive) } | Select-Object -First 1
        if (-not $u) {
            $rebootRequired = $true
            $mismatches.Add([ordered]@{ drive = $drive; configured_initial_mb = $s.initial_mb; allocated_mb = $null })
        } elseif ([int]$s.initial_mb -gt 0 -and [int]$s.initial_mb -gt ([int]$u.allocated_base_mb * 1.05)) {
            $rebootRequired = $true
            $mismatches.Add([ordered]@{ drive = $drive; configured_initial_mb = $s.initial_mb; allocated_mb = $u.allocated_base_mb })
        }
    }
    $tempInfo = Get-TempReclaimableInfo -Path $env:TEMP
    $winTempMB = Get-DirSizeMB -Path "C:\Windows\Temp" -MaxFiles 10000
    $recycleMB = Get-DirSizeMB -Path 'C:\$Recycle.Bin' -MaxFiles 5000
    $volumeMap = [ordered]@{
        temp = [ordered]@{
            path = $env:TEMP
            drive = [System.IO.Path]::GetPathRoot($env:TEMP)
        }
        backup_root = [ordered]@{
            path = (Join-Path $env:USERPROFILE "PCOpt-Backup")
            drive = [System.IO.Path]::GetPathRoot((Join-Path $env:USERPROFILE "PCOpt-Backup"))
        }
        pagefiles = @($pagefileSettings | ForEach-Object { [System.IO.Path]::GetPathRoot($_.name) })
    }
    $spaceConsumers = @()
    if (-not $SkipStorageScan) {
        $spaceConsumers = @(Get-KnownStorageConsumers -TimeBudgetMs 25000)
    }
    return [ordered]@{
        pagefiles                   = $pagefileUsage
        pagefile_settings           = $pagefileSettings
        pagefile_reboot_required    = $rebootRequired
        pagefile_mismatches         = $mismatches
        user_temp_mb                = if ($tempInfo) { $tempInfo.total_mb } else { $null }
        user_temp_reclaimable_mb    = if ($tempInfo) { $tempInfo.reclaimable_mb } else { $null }
        user_temp_reclaimable_files = if ($tempInfo) { $tempInfo.reclaimable_files } else { $null }
        user_temp_truncated         = if ($tempInfo) { $tempInfo.truncated } else { $null }
        windows_temp_mb             = $winTempMB
        recycle_bin_mb              = $recycleMB
        root_large_files            = @(Get-RootLargeFiles)
        shadow_storage              = @(Get-ShadowStorageInfo)
        volume_map                  = $volumeMap
        known_space_consumers       = $spaceConsumers
    }
}

function Get-RiskAlerts {
    param($Hw, $Net, $Startup, $Storage)
    $alerts = [System.Collections.Generic.List[object]]::new()
    $add = {
        param([string]$Level, [string]$Code, [string]$Message)
        $alerts.Add([ordered]@{ level = $Level; code = $Code; message = $Message })
    }
    $c = @($Hw.logical_disks) | Where-Object { $_.drive -eq "C:" } | Select-Object -First 1
    if ($c) {
        if ([double]$c.free_pct -lt 5) {
            & $add "critical" "c_drive_critical" ("C: free space is {0}% ({1} GB); stop and free space first." -f $c.free_pct, $c.free_gb)
        } elseif ([double]$c.free_pct -lt 10) {
            & $add "warning" "c_drive_low" ("C: free space is {0}% ({1} GB); cleanup is recommended." -f $c.free_pct, $c.free_gb)
        }
    }
    if ($Hw.commit) {
        if ([double]$Hw.commit.free_gb -lt 0.5 -or [double]$Hw.commit.free_pct -lt 3) {
            & $add "critical" "commit_critical" ("Commit charge is nearly exhausted: {0} GB free ({1}%). Close unused apps and reboot." -f $Hw.commit.free_gb, $Hw.commit.free_pct)
        } elseif ([double]$Hw.commit.free_gb -lt 1.5 -or [double]$Hw.commit.free_pct -lt 8) {
            & $add "warning" "commit_low" ("Commit charge is low: {0} GB free ({1}%)." -f $Hw.commit.free_gb, $Hw.commit.free_pct)
        }
    }
    if ($Hw.ram_used_pct -ne $null -and [double]$Hw.ram_used_pct -ge 90) {
        & $add "warning" "ram_high" ("Physical memory usage is {0}%; close unused background apps." -f $Hw.ram_used_pct)
    }
    if ($Storage.pagefile_reboot_required) {
        & $add "warning" "pagefile_reboot_required" "A pagefile is configured larger than its current allocation; reboot to apply it."
    }
    if ($Hw.os_support -and $Hw.os_support.status -eq "eol") {
        & $add "warning" "os_eol" $Hw.os_support.note
    }
    if ($Hw.battery_health -and $Hw.battery_health.wear_pct -ne $null -and [double]$Hw.battery_health.wear_pct -ge 30) {
        & $add "warning" "battery_wear" ("Battery wear is {0}%; runtime may be reduced." -f $Hw.battery_health.wear_pct)
    }
    if ($Startup -and [int]$Startup.third_party_tasks_count -gt 20) {
        & $add "info" "startup_tasks_many" ("{0} non-Microsoft scheduled tasks are registered; review them with the user." -f $Startup.third_party_tasks_count)
    }
    if ($Hw.fast_startup_warn) {
        & $add "info" "long_uptime" ("System uptime is {0} hours; a full restart is recommended." -f $Hw.uptime_hours)
    }
    if ($Net -and $Net.bufferbloat -and $Net.bufferbloat.confidence -eq "low") {
        & $add "info" "bufferbloat_low_confidence" "Bufferbloat result has low confidence (short download or VPN/proxy)."
    }
    return $alerts
}

$swTotal.Stop()

$riskAlerts = @()
try {
    $riskAlerts = @(Get-RiskAlerts -Hw $probeHardware.data -Net $probeNetwork.data -Startup $probeStartup.data -Storage $probeStorage.data)
} catch {}

$report = [ordered]@{
    meta = [ordered]@{
        tool              = "zxyzx-device-boost/win-audit"
        version           = "3.2.0"
        schema_version    = "3.2"
        timestamp         = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
        ps_version        = $PSVersionTable.PSVersion.ToString()
        is_admin          = $isAdmin
        scenario          = $Scenario
        total_duration_ms = [int]$swTotal.ElapsedMilliseconds
        os_eol            = if ($probeHardware.data.os_support) { ($probeHardware.data.os_support.status -eq "eol") } else { $null }
    }
    safety_stop = [ordered]@{
        triggered = ($safetyAlerts.Count -gt 0)
        alerts    = $safetyAlerts
    }
    risk_alerts = $riskAlerts
    admin_required_notes = @(
        if (-not $isAdmin) { "Running as standard user: System GPU EventLog count and some USB power-management checks may be restricted; all core probes remain valid." }
    )
    hardware_storage = $probeHardware
    network          = $probeNetwork
    browsers         = $probeBrowsers
    input_stutter    = $probeInput
    startup_tasks    = $probeStartup
    storage_pagefile = $probeStorage
}

$json = $report | ConvertTo-Json -Depth 8
if ($OutFile) {
    $resolvedOut = [Environment]::ExpandEnvironmentVariables($OutFile)
    if (-not [System.IO.Path]::IsPathRooted($resolvedOut)) {
        $resolvedOut = Join-Path (Get-Location).Path $resolvedOut
    }
    $parent = Split-Path -Parent $resolvedOut
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($resolvedOut, $json, [System.Text.UTF8Encoding]::new($false))
}
Write-Output $json
