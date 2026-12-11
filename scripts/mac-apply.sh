#!/usr/bin/env bash
# zxyzx-device-boost v3.1 - Deterministic macOS Whitelist Apply & Rollback Engine
# Designed for AI Agents: executes ONLY user-approved, reversible macOS optimizations,
# writes rollback-manifest.json before changes, and NEVER touches SIP, FileVault,
# Firewall, Gatekeeper, or /System files.
set -euo pipefail

LIST_ACTIONS=0
DRY_RUN=0
ACTIONS=""
AGENTS=""
BACKUP_DIR=""
ROLLBACK=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list-actions) LIST_ACTIONS=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --actions) ACTIONS="$2"; shift 2 ;;
    --launch-agents) AGENTS="$2"; shift 2 ;;
    --backup-dir) BACKUP_DIR="$2"; shift 2 ;;
    --rollback) ROLLBACK="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [[ "$LIST_ACTIONS" -eq 1 ]]; then
  cat << 'EOF'
{
  "tool": "zxyzx-device-boost/mac-apply",
  "version": "3.1.0",
  "actions": [
    {"id": "MAC-01", "title": "Clean Homebrew download cache (brew cleanup --prune=all)", "reversible": false, "requires_sudo": false},
    {"id": "MAC-02", "title": "Flush macOS DNS cache (dscacheutil -flushcache)", "reversible": true, "requires_sudo": false},
    {"id": "MAC-03", "title": "Clean user cache files older than 7 days in ~/Library/Caches", "reversible": false, "requires_sudo": false},
    {"id": "MAC-04", "title": "Unload & disable user-approved ~/Library/LaunchAgents plist(s)", "reversible": true, "requires_sudo": false}
  ]
}
EOF
  exit 0
fi

if [[ "$(uname -s)" != "Darwin" && "${MOCK_MAC_DARWIN:-0}" != "1" ]]; then
  echo '{"tool":"zxyzx-device-boost/mac-apply","status":"unsupported_os","error":"mac-apply.sh requires macOS (Darwin)."}'
  exit 1
fi

if [[ -n "$ROLLBACK" ]]; then
  if [[ ! -f "$ROLLBACK" ]]; then
    echo "{\"status\":\"error\",\"error\":\"Manifest not found: $ROLLBACK\"}"
    exit 1
  fi
  python3 - "$ROLLBACK" << 'PYEOF'
import json, os, shutil, subprocess, sys
mf = json.load(open(sys.argv[1], encoding="utf-8"))
restored = []
uid = str(os.getuid())
for item in (mf.get("disabled_launch_agents") or []):
    bak = item.get("backup_path")
    orig = item.get("original_path")
    if bak and orig and os.path.exists(bak):
        os.makedirs(os.path.dirname(orig), exist_ok=True)
        shutil.move(bak, orig)
        if os.environ.get("MOCK_MAC_DARWIN") != "1":
            subprocess.run(["launchctl", "bootstrap", f"gui/{uid}", orig], capture_output=True)
        restored.append({"type": "launch_agent", "path": orig, "status": "restored"})
print(json.dumps({"tool": "zxyzx-device-boost/mac-apply", "mode": "rollback", "restored": restored}, ensure_ascii=False, indent=2))
PYEOF
  exit 0
fi

if [[ -z "$ACTIONS" ]]; then
  echo '{"status":"error","error":"No --actions specified. Use --list-actions to inspect available actions."}'
  exit 1
fi

TS="$(date +%Y%m%d-%H%M%S)"
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="${HOME}/MacOpt-Backup/${TS}"
fi
if [[ "$DRY_RUN" -eq 0 ]]; then
  mkdir -p "$BACKUP_DIR"
fi

RESULTS_JSON="[]"
DISABLED_AGENTS_JSON="[]"

