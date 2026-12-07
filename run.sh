#!/usr/bin/env bash
# meta-ads-kit command router. Always call it by absolute path from agents:
#   "$KIT/run.sh" <command> [options]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
CMD="${1:-daily-check}"
shift || true

case "$CMD" in
  daily-check|daily|check|5questions|overview|campaigns|top-creatives|creatives|bleeders|losers|winners|tops|fatigue|fatigue-check|efficiency|recommend|optimize|pacing|doctor|init|bundle|creative-copy|propose|apply|create-ad|help|-h|--help)
    exec "$ROOT_DIR/scripts/meta-kit.sh" "$CMD" "$@"
    ;;
  stealads-handoff)
    exec "$ROOT_DIR/scripts/stealads-handoff.sh" "$@"
    ;;
  *)
    echo "Unknown command: $CMD" >&2
    "$ROOT_DIR/scripts/meta-kit.sh" help
    exit 1
    ;;
esac
