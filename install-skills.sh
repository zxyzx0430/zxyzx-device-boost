#!/usr/bin/env bash
# One-command cross-IDE Skill installer for zxyzx-device-boost (Claude Code / Codex / Gemini / Cursor)
# Installs SKILL.md plus the shared scripts/ and references/ folders.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="all"
INSTALL_ROOT="${HOME}"
DRY_RUN=0
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) TARGET="$2"; shift 2 ;;
    --install-root) INSTALL_ROOT="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "Usage: bash install-skills.sh [--target claude|agents|gemini|cursor|all] [--install-root PATH] [--dry-run]" >&2; exit 2 ;;
  esac
done

DIRS=()
case "$TARGET" in
  claude) DIRS=("${INSTALL_ROOT}/.claude/skills") ;;
  agents) DIRS=("${INSTALL_ROOT}/.agents/skills") ;;
  gemini) DIRS=("${INSTALL_ROOT}/.gemini/skills") ;;
  cursor) DIRS=("${INSTALL_ROOT}/.cursor/skills") ;;
  all)    DIRS=("${INSTALL_ROOT}/.claude/skills" "${INSTALL_ROOT}/.agents/skills" "${INSTALL_ROOT}/.gemini/skills" "${INSTALL_ROOT}/.cursor/skills") ;;
  *) echo "Unknown target: $TARGET" >&2; exit 2 ;;
esac

SKILLS=(win-boost android-boost mac-boost)
for dest in "${DIRS[@]}"; do
  for sk in "${SKILLS[@]}"; do
    src="${REPO_ROOT}/skills/${sk}"
    dst="${dest}/${sk}"
    if [[ ! -d "$src" ]]; then
      echo "Source skill folder is missing: $src" >&2
      exit 1
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "[DRY-RUN] install ${src} -> ${dst}"
      for shared in scripts references; do
        [[ -d "${REPO_ROOT}/${shared}" ]] && echo "[DRY-RUN] copy ${REPO_ROOT}/${shared} -> ${dst}/${shared}"
      done
      continue
    fi

    mkdir -p "$dest"
    if [[ -d "$dst" ]]; then
      backup_root="${dest}/_backup"
      mkdir -p "$backup_root"
      backup="${backup_root}/${sk}-${TIMESTAMP}"
      mv "$dst" "$backup"
      echo "[BACKUP] ${dst} -> ${backup}"
    fi

    cp -R "$src" "$dst"
    for shared in scripts references; do
      [[ -d "${REPO_ROOT}/${shared}" ]] && cp -R "${REPO_ROOT}/${shared}" "${dst}/${shared}"
    done

    case "$sk" in
      win-boost) required=("run.ps1" "scripts/win-audit.ps1" "scripts/win-apply.ps1" "scripts/win-plan.ps1" "scripts/win-verify.ps1") ;;
      android-boost) required=("scripts/android-audit.ps1" "scripts/android-apply.ps1") ;;
      mac-boost) required=("scripts/mac-audit.sh" "scripts/mac-apply.sh") ;;
      *) required=() ;;
    esac
    for rel in "${required[@]}"; do
      if [[ ! -f "${dst}/${rel}" ]]; then
        echo "Post-install check failed: ${dst}/${rel} is missing" >&2
        exit 1
      fi
    done
    echo "[INSTALLED] ${sk} -> ${dst} (scripts + references included)"
  done
done

echo "[DONE] target=${TARGET} install_root=${INSTALL_ROOT}"
