#!/usr/bin/env bash
# The ONE network seam for the Meta Graph / Marketing API.
#
#   mk_graph_request METHOD PATH [key=value ...]
#
# - The access token travels only in an `Authorization: Bearer` header passed to
#   curl as a config file on stdin (`curl -K -`). It is never in argv, the URL,
#   shell history or logs.
# - `paging.next` is followed with the same header after stripping any
#   access_token query param Meta echoes back, up to META_KIT_MAX_PAGES (default
#   50). Hitting the cap prints `WARN: truncated at N pages` and drops a marker so
#   reports can show a "(truncated)" banner.
# - Errors are fatal: a Graph `{"error":...}` body or a curl failure prints
#   `ERROR: Graph <code>/<subcode>: <message> (fbtrace_id ...)` plus a hint to
#   stderr and returns 3. Callers must not render partial data.
#
# Requires config.sh (META_GRAPH_API_BASE, META_GRAPH_API_VERSION).

MK_GRAPH_FAIL_WITH_BODY=""

mk_graph_hint() {
  case "$1" in
    190) echo "HINT: the access token is invalid or expired. Generate a new system user token and update ACCESS_TOKEN." ;;
    200|10) echo "HINT: the token lacks a permission for this call. Reports need ads_read; apply needs ads_management." ;;
    294|17|4|80004|613) echo "HINT: Meta rate limit hit. Wait a few minutes, then retry with a narrower report." ;;
    100) echo "HINT: invalid parameter or field. Check the Graph API version (META_GRAPH_API_VERSION) and field names." ;;
    *) echo "HINT: see https://developers.facebook.com/docs/marketing-api/error-reference" ;;
  esac
}

mk_graph_cache_dir() {
  if [[ -z "${MK_CACHE_DIR:-}" || ! -d "${MK_CACHE_DIR:-}" ]]; then
    MK_CACHE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/meta-kit.XXXXXX")"
    chmod 700 "$MK_CACHE_DIR"
    export MK_CACHE_DIR
  fi
  printf '%s\n' "$MK_CACHE_DIR"
}

# Create the per-process cache dir (mode 700) and remove it on exit. Entry
# scripts call this once before any (sub)shell uses mk_graph_request.
mk_graph_init_cache() {
  if [[ -z "${MK_CACHE_DIR:-}" || ! -d "${MK_CACHE_DIR:-}" ]]; then
    MK_CACHE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/meta-kit.XXXXXX")"
    chmod 700 "$MK_CACHE_DIR"
    export MK_CACHE_DIR
    # shellcheck disable=SC2064
    trap "rm -rf '$MK_CACHE_DIR'" EXIT
  fi
}

mk_graph_detect_fail_with_body() {
  if [[ -z "$MK_GRAPH_FAIL_WITH_BODY" ]]; then
    if curl --fail-with-body --version >/dev/null 2>&1; then
      MK_GRAPH_FAIL_WITH_BODY="yes"
    else
      MK_GRAPH_FAIL_WITH_BODY="no"
    fi
  fi
}

# Strip access_token=... from a URL (Meta echoes it into paging.next).
mk_graph_strip_token() {
  printf '%s\n' "$1" | sed -E 's/([?&])access_token=[^&]*&?/\1/; s/[?&]$//'
}

# _mk_graph_curl OUT_BODY_FILE METHOD URL [curl data args...]
# Prints the HTTP status code; returns curl's exit status.
_mk_graph_curl() {
  local body_file="$1" method="$2" url="$3"
  shift 3
  local token="${ACCESS_TOKEN:-}"
  local args=(-sS -o "$body_file" -w '%{http_code}' -K -)
  if [[ "$MK_GRAPH_FAIL_WITH_BODY" == "yes" ]]; then
    args+=(--fail-with-body)
  fi
  if [[ "$method" == "GET" ]]; then
    args+=(-G)
  else
    args+=(-X "$method")
  fi
  printf 'header = "Authorization: Bearer %s"\n' "$token" | curl "${args[@]}" "$@" "$url"
}

