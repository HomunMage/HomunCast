#!/usr/bin/env bash
# Copy every table's views out of a HomunCast that still has the view API
# (0.94.x). RUN THIS BEFORE UPGRADING: V86 drops public.table_views.
#
#   HC_URL=https://host HC_TOKEN=... bash scripts/export_views.sh views.json
#
# Exports what the token can read. Needs curl and jq. Writes nothing to HC.
set -euo pipefail

: "${HC_URL:?set HC_URL, e.g. http://localhost:13491}"
: "${HC_TOKEN:?set HC_TOKEN to an access token}"
out="${1:?usage: export_views.sh <output.json>}"

get() {
    curl --fail-with-body -sS -H "Authorization: Bearer $HC_TOKEN" "$HC_URL/api/v1$1"
}

tables="$(get /tables)"
if ! jq -e 'all(.[]; has("views"))' >/dev/null <<<"$tables"; then
    echo "This server no longer returns views: it is already upgraded." >&2
    exit 1
fi
jq '[.[] | {workspace_id, table_id, table_name, views, view_order, default_view, view_config}
         | select((.views | length) > 0 or (.view_config | length) > 0 or .default_view != 0)]' \
    <<<"$tables" >"$out"
echo "Saved $(jq length "$out") tables, $(jq '[.[].views | length] | add // 0' "$out") views to $out"
