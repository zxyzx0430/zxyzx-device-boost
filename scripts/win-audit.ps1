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

    [int]$PingCount = 5,

    [int]$PingTimeoutMs = 1500
)

$ErrorActionPreference = "SilentlyContinue"
$ProgressPreference = "SilentlyContinue"

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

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
    $rtts = New-Object System.Collections.Generic.List[double]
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
    return [ordered]@{
        target   = $Target
        sent     = $Count
        received = $rtts.Count
        loss_pct = [Math]::Round(($loss / [Math]::Max($Count, 1)) * 100, 1)
        min_ms   = $stats.min
        median_ms = $stats.median
        max_ms   = $stats.max
    }
}

function Get-DirSizeMB {
    param([string]$Path, [int]$MaxFiles = 15000)
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    try {
        $sum = [int64]0
        $n = 0
        $files = [System.IO.Directory]::EnumerateFiles($Path, "*", [System.IO.SearchOption]::AllDirectories)
        foreach ($f in $files) {
            $n++
            try {
                $fi = New-Object System.IO.FileInfo($f)
                $sum += $fi.Length
            } catch {}
            if ($n -ge $MaxFiles) { break }
        }
        return [Math]::Round($sum / 1MB, 1)
    } catch {
        return $null
    }
}

$isAdmin = $false
try {
    $wp = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $isAdmin = $wp.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}

$safetyAlerts = New-Object System.Collections.Generic.List[string]

