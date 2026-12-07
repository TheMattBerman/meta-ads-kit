#!/usr/bin/env bash
# capi-send.sh -- Send one Conversions API event with hashed user_data
#
# Usage:
#   capi-send.sh <pixel_id> <event_name> [options]
#
# Safe by default: without --test-code the event would land in your LIVE pixel
# data and skew optimization and reporting. That needs BOTH --production and
# --yes. Use --dry-run to print the payload without sending.
#
# Options:
#   --email "user@example.com"
#   --phone "15551234567"           (digits only, with country code)
#   --first-name "John"
#   --last-name "Doe"
#   --city "new york"
#   --state "ny"                    (2-letter code)
#   --zip "10001"
#   --country "us"                  (2-letter ISO)
#   --external-id "crm_user_123"    (your internal user ID)
#   --value 109.97
#   --currency USD
#   --url "https://site.com/thank-you"
#   --event-id "unique_dedup_id"    (generated if omitted)
#   --ip "203.0.113.1"
#   --ua "Mozilla/5.0..."
#   --fbp "fb.1.1234567890.987654321"
#   --fbc "fb.1.1234567890.IwAR..."
#   --test-code "TEST12345"         (event goes to Test Events only)
#   --content-ids "SKU1,SKU2"
#   --num-items 1
#   --dry-run                       (print payload, send nothing)
#   --production --yes              (required to send WITHOUT --test-code)
#
# Requires: META_TOKEN or ACCESS_TOKEN (not needed for --dry-run)

set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi
if [[ $# -lt 2 ]]; then
  echo "Usage: capi-send.sh <pixel_id> <event_name> [options]  (--help for all options)" >&2
  exit 1
fi

PIXEL_ID="$1"
EVENT_NAME="$2"
shift 2

EMAIL="" PHONE="" FIRST_NAME="" LAST_NAME=""
CITY="" STATE="" ZIP="" COUNTRY="" EXTERNAL_ID=""
VALUE="" CURRENCY="USD" URL="" EVENT_ID=""
IP="" UA="" FBP="" FBC=""
TEST_CODE="" CONTENT_IDS="" NUM_ITEMS=""
DRY_RUN=false PRODUCTION=false YES=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --email)        EMAIL="$2"; shift 2 ;;
    --phone)        PHONE="$2"; shift 2 ;;
    --first-name)   FIRST_NAME="$2"; shift 2 ;;
    --last-name)    LAST_NAME="$2"; shift 2 ;;
    --city)         CITY="$2"; shift 2 ;;
    --state)        STATE="$2"; shift 2 ;;
    --zip)          ZIP="$2"; shift 2 ;;
    --country)      COUNTRY="$2"; shift 2 ;;
    --external-id)  EXTERNAL_ID="$2"; shift 2 ;;
    --value)        VALUE="$2"; shift 2 ;;
    --currency)     CURRENCY="$2"; shift 2 ;;
    --url)          URL="$2"; shift 2 ;;
    --event-id)     EVENT_ID="$2"; shift 2 ;;
    --ip)           IP="$2"; shift 2 ;;
    --ua)           UA="$2"; shift 2 ;;
    --fbp)          FBP="$2"; shift 2 ;;
    --fbc)          FBC="$2"; shift 2 ;;
    --test-code)    TEST_CODE="$2"; shift 2 ;;
    --content-ids)  CONTENT_IDS="$2"; shift 2 ;;
    --num-items)    NUM_ITEMS="$2"; shift 2 ;;
    --dry-run)      DRY_RUN=true; shift ;;
    --production)   PRODUCTION=true; shift ;;
    --yes)          YES=true; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

# ---- Production gate (before any network call) ----
if [[ "$DRY_RUN" != true && -z "$TEST_CODE" ]]; then
  if [[ "$PRODUCTION" != true || "$YES" != true ]]; then
    echo "REFUSED: no --test-code given, so this event would go to the LIVE pixel and count as a real conversion." >&2
    echo "  Use --test-code <code> (Events Manager > Test Events), or --dry-run to preview." >&2
    echo "  To really send a production event, pass both --production and --yes." >&2
    exit 2
  fi
fi

[[ -z "$EVENT_ID" ]] && EVENT_ID="$(gen_event_id)"
NOW=$(date +%s)

