#!/usr/bin/env bash
# Data acquisition (mock fixtures or Graph reads), snapshots, the official Ads
# CLI wrapper (mutation executor) and `doctor`.

# Snapshots: mock -> $STATE/outputs/mock/, live -> $STATE/outputs/live/
# Name: <UTC ts>-<pid>-<label>.json. Snapshots hold report data, never tokens.
mk_snapshot_json() {
  local label="$1" json_payload="$2" kind output_dir ts out_file
  if [[ "$(mk_mode)" == "mock" ]]; then kind="mock"; else kind="live"; fi
  output_dir="$(mk_state_dir)/outputs/${kind}"
  mkdir -p "$output_dir"
  ts="$(mk_now_compact)"
  out_file="${output_dir}/${ts}-$$-${label}.json"
  printf '%s\n' "$json_payload" > "$out_file"
  printf '%s\n' "$out_file"
}

# mk_get_insights PRESET -> internal schema JSON on stdout.
# Memoized per process (in MK_CACHE_DIR) so daily-check fetches once.
mk_get_insights() {
  local preset="$1"
  local cache_file json
  mk_graph_init_cache
  cache_file="${MK_CACHE_DIR}/insights-${preset}.json"
  if [[ -s "$cache_file" ]]; then
    cat "$cache_file"
    return 0
  fi

  if [[ "$(mk_mode)" == "mock" ]]; then
    local fixture="$META_KIT_ROOT_DIR/scripts/fixtures/insights.${preset}.json"
    local note="null"
    if [[ ! -f "$fixture" ]]; then
      fixture="$META_KIT_ROOT_DIR/scripts/fixtures/insights.last_7d.json"
      if [[ "$preset" != "last_7d" ]]; then note='"(mock: last_7d data)"'; fi
    fi
    json="$(jq --arg p "$preset" --argjson note "$note" '.preset = $p | .mock_note = $note' "$fixture")" || return 1
  else
    local account raw conv_event
    account="$(mk_account)"
    if [[ -z "$account" ]]; then
      echo "ERROR: AD_ACCOUNT_ID is required outside mock mode." >&2
      return 1
    fi
    raw="$(mk_fetch_bundle "$preset")" || return 3
    conv_event="$(mk_thresholds_json | jq -r '.conversion_event')"
    json="$(printf '%s' "$raw" | mk_assemble_insights "$preset" "$conv_event")" || return 1
  fi

  mk_snapshot_json "insights-${preset}" "$json" >/dev/null
  printf '%s\n' "$json" > "$cache_file"
  printf '%s\n' "$json"
}

# Official Ads CLI. Prefer an installed `meta`; fall back to uvx.
# META_BASE_CMD is read by mk_apply (safety.sh).
# shellcheck disable=SC2034
mk_meta_base_cmd() {
  if command -v meta >/dev/null 2>&1; then
    META_BASE_CMD=(meta)
  elif command -v uvx >/dev/null 2>&1; then
    META_BASE_CMD=(uvx --python 3.12 --from "meta-ads==${META_ADS_CLI_VERSION:-1.3.1}" meta)
  else
    echo "ERROR: Meta Ads CLI not installed and uvx is unavailable. Install with: pip install meta-ads" >&2
    return 1
  fi
}

mk_tool_line() {
  if command -v "$1" >/dev/null 2>&1; then echo "$1=found"; else echo "$1=missing"; fi
}

mk_version_sunset_line() {
  local version="$1" sunset now_epoch sunset_epoch days
  sunset="$(mk_known_version_sunsets | awk -F= -v v="$version" '$1 == v {print $2}')"
  if [[ -z "$sunset" ]]; then
    echo "WARN: ${version} is not in the known-available Marketing API versions (v25.0-v27.0, checked 2026-12-07). It may be expired." >&2
    echo "graph_version_status=unknown"
    return 0
  fi
  if [[ "$sunset" == "TBD" ]]; then
    echo "graph_version_status=available (no sunset announced)"
    return 0
  fi
  now_epoch="$(mk_now_epoch)"
  sunset_epoch="$(mk_iso_to_epoch "${sunset}T00:00:00Z")"
  days=$(( (sunset_epoch - now_epoch) / 86400 ))
  if [[ "$days" -lt 0 ]]; then
    echo "WARN: ${version} expired on ${sunset}. Set META_GRAPH_API_VERSION=${META_KIT_DEFAULT_GRAPH_VERSION}." >&2
    echo "graph_version_status=expired ${sunset}"
  elif [[ "$days" -le 60 ]]; then
    echo "WARN: ${version} sunsets on ${sunset} (${days} days). Plan the move to ${META_KIT_DEFAULT_GRAPH_VERSION}." >&2
    echo "graph_version_status=sunsets ${sunset} (${days} days)"
  else
    echo "graph_version_status=available until ${sunset}"
  fi
}

mk_meta_cli_doctor() {
  local online="$1"
  local mode account status=0
  mode="$(mk_mode)"
  account="$(mk_account)"

  echo "meta-ads-kit doctor"
  echo "kit_version=$(mk_kit_version)"
  echo "kit_root=$META_KIT_ROOT_DIR"
  echo "mode=$mode output=$(mk_output_format)"
  echo "config_home=$(mk_home_dir)"
  echo "env_file=${META_KIT_ENV_FILE_USED:-none}"
  echo "ad_config=$(mk_config_path)"
  echo "state_dir=$(mk_state_dir)"
  echo "graph_api=${META_GRAPH_API_BASE}/${META_GRAPH_API_VERSION}"
  mk_version_sunset_line "$META_GRAPH_API_VERSION"
  mk_tool_line jq
  mk_tool_line curl
  mk_tool_line python3
  mk_tool_line uvx
  if command -v meta >/dev/null 2>&1; then
    echo "meta=found ($(meta --version 2>/dev/null | head -n 1 || echo 'version unknown'))"
  else
    echo "meta=missing (needed only for apply; pip install meta-ads, or uvx is used)"
  fi
  if [[ -n "$account" ]]; then
    echo "ad_account_id=$account"
  else
    echo "ad_account_id=missing"
  fi
  if [[ -n "${ACCESS_TOKEN:-}" ]]; then
    echo "access_token=present (len ${#ACCESS_TOKEN})"
  else
    echo "access_token=missing"
  fi

  if [[ "$mode" != "mock" ]]; then
    if [[ -z "${ACCESS_TOKEN:-}" || -z "$account" ]]; then
      echo "doctor_status=fail (mode $mode needs ACCESS_TOKEN and AD_ACCOUNT_ID)"
      return 1
    fi
  fi

  if [[ "$online" == "true" ]]; then
    if [[ "$mode" == "mock" ]]; then
      echo "online_check=skipped (mock mode)"
    else
      local me acct
      me="$(mk_graph_request GET me "fields=id,name")" || { echo "online_check=fail"; return 3; }
      acct="$(mk_graph_request GET "$account" "fields=name,currency")" || { echo "online_check=fail"; return 3; }
      echo "online_user=$(jq -r '.name // .id' <<<"$me")"
      echo "online_account=$(jq -r '"\(.name // "?") (\(.currency // "?"))"' <<<"$acct")"
      echo "online_check=ok"
    fi
  fi

  if [[ "$mode" == "mock" ]]; then
    echo "doctor_status=ok (mock mode: fixtures only, no network)"
  else
    echo "doctor_status=ok"
  fi
  return "$status"
}
