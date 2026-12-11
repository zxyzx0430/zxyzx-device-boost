#!/usr/bin/env bash
# zxyzx-device-boost v3.0 - Deterministic No-Root ADB Whitelist Apply & Rollback Engine
# Designed for AI Agents: executes ONLY user-approved reversible ADB actions,
# saves exact pre-change values to rollback-manifest.json, blocks core system/payment
# packages from accidental disable, and runs a DNS ping watchdog with auto-rollback.
set -euo pipefail

LIST_ACTIONS=0
DRY_RUN=0
ACTIONS=""
PACKAGES=""
DNS_MODE=""
DNS_HOST=""
SERIAL=""
BACKUP_DIR=""
ROLLBACK=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list-actions) LIST_ACTIONS=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --actions) ACTIONS="$2"; shift 2 ;;
    --packages) PACKAGES="$2"; shift 2 ;;
    --dns-mode) DNS_MODE="$2"; shift 2 ;;
    --dns-host) DNS_HOST="$2"; shift 2 ;;
    --serial) SERIAL="$2"; shift 2 ;;
    --backup-dir) BACKUP_DIR="$2"; shift 2 ;;
    --rollback) ROLLBACK="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [[ "$LIST_ACTIONS" -eq 1 ]]; then
  cat << 'EOF'
{
  "tool": "zxyzx-device-boost/android-apply",
  "version": "3.0.0",
  "actions": [
    {"id": "AND-01", "title": "Set UI animation scales to 0.5x", "reversible": true, "touches_network": false},
    {"id": "AND-02", "title": "Trim system app caches (1024M)", "reversible": false, "touches_network": false},
    {"id": "AND-03", "title": "Compile ART speed-profile for user-approved packages", "reversible": true, "touches_network": false},
    {"id": "AND-04", "title": "Disable user-approved non-core bloat packages (pm disable-user --user 0)", "reversible": true, "touches_network": false},
    {"id": "AND-05", "title": "Configure Private DNS with automatic ping rollback watchdog", "reversible": true, "touches_network": true}
  ]
}
EOF
  exit 0
fi

if ! command -v adb >/dev/null 2>&1; then
  echo '{"status":"error","error":"adb not found in PATH"}'
  exit 1
fi

ADB_ARGS=()
if [[ -n "$SERIAL" ]]; then
  ADB_ARGS+=(-s "$SERIAL")
fi

