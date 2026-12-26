#!/usr/bin/env bash
# T012: an immediate invoice writes what it wrote before. Runs scripts/db-immediate-compare.sql on two databases and compares what it prints:
#   BASE_DB_URL  migrated up to 20270125000001 (T011)     NEW_DB_URL  with the T012 migrations
#   BASE_TREE    a checkout of the commit before T012 (its test helpers), e.g. `git worktree add /tmp/base aba6fb9`
# T014: the same with COMPARE_SQL=db-till-compare.sql COMPARE_GROUP=pos (what the tills upload where no count stands), its base being the commit before T014.
# Ids become '#', clock times 'T', and the keys T012 added to the reports go. Any other difference fails. Both runs are rolled back.
set -euo pipefail
: "${BASE_DB_URL:?}" "${NEW_DB_URL:?}" "${BASE_TREE:?}"
sql="${COMPARE_SQL:-db-immediate-compare.sql}"; group="${COMPARE_GROUP:-sales_returns}"
here="$(cd "$(dirname "$0")/.." && pwd)"; out="${OUT:-$(mktemp -d)}"
run() { # tree url name
  (cd "$1" && node scripts/db-test-bundle.mjs --assume-applied --split-dir "$out/$3" >/dev/null)
  { sed -e 's/^select \* from runtests.*//' -e '/^rollback;$/d' "$out/$3/bundle-$group.sql"; cat "$here/scripts/$sql"; echo 'rollback;'; } > "$out/$3.sql"
  psql "$2" -X -q -v ON_ERROR_STOP=1 -f "$out/$3.sql" 2>"$out/$3.err" > "$out/$3.raw" || { grep -v NOTICE "$out/$3.err" | head; exit 1; }
  sed -E -e 's/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/#/g' -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:]+\.?[0-9]*\+[0-9:]+/T/g' -e 's/"request_hash": "[0-9a-f]+"/"request_hash": "h"/g' \
         -e 's/, "(reserved|available)": -?[0-9.]+//g' -e 's/"(reserved|available)": -?[0-9.]+, //g' -e 's/, "reserved_value": [0-9.]+//g' -e 's/"reserved_value": [0-9.]+, //g' \
         -e 's/"note": (null|\{[^}]*\}), //g' "$out/$3.raw" > "$out/$3.txt"
}
run "$BASE_TREE" "$BASE_DB_URL" base; run "$here" "$NEW_DB_URL" new
echo "lines: $(wc -l < "$out/base.txt") before, $(wc -l < "$out/new.txt") after; $(grep -c '^[123] [0-9m.]* sell' "$out/new.txt") sales, $(grep -c '^[123] [0-9m.]* return' "$out/new.txt") returns, $(grep -c '^[123] [0-9m.]* cancel' "$out/new.txt") cancels, $(grep -c '^[123] [0-9m.]* refused' "$out/new.txt") refused, $(grep -c '^move' "$out/new.txt") moves, $(grep -c '^entry' "$out/new.txt") entry lines, $(grep -c '^report' "$out/new.txt") reports"
if diff "$out/base.txt" "$out/new.txt" > "$out/diff.txt"; then echo "$sql: no difference"; else echo "DIFFERENT ($out/diff.txt):"; cut -c1-600 "$out/diff.txt" | head -20; exit 1; fi
