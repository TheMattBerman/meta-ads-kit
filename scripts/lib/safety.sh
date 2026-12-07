#!/usr/bin/env bash
# The one gated mutation path: propose -> user's explicit yes -> apply.
#
#   propose <action> ...   writes $STATE/proposals/<ts>-<action>.json. No writes
#                          to Meta in any mode. In read-only/live-approved it
#                          reads the target's current state and runs Meta's
#                          server-side validate_only check (spends nothing,
#                          changes nothing).
#   apply --proposal F --confirm HASH
#                          executes only in live-approved mode, with
#                          META_KIT_APPROVAL_ID, a matching unexpired plan_hash,
#                          the same account, and no drift since the proposal.
#
# Supported actions: pause, resume, set-daily-budget, create-ad, swap-creative.
# Deletes are unsupported. Creates are PAUSED-only.

MK_PROPOSAL_SCHEMA="meta-ads-kit/proposal@1"
MK_PROPOSAL_TTL_SECONDS=1800

mk_is_mutation_action() {
  case "$1" in
    pause|resume|set-daily-budget|create-ad|swap-creative) return 0 ;;
    *) return 1 ;;
  esac
}

mk_proposals_dir() {
  printf '%s\n' "$(mk_state_dir)/proposals"
}

mk_audit_log_path() {
  printf '%s\n' "$(mk_state_dir)/audit.log"
}

# Canonical hash over account, action, target (type, id, current), change,
# commands, image digest (create-ad) and expiry. First 12 hex chars.
mk_plan_hash() {
  jq -cS '{account_id, action, target: {type: .target.type, id: .target.id, current: .target.current}, change, payload_sha256: (.payload_sha256 // null), commands, expires_at}' "$1" | tr -d '\n' | mk_sha256 | cut -c1-12
}

mk_object_fields() {
  case "$1" in
    ad) echo "id,name,status,effective_status,creative" ;;
    adset|campaign) echo "id,name,status,effective_status,daily_budget,lifetime_budget" ;;
  esac
}

# mk_read_object TYPE ID -> normalized {id,name,status,daily_budget,lifetime_budget,creative_id,currency}
mk_read_object() {
  local type="$1" id="$2" raw currency
  if [[ "$(mk_mode)" == "mock" ]]; then
    local fixture
    case "$type" in
      ad) fixture="ads.list.json" ;;
      adset) fixture="adsets.list.json" ;;
      campaign) fixture="campaigns.list.json" ;;
    esac
    raw="$(jq --arg id "$id" '.data | map(select(.id == $id)) | .[0] // empty' "$META_KIT_ROOT_DIR/scripts/fixtures/$fixture")"
    if [[ -z "$raw" ]]; then
      echo "ERROR: $type $id not found in mock fixtures." >&2
      return 1
    fi
    currency="$(jq -r '.account_summary.currency' "$META_KIT_ROOT_DIR/scripts/fixtures/insights.last_7d.json")"
  else
    raw="$(mk_graph_request GET "$id" "fields=$(mk_object_fields "$type")")" || return 3
    currency="$(mk_graph_request GET "$(mk_account)" "fields=currency" | jq -r '.currency // "USD"')" || return 3
  fi
  jq --arg cur "$currency" --argjson factor "$(mk_currency_factor "$currency")" '
    def budget: if . == null or . == "" or ((tonumber? // 0) == 0) then null
                else (tonumber / $factor) as $v | if $factor == 1 then ($v|floor|tostring)
                else (($v * 100 | round) as $c | "\($c / 100 | floor).\(($c % 100) | tostring | ("00"[0:(2 - length)]) + .)") end end;
    { id: .id, name: (.name // null), status: (.status // null),
      effective_status: (.effective_status // null),
      daily_budget: (.daily_budget | budget), lifetime_budget: (.lifetime_budget | budget),
      creative_id: (.creative.id // null), currency: $cur }' <<<"$raw"
}

# The comparable subset of an object's state, per action.
mk_current_for_action() {
  local action="$1" obj="$2"
  case "$action" in
    pause|resume) jq -c '{status}' <<<"$obj" ;;
    set-daily-budget) jq -c '{status, daily_budget}' <<<"$obj" ;;
    swap-creative) jq -c '{status, creative_id}' <<<"$obj" ;;
    *) echo '{}' ;;
  esac
}

mk_image_kind() {
  local magic
  magic="$(od -An -N8 -tx1 "$1" 2>/dev/null | tr -d ' \n')"
  case "$magic" in
    89504e470d0a1a0a) echo "png" ;;
    ffd8ff*) echo "jpg" ;;
    *) echo "unknown" ;;
  esac
}

