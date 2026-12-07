#!/usr/bin/env bash
# pixel-audit.sh -- Audit Meta Pixel config, matching fields, event stats and EMQ
#
# Usage:
#   pixel-audit.sh <account_id_or_pixel_id>
#
# An ad account ID (act_XXXX, or a short number) audits every pixel on the
# account; anything else is treated as one pixel ID. One pixel failing does not
# stop the others.
#
# "CAPI active" = the pixel has fired recently AND the Dataset Quality API
# returns server-event quality data for it. (AdsPixel has no field that reports CAPI setup.)
#
# Requires: META_TOKEN or ACCESS_TOKEN

set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: pixel-audit.sh <account_id_or_pixel_id>" >&2
  exit 1
fi
require_token

INPUT="$1"
if [[ "$INPUT" =~ ^act_ ]]; then
  INPUT_NORM="$INPUT"
elif [[ "$INPUT" =~ ^[0-9]+$ ]] && [[ ${#INPUT} -lt 16 ]]; then
  INPUT_NORM="act_${INPUT}"
else
  INPUT_NORM="$INPUT"
fi

estimate_emq() {
  local fields_json="$1" score="1.5" pair key weight
  for pair in em:2.5 ph:2.0 fn:0.8 ln:0.8 ct:0.3 st:0.3 zp:0.3 country:0.2 external_id:0.5; do
    key="${pair%%:*}"
    weight="${pair#*:}"
    if has_match_field "$fields_json" "$key"; then score="$(fadd "$score" "$weight")"; fi
  done
  awk -v s="$score" 'BEGIN { if (s > 9.9) print "9.9"; else printf "%.1f\n", s }'
}

audit_pixel() {
  local pixel_id="$1" pixel_name="${2:-$1}" config
  echo ""
  echo "========================================"
  echo "PIXEL AUDIT: $pixel_name ($pixel_id)"
  echo "========================================"

  if ! config="$(graph_get "$pixel_id" "fields=name,automatic_matching_fields,first_party_cookie_status,data_use_setting,last_fired_time")"; then
    echo "  ERROR: could not fetch pixel config (Graph error above)"
    return 1
  fi

  local name auto_fields cookie_status data_use last_fired
  name=$(jq -r '.name // "Unknown"' <<<"$config")
  auto_fields=$(jq -c '.automatic_matching_fields // []' <<<"$config")
  cookie_status=$(jq -r '.first_party_cookie_status // "unknown"' <<<"$config")
  data_use=$(jq -r '.data_use_setting // "unknown"' <<<"$config")
  last_fired=$(jq -r '.last_fired_time // "never"' <<<"$config")

  echo ""
  echo "-- CONFIGURATION CHECKS --"
  if [[ "$cookie_status" == "FIRST_PARTY_COOKIE_ENABLED" ]]; then
    echo "  [PASS] First-party cookies: ENABLED"
  else
    echo "  [WARN] First-party cookies: $cookie_status (should be ENABLED)"
  fi
  echo "  [INFO] Pixel name: $name"
  echo "  [INFO] Data use setting: $data_use"
  echo "  [INFO] Last fired: $last_fired"

  echo ""
  echo "-- AUTOMATIC MATCHING FIELDS --"
  local pair key label
  for pair in "em:Email (em) -- highest impact" "ph:Phone (ph) -- high impact" "fn:First name (fn)" "ln:Last name (ln)" \
              "ct:City (ct)" "st:State (st)" "zp:ZIP (zp)" "country:Country" "external_id:External ID"; do
    key="${pair%%:*}"
    label="${pair#*:}"
    if has_match_field "$auto_fields" "$key"; then echo "  [PASS] $label"; else echo "  [MISS] $label"; fi
  done
  echo "  [INFO] FBP/FBC, IP and user agent cannot be read from the API; verify your CAPI code passes them"

  echo ""
  echo "-- SERVER EVENTS (CAPI) + REAL EMQ --"
  local scores capi=false
  if scores="$(dataset_quality_scores "$pixel_id" 2>/dev/null)" && [[ -n "$scores" ]]; then
    capi=true
    echo "  [PASS] Dataset Quality API has server-event data (CAPI active)"
    while IFS="$(printf '\t')" read -r ev score; do
      [[ -n "$ev" ]] && echo "  [INFO] $ev EMQ: $score / 10 (Meta Dataset Quality API)"
    done <<<"$scores"
  else
    echo "  [WARN] No Dataset Quality data: CAPI not confirmed active"
  fi
  if [[ "$last_fired" == "never" ]]; then
    echo "  [WARN] Pixel has never fired"
  fi

  echo ""
  echo "-- EVENT STATS (last 24h) --"
  local stats lines
  if stats="$(graph_get "$pixel_id/stats" "start_time=$(($(date +%s) - 86400))" "aggregation=event" 2>/dev/null)"; then
    lines="$(jq -r '[(.data // [])[] | (.data // [ {value: .event_name, count: .count} ])[]] | group_by(.value)
                    | map("  [INFO] \(.[0].value): \(map(.count) | add) events") | .[]' <<<"$stats" 2>/dev/null || true)"
    if [[ -n "$lines" ]]; then echo "$lines"; else echo "  [WARN] No events in last 24h -- pixel may not be firing, or no traffic"; fi
  else
    echo "  [WARN] Could not read event stats"
  fi

  if [[ "$capi" != true ]]; then
    echo ""
    echo "-- EMQ ESTIMATE --"
    echo "  EMQ: $(estimate_emq "$auto_fields") / 10 -- estimated (heuristic) from configured matching fields, NOT Meta's score"
  fi

  echo ""
  echo "-- RECOMMENDATIONS (by impact) --"
  has_match_field "$auto_fields" em || echo "  - [HIGH] Pass em (hashed email) in CAPI user_data and enable automatic advanced matching."
  has_match_field "$auto_fields" ph || echo "  - [HIGH] Pass ph (hashed phone)."
  [[ "$capi" == true ]] || echo "  - [HIGH] Set up CAPI, then run capi-test.sh $pixel_id"
  [[ "$cookie_status" == "FIRST_PARTY_COOKIE_ENABLED" ]] || echo "  - [MEDIUM] Enable first-party cookies in pixel settings."
  echo "  - [MEDIUM] Verify fbp, fbc, client_ip_address and client_user_agent are on every CAPI event."
  return 0
}

FAILED=0
if [[ "$INPUT_NORM" =~ ^act_ ]]; then
  echo "Fetching pixels for account: $INPUT_NORM"
  PIXELS="$(graph_get "$INPUT_NORM/adspixels" "fields=id,name,last_fired_time")" || exit 3
  COUNT=$(jq '.data | length' <<<"$PIXELS")
  echo "Found $COUNT pixel(s)"
  while IFS="$(printf '\t')" read -r pid pname; do
    [[ -z "$pid" ]] && continue
    audit_pixel "$pid" "$pname" || FAILED=$((FAILED + 1))
  done < <(jq -r '.data[] | "\(.id)\t\(.name // "Unnamed")"' <<<"$PIXELS")
else
  audit_pixel "$INPUT_NORM" || FAILED=$((FAILED + 1))
fi

echo ""
echo "========================================"
if [[ "$FAILED" -gt 0 ]]; then
  echo "Audit complete with $FAILED pixel(s) that could not be read."
else
  echo "Audit complete."
fi
echo "Verify EMQ in Events Manager > Data Sources > [Pixel] > Overview"
echo "========================================"
[[ "$FAILED" -eq 0 ]]
