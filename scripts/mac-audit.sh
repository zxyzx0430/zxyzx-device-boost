#!/usr/bin/env bash
# zxyzx-device-boost: macOS Read-Only System Audit Script (Zero Modifications)
# Compatible with Apple Silicon (arm64) and Intel (x86_64), non-root.
set -u

SCENARIO="balanced"
OUT_FILE=""
SKIP_NETWORK=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scenario) SCENARIO="${2:-balanced}"; shift 2 ;;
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

if [[ "$(uname -s)" != "Darwin" ]]; then
  emit_json '{"meta":{"tool":"zxyzx-device-boost/mac-audit","version":"2.0.0","status":"unsupported_os"},"error":"mac-audit.sh must be run on macOS (Darwin)."}'
  exit 1
fi

ARCH="$(uname -m)"
MAC_VER="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
CPU_BRAND="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
MEM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
SWAP_RAW="$(sysctl -n vm.swapusage 2>/dev/null || echo '')"
DF_ROOT="$(df -h / 2>/dev/null || echo '')"
BATT_RAW="$(pmset -g batt 2>/dev/null || echo '')"
POWER_COND="$(system_profiler SPPowerDataType 2>/dev/null | grep -E 'Condition:|Cycle Count:|Maximum Capacity:' || echo '')"
TOP_MEM="$(ps -axo pid,rss,pcpu,comm -r 2>/dev/null | head -n 12 || echo '')"
SPOTLIGHT_CPU="$(ps -axo pcpu,comm 2>/dev/null | grep -E 'mds_stores|mds$' || echo '')"
USER_AGENTS="$(ls -1 "$HOME/Library/LaunchAgents" 2>/dev/null || echo '')"
SYS_AGENTS="$(ls -1 /Library/LaunchAgents 2>/dev/null || echo '')"

dir_mb() {
  if [[ -d "$1" ]]; then
    du -sk "$1" 2>/dev/null | awk '{printf "%.1f", $1/1024}'
  else
    echo "0.0"
  fi
}

CACHES_MB="$(dir_mb "$HOME/Library/Caches")"
XCODE_DD_MB="$(dir_mb "$HOME/Library/Developer/Xcode/DerivedData")"
BREW_CACHE_MB="$(dir_mb "$HOME/Library/Caches/Homebrew")"
DOCKER_MB="$(dir_mb "$HOME/Library/Containers/com.docker.docker/Data/vms")"

if [[ "$SKIP_NETWORK" -eq 0 ]]; then
  PING_OUT="$(ping -c 4 -t 6 223.5.5.5 2>/dev/null || echo 'unreachable')"
else
  PING_OUT="skipped"
fi

JSON_OUT="$(python3 - "$SCENARIO" "$ARCH" "$MAC_VER" "$CPU_BRAND" "$MEM_BYTES" "$SWAP_RAW" "$DF_ROOT" "$BATT_RAW" "$POWER_COND" "$TOP_MEM" "$SPOTLIGHT_CPU" "$USER_AGENTS" "$SYS_AGENTS" "$CACHES_MB" "$XCODE_DD_MB" "$BREW_CACHE_MB" "$DOCKER_MB" "$PING_OUT" << 'PYEOF'
import json, re, sys, datetime
(scenario, arch, mac_ver, cpu_brand, mem_bytes, swap_raw, df_root, batt_raw, power_cond,
 top_mem, spotlight_cpu, user_agents, sys_agents, caches_mb, xcode_mb, brew_mb, docker_mb, ping_out) = sys.argv[1:]

alerts = []
if "Service Recommended" in power_cond:
    alerts.append("Battery condition reports 'Service Recommended'. Back up data and plan battery service.")
m_pct = re.search(r"(\d+)%", df_root)
if m_pct and int(m_pct.group(1)) >= 95:
    alerts.append(f"Root volume is {m_pct.group(1)}% full (<5% free). Free disk space immediately.")

out = {
    "meta": {
        "tool": "zxyzx-device-boost/mac-audit",
        "version": "2.0.0",
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "scenario": scenario,
    },
    "safety_stop": {"triggered": len(alerts) > 0, "alerts": alerts},
    "hardware": {
        "arch": arch,
        "macos_version": mac_ver,
        "cpu": cpu_brand,
        "ram_total_gb": round(int(mem_bytes or 0) / (1024**3), 2),
        "battery_brief": batt_raw.strip(),
        "power_condition": power_cond.strip(),
    },
    "memory_cpu": {
        "swap_usage": swap_raw.strip(),
        "top_processes": top_mem.strip(),
        "spotlight_processes": spotlight_cpu.strip(),
    },
    "storage_caches_mb": {
        "root_df": df_root.strip(),
        "user_caches_mb": float(caches_mb or 0),
        "xcode_derived_data_mb": float(xcode_mb or 0),
        "homebrew_cache_mb": float(brew_mb or 0),
        "docker_vm_mb": float(docker_mb or 0),
    },
    "launch_agents": {
        "user_agents": [x for x in user_agents.splitlines() if x.strip()],
        "system_agents": [x for x in sys_agents.splitlines() if x.strip()],
    },
    "network": {
        "ping_public_raw": ping_out.strip(),
    },
}
print(json.dumps(out, ensure_ascii=False, indent=2))
PYEOF
)"

emit_json "$JSON_OUT"
