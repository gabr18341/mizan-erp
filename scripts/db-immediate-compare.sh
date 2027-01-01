#!/usr/bin/env bash
# T012: an immediate invoice writes what it wrote before. Runs scripts/db-immediate-compare.sql on two databases and compares what it prints:
#   BASE_DB_URL  migrated up to 20270125000001 (T011)     NEW_DB_URL  with the T012 migrations
#   BASE_TREE    a checkout of the commit before T012 (its test helpers), e.g. `git worktree add /tmp/base aba6fb9`
# T014: the same with COMPARE_SQL=db-till-compare.sql COMPARE_GROUP=pos (what the tills upload where no count stands), its base being the commit before T014.
# T013: the same with COMPARE_SQL=db-purchase-compare.sql COMPARE_GROUP=purchases_returns (300 immediate purchases, and 180 chains of returns and price credits), its base being the commit before T013. The CI runs it
#   in the job db-upgrade, on one database before and after T013: `... db-immediate-compare.sh base` when only what is before has been applied, `... new` later; without a word, both.
# Ids become '#', clock times 'T', and the keys T012 added to the reports go. Any other difference fails. Both runs are rolled back.
set -euo pipefail
case "${1:-both}" in base|both) : "${BASE_DB_URL:?}" "${BASE_TREE:?}" ;; esac
case "${1:-both}" in new|both) : "${NEW_DB_URL:?}" ;; esac
sql="${COMPARE_SQL:-db-immediate-compare.sql}"; group="${COMPARE_GROUP:-sales_returns}"
here="$(cd "$(dirname "$0")/.." && pwd)"; out="${OUT:-$(mktemp -d)}"; mkdir -p "$out"
run() { # tree url name
  (cd "$1" && node scripts/db-test-bundle.mjs --assume-applied --split-dir "$out/$3" >/dev/null)
  { sed -e 's/^select \* from runtests.*//' -e '/^rollback;$/d' "$out/$3/bundle-$group.sql"; cat "$here/scripts/$sql"; echo 'rollback;'; } > "$out/$3.sql"
  psql "$2" -X -q -v ON_ERROR_STOP=1 -f "$out/$3.sql" 2>"$out/$3.err" > "$out/$3.raw" || { grep -v NOTICE "$out/$3.err" | head; exit 1; }
  local t12=()                       # the keys T012 added, for the two comparisons whose base is before it
  # and the one T013 added to the valuation beside the transfers' (0 here: the script buys nothing that is received later)
  # and the four PR 4a added to an invoice, only while they are as a purchase from before them has them (false and null): any other value is a difference
  [ "$sql" = db-purchase-compare.sql ] && t12=(-e 's/, "purchases_in_transit_value": 0(\.00)?//g' -e 's/"purchases_in_transit_value": 0(\.00)?, //g' -e 's/, "is_import": false//g' -e 's/"is_import": false, //g' -e 's/, "(incoterm|bill_of_lading|customs_declaration_no)": null//g' -e 's/"(incoterm|bill_of_lading|customs_declaration_no)": null, //g') || t12=(-e 's/, "(reserved|available)": -?[0-9.]+//g' -e 's/"(reserved|available)": -?[0-9.]+, //g' -e 's/, "reserved_value": [0-9.]+//g' -e 's/"reserved_value": [0-9.]+, //g')
  sed -E -e 's/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/#/g' -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:]+\.?[0-9]*\+[0-9:]+/T/g' -e 's/"request_hash": "[0-9a-f]+"/"request_hash": "h"/g' \
         "${t12[@]}" -e 's/"note": (null|\{[^}]*\}), //g' "$out/$3.raw" > "$out/$3.txt"
  grep -o 'cmp: .*' "$out/$3.err" || true
}
case "${1:-both}" in
  base) run "$BASE_TREE" "$BASE_DB_URL" base; exit 0 ;;
  new)  run "$here" "$NEW_DB_URL" new ;;
  both) run "$BASE_TREE" "$BASE_DB_URL" base; run "$here" "$NEW_DB_URL" new ;;
esac
if [ "$sql" = db-purchase-compare.sql ]; then
  echo "lines: $(wc -l < "$out/base.txt") before, $(wc -l < "$out/new.txt") after; $(grep -c '^[123] [0-9]* buy' "$out/new.txt") purchases, $(grep -c '^[123] [0-9]* return' "$out/new.txt") returns, $(grep -c '^[123] chain .* one more' "$out/new.txt") chains, $(grep -c '^[123] [0-9]* credit' "$out/new.txt") price credits, $(grep -c '^[123] [0-9]* cancel' "$out/new.txt") cancels, $(grep -c '^[123] [0-9]* pay' "$out/new.txt") payments, $(grep -c '^[123] [0-9]* refused' "$out/new.txt") refused, $(grep -c '^move' "$out/new.txt") moves, $(grep -c '^entry' "$out/new.txt") entry lines, $(grep -c '^report' "$out/new.txt") reports"
else echo "lines: $(wc -l < "$out/base.txt") before, $(wc -l < "$out/new.txt") after; $(grep -c '^[123] [0-9m.]* sell' "$out/new.txt") sales, $(grep -c '^[123] [0-9m.]* return' "$out/new.txt") returns, $(grep -c '^[123] [0-9m.]* cancel' "$out/new.txt") cancels, $(grep -c '^[123] [0-9m.]* refused' "$out/new.txt") refused, $(grep -c '^move' "$out/new.txt") moves, $(grep -c '^entry' "$out/new.txt") entry lines, $(grep -c '^report' "$out/new.txt") reports"; fi
if diff "$out/base.txt" "$out/new.txt" > "$out/diff.txt"; then echo "$sql: no difference"; else echo "DIFFERENT ($out/diff.txt):"; cut -c1-600 "$out/diff.txt" | head -20; exit 1; fi