# _mk_graph_check BODY_FILE CURL_STATUS HTTP_CODE CONTEXT
_mk_graph_check() {
  local body_file="$1" curl_status="$2" http_code="$3" context="$4"
  local code sub msg trace
  if [[ -s "$body_file" ]] && jq -e 'type == "object" and has("error")' "$body_file" >/dev/null 2>&1; then
    code="$(jq -r '.error.code // "?"' "$body_file")"
    sub="$(jq -r '.error.error_subcode // "-"' "$body_file")"
    msg="$(jq -r '.error.error_user_msg // .error.message // "unknown error"' "$body_file" | mk_redact)"
    trace="$(jq -r '.error.fbtrace_id // "n/a"' "$body_file")"
    echo "ERROR: Graph ${code}/${sub}: ${msg} (fbtrace_id ${trace}) [${context}]" >&2
    mk_graph_hint "$code" >&2
    return 3
  fi
  if [[ "$curl_status" -ne 0 ]]; then
    echo "ERROR: Graph request failed (curl exit ${curl_status}, HTTP ${http_code:-000}) [${context}]" >&2
    return 3
  fi
  case "$http_code" in
    2??) ;;
    *)
      echo "ERROR: Graph HTTP ${http_code:-000} with no error body [${context}]" >&2
      return 3
      ;;
  esac
  if ! jq -e . "$body_file" >/dev/null 2>&1; then
    echo "ERROR: Graph returned a non-JSON body [${context}]" >&2
    return 3
  fi
  return 0
}

mk_graph_request() {
  local method="$1" path="$2"
  shift 2

  if [[ -z "${ACCESS_TOKEN:-}" ]]; then
    echo "ERROR: ACCESS_TOKEN is not set. Run '$META_KIT_ROOT_DIR/run.sh init' and add a token, or use META_KIT_MODE=mock." >&2
    return 3
  fi

  mk_graph_detect_fail_with_body
  local cache
  cache="$(mk_graph_cache_dir)"
  local url="${META_GRAPH_API_BASE}/${META_GRAPH_API_VERSION}/${path#/}"
  local context="${method} /${META_GRAPH_API_VERSION}/${path#/}"

  local data_args=() kv
  for kv in "$@"; do
    data_args+=(--data-urlencode "$kv")
  done

  local body="$cache/body.$$.$RANDOM"
  local http_code status=0
  http_code="$(_mk_graph_curl "$body" "$method" "$url" ${data_args[@]+"${data_args[@]}"})" || status=$?
  if ! _mk_graph_check "$body" "$status" "$http_code" "$context"; then
    rm -f "$body"
    return 3
  fi

  local next
  next="$(jq -r 'if type == "object" then (.paging.next // empty) else empty end' "$body")"
  if [[ -z "$next" ]]; then
    cat "$body"
    rm -f "$body"
    return 0
  fi

  local max_pages="${META_KIT_MAX_PAGES:-50}"
  local merged="$cache/merged.$$.$RANDOM" page="$cache/page.$$.$RANDOM"
  jq '{data: (.data // [])}' "$body" > "$merged"
  local pages=1
  while [[ -n "$next" ]]; do
    if [[ "$pages" -ge "$max_pages" ]]; then
      echo "WARN: truncated at ${pages} pages [${context}] (raise META_KIT_MAX_PAGES to fetch more)" >&2
      : > "$cache/truncated"
      break
    fi
    next="$(mk_graph_strip_token "$next")"
    status=0
    http_code="$(_mk_graph_curl "$page" GET "$next")" || status=$?
    if ! _mk_graph_check "$page" "$status" "$http_code" "${context} page $((pages + 1))"; then
      rm -f "$body" "$merged" "$page"
      return 3
    fi
    jq -s '{data: ((.[0].data // []) + (.[1].data // []))}' "$merged" "$page" > "$merged.tmp" && mv "$merged.tmp" "$merged"
    next="$(jq -r '.paging.next // empty' "$page")"
    pages=$((pages + 1))
  done
  cat "$merged"
  rm -f "$body" "$merged" "$page"
}

mk_graph_was_truncated() {
  [[ -n "${MK_CACHE_DIR:-}" && -f "${MK_CACHE_DIR}/truncated" ]]
}