MK_VALID_CTAS="APPLY_NOW BOOK_TRAVEL BUY_NOW CONTACT_US DOWNLOAD GET_OFFER GET_QUOTE LEARN_MORE NO_BUTTON OPEN_LINK SHOP_NOW SIGN_UP SUBSCRIBE WATCH_MORE"

# Validates a create-ad payload. Prints the normalized payload JSON (with an
# absolute image path) or errors to stderr and returns 1.
mk_validate_create_ad_payload() {
  local payload="$1" errors=0 dir img kind cta c ok
  if [[ ! -f "$payload" ]]; then
    echo "ERROR: payload file not found: $payload" >&2
    return 1
  fi
  if ! jq -e 'type == "object"' "$payload" >/dev/null 2>&1; then
    echo "ERROR: payload is not a JSON object: $payload" >&2
    return 1
  fi
  local status
  status="$(jq -r '.status // "PAUSED"' "$payload")"
  if [[ "$status" != "PAUSED" ]]; then
    echo "ERROR: create-ad status must be PAUSED (got '$status'). Activation is a separate, explicitly approved resume." >&2
    errors=$((errors + 1))
  fi
  local field
  for field in .name .adset_id .creative.name .creative.page_id .creative.image .creative.body; do
    if [[ -z "$(jq -r "$field // empty" "$payload")" ]]; then
      echo "ERROR: payload is missing $field" >&2
      errors=$((errors + 1))
    fi
  done
  local adset page
  adset="$(jq -r '.adset_id // "" | tostring' "$payload")"
  page="$(jq -r '.creative.page_id // "" | tostring' "$payload")"
  [[ -n "$adset" && ! "$adset" =~ ^[0-9]+$ ]] && { echo "ERROR: adset_id must be numeric (got '$adset')" >&2; errors=$((errors + 1)); }
  [[ -n "$page" && ! "$page" =~ ^[0-9]+$ ]] && { echo "ERROR: creative.page_id must be numeric (got '$page')" >&2; errors=$((errors + 1)); }

  dir="$(cd "$(dirname "$payload")" && pwd)"
  img="$(jq -r '.creative.image // empty' "$payload")"
  if [[ -n "$img" ]]; then
    [[ "$img" != /* ]] && img="$dir/${img#./}"
    if [[ ! -f "$img" ]]; then
      echo "ERROR: image not found: $img" >&2
      errors=$((errors + 1))
    else
      kind="$(mk_image_kind "$img")"
      if [[ "$kind" == "unknown" ]]; then
        echo "ERROR: image must be JPG or PNG: $img" >&2
        errors=$((errors + 1))
      fi
    fi
  fi

  cta="$(jq -r '.creative.cta // empty' "$payload")"
  if [[ -n "$cta" ]]; then
    ok=false
    for c in $MK_VALID_CTAS; do [[ "$c" == "$cta" ]] && ok=true; done
    if [[ "$ok" != true ]]; then
      echo "ERROR: creative.cta '$cta' is not a valid CTA ($MK_VALID_CTAS)" >&2
      errors=$((errors + 1))
    fi
    if [[ -z "$(jq -r '.creative.link_url // empty' "$payload")" ]]; then
      echo "ERROR: creative.link_url is required when a CTA is set" >&2
      errors=$((errors + 1))
    fi
  fi
  local hl
  hl="$(jq -r '.creative.headline // "" | length' "$payload")"
  if [[ "$hl" -gt 40 ]]; then
    echo "WARN: headline is $hl chars; it truncates on mobile above ~40." >&2
  fi

  [[ "$errors" -gt 0 ]] && return 1
  jq --arg img "$img" '.creative.image = $img | .status = "PAUSED"' "$payload"
}

mk_ads_manager_link() {
  local type="$1" account num
  account="$(mk_account)"
  num="${account#act_}"
  case "$type" in
    campaign) echo "https://adsmanager.facebook.com/adsmanager/manage/campaigns?act=${num}" ;;
    adset) echo "https://adsmanager.facebook.com/adsmanager/manage/adsets?act=${num}" ;;
    *) echo "https://adsmanager.facebook.com/adsmanager/manage/ads?act=${num}" ;;
  esac
}

# mk_validate_only TYPE ID key=value... -> {"ran":true,"ok":bool,"error":...}
mk_validate_only() {
  local id="$2"
  shift 2
  if [[ "$(mk_mode)" == "mock" ]]; then
    echo '{"ran":false,"ok":null,"reason":"mock mode (no network)"}'
    return 0
  fi
  local err out
  err="$(mktemp "${MK_CACHE_DIR:-${TMPDIR:-/tmp}}/validate.XXXXXX")"
  if out="$(mk_graph_request POST "$id" "$@" 'execution_options=["validate_only"]' 2>"$err")"; then
    jq -c '{ran: true, ok: true, response: .}' <<<"$out"
  else
    jq -nc --arg e "$(grep -m1 '^ERROR' "$err" | mk_redact)" '{ran: true, ok: false, error: $e}'
  fi
  rm -f "$err"
}

mk_propose() {
  local action="${1:-}"
  shift || true
  local ad_id="" adset_id="" campaign_id="" budget="" payload="" creative_id="" allow_large=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ad-id) ad_id="$2"; shift 2 ;;
      --adset-id) adset_id="$2"; shift 2 ;;
      --campaign-id) campaign_id="$2"; shift 2 ;;
      --daily-budget) budget="$2"; shift 2 ;;
      --payload) payload="$2"; shift 2 ;;
      --creative-id) creative_id="$2"; shift 2 ;;
      --allow-large-change) allow_large=true; shift ;;
      *) echo "ERROR: unknown propose option: $1" >&2; return 1 ;;
    esac
  done

  case "$action" in
    delete|delete-*) echo "ERROR: deletes are not supported. Pause instead." >&2; return 1 ;;
  esac
  if ! mk_is_mutation_action "$action"; then
    echo "ERROR: unknown action '$action'. Use: pause | resume | set-daily-budget | create-ad | swap-creative" >&2
    return 1
  fi

  local account mode
  account="$(mk_account)"
  mode="$(mk_mode)"
  if [[ -z "$account" ]]; then
    if [[ "$mode" == "mock" ]]; then
      account="$(jq -r '.account_summary.account_id' "$META_KIT_ROOT_DIR/scripts/fixtures/insights.last_7d.json")"
    else
      echo "ERROR: AD_ACCOUNT_ID is required." >&2
      return 1
    fi
  fi

  local type="" id=""
  if [[ -n "$ad_id" ]]; then type="ad"; id="$ad_id"; fi
  if [[ -n "$adset_id" ]]; then type="adset"; id="$adset_id"; fi
  if [[ -n "$campaign_id" ]]; then type="campaign"; id="$campaign_id"; fi

  local created_at created_epoch expires_at
  created_at="$(mk_now_iso)"
  created_epoch="$(mk_iso_to_epoch "$created_at")"
  expires_at="$(mk_epoch_to_iso $((created_epoch + MK_PROPOSAL_TTL_SECONDS)))"

  local target change spend_impact commands validate notes='[]' payload_sha="null" obj current
  local v27_note="Marketing API v27 turns on product showcase and device expansion (Sales ad sets) by default for API-created ads; review both in Ads Manager before activating."

  case "$action" in
    pause|resume|set-daily-budget|swap-creative)
      if [[ -z "$type" ]]; then
        echo "ERROR: $action needs --ad-id, --adset-id or --campaign-id." >&2
        return 1
      fi
      if [[ ! "$id" =~ ^[0-9]+$ ]]; then
        echo "ERROR: object id must be numeric (got '$id')." >&2
        return 1
      fi
      obj="$(mk_read_object "$type" "$id")" || return $?
      current="$(mk_current_for_action "$action" "$obj")"
      target="$(jq -c --arg type "$type" --argjson cur "$current" '{type: $type, id: .id, name: .name, current: $cur}' <<<"$obj")"
      ;;
  esac

  case "$action" in
    pause)
      change='{"status":"PAUSED"}'
      spend_impact="stops delivery"
      commands="$(jq -nc --arg t "$type" --arg id "$id" '[["meta","--output","json","--no-input","ads",$t,"update",$id,"--status","PAUSED"]]')"
      validate="$(mk_validate_only "$type" "$id" "status=$(jq -r .status <<<"$change")")"
      ;;
    resume)
      change='{"status":"ACTIVE"}'
      spend_impact="starts delivery (spends money)"
      commands="$(jq -nc --arg t "$type" --arg id "$id" '[["meta","--output","json","--no-input","ads",$t,"update",$id,"--status","ACTIVE"]]')"
      validate="$(mk_validate_only "$type" "$id" "status=$(jq -r .status <<<"$change")")"
      ;;
    swap-creative)
      if [[ "$type" != "ad" || ! "$creative_id" =~ ^[0-9]+$ ]]; then
        echo "ERROR: swap-creative needs --ad-id and a numeric --creative-id." >&2
        return 1
      fi
      change="$(jq -nc --arg c "$creative_id" '{creative_id: $c}')"
      spend_impact="sends the ad back to review; may reset learning; delivery continues on the new creative once approved"
      commands="$(jq -nc --arg id "$id" --arg c "$creative_id" '[["meta","--output","json","--no-input","ads","ad","update",$id,"--creative-id",$c]]')"
      validate="$(mk_validate_only ad "$id" "creative={\"creative_id\":\"$creative_id\"}")"
      ;;
    set-daily-budget)
      if [[ "$type" == "ad" ]]; then
        echo "ERROR: budgets live on campaigns (CBO) or ad sets (ABO), not ads." >&2
        return 1
      fi
      if [[ ! "$budget" =~ ^[0-9]+(\.[0-9]{1,2})?$ ]]; then
        echo "ERROR: --daily-budget must be a positive amount in account currency, e.g. 120 or 120.50" >&2
        return 1
      fi
      local old currency factor minor pct thresholds max_pct max_daily large=false
      old="$(jq -r '.daily_budget // empty' <<<"$obj")"
      currency="$(jq -r '.currency' <<<"$obj")"
      if [[ -z "$old" ]]; then
        echo "ERROR: $type $id has no daily budget (lifetime budget or budget on the other level). Not supported." >&2
        return 1
      fi
      factor="$(mk_currency_factor "$currency")"
      if [[ "$factor" == "1" && "$budget" == *.* ]]; then
        echo "ERROR: $currency has no minor unit; use a whole amount." >&2
        return 1
      fi
      minor="$(awk -v b="$budget" -v f="$factor" 'BEGIN { printf "%d", (b * f) + 0.5 }')"
      pct="$(awk -v o="$old" -v n="$budget" 'BEGIN { if (o > 0) printf "%+.0f", (n - o) / o * 100; else print "+inf" }')"
      thresholds="$(mk_thresholds_json)"
      max_pct="$(jq -r '.max_budget_change_pct' <<<"$thresholds")"
      max_daily="$(jq -r '.max_daily_budget // empty' <<<"$thresholds")"
      if awk -v o="$old" -v n="$budget" -v m="$max_pct" 'BEGIN { d = (n - o) / o * 100; if (d < 0) d = -d; exit !(d > m) }'; then
        large=true
        notes="$(jq -c --arg n "Change of ${pct}% exceeds the ±${max_pct}% guard (alerts.max_budget_change_pct)." '. + [$n]' <<<"$notes")"
      fi
      if [[ -n "$max_daily" ]] && awk -v n="$budget" -v m="$max_daily" 'BEGIN { exit !(n > m) }'; then
        large=true
        notes="$(jq -c --arg n "New budget is above alerts.max_daily_budget (${max_daily})." '. + [$n]' <<<"$notes")"
      fi
      if [[ "$large" == true && "$allow_large" != true ]]; then
        jq -r '.[]' <<<"$notes" >&2
        echo "ERROR: large budget change. Re-run with --allow-large-change after the user explicitly confirms this size of change." >&2
        return 4
      fi
      local new_fmt
      new_fmt="$(awk -v b="$budget" -v f="$factor" 'BEGIN { if (f == 1) printf "%d", b; else printf "%.2f", b }')"
      change="$(jq -nc --arg b "$new_fmt" '{daily_budget: $b}')"
      spend_impact="budget ${old} -> ${new_fmt} ${currency}/day (${pct}%)"
      if [[ "$large" == true ]]; then
        spend_impact="${spend_impact}; LARGE CHANGE: user must explicitly confirm this amount"
      fi
      commands="$(jq -nc --arg t "$type" --arg id "$id" --arg m "$minor" '[["meta","--output","json","--no-input","ads",$t,"update",$id,"--daily-budget",$m]]')"
      validate="$(mk_validate_only "$type" "$id" "daily_budget=$minor")"
      ;;
    create-ad)
      if [[ -z "$payload" ]]; then
        echo "ERROR: create-ad needs --payload <file.json>." >&2
        return 1
      fi
      local norm img
      norm="$(mk_validate_create_ad_payload "$payload")" || return 1
      img="$(jq -r '.creative.image' <<<"$norm")"
      payload_sha="\"$(mk_sha256 < "$img")\""
      target="$(jq -c '{type: "adset", id: (.adset_id|tostring), name: null, current: {}}' <<<"$norm")"
      change="$(jq -c '{create: "ad", status: "PAUSED", name: .name, creative: .creative}' <<<"$norm")"
      spend_impact="none while PAUSED (creates a PAUSED ad; activating it later is a separate approved resume). ${v27_note}"
      notes="$(jq -c --arg n "$v27_note" '. + [$n]' <<<"$notes")"
      commands="$(jq -c '
        [ ( ["meta","--output","json","--no-input","ads","creative","create",
             "--name", .creative.name, "--image", .creative.image,
             "--page-id", (.creative.page_id|tostring), "--body", .creative.body,
             "--status", "PAUSED"]
            + (if .creative.headline then ["--title", .creative.headline] else [] end)
            + (if .creative.link_url then ["--link-url", .creative.link_url] else [] end)
            + (if .creative.cta then ["--call-to-action", .creative.cta] else [] end) ),
          ["meta","--output","json","--no-input","ads","ad","create",
           "--adset-id", (.adset_id|tostring), "--name", .name,
           "--creative-id", "{creative_id}", "--status", "PAUSED"] ]' <<<"$norm")"
      validate='{"ran":false,"ok":null,"reason":"validated locally; the creative is created during apply, so Meta validate_only cannot run before it exists"}'
      ;;
  esac

  if [[ "$(jq -r '.ran' <<<"$validate")" == "true" && "$(jq -r '.ok' <<<"$validate")" != "true" ]]; then
    echo "WARN: Meta validate_only rejected this change: $(jq -r '.error' <<<"$validate")" >&2
    echo "WARN: the proposal is recorded but apply will refuse it until a new proposal validates." >&2
  fi

  local dir ts out
  dir="$(mk_proposals_dir)"
  mkdir -p "$dir"
  ts="$(mk_now_compact)"
  out="$dir/${ts}-${action}.json"
  [[ -e "$out" ]] && out="$dir/${ts}-$$-${action}.json"

  jq -n \
    --arg schema "$MK_PROPOSAL_SCHEMA" --arg created_at "$created_at" --arg expires_at "$expires_at" \
    --arg account "$account" --arg action "$action" --arg mode "$mode" \
    --argjson target "$target" --argjson change "$change" --arg spend_impact "$spend_impact" \
    --argjson commands "$commands" --argjson validate "$validate" --argjson notes "$notes" \
    --argjson payload_sha "$payload_sha" \
    '{schema: $schema, created_at: $created_at, account_id: $account, mode: $mode,
      action: $action, target: $target, change: $change, spend_impact: $spend_impact,
      commands: $commands, validate_only: $validate, notes: $notes,
      payload_sha256: $payload_sha, expires_at: $expires_at}' > "$out"

  local hash
  hash="$(mk_plan_hash "$out")"
  jq --arg h "$hash" '. + {plan_hash: $h}' "$out" > "$out.tmp" && mv "$out.tmp" "$out"

  if [[ "$(mk_output_format)" == "json" ]]; then
    jq -c --arg file "$out" '{proposal: $file, plan_hash, action, target: {type: .target.type, id: .target.id, name: .target.name}, spend_impact, expires_at}' "$out"
  else
    echo "Proposal written: $out"
    echo "Action: $action $(jq -r '"\(.target.type) \(.target.id)" + (if .target.name then " (\(.target.name))" else "" end)' "$out")"
    echo "Change: $(jq -c '.target.current' "$out") -> $(jq -c '.change' "$out")"
    echo "Spend impact: $spend_impact"
    echo "Meta validate_only: $(jq -r '.validate_only | if .ran then (if .ok then "passed" else "FAILED: \(.error)" end) else "not run (\(.reason))" end' "$out")"
    echo "plan_hash: $hash (expires $expires_at)"
    echo ""
    echo "Nothing has changed in Meta. To apply after the user's explicit yes:"
    echo "  META_KIT_MODE=live-approved META_KIT_APPROVAL_ID=<who-approved> \"$META_KIT_ROOT_DIR/run.sh\" apply --proposal \"$out\" --confirm $hash"
  fi
}

mk_audit() {
  local log
  log="$(mk_audit_log_path)"
  mkdir -p "$(dirname "$log")"
  printf '%s\n' "$1" | mk_redact >> "$log"
}

mk_apply() {
  local file="" confirm=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --proposal) file="$2"; shift 2 ;;
      --confirm) confirm="$2"; shift 2 ;;
      *) echo "ERROR: unknown apply option: $1" >&2; return 1 ;;
    esac
  done
  if [[ -z "$file" || -z "$confirm" ]]; then
    echo "ERROR: apply needs --proposal <file> --confirm <plan_hash>." >&2
    return 1
  fi
  local mode
  mode="$(mk_mode)"
  if [[ "$mode" != "live-approved" ]]; then
    echo "ERROR: apply is blocked in mode '$mode'. It runs only with META_KIT_MODE=live-approved, set after the user's explicit yes." >&2
    return 2
  fi
  if [[ -z "${META_KIT_APPROVAL_ID:-}" ]]; then
    echo "ERROR: apply requires META_KIT_APPROVAL_ID (who approved, e.g. a name or ticket)." >&2
    return 2
  fi
  if [[ ! -f "$file" ]] || ! jq -e --arg s "$MK_PROPOSAL_SCHEMA" '.schema == $s' "$file" >/dev/null 2>&1; then
    echo "ERROR: not a meta-ads-kit proposal: $file" >&2
    return 2
  fi
  local action stored recomputed
  action="$(jq -r '.action' "$file")"
  if ! mk_is_mutation_action "$action"; then
    echo "ERROR: unsupported action in proposal: $action" >&2
    return 2
  fi
  stored="$(jq -r '.plan_hash // empty' "$file")"
  recomputed="$(mk_plan_hash "$file")"
  if [[ "$stored" != "$recomputed" ]]; then
    echo "ERROR: proposal was modified after it was written (plan_hash mismatch). Create a new proposal." >&2
    return 2
  fi
  if [[ "$confirm" != "$stored" ]]; then
    echo "ERROR: --confirm does not match this proposal's plan_hash." >&2
    return 2
  fi
  if [[ -e "$file.applied" ]]; then
    echo "ERROR: this proposal was already applied ($(cat "$file.applied")). Create a new one." >&2
    return 2
  fi
  local now expires
  now="$(mk_now_epoch)"
  expires="$(mk_iso_to_epoch "$(jq -r '.expires_at' "$file")")"
  if [[ "$now" -ge "$expires" ]]; then
    echo "ERROR: proposal expired at $(jq -r '.expires_at' "$file"). Create a new proposal and confirm again." >&2
    return 2
  fi
  local account
  account="$(mk_account)"
  if [[ "$account" != "$(jq -r '.account_id' "$file")" ]]; then
    echo "ERROR: proposal is for $(jq -r '.account_id' "$file") but AD_ACCOUNT_ID is ${account:-unset}." >&2
    return 2
  fi
  if [[ "$(jq -r '.validate_only.ran' "$file")" == "true" && "$(jq -r '.validate_only.ok' "$file")" != "true" ]]; then
    echo "ERROR: Meta validate_only rejected this proposal. Fix the cause and propose again." >&2
    return 2
  fi

  # Drift check: the target must still look exactly like it did at propose time.
  local type id
  type="$(jq -r '.target.type' "$file")"
  id="$(jq -r '.target.id' "$file")"
  if [[ "$action" == "create-ad" ]]; then
    local img now_sha
    img="$(jq -r '.change.creative.image' "$file")"
    if [[ ! -f "$img" ]]; then
      echo "ERROR: image no longer exists: $img" >&2
      return 2
    fi
    now_sha="$(mk_sha256 < "$img")"
    if [[ "$now_sha" != "$(jq -r '.payload_sha256' "$file")" ]]; then
      echo "ERROR: image changed since the proposal ($img). Propose again." >&2
      return 2
    fi
  else
    local obj cur_now cur_then
    obj="$(mk_read_object "$type" "$id")" || return 3
    cur_now="$(mk_current_for_action "$action" "$obj" | jq -cS .)"
    cur_then="$(jq -cS '.target.current' "$file")"
    if [[ "$cur_now" != "$cur_then" ]]; then
      echo "ERROR: $type $id changed since the proposal (was $cur_then, now $cur_now). Aborting; propose again." >&2
      return 2
    fi
  fi

  mk_meta_base_cmd || return 1
  local n i step_json out status=0 creative_id="" results='[]'
  n="$(jq '.commands | length' "$file")"
  i=0
  while [[ "$i" -lt "$n" ]]; do
    step_json="$(jq -c --argjson i "$i" --arg cid "$creative_id" '.commands[$i] | map(if . == "{creative_id}" then $cid else . end) | .[1:]' "$file")"
    local argv=()
    while IFS= read -r line; do argv+=("$line"); done < <(jq -r '.[]' <<<"$step_json")
    out="$("${META_BASE_CMD[@]}" ${argv[@]+"${argv[@]}"} 2>&1)" || status=$?
    if [[ "$status" -ne 0 ]]; then
      echo "ERROR: step $((i + 1))/$n failed (exit $status): $(printf '%s' "$out" | mk_redact | head -n 5)" >&2
      break
    fi
    results="$(jq -c --argjson i "$i" --arg out "$out" '. + [{step: ($i + 1), id: (($out | fromjson? | .id) // null)}]' <<<"$results")"
    if [[ "$action" == "create-ad" && "$i" -eq 0 ]]; then
      creative_id="$(jq -r '.[-1].id // empty' <<<"$results")"
      if [[ -z "$creative_id" ]]; then
        echo "ERROR: creative create returned no id; stopping before ad create." >&2
        status=5
        break
      fi
    fi
    i=$((i + 1))
  done

  local result="ok"
  [[ "$status" -ne 0 ]] && result="failed"
  mk_audit "$(jq -nc --arg ts "$(mk_now_iso)" --arg hash "$stored" --arg approval "$META_KIT_APPROVAL_ID" \
    --arg action "$action" --arg type "$type" --arg id "$id" --arg account "$account" \
    --arg result "$result" --argjson exit "$status" --argjson steps "$results" --arg proposal "$file" \
    '{ts: $ts, plan_hash: $hash, approval_id: $approval, account_id: $account, action: $action,
      target: {type: $type, id: $id}, result: $result, exit: $exit, steps: $steps, proposal: $proposal}')"

  if [[ "$status" -ne 0 ]]; then
    echo "Apply FAILED. Logged to $(mk_audit_log_path)." >&2
    return "$status"
  fi
  printf '%s %s\n' "$(mk_now_iso)" "$META_KIT_APPROVAL_ID" > "$file.applied"
  echo "Applied: $action on $type $id ($(jq -r '.spend_impact' "$file"))"
  echo "Audit: $(mk_audit_log_path)"
  echo "Review in Ads Manager: $(mk_ads_manager_link "$( [[ "$action" == "create-ad" ]] && echo ad || echo "$type")")"
}
