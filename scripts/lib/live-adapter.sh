#!/usr/bin/env bash

# Live adapter: turns raw Meta Marketing API (Graph) responses into the kit's
# internal report schema (meta-ads-kit/insights@2, the same shape as
# scripts/fixtures/insights.last_7d.json).
#
# Why Graph and not the official `meta` CLI for reads: the Ads CLI's
# `insights get` is account-level only (no --level), so it cannot return
# per-campaign or per-ad rows. Winners, bleeders, pacing-by-campaign and fatigue
# all need them. Graph is the ONLY read backend for reports (one auth path, one
# mock seam: mk_graph_request in graph.sh). The official CLI is used for doctor
# diagnostics and as the propose/apply mutation executor.
#
# mk_assemble_insights is a PURE jq transform over a raw bundle, unit-testable
# offline. mk_fetch_bundle is the only part that touches the network.

# mk_assemble_insights PRESET CONVERSION_EVENT  (reads a raw bundle on stdin)
# Raw bundle keys: acct_meta, acct_period, acct_today, camp_period, camp_today,
#                  ad_period, ad_daily, campaigns, adsets, ads_active, truncated
mk_assemble_insights() {
  local preset="${1:-last_7d}" conv_event="${2:-offsite_conversion.fb_pixel_purchase}"
  jq --arg preset "$preset" --arg ev "$conv_event" --argjson zero "$(mk_zero_decimal_json)" "$(cat "$META_KIT_LIB_DIR/analysis.jq")"'
    def action_value($list): ($list // []) | map(select(.action_type == $ev)) | (.[0].value // null);
    def roas_value: (.purchase_roas // []) as $r
      | (($r | map(select(.action_type == $ev or .action_type == "omni_purchase")) | .[0].value) // ($r[0].value) // null);
    def metric2: if . == null then "0.00" else fixed(2) end;
    def conv_fields:
      (action_value(.actions)) as $c
      | (action_value(.cost_per_action_type)) as $cpa
      | { conversions: (if $c == null then null else ($c|num|tostring) end),
          cpa: (if $cpa == null then null else ($cpa|fixed(2)) end),
          roas: (roas_value | if . == null then null else fixed(2) end) };

    .acct_meta as $meta
    | ($meta.currency // (.acct_period.data[0].account_currency) // "USD") as $cur
    | (if ($zero | index($cur)) then 1 else 100 end) as $factor
    | (if $factor == 1 then 0 else 2 end) as $dp
    | def spendfmt: fixed($dp);
    def budget: if . == null or . == "" or (num) == 0 then null else (num / $factor | fixed($dp)) end;
    [ (.campaigns.data // [])[] | {
        id: (.id // ""), name: (.name // "(unknown)"),
        status: (.status // .effective_status // "UNKNOWN"),
        effective_status: (.effective_status // .status // "UNKNOWN"),
        objective: (.objective // null),
        daily_budget: (.daily_budget | budget),
        lifetime_budget: (.lifetime_budget | budget) } ] as $camps
    | [ (.adsets.data // [])[] | {
        id: (.id // ""), effective_status: (.effective_status // "UNKNOWN"),
        daily_budget: (.daily_budget | budget),
        lifetime_budget: (.lifetime_budget | budget) } ] as $adsets
    | ([ ($camps + $adsets)[] | select(.effective_status == "ACTIVE" and .daily_budget != null) | (.daily_budget|num) ] | add // 0) as $daily
    | ([ ($camps + $adsets)[] | select(.effective_status == "ACTIVE" and .daily_budget == null and .lifetime_budget != null) ] | length) as $lifetime
    | {
        schema: "meta-ads-kit/insights@2",
        preset: $preset,
        mock_note: null,
        truncated: (.truncated // false),
        account_summary: {
          account_id: ($meta.id // ""),
          account_name: ($meta.name // null),
          currency: $cur,
          spend_period: ((.acct_period.data[0].spend // "0") | fixed($dp)),
          spend_today: ((.acct_today.data[0].spend // "0") | fixed($dp)),
          daily_budget_target: ($daily | fixed($dp)),
          lifetime_budget_campaigns: $lifetime,
          active_campaigns: ([ $camps[] | select(.effective_status == "ACTIVE") ] | length),
          active_ads: (.ads_active.summary.total_count // 0)
        },
        campaigns: $camps,
        campaign_insights: [ (.camp_period.data // [])[] | {
            campaign_id: (.campaign_id // ""), campaign_name: (.campaign_name // "(unknown)"),
            spend: (.spend | spendfmt), impressions: ((.impressions // "0")|num|tostring),
            clicks: ((.clicks // "0")|num|tostring),
            ctr: (.ctr | metric2), cpc: (.cpc | metric2) } + conv_fields ],
        ad_insights: [ (.ad_period.data // [])[] | {
            ad_id: (.ad_id // ""), ad_name: (.ad_name // "(unknown)"),
            campaign_name: (.campaign_name // null),
            spend: (.spend | spendfmt), impressions: ((.impressions // "0")|num|tostring),
            clicks: ((.clicks // "0")|num|tostring),
            ctr: (.ctr | metric2), cpc: (.cpc | metric2),
            frequency: (.frequency | metric2) } + conv_fields ],
        ad_daily: ([ (.ad_daily.data // [])[] | {
            ad_id: (.ad_id // ""), ad_name: (.ad_name // "(unknown)"),
            date_start: (.date_start // ""),
            ctr: (.ctr | metric2), cpc: (.cpc | metric2), frequency: (.frequency | metric2) } ]
          | sort_by(.ad_id, .date_start)),
        today_campaign_spend: [ (.camp_today.data // [])[] | {
            campaign_id: (.campaign_id // ""), campaign_name: (.campaign_name // "(unknown)"),
            spend_today: (.spend | spendfmt) } ]
      }
  '
}

# mk_fetch_bundle PRESET  (network, via mk_graph_request only)
# Prints the raw bundle JSON. Pacing always uses date_preset=today; everything
# else uses PRESET. Returns non-zero on the first Graph error (no partial data).
mk_fetch_bundle() {
  local preset="$1"
  local account
  account="$(mk_account)"
  local conv_fields="actions,cost_per_action_type,purchase_roas"
  local acct_meta acct_period acct_today camp_period camp_today ad_period ad_daily campaigns adsets ads_active

  acct_meta="$(mk_graph_request GET "$account" "fields=id,name,currency")" || return 3
  acct_period="$(mk_graph_request GET "$account/insights" "date_preset=$preset" "fields=spend,account_currency")" || return 3
  acct_today="$(mk_graph_request GET "$account/insights" "date_preset=today" "fields=spend")" || return 3
  camp_period="$(mk_graph_request GET "$account/insights" "level=campaign" "date_preset=$preset" \
    "fields=campaign_id,campaign_name,spend,impressions,clicks,ctr,cpc,$conv_fields" "limit=200")" || return 3
  camp_today="$(mk_graph_request GET "$account/insights" "level=campaign" "date_preset=today" \
    "fields=campaign_id,campaign_name,spend" "limit=200")" || return 3
  ad_period="$(mk_graph_request GET "$account/insights" "level=ad" "date_preset=$preset" \
    "fields=ad_id,ad_name,campaign_name,spend,impressions,clicks,ctr,cpc,frequency,$conv_fields" "limit=500")" || return 3
  ad_daily="$(mk_graph_request GET "$account/insights" "level=ad" "date_preset=$preset" "time_increment=1" \
    "fields=ad_id,ad_name,ctr,cpc,frequency" "limit=500")" || return 3
  campaigns="$(mk_graph_request GET "$account/campaigns" \
    "fields=id,name,status,effective_status,daily_budget,lifetime_budget,objective" "limit=500")" || return 3
  adsets="$(mk_graph_request GET "$account/adsets" \
    "fields=id,effective_status,daily_budget,lifetime_budget" "limit=500")" || return 3
  ads_active="$(mk_graph_request GET "$account/ads" 'effective_status=["ACTIVE"]' "summary=total_count" "limit=0")" || return 3

  local truncated=false
  if mk_graph_was_truncated; then truncated=true; fi

  jq -n \
    --argjson acct_meta "$acct_meta" --argjson acct_period "$acct_period" \
    --argjson acct_today "$acct_today" --argjson camp_period "$camp_period" \
    --argjson camp_today "$camp_today" --argjson ad_period "$ad_period" \
    --argjson ad_daily "$ad_daily" --argjson campaigns "$campaigns" \
    --argjson adsets "$adsets" --argjson ads_active "$ads_active" \
    --argjson truncated "$truncated" \
    '{acct_meta:$acct_meta, acct_period:$acct_period, acct_today:$acct_today,
      camp_period:$camp_period, camp_today:$camp_today, ad_period:$ad_period,
      ad_daily:$ad_daily, campaigns:$campaigns, adsets:$adsets,
      ads_active:$ads_active, truncated:$truncated}'
}
