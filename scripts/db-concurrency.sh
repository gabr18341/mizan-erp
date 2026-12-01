#!/usr/bin/env bash
# T003 Task 3: the stock engine under real concurrency (two psql sessions; pgTAP runs in one session and cannot show this).
# Needs a migrated database and LOCAL_DB_URL (the CI local stack). It COMMITS its own fixture company, so run it on a throwaway
# database, after the pgTAP bundle.
#   1. negative control: two sessions that lock the items [A, B] and [B, A] by hand in that order DO deadlock (40P01);
#   2. private.lock_items with the same two orders: both sessions finish, nothing deadlocks;
#   3. the last piece sold from two sessions at the same moment: no deadlock, the balance ends at -1 and exactly one of the
#      two results carries NEGATIVE_STOCK, and the invariant balance = sum(moves) holds;
#   4. (R18) a move WITHOUT lock_items racing item_upsert(track_batches = true), in both orders: the engine locks the item itself
#      (FOR NO KEY UPDATE), so the move is refused (batch_id/required) or item_upsert is refused (IN_USE has_moves), never both
#      applied. (b) is made deterministic with a fixture trigger that pauses the move after the engine read the item and before it
#      writes anything: without the engine's item lock item_upsert slips in and both are applied (shown red by removing the lock);
#   5. a cost-difference entry racing fiscal_period_close: the move waits for the period lock, then is refused with PERIOD_CLOSED
#      and nothing is written;
#   6. (I-N1) two documents that each insert a row referencing the SAME item (a batch: FOR KEY SHARE on the item) and then call
#      the engine, one without and one with lock_items: both commit, no deadlock (FOR UPDATE on the item row would deadlock them).
set -uo pipefail
: "${LOCAL_DB_URL:?set LOCAL_DB_URL}"
P=(psql "$LOCAL_DB_URL" -X -q -A -t -v ON_ERROR_STOP=1)
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

"${P[@]}" <<'SQL' || fail "fixture"
do $$
declare
  v_o uuid := gen_random_uuid(); r jsonb; v_c uuid; v_b uuid; v_w uuid; v_u uuid; v_p uuid;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (v_o, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'concurrency@x.test', now(), now());
  insert into public.profiles (user_id, full_name) values (v_o, 'concurrency') on conflict (user_id) do nothing;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_o::text, 'role', 'authenticated')::text, true);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'Concurrency',
         'branch_name', 'فرع', 'activity_type', 'supermarket'));
  perform set_config('request.jwt.claims', '', true);
  v_c := (r ->> 'company_id')::uuid; v_b := (r ->> 'branch_id')::uuid;
  select id into v_w from public.warehouses where company_id = v_c and kind = 'normal';
  select id into v_u from public.units where company_id = v_c and name_ar = 'حبة';
  select id into v_p from public.fiscal_periods
   where company_id = v_c and start_date <= (now() at time zone 'Africa/Khartoum')::date and end_date >= (now() at time zone 'Africa/Khartoum')::date;
  insert into public.items (id, company_id, code, name_ar, base_unit_id) values
    ('00000000-0000-0000-0000-00000000000a', v_c, 'A', 'A', v_u), ('00000000-0000-0000-0000-00000000000b', v_c, 'B', 'B', v_u),
    ('00000000-0000-0000-0000-0000000000a1', v_c, 'R1', 'R1', v_u), ('00000000-0000-0000-0000-0000000000a2', v_c, 'R2', 'R2', v_u),
    ('00000000-0000-0000-0000-0000000000a3', v_c, 'NEG', 'NEG', v_u),
    ('00000000-0000-0000-0000-0000000000a4', v_c, 'D1', 'D1', v_u), ('00000000-0000-0000-0000-0000000000a5', v_c, 'D2', 'D2', v_u);
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000a', null, 1, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-00000000000b', null, 5, 10, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-0000000000a3', null, 10, 100, 'purchase_receipt', 'fixture', gen_random_uuid(), null, now());
  perform private.apply_stock_move(v_c, v_b, v_w, '00000000-0000-0000-0000-0000000000a3', null, -15, null, 'sale', 'fixture', gen_random_uuid(), null, now());
  drop table if exists public.zz_concurrency;
  create table public.zz_concurrency (company uuid, branch uuid, wh uuid, owner uuid, period uuid);
  insert into public.zz_concurrency values (v_c, v_b, v_w, v_o, v_p);
  -- a fixture hook: with the GUC zz.pause = '1' the first cost-row insert of a move sleeps (after the engine read the item,
  -- before it wrote anything)
  create or replace function public.zz_pause() returns trigger language plpgsql as $f$
  begin
    if current_setting('zz.pause', true) = '1' then perform pg_sleep(1.5); end if;
    return new;
  end $f$;
  drop trigger if exists zz_pause on public.item_costs;
  create trigger zz_pause before insert on public.item_costs for each row execute function public.zz_pause();
end $$;
SQL
read -r C B W O PER < <("${P[@]}" -F ' ' -c "select company, branch, wh, owner, period from public.zz_concurrency")
CLAIMS="select set_config('request.jwt.claims', '{\"sub\":\"$O\",\"role\":\"authenticated\"}', true);"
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