# 1. Hardware, OS, Display & Storage Health
$probeHardware = Invoke-SafeProbe -Name "hardware_storage" -Block {
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $batteries = @(Get-CimInstance Win32_Battery)
    $formFactor = if ($batteries.Count -gt 0) { "laptop" } else { "desktop" }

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
            }
        })
    } catch {}

    $pnpErrors = @()
    try {
        $pnpErrors = @(Get-CimInstance Win32_PnPEntity -Filter "ConfigManagerErrorCode <> 0" | Select-Object -First 10 | ForEach-Object {
            [ordered]@{
                name       = $_.Name
                error_code = $_.ConfigManagerErrorCode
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
    $topCpu = @($procs | Sort-Object CPU -Descending | Select-Object -First 10 | ForEach-Object {
        [ordered]@{
            name    = $_.ProcessName
            pid     = $_.Id
            cpu_sec = if ($_.CPU) { [Math]::Round($_.CPU, 1) } else { 0 }
        }
    })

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
        gpus_and_displays   = $gpus
        logical_disks       = $disks
        physical_disks      = $physicalDisks
        pnp_error_devices   = $pnpErrors
        active_power_plan   = $powerPlan
        gpu_error_events_7d = $gpuErrors7d
        process_count       = $procs.Count
        top_mem_processes   = $topMem
        top_cpu_processes   = $topCpu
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
                $wifiInfo = [ordered]@{
                    signal_pct  = $sig
                    channel     = $chan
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

        $dnsTimes = New-Object System.Collections.Generic.List[double]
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
            $probeUrl = "https://speed.cloudflare.com/__down?bytes=4000000"
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add("User-Agent", "zxyzx-device-boost/3.0")
            $dlTask = $wc.DownloadDataTaskAsync($probeUrl)
            Start-Sleep -Milliseconds 250
            $loadedGw = if ($gateway) { Measure-PingHost -Target $gateway -Count 4 -TimeoutMs $PingTimeoutMs } else { $null }
            $loadedPub = Measure-PingHost -Target "223.5.5.5" -Count 4 -TimeoutMs $PingTimeoutMs
            if ($loadedPub.received -eq 0) {
                $loadedPub = Measure-PingHost -Target "1.1.1.1" -Count 4 -TimeoutMs $PingTimeoutMs
            }
            if (-not $dlTask.IsCompleted) { $wc.CancelAsync() }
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
            $bufferbloat = [ordered]@{
                loaded_ping_gateway = $loadedGw
                loaded_ping_public  = $loadedPub
                delta_public_ms     = $deltaPub
                grade               = $grade
            }
        } catch {
            $bufferbloat = [ordered]@{ status = "unavailable"; error = $_.Exception.Message }
        }
    }

    return [ordered]@{
        active_adapters         = $adapters
        default_gateway         = $gateway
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
    foreach ($t in $targets) {
        $ps = @(Get-Process -Name $t.proc -ErrorAction SilentlyContinue)
        $totalWsMB = [Math]::Round((($ps | Measure-Object WorkingSet64 -Sum).Sum) / 1MB, 1)
        $totalPrivMB = [Math]::Round((($ps | Measure-Object PrivateMemorySize64 -Sum).Sum) / 1MB, 1)

        $caches = [ordered]@{}
        if (Test-Path -LiteralPath $t.userData) {
            $cacheDirs = @(
                @{ name = "GrShaderCache";     rel = "GrShaderCache" },
                @{ name = "ShaderCache";       rel = "ShaderCache" },
                @{ name = "GraphiteDawnCache"; rel = "GraphiteDawnCache" },
                @{ name = "Default_Cache";     rel = "Default\Cache" },
                @{ name = "Default_CodeCache"; rel = "Default\Code Cache" },
                @{ name = "Default_GPUCache";  rel = "Default\GPUCache" }
            )
            foreach ($cd in $cacheDirs) {
                $full = Join-Path $t.userData $cd.rel
                if (Test-Path -LiteralPath $full) {
                    $caches[$cd.name] = Get-DirSizeMB -Path $full -MaxFiles 10000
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

        $extNames = New-Object System.Collections.Generic.List[string]
        $adblockMatches = New-Object System.Collections.Generic.List[string]
        $extRoot = Join-Path $t.userData "Default\Extensions"
        if (Test-Path -LiteralPath $extRoot) {
            try {
                Get-ChildItem -LiteralPath $extRoot -Directory -ErrorAction SilentlyContinue | Select-Object -First 60 | ForEach-Object {
                    $verDir = Get-ChildItem -LiteralPath $_.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
                    if ($verDir) {
                        $mf = Join-Path $verDir.FullName "manifest.json"
                        if (Test-Path -LiteralPath $mf) {
                            try {
                                $mObj = Get-Content -LiteralPath $mf -Raw -Encoding UTF8 | ConvertFrom-Json
                                $n = [string]$mObj.name
                                if ($n -and $n -notmatch "^__MSG_") {
                                    $extNames.Add($n)
                                    if ($n -match "AdBlock|Adblock|uBlock|AdGuard|Ghostery|Privacy Badger") {
                                        $adblockMatches.Add($n)
                                    }
                                } else {
                                    $extNames.Add($_.Name)
                                }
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
            caches_mb              = $caches
            installed_extensions   = $extNames.Count
            extension_sample       = @($extNames | Select-Object -First 20)
            adblockers_detected    = @($adblockMatches)
            duplicate_adblock_warn = ($adblockMatches.Count -ge 2)
        }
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
    return [ordered]@{
        overlay_or_hook_suspects = $suspects
        top_handle_processes     = $topHandles
    }
}

# 5. Startup Items & Non-Microsoft Scheduled Tasks
$probeStartup = Invoke-SafeProbe -Name "startup_tasks" -Block {
    $runItems = New-Object System.Collections.Generic.List[object]
    $regPaths = @(
        @{ scope = "HKCU"; path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ scope = "HKLM"; path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run" }
    )
    foreach ($rp in $regPaths) {
        if (Test-Path -LiteralPath $rp.path) {
            $props = Get-ItemProperty -LiteralPath $rp.path
            foreach ($p in $props.PSObject.Properties) {
                if ($p.Name -notmatch "^PS(Path|ParentPath|ChildName|Drive|Provider)$") {
                    $runItems.Add([ordered]@{
                        scope   = $rp.scope
                        name    = $p.Name
                        command = [string]$p.Value
                    })
                }
            }
        }
    }

    $tasks = @()
    try {
        $tasks = @(Get-ScheduledTask | Where-Object {
            $_.State -eq "Ready" -and $_.TaskPath -notlike "\Microsoft\Windows\*"
        } | Select-Object -First 40 | ForEach-Object {
            [ordered]@{
                path   = $_.TaskPath
                name   = $_.TaskName
                author = $_.Author
            }
        })
    } catch {}

    return [ordered]@{
        registry_run_count      = $runItems.Count
        registry_run_items      = $runItems
        third_party_tasks_count = $tasks.Count
        third_party_tasks       = $tasks
    }
}

# 6. Pagefile & Reclaimable Temp Storage
$probeStorage = Invoke-SafeProbe -Name "storage_pagefile" -Block {
    $pagefiles = @(Get-CimInstance Win32_PageFileUsage | ForEach-Object {
        [ordered]@{
            name              = $_.Name
            allocated_base_mb = $_.AllocatedBaseSize
            current_usage_mb  = $_.CurrentUsage
            peak_usage_mb     = $_.PeakUsage
        }
    })
    $userTempMB = Get-DirSizeMB -Path $env:TEMP -MaxFiles 10000
    $winTempMB  = Get-DirSizeMB -Path "C:\Windows\Temp" -MaxFiles 10000
    return [ordered]@{
        pagefiles         = $pagefiles
        user_temp_mb      = $userTempMB
        windows_temp_mb   = $winTempMB
    }
}

$swTotal.Stop()

$report = [ordered]@{
    meta = [ordered]@{
        tool              = "zxyzx-device-boost/win-audit"
        version           = "3.0.0"
        timestamp         = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
        ps_version        = $PSVersionTable.PSVersion.ToString()
        is_admin          = $isAdmin
        scenario          = $Scenario
        total_duration_ms = [int]$swTotal.ElapsedMilliseconds
    }
    safety_stop = [ordered]@{
        triggered = ($safetyAlerts.Count -gt 0)
        alerts    = $safetyAlerts
    }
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
