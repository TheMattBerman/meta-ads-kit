#!/usr/bin/env bash
# meta-ads-kit dispatcher: reports, propose/apply, doctor, init.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/config.sh
source "$SCRIPT_DIR/lib/config.sh"
# shellcheck source=lib/graph.sh
source "$SCRIPT_DIR/lib/graph.sh"
# shellcheck source=lib/live-adapter.sh
source "$SCRIPT_DIR/lib/live-adapter.sh"
# shellcheck source=lib/meta-cli.sh
source "$SCRIPT_DIR/lib/meta-cli.sh"
# shellcheck source=lib/safety.sh
source "$SCRIPT_DIR/lib/safety.sh"

CMD="${1:-daily-check}"
shift || true

# Global options may appear anywhere; everything else is passed to the command.
PRESET_ARG=""
OUTPUT_ARG=""
REST=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --account) export AD_ACCOUNT_ID="$2"; shift 2 ;;
    --config) export META_KIT_CONFIG="$2"; shift 2 ;;
    --preset) PRESET_ARG="$2"; shift 2 ;;
    --output) OUTPUT_ARG="$2"; shift 2 ;;
    *) REST+=("$1"); shift ;;
  esac
done

mk_load_env
mk_require_jq
mk_validate_mode
mk_graph_init_cache

if [[ -n "$OUTPUT_ARG" ]]; then
  case "$OUTPUT_ARG" in
    text|json) export META_KIT_OUTPUT="$OUTPUT_ARG" ;;
    *) echo "ERROR: --output must be text or json (got '$OUTPUT_ARG')." >&2; exit 1 ;;
  esac
fi
OUTPUT="$(mk_output_format)"

if [[ -n "${AD_ACCOUNT_ID:-}" ]]; then
  AD_ACCOUNT_ID="$(mk_normalize_account "$AD_ACCOUNT_ID")"
  export AD_ACCOUNT_ID
fi

PRESET="${PRESET_ARG:-$(mk_default_preset)}"
if ! mk_valid_preset "$PRESET"; then
  echo "ERROR: invalid --preset '$PRESET'. Use one of: today yesterday last_3d last_7d last_14d last_30d last_90d this_month last_month" >&2
  exit 1
fi

STATUS_FILTER=""
LIMIT=10
ONLINE=false
AD_IDS=""

parse_report_args() {
  local i=0 a
  while [[ $i -lt ${#REST[@]} ]]; do
    a="${REST[$i]}"
    case "$a" in
      --status) STATUS_FILTER="${REST[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --limit) LIMIT="${REST[$((i + 1))]:-10}"; i=$((i + 2)) ;;
      --online) ONLINE=true; i=$((i + 1)) ;;
      --ad-ids) AD_IDS="${REST[$((i + 1))]:-}"; i=$((i + 2)) ;;
      *) echo "Unknown arg: $a" >&2; exit 1 ;;
    esac
  done
  if [[ ! "$LIMIT" =~ ^[0-9]+$ ]]; then
    echo "ERROR: --limit must be a number." >&2
    exit 1
  fi
}

ANALYSIS_JQ="$(cat "$SCRIPT_DIR/lib/analysis.jq")"