# ---------------------------------------------------------------- 4. R18: the engine locks the item itself
R1=00000000-0000-0000-0000-0000000000a1
R2=00000000-0000-0000-0000-0000000000a2
mv_in() { echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, 5, 10, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text;"; }
# 4a. item_upsert(track_batches = true) first and slow; a batch-less move (no lock_items) starts behind it
"${P[@]}" -c "begin; $CLAIMS select public.item_upsert('$C', '{\"id\":\"$R1\",\"track_batches\":true}'::jsonb)::text; select pg_sleep(1.5); commit;" >"$T/u1.out" 2>"$T/u1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; $(mv_in $R1) commit;" >"$T/u2.out" 2>"$T/u2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "4a: item_upsert failed: $(cat "$T/u1.err")"
[ $r2 -ne 0 ] && grep -q "VALIDATION_FAILED" "$T/u2.err" && grep -q "required" "$T/u2.err" || fail "4a: the batch-less move should be refused with batch_id/required, got: $(cat "$T/u2.out" "$T/u2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$R1'")" = "0" ] || fail "4a: a move was written for a batch-tracked item without a batch"
echo "ok - R18 (a): item_upsert(track_batches) first: the move without lock_items is refused (batch_id/required), nothing written"
# 4b. a move first, paused by the fixture hook after the engine read the item and before it wrote anything;
# item_upsert(track_batches = true) starts behind it
"${P[@]}" -c "begin; set local zz.pause = '1'; $(mv_in $R2) commit;" >"$T/v1.out" 2>"$T/v1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; $CLAIMS select public.item_upsert('$C', '{\"id\":\"$R2\",\"track_batches\":true}'::jsonb)::text; commit;" >"$T/v2.out" 2>"$T/v2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "4b: the move failed: $(cat "$T/v1.err")"
[ $r2 -ne 0 ] && grep -q "IN_USE" "$T/v2.err" || fail "4b: item_upsert should be refused with IN_USE, got: $(cat "$T/v2.out" "$T/v2.err")"
[ "$("${P[@]}" -c "select track_batches from public.items where id = '$R2'")" = "f" ] || fail "4b: track_batches changed under a move"
echo "ok - R18 (b): a move first: item_upsert(track_batches) is refused (IN_USE has_moves)"

# ---------------------------------------------------------------- 5. a cost-difference entry racing fiscal_period_close
NEG=00000000-0000-0000-0000-0000000000a3
moves_before=$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$NEG'")
"${P[@]}" -c "begin; $CLAIMS select public.fiscal_period_close('$C', '$PER')::text; select pg_sleep(1.5); commit;" >"$T/c1.out" 2>"$T/c1.err" & p1=$!
sleep 0.5
"${P[@]}" -c "begin; select private.apply_stock_move('$C', '$B', '$W', '$NEG', null, 10, 130, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text; commit;" >"$T/c2.out" 2>"$T/c2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] || fail "5: fiscal_period_close failed: $(cat "$T/c1.err")"
[ $r2 -ne 0 ] && grep -q "PERIOD_CLOSED" "$T/c2.err" || fail "5: the move should be refused with PERIOD_CLOSED once the period closes, got: $(cat "$T/c2.out" "$T/c2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$NEG'")" = "$moves_before" ] || fail "5: a move was written after PERIOD_CLOSED"
[ "$("${P[@]}" -c "select sum(qty) from public.stock_balances where item_id = '$NEG'")" = "-5.000000" ] || fail "5: the balance changed"
echo "ok - period lock: a cost-difference entry waiting behind fiscal_period_close is refused with PERIOD_CLOSED, nothing written"

# ---------------------------------------------------------------- 6. documents that insert an item-referencing row first (I-N1)
D1=00000000-0000-0000-0000-0000000000a4
D2=00000000-0000-0000-0000-0000000000a5
mv_d() { echo "select private.apply_stock_move('$C', '$B', '$W', '$1', null, 5, 10, 'purchase_receipt', 'conc', gen_random_uuid(), null, now())::text;"; }
ins_batch() { echo "insert into public.batches (company_id, item_id, batch_no) values ('$C', '$1', '$2');"; }
# 6a. both without lock_items
"${P[@]}" -c "begin; $(ins_batch $D1 X1) select pg_sleep(1.5); $(mv_d $D1) commit;" >"$T/d1.out" 2>"$T/d1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(ins_batch $D1 X2) select pg_sleep(0.3); $(mv_d $D1) commit;" >"$T/d2.out" 2>"$T/d2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "6a: two documents that insert a batch of the same item and then call the engine must both commit: $(cat "$T/d1.err" "$T/d2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$D1'")" = "2" ] || fail "6a: expected 2 moves"
# 6b. both with lock_items after the insert
"${P[@]}" -c "begin; $(ins_batch $D2 X1) select pg_sleep(1.5); select private.lock_items(array['$D2']::uuid[]); $(mv_d $D2) commit;" >"$T/e1.out" 2>"$T/e1.err" & p1=$!
sleep 0.4
"${P[@]}" -c "begin; $(ins_batch $D2 X2) select pg_sleep(0.3); select private.lock_items(array['$D2']::uuid[]); $(mv_d $D2) commit;" >"$T/e2.out" 2>"$T/e2.err" & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
[ $r1 -eq 0 ] && [ $r2 -eq 0 ] || fail "6b: same with lock_items: both must commit: $(cat "$T/e1.err" "$T/e2.err")"
[ "$("${P[@]}" -c "select count(*) from public.stock_moves where item_id = '$D2'")" = "2" ] || fail "6b: expected 2 moves"
echo "ok - I-N1: two documents that insert a batch of the same item and then call the engine (with and without lock_items) both commit, no deadlock"
