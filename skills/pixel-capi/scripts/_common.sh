#!/usr/bin/env bash
# Shared helpers for the pixel-capi scripts. Sourced, not executed.
#
# Loads the kit's config (META_GRAPH_API_VERSION, default v27.0; META_GRAPH_API_BASE)
# and its single Graph seam, mk_graph_request: the token goes in an
# Authorization header via `curl -K -`, never in argv or URLs, and Graph error
# bodies are printed instead of being swallowed.
#
# Token: META_TOKEN if set, else ACCESS_TOKEN (META_TOKEN is an alias).

PIXEL_SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIXEL_KIT_ROOT="$(cd "$PIXEL_SCRIPTS_DIR/../../.." && pwd)"

if [[ ! -f "$PIXEL_KIT_ROOT/scripts/lib/graph.sh" ]]; then
  echo "ERROR: cannot find meta-ads-kit scripts/lib next to this skill ($PIXEL_KIT_ROOT)." >&2
  exit 1
fi
# shellcheck source=../../../scripts/lib/config.sh
source "$PIXEL_KIT_ROOT/scripts/lib/config.sh"
# shellcheck source=../../../scripts/lib/graph.sh
source "$PIXEL_KIT_ROOT/scripts/lib/graph.sh"

mk_load_env
mk_require_jq || exit 1
mk_graph_init_cache
if [[ -n "${META_TOKEN:-}" ]]; then
  export ACCESS_TOKEN="$META_TOKEN"
fi

require_token() {
  if [[ -z "${ACCESS_TOKEN:-}" ]]; then
    echo "ERROR: META_TOKEN or ACCESS_TOKEN not set" >&2
    echo "Add it to \$META_KIT_HOME/.env (see: run.sh init) or export META_TOKEN=..." >&2
    exit 1
  fi
}

# graph_get PATH [k=v ...] / graph_post PATH [k=v ...]
# Print the JSON body on success. On a Graph error print it to stderr and return 3.
graph_get() {
  local path="$1"
  shift
  mk_graph_request GET "$path" "$@"
}

graph_post() {
  local path="$1"
  shift
  mk_graph_request POST "$path" "$@"
}

sha256_str() {
  printf '%s' "$1" | mk_sha256
}

lower_trim() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# Meta normalization rules (Conversions API customer information parameters).
norm_value() {
  local key="$1" val="$2"
  case "$key" in
    ph) printf '%s' "$val" | tr -dc '0-9' ;;
    ct) lower_trim "$val" | tr -d '[:space:][:punct:]' ;;
    st|country) lower_trim "$val" | tr -d '[:space:][:punct:]' ;;
    zp) lower_trim "$val" | tr -d '[:space:]' | sed 's/-.*//' ;;
    *) lower_trim "$val" ;;
  esac
}

hash_field() {
  sha256_str "$(norm_value "$1" "$2")"
}

gen_event_id() {
  printf 'evt_%s_%s\n' "$(date +%s)" "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
}

# float compare without bc: fcmp A OP B  (OP: ge gt le lt)
fcmp() {
  awk -v a="$1" -v b="$3" -v op="$2" 'BEGIN {
    if (op == "ge") exit !(a >= b); if (op == "gt") exit !(a > b);
    if (op == "le") exit !(a <= b); if (op == "lt") exit !(a < b); exit 1 }'
}

fadd() {
  awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f\n", a + b }'
}

# Matching-field presence in AdsPixel.automatic_matching_fields. Accepts the
# documented short keys (em, ph, ...) and long names (EMAIL, PHONE, ...).
has_match_field() {
  local fields_json="$1" key="$2" long
  case "$key" in
    em) long=EMAIL ;; ph) long=PHONE ;; fn) long=FIRST_NAME ;; ln) long=LAST_NAME ;;
    ct) long=CITY ;; st) long=STATE ;; zp) long=ZIP ;; country) long=COUNTRY ;;
    external_id) long=EXTERNAL_ID ;; *) long="$key" ;;
  esac
  jq -e --arg k "$key" --arg l "$long" 'map(ascii_downcase) | (index($k) != null) or (index($l | ascii_downcase) != null)' <<<"$fields_json" >/dev/null 2>&1
}

# Dataset Quality API: real Event Match Quality per event.
# Prints "<event>\t<score>" lines, or returns 1 if unavailable.
dataset_quality_scores() {
  local pixel_id="$1" body
  body="$(graph_get dataset_quality "dataset_id=${pixel_id}" "fields=web{event_name,event_match_quality}")" || return 1
  jq -r '(.web // .data // [])[] | select(.event_match_quality != null)
         | "\(.event_name)\t\(.event_match_quality.composite_score // .event_match_quality)"' <<<"$body"
}
