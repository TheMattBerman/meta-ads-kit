#!/usr/bin/env bash
# Install meta-ads-kit as an agent skill (Claude Code, Codex, any SKILL.md agent).
#
# Never copies secrets or state: .env, ad-config.json, local/, workspace/ and
# memory/ stay out of the install. Config and state live in
# ${XDG_CONFIG_HOME:-~/.config}/meta-ads-kit (see: run.sh init), so reinstalling
# never wipes them.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_NAME="meta-ads-kit"
TARGET_BASE="${HOME}/.claude/skills"
CODEX=0
DRY_RUN=0

# Paths (relative to the repo root) that are never installed.
EXCLUDES=(
  ".git/"
  ".github/"
  ".env"
  ".env.*"
  "ad-config.json"
  "local/"
  "workspace/"
  "memory/"
  "output/"
  "evals/"
  "examples/golden/"
  "__pycache__/"
  ".DS_Store"
)

usage() {
  cat <<USAGE
Usage: $0 [--target PATH] [--codex] [--dry-run] [--help]

Install ${SKILL_NAME} into a local agent skills directory as <base>/${SKILL_NAME}.

Options:
  --target PATH   Base skills directory (default: ${TARGET_BASE})
  --codex         Also install into \${CODEX_HOME:-~/.codex}/skills
  --dry-run       Show what would happen, including excludes; copy nothing
  --help          Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      TARGET_BASE="$2"
      shift 2
      ;;
    --codex)
      CODEX=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown arg: $1" >&2
      usage
      exit 1
      ;;
  esac
done

TARGETS=("${TARGET_BASE%/}")
if [[ "$CODEX" -eq 1 ]]; then
  TARGETS+=("${CODEX_HOME:-${HOME}/.codex}/skills")
fi

copy_tree() {
  local src="$1" dst="$2" e
  if command -v rsync >/dev/null 2>&1; then
    local args=(-a --delete --include '.env.example')
    for e in "${EXCLUDES[@]}"; do args+=(--exclude "$e"); done
    rsync "${args[@]}" "$src/" "$dst/"
  else
    # Same excludes via tar; .env.example is copied back explicitly.
    local targs=()
    for e in "${EXCLUDES[@]}"; do targs+=(--exclude "./${e%/}"); done
    rm -rf "$dst"
    mkdir -p "$dst"
    (cd "$src" && tar -cf - "${targs[@]}" .) | (cd "$dst" && tar -xf -)
    cp "$src/.env.example" "$dst/.env.example"
  fi
}

CONFIG_HOME="${META_KIT_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/meta-ads-kit}"

for BASE in "${TARGETS[@]}"; do
  TARGET_DIR="${BASE}/${SKILL_NAME}"
  echo "Installing to: ${TARGET_DIR}"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] mkdir -p '${BASE}'"
    if command -v rsync >/dev/null 2>&1; then
      echo "[dry-run] rsync -a --delete '${SCRIPT_DIR}/' '${TARGET_DIR}/'"
    else
      echo "[dry-run] tar copy '${SCRIPT_DIR}' -> '${TARGET_DIR}'"
    fi
    echo "[dry-run] excludes: ${EXCLUDES[*]} (keeps .env.example)"
    continue
  fi
  mkdir -p "$BASE"
  copy_tree "$SCRIPT_DIR" "$TARGET_DIR"
  echo "Install complete: ${TARGET_DIR}"
done

if [[ "$DRY_RUN" -eq 0 ]]; then
  FIRST="${TARGETS[0]}/${SKILL_NAME}"
  cat <<NEXT

Config and state (never inside the install): ${CONFIG_HOME}
Next:
  "${FIRST}/run.sh" init                              # creates ${CONFIG_HOME}/.env + ad-config.json
  META_KIT_MODE=mock "${FIRST}/run.sh" daily-check    # no credentials needed
  "${FIRST}/run.sh" doctor
NEXT
fi
