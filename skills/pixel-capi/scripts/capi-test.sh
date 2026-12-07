#!/usr/bin/env bash
# capi-test.sh -- Send test CAPI events to verify the Conversions API is working
#
# Usage:
#   capi-test.sh <pixel_id> [test_event_code]
#
# Sends a test PageView and a test Purchase. Both always carry a
# test_event_code, so they appear only in Events Manager > Test Events and never
# count as real conversions.
#
# Requires: META_TOKEN or ACCESS_TOKEN

set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: capi-test.sh <pixel_id> [test_event_code]" >&2
  exit 1
fi

PIXEL_ID="$1"
TEST_CODE="${2:-TEST$(date +%s | tail -c 6)}"
require_token

NOW=$(date +%s)
RAND="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"

# Documented test identity (Meta's normalization: lowercase, trimmed; city
# without spaces; zip digits; 2-letter state/country). Hashes are computed here,
# never hardcoded.
EM="$(hash_field em 'test@example.com')"
PH="$(hash_field ph '15555550100')"
FN="$(hash_field fn 'john')"
LN="$(hash_field ln 'doe')"
CT="$(hash_field ct 'new york')"
ST="$(hash_field st 'ny')"
ZP="$(hash_field zp '10001')"
COUNTRY="$(hash_field country 'us')"

echo ""
echo "========================================"
echo "CAPI TEST"
echo "Pixel ID: $PIXEL_ID"
echo "Test Event Code: $TEST_CODE"
echo "========================================"
echo "Test events use fake, hashed user data and appear in Test Events only."
echo ""

send_test() {
  local label="$1" data="$2" resp received
  if ! resp="$(graph_post "$PIXEL_ID/events" "data=$data" "test_event_code=$TEST_CODE")"; then
    echo "  [FAIL] $label (Graph error above)"
    return 1
  fi
  received="$(jq -r '.events_received // 0' <<<"$resp")"
  if [[ "$received" -gt 0 ]]; then
    echo "  [PASS] $label received -- events_received: $received (fbtrace_id $(jq -r '.fbtrace_id // "n/a"' <<<"$resp"))"
    return 0
  fi
  echo "  [WARN] $label: Graph reported 0 events received"
  return 1
}

PAGEVIEW_EVENT_ID="test_pv_${RAND}_${NOW}"
PV_DATA=$(jq -c -n --arg id "$PAGEVIEW_EVENT_ID" --argjson t "$NOW" --arg em "$EM" '[{
  event_name: "PageView", event_time: $t, event_id: $id,
  event_source_url: "https://test.example.com/", action_source: "website",
  user_data: {em: $em, client_ip_address: "203.0.113.1",
              client_user_agent: "Mozilla/5.0 (Test) AppleWebKit/537.36 CAPI-Test",
              fbp: "fb.1.1234567890.987654321", fbc: "fb.1.1234567890.testfbclid123"}}]')

PURCHASE_EVENT_ID="test_purchase_${RAND}_${NOW}"
PU_DATA=$(jq -c -n --arg id "$PURCHASE_EVENT_ID" --argjson t "$((NOW - 30))" \
  --arg em "$EM" --arg ph "$PH" --arg fn "$FN" --arg ln "$LN" \
  --arg ct "$CT" --arg st "$ST" --arg zp "$ZP" --arg country "$COUNTRY" '[{
  event_name: "Purchase", event_time: $t, event_id: $id,
  event_source_url: "https://test.example.com/thank-you", action_source: "website",
  user_data: {em: $em, ph: $ph, fn: $fn, ln: $ln, ct: $ct, st: $st, zp: $zp, country: $country,
              client_ip_address: "203.0.113.1",
              client_user_agent: "Mozilla/5.0 (Test) AppleWebKit/537.36 CAPI-Test",
              fbp: "fb.1.1234567890.987654321", fbc: "fb.1.1234567890.testfbclid123"},
  custom_data: {currency: "USD", value: 1.00, contents: [{id: "test_sku", quantity: 1}], num_items: 1}}]')

echo "Sending test PageView..."
PV_OK=true; send_test "PageView" "$PV_DATA" || PV_OK=false
echo ""
echo "Sending test Purchase..."
PU_OK=true; send_test "Purchase" "$PU_DATA" || PU_OK=false

echo ""
echo "========================================"
echo "RESULTS"
echo "========================================"
if [[ "$PV_OK" == true && "$PU_OK" == true ]]; then
  echo "  SUCCESS -- CAPI is working."
  echo "  Verify: Events Manager > Data Sources > [Pixel] > Test Events, code $TEST_CODE"
  echo "  Events appear within 1-2 minutes."
elif [[ "$PV_OK" == true || "$PU_OK" == true ]]; then
  echo "  PARTIAL -- some events failed. Check errors above."
else
  echo "  FAILED -- no events received. Check the Graph errors above."
  echo "  Common fixes: token needs ads_management; verify pixel ID $PIXEL_ID; token not expired."
fi
echo ""
echo "Test Event Code used: $TEST_CODE"
echo "PageView Event ID: $PAGEVIEW_EVENT_ID"
echo "Purchase Event ID: $PURCHASE_EVENT_ID"
echo "========================================"
[[ "$PV_OK" == true && "$PU_OK" == true ]]
