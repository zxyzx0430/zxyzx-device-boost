<#
.SYNOPSIS
    zxyzx-device-boost: Android No-Root ADB Read-Only Audit Script (Windows PowerShell Host).
.DESCRIPTION
    Collects 6-domain Android diagnostic telemetry via read-only ADB commands into UTF-8 JSON.
    Handles missing ADB, 0 devices, unauthorized/offline devices, multi-device selection,
    vendor ROM permission blocks, and hardware Safety Stop triggers cleanly.
#>
[CmdletBinding()]
param(
    [string]$Serial = "",
    [ValidateSet("battery", "gaming", "revive")]
    [string]$Scenario = "battery",
    [string]$OutFile = "",
    [switch]$SkipNetwork
)

$ErrorActionPreference = "SilentlyContinue"
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$swTotal = [System.Diagnostics.Stopwatch]::StartNew()
$safetyAlerts = New-Object System.Collections.Generic.List[string]

function Emit-AndExit {
    param($Obj, [int]$Code = 0)
    $json = $Obj | ConvertTo-Json -Depth 8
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
    exit $Code
}

$adbCmd = Get-Command adb -ErrorAction SilentlyContinue
if (-not $adbCmd) {
    Emit-AndExit -Code 1 -Obj ([ordered]@{
        meta = [ordered]@{ tool = "zxyzx-device-boost/android-audit"; version = "2.0.0"; status = "adb_not_found" }
        error = "adb not found in PATH. Install Android platform-tools and retry."
    })
}

$devLines = @(& adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_.Trim() -ne "" })
$devices = @()
foreach ($dl in $devLines) {
    if ($dl -match "^(\S+)\s+(\S+)") {
        $devices += [ordered]@{ serial = $matches[1]; state = $matches[2] }
    }
}

$ready = @($devices | Where-Object { $_.state -eq "device" })
if ($Serial) {
    $targetDev = $ready | Where-Object { $_.serial -eq $Serial } | Select-Object -First 1
    if (-not $targetDev) {
        Emit-AndExit -Code 1 -Obj ([ordered]@{
            meta = [ordered]@{ tool = "zxyzx-device-boost/android-audit"; version = "2.0.0"; status = "serial_not_ready" }
            devices = $devices
            error = "Requested serial '$Serial' is not connected or authorized."
        })
    }
    $chosenSerial = $targetDev.serial
} elseif ($ready.Count -eq 0) {
    Emit-AndExit -Code 1 -Obj ([ordered]@{
        meta = [ordered]@{ tool = "zxyzx-device-boost/android-audit"; version = "2.0.0"; status = "no_ready_device" }
        devices = $devices
        error = "No authorized ADB device found. Enable USB debugging (or Wireless debugging) and accept the RSA prompt on your phone."
    })
} elseif ($ready.Count -gt 1) {
    Emit-AndExit -Code 1 -Obj ([ordered]@{
        meta = [ordered]@{ tool = "zxyzx-device-boost/android-audit"; version = "2.0.0"; status = "multiple_devices" }
        devices = $devices
        error = "Multiple ADB devices connected. Re-run with -Serial <id>."
    })
} else {
    $chosenSerial = $ready[0].serial
}

function Invoke-AdbShell {
    param([string]$Cmd)
    $out = & adb -s $chosenSerial shell $Cmd 2>&1
    return ($out -join "`n").Trim()
}

function Invoke-SafeAdbProbe {
    param([scriptblock]$Block)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $data = & $Block
        $sw.Stop()
        return [ordered]@{ status = "ok"; duration_ms = [int]$sw.ElapsedMilliseconds; data = $data }
    } catch {
        $sw.Stop()
        return [ordered]@{ status = "restricted"; duration_ms = [int]$sw.ElapsedMilliseconds; reason = $_.Exception.Message; data = $null }
    }
}

# 1. Device, ROM & Battery/Thermal Safety Check
$probeDevice = Invoke-SafeAdbProbe {
    $model   = Invoke-AdbShell "getprop ro.product.model"
    $brand   = Invoke-AdbShell "getprop ro.product.brand"
    $android = Invoke-AdbShell "getprop ro.build.version.release"
    $sdk     = Invoke-AdbShell "getprop ro.build.version.sdk"
    $soc     = Invoke-AdbShell "getprop ro.board.platform"
    $rom     = Invoke-AdbShell "getprop ro.build.display.id"

    $battRaw = Invoke-AdbShell "dumpsys battery"
    $tempC   = if ($battRaw -match "temperature:\s*(\d+)") { [Math]::Round([double]$matches[1] / 10.0, 1) } else { $null }
    $level   = if ($battRaw -match "level:\s*(\d+)") { [int]$matches[1] } else { $null }
    $health  = if ($battRaw -match "health:\s*(\d+)") { [int]$matches[1] } else { $null }
    $charging = ($battRaw -match "(?:AC|USB|Wireless) powered:\s*true")

    if ($tempC -ne $null -and $tempC -ge 45.0) {
        $safetyAlerts.Add("Battery temperature is ${tempC}C (>=45C). Disconnect charger and let phone cool before running software tweaks.")
    }
    if ($health -ne $null -and $health -in @(3, 4, 5, 6)) {
        $safetyAlerts.Add("Battery reports abnormal health code ($health). Back up data and inspect hardware.")
    }

    $thermRaw = Invoke-AdbShell "dumpsys thermalservice"
    $thermStatus = if ($thermRaw -match "Thermal Status:\s*(\d+)") { [int]$matches[1] } else { $null }
    if ($thermStatus -ne $null -and $thermStatus -ge 3) {
        $safetyAlerts.Add("Device is currently in severe thermal throttling (status=$thermStatus).")
    }

    $disabledPkgs = @(Invoke-AdbShell "pm list packages -d" -split "`n" | Where-Object { $_ -match "^package:" })

    return [ordered]@{
        brand                 = $brand
        model                 = $model
        soc                   = $soc
        android_version       = $android
        sdk                   = $sdk
        rom_display_id        = $rom
        battery_level_pct     = $level
        battery_temp_c        = $tempC
        battery_health_code   = $health
        is_charging           = $charging
        thermal_status        = $thermStatus
        disabled_packages_cnt = $disabledPkgs.Count
    }
}

