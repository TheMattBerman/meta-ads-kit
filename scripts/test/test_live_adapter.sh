#!/usr/bin/env bash
# Offline unit tests for the live adapter's PURE transform (mk_assemble_insights)
# and the shared report analysis (scripts/lib/analysis.jq). No network.
#
# Run: ./scripts/test/test_live_adapter.sh   (also run by ./evals/run.py)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
FIXTURES="$SCRIPT_DIR/fixtures"

# shellcheck source=../lib/config.sh
source "$ROOT_DIR/scripts/lib/config.sh"
# shellcheck source=../lib/live-adapter.sh
source "$ROOT_DIR/scripts/lib/live-adapter.sh"

PASS=0
FAIL=0
check() { # check <description> <actual> <expected>
  if [[ "$2" == "$3" ]]; then
    PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"
  else
    FAIL=$((FAIL + 1)); printf '  FAIL %s\n       expected [%s] got [%s]\n' "$1" "$3" "$2"
  fi
}

echo "== mk_assemble_insights (pure transform) =="
OUT="$(mk_assemble_insights last_7d < "$FIXTURES/raw-graph-bundle.json")"

for key in account_summary campaigns campaign_insights ad_insights ad_daily today_campaign_spend; do
  has="$(jq -r --arg k "$key" 'has($k)' <<<"$OUT")"
  check "schema has .$key" "$has" "true"
done

check "preset"           "$(jq -r '.preset' <<<"$OUT")"                          "last_7d"
check "currency"         "$(jq -r '.account_summary.currency' <<<"$OUT")"        "USD"
check "spend_period"     "$(jq -r '.account_summary.spend_period' <<<"$OUT")"    "1640.25"
check "spend_today"      "$(jq -r '.account_summary.spend_today' <<<"$OUT")"     "241.10"
check "active_campaigns" "$(jq -r '.account_summary.active_campaigns' <<<"$OUT")" "2"
check "active_ads (active ads total_count)" "$(jq -r '.account_summary.active_ads' <<<"$OUT")" "3"
# daily_budget_target = (15000 + 8000)/100 ; paused 4000 excluded ; adset 0
check "daily_budget_target" "$(jq -r '.account_summary.daily_budget_target' <<<"$OUT")" "230.00"
check "campaign budget in major units" "$(jq -r '.campaigns[0].daily_budget' <<<"$OUT")" "150.00"

# CTR/CPC rounded to 2dp (raw 1.434221 -> 1.43, 0.521988 -> 0.52)
check "campaign ctr rounded" "$(jq -r '.campaign_insights[0].ctr' <<<"$OUT")" "1.43"
check "campaign cpc rounded" "$(jq -r '.campaign_insights[0].cpc' <<<"$OUT")" "0.52"
check "ad freq rounded"      "$(jq -r '.ad_insights[0].frequency' <<<"$OUT")" "3.90"

check "campaign_insights count" "$(jq -r '.campaign_insights|length' <<<"$OUT")" "2"
check "ad_insights count"       "$(jq -r '.ad_insights|length' <<<"$OUT")"       "3"
check "ad_daily count"          "$(jq -r '.ad_daily|length' <<<"$OUT")"          "3"
check "today_campaign_spend count" "$(jq -r '.today_campaign_spend|length' <<<"$OUT")" "2"

echo "== zero-decimal currency =="
JPY="$(jq '.acct_meta.currency = "JPY"' "$FIXTURES/raw-graph-bundle.json" | mk_assemble_insights last_7d)"
check "JPY budget not divided by 100" "$(jq -r '.account_summary.daily_budget_target' <<<"$JPY")" "23000"

echo "== analysis over assembled schema =="
T="$(mk_thresholds_json)"
A="$(cat "$ROOT_DIR/scripts/lib/analysis.jq")"
WIN="$(jq -r --argjson t "$T" "$A"' winners($t) | map(.ad_name) | join(",")' <<<"$OUT" 2>&1)"
check "winners exclude bleeders" "$WIN" "UGC Retargeting - Testimonial"
BLEED="$(jq -r --argjson t "$T" "$A"' bleeders($t) | map(.ad_name) | join(",")' <<<"$OUT" 2>&1)"
check "bleeders" "$BLEED" "Carousel - Pain Points,Discount Reminder"
FAT="$(jq -r --argjson t "$T" "$A"' fatigue($t) | map("\(.ad_name)=\(.status)") | join(",")' <<<"$OUT" 2>&1)"
check "fatigue peak-to-latest" "$FAT" "Carousel - Pain Points=FATIGUED"

echo
echo "RESULT: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