USER_DATA="{}"
add_hashed() {
  local key="$1" raw="$2"
  [[ -z "$raw" ]] && return 0
  USER_DATA="$(jq --arg k "$key" --arg v "$(hash_field "$key" "$raw")" '. + {($k): $v}' <<<"$USER_DATA")"
  echo "  $key: hashed"
}
add_plain() {
  local key="$1" raw="$2"
  [[ -z "$raw" ]] && return 0
  USER_DATA="$(jq --arg k "$key" --arg v "$raw" '. + {($k): $v}' <<<"$USER_DATA")"
  echo "  $key: set"
}

echo ""
echo "========================================"
echo "CAPI EVENT"
echo "Pixel: $PIXEL_ID | Event: $EVENT_NAME | Event ID: $EVENT_ID"
if [[ -n "$TEST_CODE" ]]; then echo "Mode: TEST ONLY (test_event_code $TEST_CODE)"; elif [[ "$DRY_RUN" == true ]]; then echo "Mode: DRY RUN"; else echo "Mode: PRODUCTION"; fi
echo "========================================"
echo ""
echo "User data:"
add_hashed em "$EMAIL"
add_hashed ph "$PHONE"
add_hashed fn "$FIRST_NAME"
add_hashed ln "$LAST_NAME"
add_hashed ct "$CITY"
add_hashed st "$STATE"
add_hashed zp "$ZIP"
add_hashed country "$COUNTRY"
add_hashed external_id "$EXTERNAL_ID"
add_plain client_ip_address "$IP"
add_plain client_user_agent "$UA"
add_plain fbp "$FBP"
add_plain fbc "$FBC"

EVENT=$(jq -n --arg name "$EVENT_NAME" --argjson time "$NOW" --arg id "$EVENT_ID" --arg url "$URL" \
  --argjson user_data "$USER_DATA" \
  '{event_name: $name, event_time: $time, event_id: $id, action_source: "website", user_data: $user_data}
   + (if $url != "" then {event_source_url: $url} else {} end)')

if [[ -n "$VALUE" || -n "$CONTENT_IDS" ]]; then
  CUSTOM_DATA=$(jq -n --arg cur "$CURRENCY" --arg v "$VALUE" --arg n "$NUM_ITEMS" --arg ids "$CONTENT_IDS" '
    {currency: $cur}
    + (if $v != "" then {value: ($v | tonumber)} else {} end)
    + (if $n != "" then {num_items: ($n | tonumber)} else {} end)
    + (if $ids != "" then {contents: ($ids | split(",") | map({id: ., quantity: 1}))} else {} end)')
  EVENT=$(jq --argjson cd "$CUSTOM_DATA" '. + {custom_data: $cd}' <<<"$EVENT")
fi

DATA=$(jq -c -n --argjson e "$EVENT" '[$e]')

echo ""
echo "-- PAYLOAD --"
jq -n --argjson d "$DATA" --arg tc "$TEST_CODE" '{data: $d} + (if $tc != "" then {test_event_code: $tc} else {} end)'

if [[ "$DRY_RUN" == true ]]; then
  echo ""
  echo "[DRY RUN] Not sending."
  exit 0
fi

require_token

if [[ -z "$TEST_CODE" ]]; then
  PIXEL_NAME="$(graph_get "$PIXEL_ID" "fields=name" | jq -r '.name // "unknown"')" || exit 3
  echo ""
  echo "WARNING: sending a PRODUCTION event to pixel '$PIXEL_NAME' ($PIXEL_ID):"
  echo "  event $EVENT_NAME, value ${VALUE:-none} ${CURRENCY}. It will count as a real conversion."
fi

echo ""
echo "Sending..."
POST_ARGS=("data=$DATA")
[[ -n "$TEST_CODE" ]] && POST_ARGS+=("test_event_code=$TEST_CODE")
RESPONSE="$(graph_post "$PIXEL_ID/events" "${POST_ARGS[@]}")" || { echo "FAILED -- see the Graph error above"; exit 3; }

EVENTS_RECEIVED=$(jq -r '.events_received // 0' <<<"$RESPONSE")
echo ""
echo "========================================"
if [[ "$EVENTS_RECEIVED" -gt 0 ]]; then
  echo "SUCCESS -- events_received: $EVENTS_RECEIVED (fbtrace_id $(jq -r '.fbtrace_id // "n/a"' <<<"$RESPONSE"))"
  echo "Event ID: $EVENT_ID"
  if [[ -n "$TEST_CODE" ]]; then
    echo "Check Events Manager > Data Sources > [Pixel] > Test Events (code $TEST_CODE)"
  fi
else
  echo "UNKNOWN -- Graph accepted the call but reported 0 events received"
  jq -r '.messages[]? // empty' <<<"$RESPONSE" | mk_redact
fi
echo "========================================"
