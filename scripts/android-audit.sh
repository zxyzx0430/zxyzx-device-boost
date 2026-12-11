#!/usr/bin/env bash
# zxyzx-device-boost: Android No-Root ADB Read-Only Audit Script (macOS / Linux Host)
# Strictly read-only: NEVER modifies phone settings, packages, or data.
set -u

SERIAL=""
SCENARIO="battery"
OUT_FILE=""
SKIP_NETWORK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --serial) SERIAL="${2:-}"; shift 2 ;;
    --scenario) SCENARIO="${2:-battery}"; shift 2 ;;
    --out) OUT_FILE="${2:-}"; shift 2 ;;
    --skip-network) SKIP_NETWORK=1; shift ;;
    *) shift ;;
  esac
done

emit_json() {
  local content="$1"
  if [[ -n "$OUT_FILE" ]]; then
    mkdir -p "$(dirname "$OUT_FILE")"
    printf '%s\n' "$content" > "$OUT_FILE"
  fi
  printf '%s\n' "$content"
}

if ! command -v adb >/dev/null 2>&1; then
  emit_json '{"meta":{"tool":"zxyzx-device-boost/android-audit","version":"2.0.0","status":"adb_not_found"},"error":"adb not found in PATH. Install Android platform-tools and retry."}'
  exit 1
fi

READY_SERIALS=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  dev_id="$(awk '{print $1}' <<<"$line")"
  dev_st="$(awk '{print $2}' <<<"$line")"
  if [[ "$dev_st" == "device" ]]; then
    READY_SERIALS+=("$dev_id")
  fi
done < <(adb devices 2>/dev/null | tail -n +2)

if [[ -n "$SERIAL" ]]; then
  FOUND=0
  for s in "${READY_SERIALS[@]:-}"; do
    [[ "$s" == "$SERIAL" ]] && FOUND=1
  done
  if [[ "$FOUND" -eq 0 ]]; then
    emit_json "{\"meta\":{\"tool\":\"zxyzx-device-boost/android-audit\",\"version\":\"2.0.0\",\"status\":\"serial_not_ready\"},\"error\":\"Requested serial not ready.\"}"
    exit 1
  fi
  CHOSEN="$SERIAL"
elif [[ "${#READY_SERIALS[@]}" -eq 0 ]]; then
  emit_json '{"meta":{"tool":"zxyzx-device-boost/android-audit","version":"2.0.0","status":"no_ready_device"},"error":"No authorized ADB device found. Enable USB or Wireless debugging and accept the RSA prompt."}'
  exit 1
elif [[ "${#READY_SERIALS[@]}" -gt 1 ]]; then
  emit_json '{"meta":{"tool":"zxyzx-device-boost/android-audit","version":"2.0.0","status":"multiple_devices"},"error":"Multiple ADB devices connected. Re-run with --serial <id>."}'
  exit 1
else
  CHOSEN="${READY_SERIALS[0]}"
fi

adb_sh() {
  adb -s "$CHOSEN" shell "$1" 2>/dev/null | tr -d '\r'
}

MODEL="$(adb_sh 'getprop ro.product.model')"
BRAND="$(adb_sh 'getprop ro.product.brand')"
ANDROID_VER="$(adb_sh 'getprop ro.build.version.release')"
SDK_VER="$(adb_sh 'getprop ro.build.version.sdk')"
SOC="$(adb_sh 'getprop ro.board.platform')"
BATT="$(adb_sh 'dumpsys battery')"
THERM="$(adb_sh 'dumpsys thermalservice')"
MEMINFO="$(adb_sh 'cat /proc/meminfo')"
WHITELIST="$(adb_sh 'dumpsys deviceidle whitelist')"
WIN_ANIM="$(adb_sh 'settings get global window_animation_scale')"
TRANS_ANIM="$(adb_sh 'settings get global transition_animation_scale')"
DUR_ANIM="$(adb_sh 'settings get global animator_duration_scale')"
DF_DATA="$(adb_sh 'df -h /data')"
DNS_MODE="$(adb_sh 'settings get global private_dns_mode')"
DNS_SPEC="$(adb_sh 'settings get global private_dns_specifier')"
DISABLED_CNT="$(adb_sh 'pm list packages -d' | grep -c '^package:' || true)"
if [[ "$SKIP_NETWORK" -eq 0 ]]; then
  PING_OUT="$(adb_sh 'ping -c 4 -W 2 223.5.5.5')"
