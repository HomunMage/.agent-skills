#!/usr/bin/env bash
# hc_api.sh — Internal HTTP foundation for developing/project-management.
# Thin curl wrappers: one function per route; no PM domain rules, caching, or
# hidden side effects. pm_tool.sh sources this file to add PM workflows.
#
# Source this; it only defines functions, no side effects.
#   source /path/to/developing/project-management/hc_api.sh
#
# Caller MUST set before authenticated hc_* calls:
#   HC_API           — base URL, e.g. http://localhost:13491/api/v1
#   HC_AUTH_HEADER   — full header, e.g. "Authorization: Bearer <access_token>"
# Optional:
#   HC_THROTTLE_MS   — sleep between calls (default 0)
#
# All functions write JSON/text to stdout on success and exit non-zero
# on HTTP error (curl -sf), with the response body on stderr.

# ── Internals ─────────────────────────────────────────────────────────────

_hc_throttle() {
    local ms="${HC_THROTTLE_MS:-0}"
    [ "$ms" -gt 0 ] 2>/dev/null && sleep "$(awk "BEGIN{print $ms/1000}")"
    return 0
}

_hc_check_env() {
    : "${HC_API:?HC_API must be set (e.g. http://localhost:13491/api/v1)}"
    : "${HC_AUTH_HEADER:?HC_AUTH_HEADER must be set (e.g. 'Authorization: Bearer ...')}"
}

# _hc_curl METHOD PATH [BODY_FILE] [EXTRA_HEADER ...]
# Body, if any, is a file path; never a shell-substituted string.
_hc_curl() {
    _hc_check_env
    _hc_throttle
    local method="$1" path="$2" body_file="${3:-}"
    shift 3 2>/dev/null || shift $#
    local args=(-sf -X "$method" -H "$HC_AUTH_HEADER")
    for h in "$@"; do args+=(-H "$h"); done
    if [ -n "$body_file" ]; then
        args+=(--data-binary "@${body_file}")
    fi
    local out err rc
    err=$(mktemp)
    out=$(curl "${args[@]}" "${HC_API}${path}" 2>"$err")
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "hc_api: ${method} ${path} failed (curl rc=${rc})" >&2
        cat "$err" >&2
        rm -f "$err"
        return "$rc"
    fi
    rm -f "$err"
    printf '%s' "$out"
}

# Helper: serialize a JSON dict from a here-doc into a temp file path.
# Usage:  body=$(_hc_json '{"foo":"bar"}'); ... ; rm -f "$body"
_hc_json() {
    local f
    f=$(mktemp --suffix=.json)
    printf '%s' "$1" > "$f"
    printf '%s' "$f"
}

# URL-encode a single segment for path components (rough-and-ready).
_hc_uenc() {
    python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=""))' "$1"
}

# Views are the client's own; pm_views.py keeps them in `_config`.
_hc_views() {
    _hc_check_env
    _hc_throttle
    HC_API="$HC_API" HC_AUTH_HEADER="$HC_AUTH_HEADER" \
        python3 "$(dirname "${BASH_SOURCE[0]}")/pm_views.py" "$@"
}

# ── Health + auth ─────────────────────────────────────────────────────────

hc_status() { _hc_curl GET "/status"; }

# hc_login_password USER PASS → echoes access_token (raw)
hc_login_password() {
    local body; body=$(_hc_json "$(printf '{"user_name":"%s","password":"%s"}' "$1" "$2")")
    local out rc
    # Login is public. Do not fabricate a bearer token from a user name:
    # obtain a real token here, then callers set HC_AUTH_HEADER.
    _hc_throttle
    out=$(curl -sf -X POST "${HC_API:?HC_API must be set (e.g. http://localhost:13491/api/v1)}/login/password" \
        -H "Content-Type: application/json" \
        --data-binary "@${body}")
    rc=$?
    rm -f "$body"
    [ "$rc" -ne 0 ] && return "$rc"
    printf '%s' "$out" | python3 -c "import sys,json; print(json.load(sys.stdin).get('access_token',''))"
}

# ── Workspaces ────────────────────────────────────────────────────────────

hc_workspace_list()   { _hc_curl GET "/workspaces"; }
hc_workspace_create() {
    local body; body=$(_hc_json "$(printf '{"workspace_name":"%s"}' "$1")")
    _hc_curl POST "/workspaces" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}
hc_workspace_member_add() {
    # $1=workspace_id $2=user_name $3=role
    local body; body=$(_hc_json "$(printf '{"user_name":"%s","role":"%s"}' "$2" "$3")")
    _hc_curl POST "/workspaces/$1/members" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}

# ── Tables ────────────────────────────────────────────────────────────────

hc_table_list() {
    if [ -n "${1:-}" ]; then
        _hc_curl GET "/tables?workspace_id=$1"
    else
        _hc_curl GET "/tables"
    fi
}
hc_table_get()    { _hc_curl GET    "/tables/$1"; }
hc_table_delete() { _hc_curl DELETE "/tables/$1"; }

# ── Columns ───────────────────────────────────────────────────────────────
# v40: per-aspect GET /columns was removed. Read columns from
# GET /tables/{tid} response (`.columns` array). Every mutation returns
# the full TableSchema {columns}.

hc_column_create()  {
    local body; body=$(_hc_json "$2")
    _hc_curl POST "/tables/$1/columns" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}
hc_column_update()  {
    local body; body=$(_hc_json "$3")
    _hc_curl PATCH "/tables/$1/columns/$2" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}
hc_column_delete()  { _hc_curl DELETE "/tables/$1/columns/$2"; }

