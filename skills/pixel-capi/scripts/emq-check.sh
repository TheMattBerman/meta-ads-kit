#!/usr/bin/env bash
# emq-check.sh -- Event Match Quality for a Meta Pixel / dataset, plus fixes
#
# Usage:
#   emq-check.sh <pixel_id>
#
# 1. Real EMQ from the Dataset Quality API
#    (GET /<version>/dataset_quality?dataset_id=<pixel>&fields=web{event_name,event_match_quality}).
# 2. If that is unavailable (no server events yet, or missing permission), an
#    estimate from the pixel's configured matching fields, labelled
#    "estimated (heuristic)". It is not Meta's score.
#
# Requires: META_TOKEN or ACCESS_TOKEN

set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: emq-check.sh <pixel_id>" >&2
  exit 1
fi
PIXEL_ID="$1"
require_token

echo ""
echo "========================================"
echo "EMQ ANALYSIS"
echo "Pixel: $PIXEL_ID"
echo "========================================"
echo ""
echo "Fetching pixel configuration..."

CONFIG="$(graph_get "$PIXEL_ID" "fields=name,automatic_matching_fields,first_party_cookie_status,data_use_setting,last_fired_time")" || exit 3

PIXEL_NAME=$(jq -r '.name // "Unknown"' <<<"$CONFIG")
AUTO_FIELDS=$(jq -c '.automatic_matching_fields // []' <<<"$CONFIG")
COOKIE_STATUS=$(jq -r '.first_party_cookie_status // "unknown"' <<<"$CONFIG")
LAST_FIRED=$(jq -r '.last_fired_time // "never"' <<<"$CONFIG")

echo "  Pixel: $PIXEL_NAME"
echo "  Last fired: $LAST_FIRED"
echo "  First-party cookies: $COOKIE_STATUS"

# ---- Real EMQ (Dataset Quality API) ----
echo ""
echo "========================================"
echo "EVENT MATCH QUALITY (Dataset Quality API)"
echo "========================================"
CAPI_ACTIVE=false
DQ_ERR="$(mktemp "$MK_CACHE_DIR/dq.XXXXXX")"
if SCORES="$(dataset_quality_scores "$PIXEL_ID" 2>"$DQ_ERR")" && [[ -n "$SCORES" ]]; then
  CAPI_ACTIVE=true
  while IFS="$(printf '\t')" read -r ev score; do
    [[ -z "$ev" ]] && continue
    if fcmp "$score" ge 9.3; then verdict="EXCELLENT"
    elif fcmp "$score" ge 8.0; then verdict="GOOD"
    elif fcmp "$score" ge 6.0; then verdict="NEEDS WORK"
    else verdict="CRITICAL"; fi
    printf "  %-20s EMQ %s / 10  [%s]\n" "$ev" "$score" "$verdict"
  done <<<"$SCORES"
  echo ""
  echo "  Source: Meta Dataset Quality API (real score for server events)."
else
  echo "  Not available: $(grep -m1 '^ERROR' "$DQ_ERR" 2>/dev/null || echo 'no server (CAPI) events with quality data yet')"
  echo "  Falling back to an estimate below."
fi

# ---- Configured matching fields + heuristic estimate ----
echo ""
echo "========================================"
echo "MATCHING PARAMETER SCORECARD (configured fields)"
echo "========================================"
echo ""
echo "  Weight | Field                     | Status"
echo "  -------|---------------------------|-----------"

SCORE="1.5"  # IP + UA, assumed present on CAPI events
score_field() {
  local key="$1" display="$2" weight="$3"
  if has_match_field "$AUTO_FIELDS" "$key"; then
    SCORE="$(fadd "$SCORE" "$weight")"
    printf "  %6s | %-25s | %s\n" "$weight" "$display ($key)" "ENABLED"
  else
    printf "  %6s | %-25s | %s\n" "$weight" "$display ($key)" "missing"
  fi
}
score_field em "Email" 2.5
score_field ph "Phone" 2.0
score_field fn "First name" 0.8
score_field ln "Last name" 0.8
score_field ct "City" 0.3
score_field st "State" 0.3
score_field zp "ZIP" 0.3
score_field country "Country" 0.2
score_field external_id "External ID" 0.5
echo "  FBP/FBC cookies and IP/UA cannot be read from the API; verify them in your CAPI code."

EST="$(awk -v s="$SCORE" 'BEGIN { if (s > 9.9) print "9.9"; else printf "%.1f\n", s }')"
echo ""
if [[ "$CAPI_ACTIVE" == true ]]; then
  echo "  Configured-fields estimate: $EST / 10 (estimated (heuristic); the Dataset Quality scores above are the real ones)"
else
  echo "  EMQ: $EST / 10 -- estimated (heuristic) from configured matching fields, NOT Meta's score."
  echo "  Real EMQ appears in Events Manager > Data Sources > $PIXEL_NAME > Overview once CAPI events flow."
fi

# ---- Event volume ----
echo ""
echo "========================================"
echo "EVENT VOLUME (last 24h)"
echo "========================================"
SINCE=$(($(date +%s) - 86400))
if STATS="$(graph_get "$PIXEL_ID/stats" "start_time=${SINCE}" "aggregation=event" 2>/dev/null)"; then
  LINES="$(jq -r '[(.data // [])[] | (.data // [ {value: .event_name, count: .count} ])[]] | group_by(.value)
                  | map("  \(.[0].value): \(map(.count) | add) events") | .[]' <<<"$STATS" 2>/dev/null || true)"
  if [[ -n "$LINES" ]]; then echo "$LINES"; else echo "  [WARN] No events in the last 24h"; fi
else
  echo "  [WARN] Could not read event stats"
fi

# ---- Recommendations ----
echo ""
echo "========================================"
echo "RECOMMENDATIONS (highest impact first)"
echo "========================================"
N=1
rec() { echo "  $N. $1"; N=$((N + 1)); }
has_match_field "$AUTO_FIELDS" em || rec "[CRITICAL] Pass em (hashed email) on every CAPI event; enable automatic advanced matching."
has_match_field "$AUTO_FIELDS" ph || rec "[HIGH] Pass ph (hashed phone, digits with country code)."
[[ "$CAPI_ACTIVE" == true ]] || rec "[HIGH] Set up CAPI; test it with: capi-test.sh $PIXEL_ID"
[[ "$COOKIE_STATUS" == "FIRST_PARTY_COOKIE_ENABLED" ]] || rec "[MEDIUM] Enable first-party cookies in the pixel settings."
rec "[MEDIUM] Pass fbp and fbc (from _fbp/_fbc cookies or fbclid) on every CAPI event."
{ has_match_field "$AUTO_FIELDS" fn && has_match_field "$AUTO_FIELDS" ln; } || rec "[MEDIUM] Pass fn and ln (hashed, lowercase)."
has_match_field "$AUTO_FIELDS" external_id || rec "[MEDIUM] Pass external_id (hashed CRM user ID)."
echo ""
echo "Target: 9.3+ on Purchase | 8.0+ on Lead"
echo "========================================"
