#!/usr/bin/env bash
# T003 Task 3: the stock engine under real concurrency (two psql sessions; pgTAP runs in one session and cannot show this).
# Needs a migrated database and LOCAL_DB_URL (the CI local stack). It COMMITS its own fixture company, so run it on a throwaway
# database, after the pgTAP bundle.
#   1. negative control: two sessions that lock the items [A, B] and [B, A] by hand in that order DO deadlock (40P01);
#   2. private.lock_items with the same two orders: both sessions finish, nothing deadlocks;
#   3. the last piece sold from two sessions at the same moment: no deadlock, the balance ends at -1 and exactly one of the
#      two results carries NEGATIVE_STOCK, and the invariant balance = sum(moves) holds.
set -uo pipefail
: "${LOCAL_DB_URL:?set LOCAL_DB_URL}"
P=(psql "$LOCAL_DB_URL" -X -q -A -t -v ON_ERROR_STOP=1)
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

"${P[@]}" <<'SQL' || fail "fixture"
do $$
declare v_c uuid := gen_random_uuid(); v_b uuid := gen_random_uuid(); v_u uuid := gen_random_uuid(); v_w uuid; v_a uuid; v_i uuid;
begin
  insert into public.companies (id, name, status, trial_ends_at, max_branches) values (v_c, 'Concurrency', 'trial', now() + interval '14 days', 2);
  insert into public.branches (id, company_id, code, name_ar) values (v_b, v_c, 'B1', 'فرع');
  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales) values (v_c, v_b, 'W1', 'مخزن', 'normal', true) returning id into v_w;
  insert into public.units (id, company_id, name_ar) values (v_u, v_c, 'حبة');
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values ('00000000-0000-0000-0000-00000000000a', v_c, 'A', 'A', v_u),
                                                                                ('00000000-0000-0000-0000-00000000000b', v_c, 'B', 'B', v_u);
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000a', null, 1, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000b', null, 5, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  drop table if exists public.zz_concurrency;
  create table public.zz_concurrency (company uuid, branch uuid, wh uuid);
  insert into public.zz_concurrency values (v_c, v_b, v_w);
end $$;
SQL
read -r C B W < <("${P[@]}" -F ' ' -c "select company, branch, wh from public.zz_concurrency")
A=00000000-0000-0000-0000-00000000000a
BB=00000000-0000-0000-0000-00000000000b

# ---------------------------------------------------------------- 1. negative control: hand locks in opposite order deadlock
"${P[@]}" -c "begin; select 1 from public.items where id = '$A' for update; select pg_sleep(1.5); select 1 from public.items where id = '$BB' for update; commit;" >"$T/n1.out" 2>"$T/n1.err" & p1=$!
"${P[@]}" -c "begin; select 1 from public.items where id = '$BB' for update; select pg_sleep(1.5); select 1 from public.items where id = '$A' for update; commit;" >"$T/n2.out" 2>"$T/n2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
if [ $((r1 + r2)) -eq 0 ] || ! cat "$T/n1.err" "$T/n2.err" | grep -q "deadlock detected"; then
  fail "negative control: expected one of the two opposite-order sessions to die with a deadlock (exit $r1/$r2)"
fi
echo "ok - control: items locked by hand in opposite orders deadlock (as expected)"

# ---------------------------------------------------------------- 2. lock_items: [A,B] and [B,A]
mv_sql() { # item
  echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, -1, null, 'sale', 'conc', gen_random_uuid(), null, now())::text;"
}
"${P[@]}" -c "begin; select private.lock_items(array['$A', '$BB']::uuid[]); select pg_sleep(1.5); $(mv_sql $A) $(mv_sql $BB) commit;" >"$T/l1.out" 2>"$T/l1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; select private.lock_items(array['$BB', '$A']::uuid[]); select pg_sleep(0.2); $(mv_sql $BB) $(mv_sql $A) commit;" >"$T/l2.out" 2>"$T/l2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "lock_items [A,B] / [B,A]: a session failed: $(cat "$T/l1.err" "$T/l2.err")"
echo "ok - lock_items [A,B] and [B,A]: both finished, no deadlock"

# ---------------------------------------------------------------- 3. the last piece from two devices
# item A holds 1 - 1 (session 1 above) - 1 (session 2 above) = -1; reset it to exactly 1 with a receipt of 2 first
"${P[@]}" -c "select private.apply_stock_move('$C', '$B', '$W', '$A', null, 2, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());" >/dev/null || fail "refill"
before=$("${P[@]}" -c "select coalesce(sum(qty), 0) from public.stock_balances where item_id = '$A'")
[ "$before" = "1.000000" ] || fail "expected a balance of 1 before the race, got $before"
for n in 1 2; do
  "${P[@]}" -c "begin; select private.lock_items(array['$A']::uuid[]); select pg_sleep(1); $(mv_sql $A) commit;" >"$T/s$n.out" 2>"$T/s$n.err" &
  eval "p$n=\$!"
  sleep 0.3
done
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "last piece: a session failed: $(cat "$T/s1.err" "$T/s2.err")"
after=$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$A'")
[ "$after" = "-1.000000" ] || fail "last piece: the balance should end at -1, got $after"
neg=$(cat "$T/s1.out" "$T/s2.out" | grep -c NEGATIVE_STOCK || true)
[ "$neg" = "1" ] || fail "last piece: exactly one result should carry NEGATIVE_STOCK, got $neg"
bad=$("${P[@]}" -c "select count(*) from (select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves group by 1, 2, 3
                     except select item_id, warehouse_id, batch_id, qty from public.stock_balances) x")
[ "$bad" = "0" ] || fail "balance != sum(moves) after the race"
echo "ok - last piece sold from two sessions: balance -1, one NEGATIVE_STOCK warning, no deadlock, balance = sum(moves)"