adb_sh() {
  adb "${ADB_ARGS[@]}" shell "$@" 2>/dev/null | tr -d '\r'
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIER_FILE="${SCRIPT_DIR}/../references/android-protected-tiers.json"

# 4-Tier Sentinel Core protection: NEVER allow disabling system/launcher/packageinstaller/payment cores
is_protected_pkg() {
  local pkg="$1"
  python3 - "$pkg" "$TIER_FILE" << 'PYCHK'
import json, os, sys
pkg, tf = sys.argv[1], sys.argv[2]
exact = {"android","com.android.systemui","com.android.phone","com.android.mms","com.android.settings","com.android.packageinstaller","com.google.android.gms","com.tencent.mm","com.eg.android.AlipayGphone"}
prefixes = ["com.android.providers.","com.android.server."]
if os.path.exists(tf):
    d = json.load(open(tf, encoding="utf-8"))
    exact = set(d.get("tier4_hard_blocked_exact") or exact)
    prefixes = list(d.get("tier4_hard_blocked_prefixes") or prefixes)
blocked = (pkg in exact) or any(pkg.startswith(p) for p in prefixes)
sys.exit(0 if blocked else 1)
PYCHK
}

if [[ -n "$ROLLBACK" ]]; then
  if [[ ! -f "$ROLLBACK" ]]; then
    echo "{\"status\":\"error\",\"error\":\"Manifest not found: $ROLLBACK\"}"
    exit 1
  fi
  python3 - "$ROLLBACK" "${ADB_ARGS[*]:-}" << 'PYEOF'
import json, subprocess, sys
mf_path = sys.argv[1]
adb_prefix = ["adb"] + (sys.argv[2].split() if sys.argv[2] else [])
mf = json.load(open(mf_path, encoding="utf-8"))
restored = []
def sh(cmd):
    subprocess.run(adb_prefix + ["shell"] + cmd, capture_output=True, text=True)

for k, v in (mf.get("settings_global_backup") or {}).items():
    if v in (None, "", "null"):
        sh(["settings", "delete", "global", k])
    else:
        sh(["settings", "put", "global", k, str(v)])
    restored.append({"type": "settings_global", "key": k, "restored_to": v})

for pkg in (mf.get("disabled_packages") or []):
    sh(["pm", "enable", pkg])
    restored.append({"type": "package", "package": pkg, "status": "re_enabled"})

print(json.dumps({"tool": "zxyzx-device-boost/android-apply", "mode": "rollback", "restored": restored}, ensure_ascii=False, indent=2))
PYEOF
  exit 0
fi

if [[ -z "$ACTIONS" ]]; then
  echo '{"status":"error","error":"No --actions specified. Use --list-actions to inspect available actions."}'
  exit 1
fi

TS="$(date +%Y%m%d-%H%M%S)"
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="${HOME}/AndroidOpt-Backup/${TS}"
fi
if [[ "$DRY_RUN" -eq 0 ]]; then
  mkdir -p "$BACKUP_DIR"
fi

ORIG_WIN="$(adb_sh 'settings get global window_animation_scale' || true)"
ORIG_TRANS="$(adb_sh 'settings get global transition_animation_scale' || true)"
ORIG_DUR="$(adb_sh 'settings get global animator_duration_scale' || true)"
ORIG_DNS_MODE="$(adb_sh 'settings get global private_dns_mode' || true)"
ORIG_DNS_SPEC="$(adb_sh 'settings get global private_dns_specifier' || true)"

RESULTS_JSON="[]"
DISABLED_PKGS_JSON="[]"
SETTINGS_BACKUP_JSON="{}"

IFS=',' read -r -a ACTION_ARR <<< "$ACTIONS"
for act in "${ACTION_ARR[@]}"; do
  case "$act" in
    AND-01)
      SETTINGS_BACKUP_JSON="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.update({"window_animation_scale":sys.argv[2],"transition_animation_scale":sys.argv[3],"animator_duration_scale":sys.argv[4]}); print(json.dumps(d))' "$SETTINGS_BACKUP_JSON" "$ORIG_WIN" "$ORIG_TRANS" "$ORIG_DUR")"
      if [[ "$DRY_RUN" -eq 0 ]]; then
        adb_sh 'settings put global window_animation_scale 0.5' >/dev/null
        adb_sh 'settings put global transition_animation_scale 0.5' >/dev/null
        adb_sh 'settings put global animator_duration_scale 0.5' >/dev/null
        st="applied"
      else
        st="dry_run"
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-01","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    AND-02)
      if [[ "$DRY_RUN" -eq 0 ]]; then
        adb_sh 'pm trim-caches 1024M' >/dev/null || true
        st="applied"
      else
        st="dry_run"
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-02","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    AND-03)
      IFS=',' read -r -a PKG_ARR <<< "$PACKAGES"
      for pkg in "${PKG_ARR[@]}"; do
        [[ -z "$pkg" ]] && continue
        if [[ "$DRY_RUN" -eq 0 ]]; then
          adb_sh "cmd package compile -m speed-profile -f $pkg" >/dev/null || true
          st="applied"
        else
          st="dry_run"
        fi
        RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-03","package":sys.argv[2],"status":sys.argv[3]}); print(json.dumps(r))' "$RESULTS_JSON" "$pkg" "$st")"
      done
      ;;
    AND-04)
      IFS=',' read -r -a PKG_ARR <<< "$PACKAGES"
      for pkg in "${PKG_ARR[@]}"; do
        [[ -z "$pkg" ]] && continue
        if is_protected_pkg "$pkg"; then
          RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-04","package":sys.argv[2],"status":"blocked_core_package"}); print(json.dumps(r))' "$RESULTS_JSON" "$pkg")"
          continue
        fi
        if [[ "$DRY_RUN" -eq 0 ]]; then
          adb_sh "pm disable-user --user 0 $pkg" >/dev/null
          DISABLED_PKGS_JSON="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.append(sys.argv[2]); print(json.dumps(d))' "$DISABLED_PKGS_JSON" "$pkg")"
          st="applied"
        else
          st="dry_run"
        fi
        RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-04","package":sys.argv[2],"status":sys.argv[3]}); print(json.dumps(r))' "$RESULTS_JSON" "$pkg" "$st")"
      done
      ;;
    AND-05)
      if [[ -z "$DNS_MODE" ]]; then
        RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-05","status":"skipped","reason":"--dns-mode required"}); print(json.dumps(r))' "$RESULTS_JSON")"
        continue
      fi
      SETTINGS_BACKUP_JSON="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.update({"private_dns_mode":sys.argv[2],"private_dns_specifier":sys.argv[3]}); print(json.dumps(d))' "$SETTINGS_BACKUP_JSON" "$ORIG_DNS_MODE" "$ORIG_DNS_SPEC")"
      if [[ "$DRY_RUN" -eq 1 ]]; then
        st="dry_run"
      else
        adb_sh "settings put global private_dns_mode $DNS_MODE" >/dev/null
        if [[ -n "$DNS_HOST" ]]; then
          adb_sh "settings put global private_dns_specifier $DNS_HOST" >/dev/null
        fi
        if adb_sh 'ping -c 2 -W 2 223.5.5.5' | grep -q 'ttl='; then
          st="applied"
        else
          # Instant auto-rollback on connectivity loss
          if [[ -n "$ORIG_DNS_MODE" && "$ORIG_DNS_MODE" != "null" ]]; then
            adb_sh "settings put global private_dns_mode $ORIG_DNS_MODE" >/dev/null || true
          else
            adb_sh "settings delete global private_dns_mode" >/dev/null || true
          fi
          if [[ -n "$ORIG_DNS_SPEC" && "$ORIG_DNS_SPEC" != "null" ]]; then
            adb_sh "settings put global private_dns_specifier $ORIG_DNS_SPEC" >/dev/null || true
          else
            adb_sh "settings delete global private_dns_specifier" >/dev/null || true
          fi
          st="rolled_back_auto"
        fi
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"AND-05","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    *)
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":sys.argv[2],"status":"rejected"}); print(json.dumps(r))' "$RESULTS_JSON" "$act")"
      ;;
  esac
done

MANIFEST="$(python3 - "$TS" "$DRY_RUN" "$BACKUP_DIR" "$SETTINGS_BACKUP_JSON" "$DISABLED_PKGS_JSON" "$RESULTS_JSON" << 'PYEOF'
import json, sys
out = {
    "tool": "zxyzx-device-boost/android-apply",
    "version": "3.0.0",
    "timestamp": sys.argv[1],
    "dry_run": bool(int(sys.argv[2])),
    "backup_dir": sys.argv[3],
    "settings_global_backup": json.loads(sys.argv[4]),
    "disabled_packages": json.loads(sys.argv[5]),
    "results": json.loads(sys.argv[6]),
}
print(json.dumps(out, ensure_ascii=False, indent=2))
PYEOF
)"

if [[ "$DRY_RUN" -eq 0 ]]; then
  printf "%s\n" "$MANIFEST" > "${BACKUP_DIR}/rollback-manifest.json"
fi
printf "%s\n" "$MANIFEST"
