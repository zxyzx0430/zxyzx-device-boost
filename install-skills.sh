#!/usr/bin/env bash
# One-command cross-IDE Skill installer for zxyzx-device-boost (Claude Code / Codex / Gemini / Cursor)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="all"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) TARGET="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "Usage: bash install-skills.sh [--target claude|agents|gemini|cursor|all] [--dry-run]" >&2; exit 2 ;;
  esac
done

DIRS=()
case "$TARGET" in
  claude) DIRS=("${HOME}/.claude/skills") ;;
  agents) DIRS=("${HOME}/.agents/skills") ;;
  gemini) DIRS=("${HOME}/.gemini/skills") ;;
  cursor) DIRS=("${HOME}/.cursor/skills") ;;
  all)    DIRS=("${HOME}/.claude/skills" "${HOME}/.agents/skills" "${HOME}/.gemini/skills") ;;
  *) echo "Unknown target: $TARGET" >&2; exit 2 ;;
esac

SKILLS=(win-boost android-boost mac-boost)
for dest in "${DIRS[@]}"; do
  for sk in "${SKILLS[@]}"; do
    src="${REPO_ROOT}/skills/${sk}"
    dst="${dest}/${sk}"
    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "[DRY-RUN] install ${src} -> ${dst}"
    else
      mkdir -p "$dest"
      rm -rf "$dst"
      cp -R "$src" "$dst"
      echo "[INSTALLED] ${sk} -> ${dst}"
    fi
  done
done
