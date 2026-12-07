#!/usr/bin/env bash
# Shared configuration for meta-ads-kit scripts.
#
# Bash 3.2 compatible (macOS): no associative arrays, no lowercase expansion, no mapfile.
#
# Config and state live OUTSIDE the install dir so reinstalls never wipe them
# and installs never copy secrets:
#   META_KIT_HOME       default ${XDG_CONFIG_HOME:-$HOME/.config}/meta-ads-kit  (.env, ad-config.json)
#   META_KIT_STATE_DIR  default $META_KIT_HOME/local  (outputs, proposals, audit.log, stealads)

META_KIT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
META_KIT_ROOT_DIR="$(cd "$META_KIT_LIB_DIR/../.." && pwd)"

# Marketing API version used for every Graph call (reports, proposals, pixel
# scripts). PR #8's GRAPH_API_VERSION / GRAPH_API_BASE are accepted as aliases.
META_KIT_DEFAULT_GRAPH_VERSION="v27.0"

# Currencies whose Graph budget/offset is 1 (no minor unit). Budgets for every
# other currency come back in cents and are divided by 100.
# Source: Meta "Currencies" reference (currency offsets). Checked 2026-12-07.
META_KIT_ZERO_DECIMAL_CURRENCIES="CLP COP CRC HUF ISK IDR JPY KRW PYG TWD UGX VND"

mk_known_version_sunsets() {
  # Marketing API availability, from
  # https://developers.facebook.com/docs/marketing-api/marketing-api-changelog
  # (checked 2026-12-07). TBD = no end date announced yet.
  cat <<'TABLE'
v25.0=2027-02-23
v26.0=TBD
v27.0=TBD
TABLE
}

mk_home_dir() {
  printf '%s\n' "${META_KIT_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/meta-ads-kit}"
}

mk_state_dir() {
  printf '%s\n' "${META_KIT_STATE_DIR:-$(mk_home_dir)/local}"
}

mk_require_jq() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "ERROR: jq is required. Install jq (brew install jq / apt-get install jq) and retry." >&2
    return 1
  fi
}

# Resolution order: $META_KIT_ENV_FILE, $META_KIT_HOME/.env, <repo>/.env
mk_env_file_path() {
  local home
  home="$(mk_home_dir)"
  if [[ -n "${META_KIT_ENV_FILE:-}" ]]; then
    printf '%s\n' "$META_KIT_ENV_FILE"
  elif [[ -f "$home/.env" ]]; then
    printf '%s\n' "$home/.env"
  elif [[ -f "$META_KIT_ROOT_DIR/.env" ]]; then
    printf '%s\n' "$META_KIT_ROOT_DIR/.env"
  fi
}