# render REPORT INSIGHTS_JSON
render() {
  local report="$1" insights="$2"
  jq -r \
    --arg report "$report" --arg fmt "$OUTPUT" --arg status "$STATUS_FILTER" \
    --argjson limit "$LIMIT" --argjson t "$(mk_thresholds_json)" \
    --arg mode "$(mk_mode)" --arg account "$(mk_account)" \
    "$ANALYSIS_JQ"'
    def short: fixed(2) | sub("0+$"; "") | sub("\\.$"; "");
    .account_summary.currency as $cur
    | def mraw: if . == null then "n/a" elif $cur == "USD" then "$" + . else . + " " + $cur end;
    def plabel: .preset + (if .mock_note then " " + .mock_note else "" end);
    def banner: if .truncated then "(truncated: Graph results capped at META_KIT_MAX_PAGES pages; totals are incomplete)" else empty end;
    def conv_bits: (if .conversions != null then ", conv \(.conversions), CPA \(.cpa|mraw)" else "" end)
                   + (if .roas != null then ", ROAS \(.roas)" else "" end);

    def campaigns_rows:
      (.campaigns // []) | map(select($status == "" or .status == $status or .effective_status == $status));
    def campaigns_text:
      "Campaigns", "=========",
      (campaigns_rows | if length == 0 then "No campaigns found" else .[] |
        "- \(.name) [\(.effective_status)] (\(.id))"
        + (if .daily_budget then " daily \(.daily_budget|mraw)" elif .lifetime_budget then " lifetime \(.lifetime_budget|mraw)" else "" end) end);

    def overview_text:
      . as $r | .account_summary as $a |
      "Overview", "========", banner,
      "Preset: \(plabel)",
      "Spend (\(.preset)): \($a.spend_period|mraw) | Spend (today): \($a.spend_today|mraw) | Currency: \($a.currency)",
      "Active campaigns: \($a.active_campaigns) | Active ads: \($a.active_ads)",
      "",
      "Campaign performance, \(plabel):",
      ((.campaign_insights // []) | if length == 0 then "No campaign delivery in this period" else .[] |
        "- \(.campaign_name): spend \(.spend|mraw), CTR \(.ctr)%, CPC \(.cpc|mraw)" + conv_bits end);

    def bleeders_text:
      "Bleeders: \(plabel)", "========", banner,
      "Rule: spend >= \($t.bleeder_spend|short) and (CTR < \($t.bleeder_ctr|short)% or frequency > \($t.bleeder_frequency|short)"
        + (if $t.target_cpa != null then " or CPA > 1.5x target \($t.target_cpa|short)" else "" end)
        + (if $t.max_cpc != null then " or CPC > \($t.max_cpc|short)" else "" end) + ")",
      (bleeders($t) | if length == 0 then "No bleeders detected" else .[] |
        "- \(.ad_name) | spend \(.spend|mraw), CTR \(.ctr)%, freq \(.frequency), CPC \(.cpc|mraw)"
        + (if .cpa != null then ", CPA \(.cpa|mraw)" else "" end) + " | \(.reasons | join(", "))" end);

    def winners_text:
      "Winners: \(plabel)", "=======", banner,
      "Rule: spend >= \($t.winner_min_spend|short), CTR >= \($t.winner_min_ctr|short)%, frequency <= \($t.max_frequency|short), not a bleeder",
      (winners($t) | .[0:$limit] | if length == 0 then "No winner candidates" else .[] |
        "- \(.ad_name) | CTR \(.ctr)%, CPC \(.cpc|mraw), spend \(.spend|mraw), freq \(.frequency)"
        + (if .cpa != null then ", CPA \(.cpa|mraw)" else "" end) end);

    def fatigue_text:
      "Fatigue: \(plabel)", "=======", banner,
      "Rule: FATIGUED = CTR down >= \($t.fatigue_ctr_drop_pct|short)% from peak with 3+ daily points; HIGH_FREQUENCY = frequency > \($t.max_frequency|short); CPC_RISING = CPC up >= \($t.fatigue_cpc_rise_pct|short)% vs first day",
      (fatigue($t) | if length == 0 then "No fatigue data" else .[] |
        "- [\(.status)] \(.ad_name) | CTR peak \(.peak_ctr|fixed(2))% -> \(.latest_ctr|fixed(2))% (\(if .ctr_drop_pct > 0 then "-\(.ctr_drop_pct|fixed(1))%" else "no drop" end))"
        + (if .cpc_rise_pct != null then " | CPC \(if .cpc_rise_pct >= 0 then "+" else "" end)\(.cpc_rise_pct|pct0)%" else "" end)
        + " | freq \(.frequency|fixed(2)) | \(.days) days" end);

    def efficiency_text:
      "Efficiency: \(plabel)", "==========", banner,
      (efficiency_basis | "Ranked by: " + (if . == "roas" then "ROAS (higher is better)" elif . == "cpa" then "CPA (lower is better)" else "CTR/CPC (no conversion data)" end)),
      (efficiency | if length == 0 then "No campaign delivery in this period" else .[] |
        "- \(.campaign_name) | CTR \(.ctr)%, CPC \(.cpc|mraw), spend \(.spend|mraw)" + conv_bits end);

    def recommend_text:
      "Budget Recommendations: \(plabel)", "======================", banner,
      (efficiency | if length < 2 then "Not enough campaigns to compare." else
        "Ranked by: \(.[0].basis)",
        "Increase budget candidate:",
        ("- \(.[0].campaign_name) (\(.[0].campaign_id)): CTR \(.[0].ctr)%, CPC \(.[0].cpc|mraw)" + (.[0] | conv_bits)),
        "",
        "Decrease budget candidate:",
        ("- \(.[-1].campaign_name) (\(.[-1].campaign_id)): CTR \(.[-1].ctr)%, CPC \(.[-1].cpc|mraw)" + (.[-1] | conv_bits)),
        "",
        "Recommendations only; nothing was changed. To change a budget, propose it and get an explicit yes:",
        "  run.sh propose set-daily-budget --campaign-id <id> --daily-budget <amount>" end);

    def pacing_text:
      pacing($t) as $p |
      "Pacing (today)", "======", banner,
      "Today spend: \($p.spend_today|mraw) / daily target \($p.daily_budget_target|mraw)"
        + (if $p.deviation_pct != null then " (\(if $p.deviation_pct >= 0 then "+" else "" end)\($p.deviation_pct|pct0)% vs target, alert at +/-\($p.alert_pct|short)%)" else "" end),
      "Status: \($p.status)",
      (if $p.lifetime_budget_campaigns > 0 then "Lifetime-budget campaigns/ad sets: \($p.lifetime_budget_campaigns) (n/a (lifetime); not in the daily target)" else empty end),
      "",
      "Today by campaign:",
      ($p.today_by_campaign | if length == 0 then "- no spend today" else .[] | "- \(.campaign_name): \(.spend_today|mraw)" end);

    def refresh_line:
      (refresh_needed($t) | length) as $n
      | if $n > 0 then "", "Creative refresh suggested: \($n) ads → ./run.sh stealads-handoff" else empty end;

    def daily_text:
      "Meta Ads Daily Check", "====================",
      "Account: \(if $account == "" then "not-set" else $account end) | Mode: \($mode) | Preset: \(plabel)",
      banner,
      "",
      "1) Spend / pacing", pacing_text, "",
      "2) Active campaigns", campaigns_text, "",
      "3) Performance (\(.preset))", overview_text, "",
      "4) Winners and bleeders", winners_text, bleeders_text, "",
      "5) Fatigue", fatigue_text,
      refresh_line;

    def json_out:
      { report: $report, account: $account, mode: $mode, preset: .preset, mock_note: .mock_note,
        truncated: .truncated, currency: $cur }
      + (if $report == "campaigns" then {rows: campaigns_rows}
         elif $report == "overview" then {summary: .account_summary, rows: .campaign_insights}
         elif $report == "bleeders" then {rows: bleeders($t)}
         elif $report == "winners" then {rows: (winners($t) | .[0:$limit])}
         elif $report == "fatigue" then {rows: fatigue($t)}
         elif $report == "efficiency" or $report == "recommend" then {basis: efficiency_basis, rows: efficiency}
         elif $report == "pacing" then {pacing: pacing($t)}
         else {pacing: pacing($t), campaigns: campaigns_rows, summary: .account_summary,
               campaign_insights: .campaign_insights, winners: (winners($t) | .[0:$limit]),
               bleeders: bleeders($t), fatigue: fatigue($t), refresh_needed: refresh_needed($t)} end);

    if $fmt == "json" then json_out | tojson
    elif $report == "campaigns" then campaigns_text
    elif $report == "overview" then overview_text
    elif $report == "bleeders" then bleeders_text
    elif $report == "winners" then winners_text
    elif $report == "fatigue" then fatigue_text
    elif $report == "efficiency" then efficiency_text
    elif $report == "recommend" then recommend_text
    elif $report == "pacing" then pacing_text
    else daily_text end
  ' <<<"$insights"
}

run_report() {
  local report="$1" insights
  parse_report_args
  insights="$(mk_get_insights "$PRESET")" || exit $?
  render "$report" "$insights"
}

creative_copy() {
  parse_report_args
  if [[ -z "$AD_IDS" ]]; then
    echo "ERROR: creative-copy needs --ad-ids <id,id,...> (e.g. from: run.sh winners --output json)." >&2
    exit 1
  fi
  local ids id raw all='[]'
  ids="$(printf '%s' "$AD_IDS" | tr ',' ' ')"
  for id in $ids; do
    if [[ ! "$id" =~ ^[0-9]+$ ]]; then
      echo "ERROR: ad id must be numeric (got '$id')." >&2
      exit 1
    fi
    if [[ "$(mk_mode)" == "mock" ]]; then
      raw="$(jq --arg id "$id" '.[$id] // empty' "$SCRIPT_DIR/fixtures/creatives.json")"
      if [[ -z "$raw" ]]; then
        echo "ERROR: ad $id not in mock fixtures." >&2
        exit 1
      fi
    else
      raw="$(mk_graph_request GET "$id" "fields=name,creative{title,body,object_story_spec,asset_feed_spec,call_to_action_type}")" || exit 3
    fi
    all="$(jq -c --arg id "$id" --argjson r "$raw" '. + [($r + {ad_id: $id})]' <<<"$all")"
  done
  jq -r --arg fmt "$OUTPUT" '
    map({ ad_id, ad_name: (.name // "(unknown)"),
          headlines: ([.creative.title, .creative.object_story_spec.link_data.name, (.creative.asset_feed_spec.titles // [])[].text] | map(select(. != null and . != "")) | unique),
          bodies: ([.creative.body, .creative.object_story_spec.link_data.message, (.creative.asset_feed_spec.bodies // [])[].text] | map(select(. != null and . != "")) | unique),
          cta: (.creative.call_to_action_type // .creative.object_story_spec.link_data.call_to_action.type // ((.creative.asset_feed_spec.call_to_action_types // [])[0]) // null) })
    | if $fmt == "json" then tojson else
        .[] | "\(.ad_name) (\(.ad_id))",
              (.headlines[] | "  Headline: \(.)"),
              (.bodies[] | "  Body: \(.)"),
              "  CTA: \(.cta // "n/a")", ""
      end' <<<"$all"
}

init_config() {
  local home
  home="$(mk_home_dir)"
  mkdir -p "$home"
  chmod 700 "$home" 2>/dev/null || true
  if [[ -e "$home/.env" ]]; then
    echo "Kept existing $home/.env"
  else
    cp "$META_KIT_ROOT_DIR/.env.example" "$home/.env"
    echo "Created $home/.env"
  fi
  chmod 600 "$home/.env"
  if [[ -e "$home/ad-config.json" ]]; then
    echo "Kept existing $home/ad-config.json"
  else
    cp "$META_KIT_ROOT_DIR/ad-config.example.json" "$home/ad-config.json"
    echo "Created $home/ad-config.json"
  fi
  echo ""
  echo "Next:"
  echo "  1. Mock run (no credentials): META_KIT_MODE=mock \"$META_KIT_ROOT_DIR/run.sh\" daily-check"
  echo "  2. Add ACCESS_TOKEN (ads_read) and AD_ACCOUNT_ID to $home/.env, set META_KIT_MODE=read-only"
  echo "  3. \"$META_KIT_ROOT_DIR/run.sh\" doctor --online"
}

usage() {
  cat <<USAGE
meta-ads-kit $(mk_kit_version)

Usage: run.sh <command> [options]

Reports (read-only):
  daily-check      The 5 Daily Questions (start here)
  overview         Account overview with campaign breakdown
  campaigns        List campaigns (filter with --status ACTIVE)
  bleeders         Ads wasting spend
  winners          Top performing ads (passes min spend/CTR, max frequency, not a bleeder)
  fatigue          Creative fatigue scan (peak-to-latest CTR drop, CPC rise, frequency)
  efficiency       Campaign efficiency ranking (ROAS, CPA, or CTR/CPC)
  recommend        Budget shift candidates (recommendations only)
  pacing           Today's spend vs daily budget
  creative-copy    Headline/body/CTA of ads: --ad-ids 1,2
  bundle           Assembled insights JSON (for agents and stealads-handoff)
  stealads-handoff Write a StealAds creative-refresh handoff (local only)

Changes (gated):
  propose <pause|resume|set-daily-budget|create-ad|swap-creative> ...
                   Writes a proposal + plan_hash. Never changes Meta.
  apply --proposal <file> --confirm <plan_hash>
                   Executes one proposal. Needs META_KIT_MODE=live-approved,
                   META_KIT_APPROVAL_ID and the user's explicit yes.

Setup:
  init             Copy .env.example and ad-config.example.json to \$META_KIT_HOME
  doctor [--online]

Options:
  --account act_123   Override ad account
  --preset last_7d    today|yesterday|last_3d|last_7d|last_14d|last_30d|last_90d|this_month|last_month
  --output text|json  Kit rendering (json emits computed rows for agents)
  --config FILE       ad-config.json to use
  --status ACTIVE     (campaigns) filter
  --limit 10          (winners) max rows

Quick start (mock): META_KIT_MODE=mock ./run.sh daily-check
USAGE
}

case "$CMD" in
  doctor) parse_report_args; mk_meta_cli_doctor "$ONLINE" ;;
  init) init_config ;;
  daily-check|daily|check|5questions) run_report daily-check ;;
  overview) run_report overview ;;
  campaigns) run_report campaigns ;;
  bleeders|losers) run_report bleeders ;;
  winners|tops|top-creatives|creatives) run_report winners ;;
  fatigue|fatigue-check) run_report fatigue ;;
  efficiency) run_report efficiency ;;
  recommend|optimize) run_report recommend ;;
  pacing) run_report pacing ;;
  bundle) parse_report_args; mk_get_insights "$PRESET" ;;
  creative-copy) creative_copy ;;
  propose) mk_propose ${REST[@]+"${REST[@]}"} ;;
  apply) mk_apply ${REST[@]+"${REST[@]}"} ;;
  create-ad)
    echo "NOTE: create-ad is now a proposal: run.sh propose create-ad --payload <file.json>" >&2
    ARGS=()
    for a in ${REST[@]+"${REST[@]}"}; do [[ "$a" == "--dry-run" ]] || ARGS+=("$a"); done
    mk_propose create-ad ${ARGS[@]+"${ARGS[@]}"}
    ;;
  help|-h|--help) usage ;;
  *)
    usage
    exit 1
    ;;
esac