else
  PING_OUT="skipped"
fi

JSON_OUT="$(python3 - "$CHOSEN" "$SCENARIO" "$BRAND" "$MODEL" "$SOC" "$ANDROID_VER" "$SDK_VER" "$BATT" "$THERM" "$MEMINFO" "$WHITELIST" "$WIN_ANIM" "$TRANS_ANIM" "$DUR_ANIM" "$DF_DATA" "$DNS_MODE" "$DNS_SPEC" "$DISABLED_CNT" "$PING_OUT" << 'PYEOF'
import json, re, sys, datetime
(serial, scenario, brand, model, soc, android_ver, sdk, batt, therm, meminfo, wl,
 win_anim, trans_anim, dur_anim, df_data, dns_mode, dns_spec, disabled_cnt, ping_out) = sys.argv[1:]

alerts = []
m_temp = re.search(r"temperature:\s*(\d+)", batt)
temp_c = round(int(m_temp.group(1)) / 10.0, 1) if m_temp else None
m_lvl = re.search(r"level:\s*(\d+)", batt)
lvl = int(m_lvl.group(1)) if m_lvl else None
m_hlth = re.search(r"health:\s*(\d+)", batt)
hlth = int(m_hlth.group(1)) if m_hlth else None
m_th = re.search(r"Thermal Status:\s*(\d+)", therm)
th_st = int(m_th.group(1)) if m_th else None

if temp_c is not None and temp_c >= 45.0:
    alerts.append(f"Battery temperature is {temp_c}C (>=45C). Cool down before tweaking.")
if hlth in (3, 4, 5, 6):
    alerts.append(f"Abnormal battery health code ({hlth}). Back up data and inspect hardware.")
if th_st is not None and th_st >= 3:
    alerts.append(f"Severe thermal throttling active (status={th_st}).")

def kb_to_mb(key):
    m = re.search(rf"{key}:\s+(\d+)\s*kB", meminfo)
    return round(int(m.group(1)) / 1024.0, 1) if m else None

wl_lines = [l for l in wl.splitlines() if re.match(r"^(user|system|system-excidle),", l)]
user_wl = [l for l in wl_lines if l.startswith("user,")]

out = {
    "meta": {
        "tool": "zxyzx-device-boost/android-audit",
        "version": "2.0.0",
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "serial": serial,
        "scenario": scenario,
    },
    "safety_stop": {"triggered": len(alerts) > 0, "alerts": alerts},
    "device_thermal": {
        "brand": brand, "model": model, "soc": soc,
        "android_version": android_ver, "sdk": sdk,
        "battery_level_pct": lvl, "battery_temp_c": temp_c,
        "battery_health_code": hlth, "thermal_status": th_st,
        "disabled_packages_cnt": int(disabled_cnt or 0),
    },
    "memory": {
        "mem_total_mb": kb_to_mb("MemTotal"),
        "mem_available_mb": kb_to_mb("MemAvailable"),
        "swap_total_mb": kb_to_mb("SwapTotal"),
        "swap_free_mb": kb_to_mb("SwapFree"),
    },
    "background": {
        "total_whitelist_count": len(wl_lines),
        "user_whitelist_count": len(user_wl),
        "user_whitelist_sample": user_wl[:25],
    },
    "display_storage": {
        "window_animation_scale": win_anim,
        "transition_animation_scale": trans_anim,
        "animator_duration_scale": dur_anim,
        "data_partition_df": df_data,
    },
    "network": {
        "private_dns_mode": dns_mode,
        "private_dns_specifier": dns_spec,
        "ping_public_raw": ping_out,
    },
}
print(json.dumps(out, ensure_ascii=False, indent=2))
PYEOF
)"

emit_json "$JSON_OUT"