# 2. RAM, ZRAM & Swap
$probeMem = Invoke-SafeAdbProbe {
    $memRaw = Invoke-AdbShell "cat /proc/meminfo"
    $extractKB = { param($k) if ($memRaw -match "${k}:\s+(\d+)\s*kB") { [Math]::Round([double]$matches[1] / 1024.0, 1) } else { $null } }
    return [ordered]@{
        mem_total_mb     = & $extractKB "MemTotal"
        mem_available_mb = & $extractKB "MemAvailable"
        swap_total_mb    = & $extractKB "SwapTotal"
        swap_free_mb     = & $extractKB "SwapFree"
    }
}

# 3. CPU Top & Radio/Signal Heat Check
$probeCpuRadio = Invoke-SafeAdbProbe {
    $topRaw = Invoke-AdbShell "top -n 1 -b | head -n 18"
    $sigRaw = Invoke-AdbShell "dumpsys telephony.registry | grep -m 3 -E 'mSignalStrength|mServiceState'"
    return [ordered]@{
        top_snapshot    = $topRaw
        telephony_brief = if ($sigRaw) { $sigRaw } else { "restricted (ROM/permission)" }
    }
}

# 4. Battery Whitelist & Background
$probeBg = Invoke-SafeAdbProbe {
    $wlRaw = Invoke-AdbShell "dumpsys deviceidle whitelist"
    $wlLines = @($wlRaw -split "`n" | Where-Object { $_ -match "^(user|system|system-excidle)," })
    $userWl = @($wlLines | Where-Object { $_ -match "^user," })
    return [ordered]@{
        total_whitelist_count = $wlLines.Count
        user_whitelist_count  = $userWl.Count
        user_whitelist_sample = @($userWl | Select-Object -First 25)
    }
}

# 5. Display, Animations & Storage
$probeDisplayStorage = Invoke-SafeAdbProbe {
    $winAnim   = Invoke-AdbShell "settings get global window_animation_scale"
    $transAnim = Invoke-AdbShell "settings get global transition_animation_scale"
    $durAnim   = Invoke-AdbShell "settings get global animator_duration_scale"
    $dfData    = Invoke-AdbShell "df -h /data"
    $fpsLine   = Invoke-AdbShell "dumpsys display | grep -m 2 -E 'mRefreshRate|renderFrameRate|activeMode'"
    return [ordered]@{
        window_animation_scale     = $winAnim
        transition_animation_scale = $transAnim
        animator_duration_scale    = $durAnim
        refresh_rate_info          = if ($fpsLine) { $fpsLine } else { "restricted (ROM/permission)" }
        data_partition_df          = $dfData
    }
}

# 6. Network & Private DNS
$probeNet = Invoke-SafeAdbProbe {
    $dnsMode = Invoke-AdbShell "settings get global private_dns_mode"
    $dnsSpec = Invoke-AdbShell "settings get global private_dns_specifier"
    $pingOut = if (-not $SkipNetwork) { Invoke-AdbShell "ping -c 4 -W 2 223.5.5.5" } else { "skipped" }
    return [ordered]@{
        private_dns_mode      = $dnsMode
        private_dns_specifier = $dnsSpec
        ping_public_raw       = $pingOut
    }
}

$swTotal.Stop()

Emit-AndExit -Code 0 -Obj ([ordered]@{
    meta = [ordered]@{
        tool              = "zxyzx-device-boost/android-audit"
        version           = "2.0.0"
        timestamp         = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssK")
        serial            = $chosenSerial
        scenario          = $Scenario
        total_duration_ms = [int]$swTotal.ElapsedMilliseconds
    }
    safety_stop = [ordered]@{
        triggered = ($safetyAlerts.Count -gt 0)
        alerts    = $safetyAlerts
    }
    device_thermal  = $probeDevice
    memory          = $probeMem
    cpu_radio       = $probeCpuRadio
    background      = $probeBg
    display_storage = $probeDisplayStorage
    network         = $probeNet
})