mk_load_env() {
  local env_file
  env_file="$(mk_env_file_path)"
  META_KIT_ENV_FILE_USED=""

  if [[ -n "$env_file" && -f "$env_file" ]]; then
    # shellcheck disable=SC2034  # read by mk_meta_cli_doctor
    META_KIT_ENV_FILE_USED="$env_file"
    # Load .env WITHOUT clobbering variables already set in the environment, so a
    # command-line prefix wins over the file (`META_KIT_MODE=mock ./run.sh ...`).
    local _line _key _val _q
    while IFS= read -r _line || [[ -n "$_line" ]]; do
      _line="${_line%%$'\r'}"
      _line="${_line#"${_line%%[![:space:]]*}"}"   # ltrim
      [[ -z "$_line" || "$_line" == \#* ]] && continue
      _line="${_line#export }"
      [[ "$_line" != *=* ]] && continue
      _key="${_line%%=*}"
      _val="${_line#*=}"
      _key="${_key//[[:space:]]/}"
      if [[ ! "$_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        echo "WARN: ignoring invalid .env key '${_key}' in ${env_file}" >&2
        continue
      fi
      _q=""
      if [[ "$_val" == \"* ]]; then _q='"'; elif [[ "$_val" == \'* ]]; then _q="'"; fi
      if [[ -n "$_q" ]]; then
        # Quoted value: keep everything up to the matching closing quote.
        _val="${_val:1}"
        _val="${_val%%${_q}*}"
      else
        # Unquoted value: strip a trailing ` # comment` and trailing spaces.
        _val="${_val%%[[:space:]]#*}"
        _val="${_val%"${_val##*[![:space:]]}"}"
      fi
      if [[ -z "${!_key+x}" ]]; then
        export "$_key=$_val"
      fi
    done < "$env_file"
  fi

  # Official Ads CLI names are ACCESS_TOKEN, AD_ACCOUNT_ID and BUSINESS_ID.
  # META_* names are kit aliases. META_TOKEN (pixel scripts) aliases ACCESS_TOKEN.
  if [[ -z "${ACCESS_TOKEN:-}" && -n "${META_SYSTEM_USER_ACCESS_TOKEN:-}" ]]; then
    export ACCESS_TOKEN="$META_SYSTEM_USER_ACCESS_TOKEN"
  fi
  if [[ -z "${ACCESS_TOKEN:-}" && -n "${META_TOKEN:-}" ]]; then
    export ACCESS_TOKEN="$META_TOKEN"
  fi
  if [[ -z "${AD_ACCOUNT_ID:-}" && -n "${META_AD_ACCOUNT:-}" ]]; then
    AD_ACCOUNT_ID="$(mk_normalize_account "$META_AD_ACCOUNT")"
    export AD_ACCOUNT_ID
  fi
  if [[ -z "${BUSINESS_ID:-}" && -n "${META_BUSINESS_ID:-}" ]]; then
    export BUSINESS_ID="$META_BUSINESS_ID"
  fi

  META_GRAPH_API_VERSION="${META_GRAPH_API_VERSION:-${GRAPH_API_VERSION:-$META_KIT_DEFAULT_GRAPH_VERSION}}"
  META_GRAPH_API_BASE="${META_GRAPH_API_BASE:-${GRAPH_API_BASE:-https://graph.facebook.com}}"
  META_GRAPH_API_BASE="${META_GRAPH_API_BASE%/}"
  export META_GRAPH_API_VERSION META_GRAPH_API_BASE
}

mk_normalize_account() {
  local account="${1:-}"
  if [[ -n "$account" && "$account" != act_* ]]; then
    account="act_${account}"
  fi
  printf '%s\n' "$account"
}

mk_account() {
  mk_normalize_account "${AD_ACCOUNT_ID:-${META_AD_ACCOUNT:-}}"
}

# ad-config.json resolution: --config / $META_KIT_CONFIG, $META_KIT_HOME/ad-config.json,
# <repo>/ad-config.json, then the shipped example (defaults).
mk_config_path() {
  local home
  home="$(mk_home_dir)"
  if [[ -n "${META_KIT_CONFIG:-}" ]]; then
    printf '%s\n' "$META_KIT_CONFIG"
  elif [[ -f "$home/ad-config.json" ]]; then
    printf '%s\n' "$home/ad-config.json"
  elif [[ -f "$META_KIT_ROOT_DIR/ad-config.json" ]]; then
    printf '%s\n' "$META_KIT_ROOT_DIR/ad-config.json"
  else
    printf '%s\n' "$META_KIT_ROOT_DIR/ad-config.example.json"
  fi
}

mk_config_get() {
  local jq_expr="$1"
  local default_value="$2"
  local cfg value=""
  cfg="$(mk_config_path)"
  if [[ -f "$cfg" ]] && command -v jq >/dev/null 2>&1; then
    value="$(jq -r "($jq_expr) // empty" "$cfg" 2>/dev/null | head -n 1 || true)"
  fi
  if [[ -z "$value" || "$value" == "null" ]]; then
    printf '%s\n' "$default_value"
  else
    printf '%s\n' "$value"
  fi
}

# All report thresholds as one JSON object. alerts.* wins, benchmarks.* is the
# fallback, then built-in defaults.
mk_thresholds_json() {
  local cfg
  cfg="$(mk_config_path)"
  [[ -f "$cfg" ]] || cfg="/dev/null"
  jq -n --slurpfile c "$cfg" '
    ($c[0] // {}) as $c
    | ($c.alerts // {}) as $a
    | ($c.benchmarks // {}) as $b
    | def n(x; d): (x // d) | tonumber;
    {
      bleeder_ctr:        n($a.bleeder_ctr_threshold; ($b.min_ctr // 1.0)),
      bleeder_frequency:  n($a.bleeder_frequency_threshold; ($b.max_frequency // 3.5)),
      bleeder_spend:      n($a.bleeder_spend_threshold; 10),
      winner_min_ctr:     n($b.winner_min_ctr; ($b.min_ctr // 1.0)),
      winner_min_spend:   n($b.winner_min_spend; ($a.bleeder_spend_threshold // 10)),
      max_frequency:      n($b.max_frequency; ($a.bleeder_frequency_threshold // 3.5)),
      fatigue_ctr_drop_pct: n($a.fatigue_ctr_drop_pct; 20),
      fatigue_cpc_rise_pct: n($a.fatigue_cpc_rise_pct; 15),
      spend_pace_alert_pct: n($a.spend_pace_alert_pct; 15),
      max_budget_change_pct: n($a.max_budget_change_pct; 50),
      max_daily_budget:   ($a.max_daily_budget // null | if . == null then null else tonumber end),
      target_cpa:         ($b.target_cpa // null | if . == null then null else tonumber end),
      target_roas:        ($b.target_roas // null | if . == null then null else tonumber end),
      max_cpc:            ($b.max_cpc // null | if . == null then null else tonumber end),
      conversion_event:   ($b.conversion_event // "offsite_conversion.fb_pixel_purchase")
    }' 2>/dev/null || cat <<'JSON'
{"bleeder_ctr":1,"bleeder_frequency":3.5,"bleeder_spend":10,"winner_min_ctr":1,"winner_min_spend":10,"max_frequency":3.5,"fatigue_ctr_drop_pct":20,"fatigue_cpc_rise_pct":15,"spend_pace_alert_pct":15,"max_budget_change_pct":50,"max_daily_budget":null,"target_cpa":null,"target_roas":null,"max_cpc":null,"conversion_event":"offsite_conversion.fb_pixel_purchase"}
JSON
}

mk_mode() {
  printf '%s\n' "${META_KIT_MODE:-mock}"
}

mk_validate_mode() {
  case "$(mk_mode)" in
    mock|read-only|live-approved) return 0 ;;
    *)
      echo "ERROR: unknown META_KIT_MODE '$(mk_mode)'. Use mock, read-only or live-approved." >&2
      return 1
      ;;
  esac
}

# META_KIT_OUTPUT controls only the kit's own rendering: text (default) | json.
mk_output_format() {
  local v="${META_KIT_OUTPUT:-text}"
  case "$v" in
    json) printf 'json\n' ;;
    *) printf 'text\n' ;;
  esac
}

mk_default_preset() {
  local cfg_default
  cfg_default="$(mk_config_get '.reporting.default_preset' 'last_7d')"
  printf '%s\n' "${META_KIT_DEFAULT_PRESET:-$cfg_default}"
}

mk_valid_preset() {
  case "$1" in
    today|yesterday|last_3d|last_7d|last_14d|last_30d|last_90d|this_month|last_month) return 0 ;;
    *) return 1 ;;
  esac
}

mk_is_zero_decimal_currency() {
  local cur="$1" c
  for c in $META_KIT_ZERO_DECIMAL_CURRENCIES; do
    [[ "$c" == "$cur" ]] && return 0
  done
  return 1
}

# Factor between Graph budget units and display units for a currency.
mk_currency_factor() {
  if mk_is_zero_decimal_currency "${1:-USD}"; then echo 1; else echo 100; fi
}

mk_zero_decimal_json() {
  local c out="["
  for c in $META_KIT_ZERO_DECIMAL_CURRENCIES; do out="${out}\"${c}\","; done
  printf '%s]\n' "${out%,}"
}

# ---- Time (META_KIT_NOW makes every timestamp deterministic) ----

mk_now_iso() {
  if [[ -n "${META_KIT_NOW:-}" ]]; then
    printf '%s\n' "$META_KIT_NOW"
  else
    jq -nr 'now | floor | todate'
  fi
}

mk_iso_to_epoch() {
  jq -nr --arg t "$1" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601'
}

mk_epoch_to_iso() {
  jq -nr --argjson e "$1" '$e | todate'
}

mk_now_epoch() {
  mk_iso_to_epoch "$(mk_now_iso)"
}

mk_now_compact() {
  jq -nr --arg t "$(mk_now_iso)" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 | strftime("%Y%m%dT%H%M%SZ")'
}

mk_today() {
  jq -nr --arg t "$(mk_now_iso)" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 | strftime("%Y-%m-%d")'
}

# ---- Hashing (sha256sum on Linux, shasum on macOS) ----

mk_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  else
    shasum -a 256 | cut -d' ' -f1
  fi
}

mk_redact() {
  sed -E 's/access_token=[^&" ]*/access_token=REDACTED/g; s/(Bearer )[A-Za-z0-9._-]+/\1REDACTED/g'
}

mk_kit_version() {
  if [[ -f "$META_KIT_ROOT_DIR/VERSION" ]]; then
    tr -d '[:space:]' < "$META_KIT_ROOT_DIR/VERSION"
  else
    echo "unknown"
  fi
}
