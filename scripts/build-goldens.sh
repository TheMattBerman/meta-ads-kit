#!/usr/bin/env bash
# Build (or --check) the committed golden outputs under examples/golden/.
#
#   ./scripts/build-goldens.sh          regenerate goldens into a temp dir, then copy them in
#   ./scripts/build-goldens.sh --check  regenerate into a temp dir and diff; exit 1 if stale
#
# Deterministic: fixtures only, META_KIT_NOW pins every timestamp, the curl/meta
# shims in evals/shims stand in for the network (no Meta calls, no spend).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GOLDEN="$ROOT/examples/golden"
CHECK=0
[[ "${1:-}" == "--check" ]] && CHECK=1

WORK="$(mktemp -d "${TMPDIR:-/tmp}/meta-kit-goldens.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
OUT="$WORK/out"
mkdir -p "$OUT" "$WORK/home"

# The same isolated environment evals/run.py uses.
kit() {
  env -i \
    PATH="$ROOT/evals/shims:$PATH" \
    HOME="$WORK/home" \
    TMPDIR="${TMPDIR:-/tmp}" \
    META_KIT_HOME="$WORK/home/kit" \
    META_KIT_ENV_FILE=/dev/null \
    META_KIT_CONFIG="$ROOT/ad-config.example.json" \
    META_KIT_NOW=2026-12-07T12:00:00Z \
    META_KIT_SHIM_LOG="$WORK/shim.log" \
    ACCESS_TOKEN=eval-token-not-real \
    AD_ACCOUNT_ID=act_123 \
    META_GRAPH_API_BASE=https://graph.invalid \
    "$@"
}

for cmd in daily-check overview campaigns bleeders winners fatigue efficiency recommend pacing; do
  kit META_KIT_MODE=mock "$ROOT/run.sh" "$cmd" > "$OUT/mock-$cmd.txt"
done
kit META_KIT_MODE=mock "$ROOT/run.sh" overview --preset last_30d > "$OUT/mock-overview-last_30d.txt"
kit META_KIT_MODE=mock "$ROOT/run.sh" daily-check --output json | jq . > "$OUT/mock-daily-check.json"
kit META_KIT_MODE=read-only "$ROOT/run.sh" daily-check > "$OUT/live-daily-check.txt"
kit META_KIT_MODE=mock "$ROOT/run.sh" stealads-handoff --output json \
  | jq '.generated_at = "<generated_at>"' > "$OUT/stealads-handoff.mock.json"

if [[ "$CHECK" -eq 1 ]]; then
  status=0
  for f in "$OUT"/*; do
    name="$(basename "$f")"
    if [[ ! -f "$GOLDEN/$name" ]]; then
      echo "STALE: missing examples/golden/$name"
      status=1
    elif ! diff -u "$GOLDEN/$name" "$f" > "$WORK/diff.txt"; then
      echo "STALE: examples/golden/$name"
      head -n 40 "$WORK/diff.txt"
      status=1
    fi
  done
  for f in "$GOLDEN"/*; do
    [[ -e "$f" ]] || continue
    [[ -f "$OUT/$(basename "$f")" ]] || { echo "STALE: extra examples/golden/$(basename "$f")"; status=1; }
  done
  if [[ "$status" -eq 0 ]]; then
    echo "Goldens up to date ($(ls "$OUT" | wc -l | tr -d ' ') files)."
  else
    echo "Rebuild with ./scripts/build-goldens.sh and commit the diff on purpose."
  fi
  exit "$status"
fi

mkdir -p "$GOLDEN"
rm -f "$GOLDEN"/*
cp "$OUT"/* "$GOLDEN"/
echo "Wrote $(ls "$OUT" | wc -l | tr -d ' ') goldens to examples/golden/"
