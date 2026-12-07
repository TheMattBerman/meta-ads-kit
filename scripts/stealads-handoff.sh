#!/usr/bin/env bash
# stealads-handoff.sh: write a StealAds creative-refresh handoff.
#
#   run.sh stealads-handoff [--preset last_7d] [--from-snapshot <insights.json>] [--output json]
#
# Local only: this script makes no StealAds calls, spends nothing and never
# touches the access token. Without --from-snapshot it gets insights through the
# normal read path (`meta-kit.sh bundle`): fixtures in mock mode, Graph reads in
# read-only mode. The agent drives StealAds through its MCP connector, following
# skills/stealads-handoff/SKILL.md.
#
# Output: $META_KIT_STATE_DIR/stealads/<YYYY-MM-DD>/stealads-handoff.json

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/config.sh
source "$SCRIPT_DIR/lib/config.sh"

PRESET_ARG=""
SNAPSHOT=""
OUTPUT_ARG=""
PASS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --preset) PRESET_ARG="$2"; shift 2 ;;
    --from-snapshot) SNAPSHOT="$2"; shift 2 ;;
    --output) OUTPUT_ARG="$2"; shift 2 ;;
    --config) export META_KIT_CONFIG="$2"; shift 2 ;;
    --account) PASS+=(--account "$2"); shift 2 ;;
    -h|--help)
      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

mk_load_env
mk_require_jq
mk_validate_mode

PRESET="${PRESET_ARG:-$(mk_default_preset)}"
if ! mk_valid_preset "$PRESET"; then
  echo "ERROR: invalid --preset '$PRESET'." >&2
  exit 1
fi

if [[ -n "$SNAPSHOT" ]]; then
  if [[ ! -f "$SNAPSHOT" ]] || ! jq -e '.ad_insights' "$SNAPSHOT" >/dev/null 2>&1; then
    echo "ERROR: --from-snapshot must be an assembled insights JSON (run.sh bundle): $SNAPSHOT" >&2
    exit 1
  fi
  INSIGHTS="$(cat "$SNAPSHOT")"
else
  INSIGHTS="$("$SCRIPT_DIR/meta-kit.sh" bundle --preset "$PRESET" ${PASS[@]+"${PASS[@]}"})"
fi

CFG="$(mk_config_path)"
[[ -f "$CFG" ]] || CFG=/dev/null
THRESHOLDS="$(mk_thresholds_json)"
TODAY="$(mk_today)"
OUT_DIR="$(mk_state_dir)/stealads/${TODAY}"
OUT="$OUT_DIR/stealads-handoff.json"
mkdir -p "$OUT_DIR"

jq \
  --argjson t "$THRESHOLDS" --slurpfile cfg "$CFG" \
  --arg generated_at "$(mk_now_iso)" --arg mode "$(mk_mode)" \
  --arg account_env "$(mk_account)" --arg today "$TODAY" \
  "$(cat "$SCRIPT_DIR/lib/analysis.jq")"'
  ($cfg[0] // {}) as $c
  | ($c.stealads // {}) as $s
  | refresh_needed($t) as $refresh
  | (winners($t) | .[0:3] | map({ad_id, ad_name, ctr, cpc})) as $win
  | ($s.max_refresh_ads // 5) as $max
  | ($s.default_size // "4:5") as $size
  | ([$refresh[] | "\(.ad_name) (" + (.reasons | map(
        if . == "FATIGUED" then "CTR fell from its peak"
        elif . == "BLEEDER" then "spend without results"
        else "audience seeing it too often" end) | join(", ")) + ")"] | join("; ")) as $why
  | ([$win[] | "\(.ad_name) (CTR \(.ctr)%)"] | join("; ")) as $keep
  | {
      schema: "meta-ads-kit/stealads-handoff@1",
      generated_at: $generated_at,
      mode: $mode,
      status: (if ($refresh | length) > 0 then "ready" else "nothing_to_refresh" end),
      account: {
        id: (if (.account_summary.account_id // "") != "" then .account_summary.account_id else $account_env end),
        name: (.account_summary.account_name // $c.account.name // null),
        currency: (.account_summary.currency // "USD")
      },
      brand: {
        stealads_brand_id: ($s.brand_id // null),
        name_hint: ($s.brand_name // $c.account.name // .account_summary.account_name // null)
      },
      preset: .preset,
      refresh_needed: $refresh,
      winners_to_learn_from: $win,
      research: {
        competitors: ($s.competitors // []),
        category_keywords: ($s.category_keywords // []),
        suggested_calls: ["summarize_rival_ad_patterns", "find_long_running_ads", "list_new_competitor_ads"]
      },
      campaign_handoff: {
        suggested_count: ([($refresh | length), $max] | min),
        available_sizes: ["1:1", "4:5", "9:16"],
        suggested_size: $size,
        offer: null,
        prompt_draft: (if ($refresh | length) == 0 then null else
          "Fresh image ads to replace \($refresh | length) tired ads: \($why)."
          + (if $keep != "" then " Keep what works in the current best performers: \($keep)." else "" end)
          + " Use the brand product image as the hero. Do not invent offers, prices or discounts." end)
      },
      return_path: "workspace/campaigns/creative-refresh-\($today)/stealads/",
      next_step: (if ($refresh | length) > 0
        then "Ask the user whether to source fresh creative from StealAds (agent-side, needs the StealAds connector)."
        else "Nothing needs fresh creative right now. No StealAds step needed." end)
    }' <<<"$INSIGHTS" > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"

OUTPUT="${OUTPUT_ARG:-$(mk_output_format)}"
if [[ "$OUTPUT" == "json" ]]; then
  cat "$OUT"
else
  echo "StealAds handoff: $OUT"
  jq -r '"Status: \(.status)",
         (.refresh_needed[] | "- \(.ad_name): \(.reasons | join(", "))"),
         "Suggested: \(.campaign_handoff.suggested_count) ads at \(.campaign_handoff.suggested_size)",
         "Next: \(.next_step)"' "$OUT"
fi
