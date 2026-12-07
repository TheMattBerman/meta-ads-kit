# Shared jq definitions for meta-ads-kit reports and the StealAds handoff.
# Input: the kit's internal insights schema (meta-ads-kit/insights@2).
# $t: thresholds object from mk_thresholds_json.
# Prepended to report programs; contains definitions only.

def num: if . == null then 0 elif type == "number" then . else ((tostring | tonumber?) // 0) end;
def numornull: if . == null or . == "" then null else num end;

# Fixed-decimal string formatting that is identical across jq 1.6-1.8.
def fixed($d):
  (if $d == 0 then 1 elif $d == 1 then 10 else 100 end) as $m
  | (num * $m | round) as $i
  | ($i | if . < 0 then -. else . end) as $a
  | (if $i < 0 then "-" else "" end)
    + (($a / $m | floor) | tostring)
    + (if $d > 0 then "." + (($a % $m) | tostring | ("00"[0:($d - length)]) + .) else "" end);

def money: fixed(2);
def r2: (. * 100 | round) / 100;
def pct0: fixed(0);

# ---- Ad-level classification ----

def bleeder_reasons($t):
  [ (if (.ctr|num) < $t.bleeder_ctr then "LOW_CTR" else empty end),
    (if (.frequency|num) > $t.bleeder_frequency then "HIGH_FREQUENCY" else empty end),
    (if $t.target_cpa != null and (.conversions|num) > 0 and (.cpa|num) > ($t.target_cpa * 1.5) then "HIGH_CPA" else empty end),
    (if $t.max_cpc != null and (.cpc|num) > $t.max_cpc then "HIGH_CPC" else empty end) ];

def bleeders($t):
  [ (.ad_insights // [])[]
    | . + {reasons: bleeder_reasons($t)}
    | select((.spend|num) >= $t.bleeder_spend and (.reasons|length) > 0) ]
  | sort_by(-(.spend|num), .ad_name);

def winners($t):
  (bleeders($t) | map(.ad_id)) as $bad
  | [ (.ad_insights // [])[]
      | select((.spend|num) >= $t.winner_min_spend
               and (.ctr|num) >= $t.winner_min_ctr
               and (.frequency|num) <= $t.max_frequency
               and ((.ad_id) as $id | $bad | index($id) | not)) ]
  | sort_by(-(.ctr|num), (.cpc|num), .ad_name);

# Peak-to-latest CTR drop over the daily series, plus CPC rise vs the first day.
# FATIGUED needs drop >= fatigue_ctr_drop_pct AND at least 3 daily points.
def fatigue($t):
  [ (.ad_daily // [])
    | group_by(.ad_id)[]
    | sort_by(.date_start)
    | . as $s
    | (map(.ctr|num) | max) as $peak
    | ($s[-1].ctr|num) as $latest
    | ($s[0].cpc|numornull) as $cpc0
    | ($s[-1].cpc|numornull) as $cpc1
    | { ad_id: $s[0].ad_id,
        ad_name: $s[0].ad_name,
        days: ($s|length),
        peak_ctr: $peak,
        latest_ctr: $latest,
        ctr_drop_pct: (if $peak > 0 then (($peak - $latest) / $peak * 100) else 0 end),
        cpc_rise_pct: (if $cpc0 != null and $cpc1 != null and $cpc0 > 0 then (($cpc1 - $cpc0) / $cpc0 * 100) else null end),
        frequency: ($s[-1].frequency|num) }
    | .peak_ctr |= r2 | .latest_ctr |= r2 | .ctr_drop_pct |= r2
    | .cpc_rise_pct |= (if . == null then null else r2 end)
    | . + {status:
        (if .days >= 3 and .ctr_drop_pct >= $t.fatigue_ctr_drop_pct then "FATIGUED"
         elif .frequency > $t.max_frequency then "HIGH_FREQUENCY"
         elif .days >= 3 and .cpc_rise_pct != null and .cpc_rise_pct >= $t.fatigue_cpc_rise_pct then "CPC_RISING"
         elif .days < 3 then "LOW_DATA"
         else "OK" end)} ]
  | sort_by(
      (if .status == "FATIGUED" then 0 elif .status == "HIGH_FREQUENCY" then 1 elif .status == "CPC_RISING" then 2 elif .status == "OK" then 3 else 4 end),
      -.ctr_drop_pct, .ad_name);

# Ads that need fresh creative: fatigued, high frequency, or bleeding.
def refresh_needed($t):
  . as $root
  | (fatigue($t)) as $f
  | (bleeders($t)) as $b
  | [ ($f[] | select(.status == "FATIGUED" or .status == "HIGH_FREQUENCY") | .ad_id), ($b[] | .ad_id) ] | unique as $ids
  | [ $ids[] as $id
      | ($root.ad_insights // [] | map(select(.ad_id == $id)) | .[0]) as $ad
      | ($f | map(select(.ad_id == $id)) | .[0]) as $fa
      | ($b | map(select(.ad_id == $id)) | .[0]) as $ba
      | { ad_id: $id,
          ad_name: ($ad.ad_name // $fa.ad_name // "(unknown)"),
          campaign_name: ($ad.campaign_name // null),
          reasons: ([ (if $fa.status == "FATIGUED" then "FATIGUED" else empty end),
                      (if $ba != null then "BLEEDER" else empty end),
                      (if ($fa.status == "HIGH_FREQUENCY") or (($ba.reasons // []) | index("HIGH_FREQUENCY")) or (($fa.frequency // 0) > $t.max_frequency) then "HIGH_FREQUENCY" else empty end) ]),
          metrics: { spend: ($ad.spend // null), ctr: ($ad.ctr // null),
                     peak_ctr: (if $fa != null then ($fa.peak_ctr|fixed(2)) else null end),
                     ctr_drop_pct: (if $fa != null then ($fa.ctr_drop_pct|round) else null end),
                     frequency: ($ad.frequency // null), cpc: ($ad.cpc // null) },
          _spend: ($ad.spend|num) } ]
  | sort_by(-._spend, .ad_name) | map(del(._spend));

# Campaign efficiency: ROAS when available, else CPA, else CTR/CPC.
def efficiency_basis:
  if ((.campaign_insights // []) | map(.roas|numornull) | map(select(. != null and . > 0)) | length) > 0 then "roas"
  elif ((.campaign_insights // []) | map(.conversions|num) | add // 0) > 0 then "cpa"
  else "ctr_cpc" end;

def efficiency:
  efficiency_basis as $basis
  | [ (.campaign_insights // [])[]
      | . + {score: (if $basis == "roas" then (.roas|num)
                     elif $basis == "cpa" then (if (.cpa|num) > 0 then (1 / (.cpa|num)) else 0 end)
                     else ((.ctr|num) / ((.cpc|num) + 0.0001)) end)} ]
  | sort_by(-.score, .campaign_name)
  | map(. + {basis: $basis});

def pacing($t):
  .account_summary as $a
  | ($a.daily_budget_target|num) as $target
  | ($a.spend_today|num) as $today
  | (if $target > 0 then (($today - $target) / $target * 100) else null end) as $dev
  | { spend_today: $a.spend_today,
      daily_budget_target: $a.daily_budget_target,
      currency: $a.currency,
      lifetime_budget_campaigns: ($a.lifetime_budget_campaigns // 0),
      deviation_pct: $dev,
      alert_pct: $t.spend_pace_alert_pct,
      status: (if $target <= 0 then (if ($a.lifetime_budget_campaigns // 0) > 0 then "N/A (lifetime budgets only)" else "NO DAILY BUDGET" end)
               elif $dev > $t.spend_pace_alert_pct then "OVERSPENDING"
               elif $dev < -$t.spend_pace_alert_pct then "UNDERSPENDING"
               else "ON PACE" end),
      today_by_campaign: (.today_campaign_spend // []) };