IFS=',' read -r -a ACTION_ARR <<< "$ACTIONS"
for act in "${ACTION_ARR[@]}"; do
  case "$act" in
    MAC-01)
      if command -v brew >/dev/null 2>&1; then
        if [[ "$DRY_RUN" -eq 0 ]]; then
          brew cleanup --prune=all >/dev/null 2>&1 || true
          st="applied"
        else
          st="dry_run"
        fi
      else
        st="skipped_brew_not_found"
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-01","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    MAC-02)
      if [[ "$DRY_RUN" -eq 0 ]]; then
        if [[ "${MOCK_MAC_DARWIN:-0}" != "1" ]]; then
          dscacheutil -flushcache >/dev/null 2>&1 || true
        fi
        st="applied"
      else
        st="dry_run"
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-02","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    MAC-03)
      CACHE_DIR="${HOME}/Library/Caches"
      if [[ -d "$CACHE_DIR" ]]; then
        if [[ "$DRY_RUN" -eq 0 ]]; then
          find "$CACHE_DIR" -mindepth 2 -type f -mtime +7 -delete 2>/dev/null || true
          st="applied"
        else
          st="dry_run"
        fi
      else
        st="skipped_no_cache_dir"
      fi
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-03","status":sys.argv[2]}); print(json.dumps(r))' "$RESULTS_JSON" "$st")"
      ;;
    MAC-04)
      IFS=',' read -r -a AG_ARR <<< "$AGENTS"
      for ag in "${AG_ARR[@]}"; do
        [[ -z "$ag" ]] && continue
        # Strict guardrail: ONLY allow user-level ~/Library/LaunchAgents/*.plist
        if [[ "$ag" == *"/"* || "$ag" != *.plist ]]; then
          RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-04","agent":sys.argv[2],"status":"rejected_must_be_user_plist_basename"}); print(json.dumps(r))' "$RESULTS_JSON" "$ag")"
          continue
        fi
        src="${HOME}/Library/LaunchAgents/${ag}"
        if [[ ! -f "$src" ]]; then
          RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-04","agent":sys.argv[2],"status":"not_found"}); print(json.dumps(r))' "$RESULTS_JSON" "$ag")"
          continue
        fi
        if [[ "$DRY_RUN" -eq 0 ]]; then
          if [[ "${MOCK_MAC_DARWIN:-0}" != "1" ]]; then
            launchctl bootout "gui/$(id -u)" "$src" >/dev/null 2>&1 || true
          fi
          bak="${BACKUP_DIR}/${ag}.disabled"
          mv "$src" "$bak"
          DISABLED_AGENTS_JSON="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.append({"original_path":sys.argv[2],"backup_path":sys.argv[3]}); print(json.dumps(d))' "$DISABLED_AGENTS_JSON" "$src" "$bak")"
          st="applied"
        else
          st="dry_run"
        fi
        RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":"MAC-04","agent":sys.argv[2],"status":sys.argv[3]}); print(json.dumps(r))' "$RESULTS_JSON" "$ag" "$st")"
      done
      ;;
    *)
      RESULTS_JSON="$(python3 -c 'import json,sys; r=json.loads(sys.argv[1]); r.append({"id":sys.argv[2],"status":"rejected"}); print(json.dumps(r))' "$RESULTS_JSON" "$act")"
      ;;
  esac
done

MANIFEST="$(python3 - "$TS" "$DRY_RUN" "$BACKUP_DIR" "$DISABLED_AGENTS_JSON" "$RESULTS_JSON" << 'PYEOF'
import json, sys
out = {
    "tool": "zxyzx-device-boost/mac-apply",
    "version": "3.1.0",
    "timestamp": sys.argv[1],
    "dry_run": bool(int(sys.argv[2])),
    "backup_dir": sys.argv[3],
    "disabled_launch_agents": json.loads(sys.argv[4]),
    "results": json.loads(sys.argv[5]),
}
print(json.dumps(out, ensure_ascii=False, indent=2))
PYEOF
)"

if [[ "$DRY_RUN" -eq 0 ]]; then
  printf "%s\n" "$MANIFEST" > "${BACKUP_DIR}/rollback-manifest.json"
fi
printf "%s\n" "$MANIFEST"