# ── Column indexes ────────────────────────────────────────────────────────
# Never automatic: create one only on a column the user chose (see SKILL.md).

hc_index_list()   { _hc_curl GET    "/tables/$1/indexes"; }
hc_index_create() { _hc_curl POST   "/tables/$1/columns/$2/index"; }   # $2 = column_id
hc_index_delete() { _hc_curl DELETE "/tables/$1/columns/$2/index"; }

# ── Rows ──────────────────────────────────────────────────────────────────
# v40: rows are addressed by row_id (BIGINT, auto-assigned per table).
# The old `row_number` field is gone — endpoints, JSON, and URLs all
# use `row_id`.

# hc_row_list TID [LIMIT] [FILTER_JSON] — every row unless LIMIT is given.
hc_row_list() {
    local tid="$1" limit="${2:-}" filter="${3:-}" q=""
    [ -n "$limit" ] && q="limit=${limit}"
    if [ -n "$filter" ]; then
        local enc; enc=$(_hc_uenc "$filter")
        q="${q:+${q}&}filter_json=${enc}"
    fi
    _hc_curl GET "/tables/${tid}/rows${q:+?${q}}"
}

# hc_row_get TID ROW_ID
hc_row_get() { _hc_curl GET "/tables/$1/rows/$2"; }

# hc_row_create TID '{"row_data": {...}}' → echoes the new row_id
hc_row_create() {
    local body; body=$(_hc_json "$2")
    local out rc
    out=$(_hc_curl POST "/tables/$1/rows" "$body" "Content-Type: application/json")
    rc=$?; rm -f "$body"; [ "$rc" -ne 0 ] && return $rc
    printf '%s' "$out" | python3 -c "import sys,json; print(json.load(sys.stdin)['row_id'])"
}

# hc_row_update TID ROW_ID JSON_BODY (e.g. '{"row_data": {...}}')
hc_row_update() {
    local body; body=$(_hc_json "$3")
    _hc_curl PUT "/tables/$1/rows/$2" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}
# hc_row_patch TID ROW_ID JSON_BODY — merges the given fields and leaves every
# other column alone. Prefer it over hc_row_update whenever only some fields
# change: a whole-row PUT has to carry every value back, and a blob cell's
# metadata descriptor is rejected on the way in.
hc_row_patch() {
    local body; body=$(_hc_json "$3")
    _hc_curl PATCH "/tables/$1/rows/$2" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}

hc_row_delete() { _hc_curl DELETE "/tables/$1/rows/$2"; }

# ── Blob cells ────────────────────────────────────────────────────────────
# Blob cell bodies are addressed separately from row_data metadata. Every blob
# operation uses the selected-column route; there are no legacy /doc routes.

# hc_blob_doc_read TID ROW_ID COLUMN_ID
hc_blob_doc_read() { hc_blob_download "$1" "$2" "$3"; }

# hc_blob_doc_write TID ROW_ID COLUMN_ID [-f FILE]
# Without -f: reads Markdown from stdin.
hc_blob_doc_write() {
    local tid="$1" rid="$2" cid="$3" file=""
    if [ "${4:-}" = "-f" ] && [ -n "${5:-}" ]; then
        file="$5"
    else
        local scratch_dir="${PROJECT_DIR:-$PWD}/.tmp"
        mkdir -p "$scratch_dir" || return
        file=$(mktemp "${scratch_dir}/blob-doc.XXXXXX") || return
        cat > "$file"
    fi
    local rc=0
    hc_blob_upload "$tid" "$rid" "$cid" "$file" "text/markdown" || rc=$?
    [ "${4:-}" != "-f" ] && rm -f "$file"
    return $rc
}

# hc_blob_upload TID ROW_ID COLUMN_ID FILE [CONTENT_TYPE]
hc_blob_upload() {
    _hc_check_env
    _hc_throttle
    local type_suffix=""
    [ -n "${5:-}" ] && type_suffix=";type=$5"
    curl -sf -X PUT "${HC_API}/tables/$1/rows/$2/blob/$3" \
        -H "$HC_AUTH_HEADER" -F "file=@$4${type_suffix}"
}

# hc_blob_download TID ROW_ID COLUMN_ID [OUTPUT_FILE]
hc_blob_download() {
    _hc_check_env
    _hc_throttle
    if [ -n "${4:-}" ]; then
        curl -sf "${HC_API}/tables/$1/rows/$2/blob/$3" -H "$HC_AUTH_HEADER" -o "$4"
    else
        curl -sf "${HC_API}/tables/$1/rows/$2/blob/$3" -H "$HC_AUTH_HEADER"
    fi
}

hc_blob_delete() { _hc_curl DELETE "/tables/$1/rows/$2/blob/$3"; }

# ── Views ─────────────────────────────────────────────────────────────────
# The server has no views. These keep them in the workspace's `_config` table.

hc_view_list()   { _hc_views view-list "$1"; }
hc_view_get()    { _hc_views view-get "$1" "$2"; }       # $2 = view_id (int)
hc_view_create() { _hc_views view-create "$1" "$2"; }    # JSON {name, type, config}
hc_view_update() { _hc_views view-update "$1" "$2" "$3"; }
hc_view_delete() { _hc_views view-delete "$1" "$2"; }

# hc_table_config TID JSON — column order and options (a select's choices, display, note)
#   {"col_order": ["column-uuid", ...], "columns": {"column-uuid": {"options": {...}}}}
hc_table_config() {
    local body; body=$(_hc_json "$2")
    _hc_curl PATCH "/tables/$1/config" "$body" "Content-Type: application/json"
    local rc=$?; rm -f "$body"; return $rc
}
