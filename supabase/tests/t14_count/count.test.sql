-- T014-1 (migration 20270127000001): a count line is compared with the book at the moment THAT line was counted.
--   cnt_01 the cases of the design with their exact numbers, «difference / balance after the post»; the review said the same before the post
--   cnt_02 the three cases the rule cannot know, pinned AS THEY ARE (wrong against the shelf): a change of the rule shows here
--   cnt_03 T012: reserved goods, delivery notes and a reversal during a count; below what is reserved
--   cnt_04 batches; an item that never moved; a balance below zero
--   cnt_05 the moment: after the start, one for the call, new when a line is saved again (the same number too), not for a replay
--   cnt_06 the warnings before the post: which till, which sales, who is told
--   cnt_07 a late till sale: accepted, the review, the bell, who sees it, the correction ends it
--   cnt_08 who may close it without a new count, and the audit
--   cnt_09 by item and warehouse; beside another review of the same sale; the latest count is named
--   cnt_10 the review: who may ask, what it says of a count in progress; the functions' security
--   cnt_11 a document with no count: the review and the bell stay empty, the till's answer is what it was
--   cnt_12 a cancellation or a reversal takes the clock of the move it reverses: every kind, back-dated and not, the chains, and what is not a reversal
--   cnt_13 the accepted cost of that rule, pinned AS IT IS, and what the review says of it
--   cnt_14 a till whose clock is known to run behind: no false alert; a real late sale is still told
-- pgTAP runs in one transaction: now() stands still and clock_timestamp() goes on, so every time that must lie between two steps is taken with the latter.
-- The company's time zone is one where it is midday (tests.dd_noon): no case depends on the hour or the zone of the run.
-- Helpers: tests.pos_* (pos), tests.dld_* (t12_delivery), tests.cn_* / tr_* / stk_* / dd_* (inventory).

-- X1: 100 at 10 in the main warehouse (the tills' sales warehouse); Y1 with batches, empty
create or replace function tests.cnt_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.pos_new(p_email); c uuid := tests.tr_k(r, 'company');
begin
  perform tests.dd_noon(c);
  perform tests.stk_neg_off(c, 'true');
  perform tests.as_user(tests.tr_k(r, 'user'));
  r := r || jsonb_build_object('x', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'X1'), 'y', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Y1', true));
  perform tests.tr_stock(r, 'w', 'x', 100, 10);
  return r;
end $$;
create or replace function tests.cnt_start(r jsonb, p_item text default 'x', p_user text default 'user')
returns uuid language sql as $$ select tests.cn_start(r, p_user, 'w', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, p_item)))) $$;
create or replace function tests.cnt_rec(r jsonb, p_count uuid, p_qty numeric, p_item text default 'x', p_batch uuid default null)
returns void language plpgsql as $$ begin perform tests.cn_rec(r, 'user', p_count, jsonb_build_array(tests.cn_l(tests.tr_k(r, p_item), p_qty, p_batch))); end $$;
-- goods in (+) or out (-), with their entry; p_days: the document is dated that many days ago and entered now
create or replace function tests.cnt_mv(r jsonb, p_qty numeric, p_type text default null, p_days int default 0, p_item text default 'x', p_batch uuid default null)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); m uuid := tests.tr_k(r, 'main'); v jsonb;
begin
  v := tests.stk_move(c, m, tests.tr_k(r, 'w'), tests.tr_k(r, p_item), p_batch, p_qty, case when p_qty > 0 then 10 end, p_type, clock_timestamp() - make_interval(days => p_days));
  perform tests.stk_post(c, m, v, case when p_qty > 0 then 'opening_balance' else 'cogs' end);
end $$;
-- a sale as the till keeps it (not sent yet); p_at: what its clock says
create or replace function tests.cnt_sale(r jsonb, p_n int, p_qty numeric, p_at timestamptz default clock_timestamp(), p_item text default 'x', p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select tests.pos_inv(r, 't1', p_n, jsonb_build_array(tests.pos_l(tests.tr_k(r, p_item), p_qty, 100)), p_qty * 100, null, jsonb_build_object('client_created_at', p_at) || p_extra) $$;
create or replace function tests.cnt_up(r jsonb, p_doc jsonb)
returns jsonb language sql as $$ select tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(p_doc))) -> 'results' -> 0 $$;
create or replace function tests.cnt_bal(r jsonb, p_item text default 'x')
returns numeric language sql as $$ select trim_scale(tests.pos_qty(tests.tr_k(r, 'w'), tests.tr_k(r, p_item))) $$;
create or replace function tests.cnt_review(r jsonb, p_count uuid, p_user text default 'user')
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.stock_count_review(tests.tr_k(r, 'company'), p_count);
  perform tests.as_postgres();
  return v;
end $$;
-- sends, reviews and posts: «difference / balance» of each counted line (in the order of the batches), then what the review said if it differs
create or replace function tests.cnt_end(r jsonb, p_count uuid)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v jsonb; v_said text; v_did text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_submit(c, p_count);
  v := tests.cnt_review(r, p_count);
  select string_agg(trim_scale((e ->> 'diff_qty')::numeric) || ' / ' || trim_scale((e ->> 'final_qty')::numeric), ', ' order by b.batch_no) into v_said
    from jsonb_array_elements(v -> 'lines') e join public.stock_count_lines l on l.id = (e ->> 'line_id')::uuid left join public.batches b on b.id = l.batch_id;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_post(c, p_count);
  perform tests.as_postgres();
  -- each post has its own moment, as in life (now() is one for the whole test)
  update public.stock_counts set posted_at = clock_timestamp() where id = p_count;
  select string_agg(trim_scale(l.diff_qty) || ' / ' || trim_scale(coalesce(s.qty, 0)), ', ' order by b.batch_no) into v_did
    from public.stock_count_lines l join public.stock_counts k on k.id = l.count_id left join public.batches b on b.id = l.batch_id
    left join public.stock_balances s on s.warehouse_id = k.warehouse_id and s.item_id = l.item_id and s.batch_id is not distinct from l.batch_id
   where l.count_id = p_count and l.counted_qty is not null;
  if exists (select 1 from public.stock_count_lines l where l.count_id = p_count and l.counted_qty <> l.book_qty_at_start + l.moves_after_qty + l.diff_qty) then
    v_did := v_did || ' BOOK + MOVES + DIFFERENCE <> COUNTED';
  end if;
  return v_did || case when v_said = v_did then '' else ' REVIEW SAID ' || coalesce(v_said, 'nothing') end;
end $$;

-- ------------------------------------------------------------------ 01 the cases
create or replace function tests.test_cnt_01_cases()
returns setof text language plpgsql as $t$
declare r jsonb; k uuid; s jsonb; s2 jsonb;
begin
  r := tests.cnt_new('cnt01a@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 98); perform tests.cnt_mv(r, -21);
  return next is(tests.cnt_end(r, k), '-2 / 77', '1. the owner''s case: counted 98 of 100, then 21 go out');
  return query select * from tests.stk_ties(tests.tr_k(r, 'company'), 'case 1: ');
  return next is(tests.cn_entry_lines(tests.cn_entry(tests.tr_k(r, 'company'), k)), '1141:C:20 5114:D:20', 'the loss of 2 at 10 is booked, and no gain');

  r := tests.cnt_new('cnt01b@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 98); perform tests.cnt_mv(r, -5); perform tests.cnt_rec(r, k, 93); perform tests.cnt_mv(r, -3);
  return next is(tests.cnt_end(r, k), '-2 / 90', '2. a line saved twice: the second moment is the one');

  r := tests.cnt_new('cnt01c@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_mv(r, -4); perform tests.cnt_rec(r, k, 96); perform tests.cnt_mv(r, -6);
  return next is(tests.cnt_end(r, k), '0 / 90', '3. a sale before the line and one after it');

  r := tests.cnt_new('cnt01d@x.test'); k := tests.cnt_start(r);
  s := tests.cnt_sale(r, 1, 5); perform tests.cnt_rec(r, k, 95); perform tests.cnt_up(r, s);
  return next is(tests.cnt_end(r, k), '0 / 95', '4. an offline sale before the counting, uploaded before the post');

  r := tests.cnt_new('cnt01e@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 98); perform tests.cnt_up(r, tests.cnt_sale(r, 1, 5));
  return next is(tests.cnt_end(r, k), '-2 / 93', '4b. a till sale after the counting');

  r := tests.cnt_new('cnt01f@x.test');
  s := tests.cnt_sale(r, 1, 5); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 95); perform tests.cnt_up(r, s);
  return next is(tests.cnt_end(r, k), '0 / 95', '4c. an offline sale before the START of the count, uploaded before the post');

  r := tests.cnt_new('cnt01g@x.test'); k := tests.cnt_start(r);
  s := tests.cnt_sale(r, 1, 5); perform tests.cnt_rec(r, k, 95);
  return next is(tests.cnt_end(r, k), '-5 / 95', '5. an offline sale before the counting, not uploaded yet: the count finds 5 missing');
  perform tests.cnt_up(r, s);
  return next is(tests.cnt_bal(r), 90::numeric, '... and it leaves again when it comes (the alert: cnt_07)');

  r := tests.cnt_new('cnt01h@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 98); perform tests.cnt_up(r, tests.cnt_sale(r, 1, 5, clock_timestamp() + interval '3 hours'));
  return next is(tests.cnt_end(r, k), '-2 / 93', '6a. a device clock three hours ahead, a sale after the counting: its arrival is the clock');

  r := tests.cnt_new('cnt01i@x.test'); k := tests.cnt_start(r);
  s := tests.cnt_sale(r, 1, 5, clock_timestamp() - interval '1 day'); perform tests.cnt_rec(r, k, 95); perform tests.cnt_up(r, s);
  return next is(tests.cnt_end(r, k), '0 / 95', '7b. a device clock a day behind, an offline sale before the counting');

  r := tests.cnt_new('cnt01j@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 110); perform tests.cnt_mv(r, 10, 'purchase_receipt', 2);
  return next is(tests.cnt_end(r, k), '0 / 110', '8a. ten that came two days ago, on the shelf, entered after the counting: seen by the counter');
  r := tests.cnt_new('cnt01k@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 95); perform tests.cnt_mv(r, -5, 'manual_issue', 2);
  return next is(tests.cnt_end(r, k), '0 / 95', '8b. five that left two days ago, entered after the counting');
  r := tests.cnt_new('cnt01l@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 100); perform tests.cnt_mv(r, 10, 'purchase_receipt');
  return next is(tests.cnt_end(r, k), '0 / 110', '8c. ten that came after the counting, entered today');

  r := tests.cnt_new('cnt01m@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_mv(r, -7, 'transfer_out'); perform tests.cnt_rec(r, k, 93); perform tests.cnt_mv(r, 3, 'transfer_in'); perform tests.cnt_mv(r, -4, 'transfer_out');
  return next is(tests.cnt_end(r, k), '0 / 92', '10. transfers: 7 out before the line, 3 in and 4 out after it');

  -- the line says what moved up to the counting; the review says what moved after it
  r := tests.cnt_new('cnt01n@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_mv(r, -4); perform tests.cnt_rec(r, k, 96); perform tests.cnt_mv(r, -6);
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(tests.tr_k(r, 'company'), k);
  s := tests.cnt_review(r, k) -> 'lines' -> 0;
  return next is((select string_agg(x.k || ' ' || trim_scale((s ->> x.k)::numeric), ', ' order by x.n) from unnest(array['seen_qty', 'after_qty', 'diff_qty', 'balance_qty', 'final_qty']) with ordinality x(k, n)),
    'seen_qty -4, after_qty -6, diff_qty 0, balance_qty 90, final_qty 90', 'the review: what the counter saw, what moved after him, and what is left');
end $t$;

-- ------------------------------------------------------------------ 02 what no figure on the server can tell apart
create or replace function tests.test_cnt_02_known_limits()
returns setof text language plpgsql as $t$
declare r jsonb; k uuid; s jsonb;
begin
  r := tests.cnt_new('cnt02a@x.test'); k := tests.cnt_start(r);
  s := tests.cnt_sale(r, 1, 5, clock_timestamp() + interval '3 hours'); perform tests.cnt_rec(r, k, 95); perform tests.cnt_up(r, s);
  return next is(tests.cnt_end(r, k), '-5 / 90', 'KNOWN LIMIT 6b. a device clock ahead, an OFFLINE sale before the counting: 90, the shelf has 95');

  r := tests.cnt_new('cnt02b@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 98); perform tests.cnt_up(r, tests.cnt_sale(r, 1, 21, clock_timestamp() - interval '1 day'));
  return next is(tests.cnt_end(r, k), '19 / 98', 'KNOWN LIMIT 7a. a device clock a day behind, a sale after the counting: 98, the shelf has 77');

  r := tests.cnt_new('cnt02c@x.test'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 110); perform tests.cnt_mv(r, 10, 'purchase_receipt');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(tests.tr_k(r, 'company'), k);
  return next is((tests.cnt_review(r, k) -> 'lines' -> 0 ->> 'after_qty')::numeric, 10::numeric, 'KNOWN LIMIT 8d: the review shows the ten as moved after the counting');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_post(tests.tr_k(r, 'company'), k);
  return next is(tests.cnt_bal(r), 120::numeric, 'KNOWN LIMIT 8d. ten already on the shelf, entered after the counting and dated TODAY: 120, the shelf has 110');
end $t$;

-- ------------------------------------------------------------------ 03 goods sold and not delivered (T012)
create or replace function tests.test_cnt_03_deliveries()
returns setof text language plpgsql as $t$
declare r jsonb; k uuid; i uuid; n uuid; v jsonb;
begin
  r := tests.cnt_new('cnt03a@x.test'); k := tests.cnt_start(r);
  i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; perform tests.cnt_rec(r, k, 98); perform tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,10]]'));
  return next is(tests.cnt_end(r, k), '-2 / 88', '11. ten reserved and here when counted, delivered after');
  return next is(tests.stk_ledger(tests.tr_k(r, 'company')), tests.stk_value(tests.tr_k(r, 'company')), '... the books tie');

  r := tests.cnt_new('cnt03b@x.test'); k := tests.cnt_start(r);
  i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; perform tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,4]]'));
  perform tests.cnt_rec(r, k, 94); perform tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]'));
  return next is(tests.cnt_end(r, k), '-2 / 88', '11b. four delivered before the counting, six after');

  r := tests.cnt_new('cnt03c@x.test'); k := tests.cnt_start(r);
  i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,10]]')) ->> 'id')::uuid;
  perform tests.cnt_rec(r, k, 90); perform tests.dld_rev(r, 'user', n);
  return next is(tests.cnt_end(r, k), '-10 / 90', '11c. delivered before the counting, the note reversed after it: a correction of the record, so the ten that are not on the shelf are missing (cnt_13)');

  r := tests.cnt_new('cnt03d@x.test'); k := tests.cnt_start(r);
  perform tests.dld_sell(r, '[["x",90,50]]'); perform tests.cnt_rec(r, k, 88);
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(tests.tr_k(r, 'company'), k);
  v := public.stock_count_post(tests.tr_k(r, 'company'), k); perform tests.as_postgres();
  return next is((select w -> 'detail' ->> 'physical' || ' of ' || (w -> 'detail' ->> 'reserved') from jsonb_array_elements(v -> 'warnings') w where w ->> 'code' = 'BELOW_RESERVED'), '88 of 90', 'fewer than what is reserved: still said');
end $t$;

-- ------------------------------------------------------------------ 04 batches, no move, below zero
create or replace function tests.test_cnt_04_batches_and_edges()
returns setof text language plpgsql as $t$
declare r jsonb; c uuid; k uuid; b1 uuid; b2 uuid; v jsonb;
begin
  r := tests.cnt_new('cnt04a@x.test'); c := tests.tr_k(r, 'company');
  b1 := tests.stk_batch(c, tests.tr_k(r, 'y'), 'B1', '2091-01-01'); b2 := tests.stk_batch(c, tests.tr_k(r, 'y'), 'B2', '2092-01-01');
  perform tests.tr_stock(r, 'w', 'y', 20, 10, b1); perform tests.tr_stock(r, 'w', 'y', 20, 10, b2);
  k := tests.cnt_start(r, 'y');
  perform tests.cnt_rec(r, k, 19, 'y', b1); perform tests.cnt_mv(r, -5, 'sale', 0, 'y', b1); perform tests.cnt_mv(r, -3, 'sale', 0, 'y', b2);
  perform tests.cnt_rec(r, k, 17, 'y', b2); perform tests.cnt_mv(r, -2, 'sale', 0, 'y', b2);
  return next is(tests.cnt_end(r, k), '-1 / 14, 0 / 15', '9. each batch by its own moment');
  return query select * from tests.stk_ties(c, 'batches: ');

  r := tests.cnt_new('cnt04b@x.test'); perform tests.as_user(tests.tr_k(r, 'user'));
  r := r || jsonb_build_object('z', tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Z1'));
  k := tests.cnt_start(r, 'z'); perform tests.cnt_rec(r, k, 4, 'z');
  return next is(tests.cnt_end(r, k), '4 / 4', '12. an item that never moved, four found');

  r := tests.cnt_new('cnt04c@x.test'); c := tests.tr_k(r, 'company'); k := tests.cnt_start(r);
  perform tests.cnt_rec(r, k, 8); perform tests.cnt_mv(r, -95); perform tests.stk_neg_off(c);
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(c, k); v := public.stock_count_post(c, k);
  return next is(tests.cn_codes(v), 'NEGATIVE_STOCK', '13. counted 8, then 95 left, in a company that refuses negative stock: posted, and said');
  return next is(tests.cnt_bal(r), -87::numeric, '... 8 - 95');
end $t$;

-- ------------------------------------------------------------------ 05 the moment of counting
create or replace function tests.test_cnt_05_the_moment()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt05@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; t0 timestamptz; t1 timestamptz; t2 timestamptz; q uuid := gen_random_uuid(); v jsonb;
begin
  k := tests.cn_start(r, 'user', 'w', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, 'x'), tests.tr_k(r, 'a'))));
  t0 := clock_timestamp();
  v := jsonb_build_object('request_id', q, 'lines', jsonb_build_array(tests.cn_l(tests.tr_k(r, 'x'), 98), tests.cn_l(tests.tr_k(r, 'a'), 99), tests.cn_l(tests.tr_k(r, 'x'), 97)));
  perform tests.cn_rec(r, 'user', k, v); perform tests.as_postgres();
  select counted_at into t1 from public.stock_count_lines where count_id = k and item_id = tests.tr_k(r, 'x');
  return next ok(t1 > t0 and t1 < clock_timestamp(), 'counted_at is the clock at the save, not the start of the transaction');
  return next is((select count(distinct counted_at)::int from public.stock_count_lines where count_id = k), 1, 'one moment for the lines of one call');
  perform tests.cn_rec(r, 'user', k, v); perform tests.as_postgres();
  return next is((select counted_at from public.stock_count_lines where count_id = k and item_id = tests.tr_k(r, 'x')), t1, 'a replay keeps the moment');
  perform tests.cnt_rec(r, k, 97); perform tests.as_postgres();
  select counted_at into t2 from public.stock_count_lines where count_id = k and item_id = tests.tr_k(r, 'x');
  return next ok(t2 > t1, 'the same number saved again (another request): a new moment');
  return next is((select counted_at from public.stock_count_lines where count_id = k and item_id = tests.tr_k(r, 'a')), t1, '... of that line only');
end $t$;
create or replace function tests.test_cnt_05b_line_on_the_fly()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt05b@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; z uuid; t0 timestamptz;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); z := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Z1'); r := r || jsonb_build_object('z', z);
  k := tests.cn_start(r, 'user');
  perform tests.tr_stock(r, 'w', 'z', 6, 10);
  t0 := clock_timestamp(); perform tests.cnt_rec(r, k, 5, 'z'); perform tests.cnt_mv(r, -2, null, 0, 'z');
  perform tests.as_postgres();
  return next ok((select counted_at > t0 from public.stock_count_lines where count_id = k and item_id = z), 'a line that was not on the sheet: its moment');
  return next is(tests.cnt_end(r, k), '-1 / 3', '... six came after the start, five counted, two sold after');
end $t$;

-- ------------------------------------------------------------------ 06 before the post: the tills
create or replace function tests.cnt_shift(r jsonb, p_term text, p_open boolean default true)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  insert into public.pos_shifts (id, company_id, branch_id, terminal_id, cash_account_id, cashier_member_id, opened_at, opening_cash, status, closed_at, counted_cash, expected_cash)
  values (gen_random_uuid(), tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.tr_k(r, p_term), tests.tr_k(r, 'box'), tests.tr_k(r, 'cash_m'), now(), 0,
          case when p_open then 'open' else 'closed' end, case when not p_open then now() end, case when not p_open then 0 end, case when not p_open then 0 end);
end $$;
create or replace function tests.cnt_warn(r jsonb, p_count uuid, p_user text default 'user')
returns text language sql as $$
  select coalesce(string_agg(case w ->> 'code' when 'TILL_NOT_SYNCED' then 'TILLS ' || (select string_agg(t ->> 'code', '+' order by t ->> 'code') from jsonb_array_elements(w -> 'detail' -> 'terminals') t)
                                               else 'SALES ' || (w -> 'detail' ->> 'count') || ' ' || (w -> 'detail' -> 'numbers')::text end, ', ' order by w ->> 'code'), 'none')
    from jsonb_array_elements(tests.cnt_review(r, p_count, p_user) -> 'warnings') w $$;
create or replace function tests.test_cnt_06_warnings()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt06@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; k2 uuid; t timestamptz; v jsonb; s jsonb;
begin
  k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 98);
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(c, k);
  return next is(tests.cnt_warn(r, k), 'none', 'no till has an open shift: nothing to say');
  perform tests.cnt_shift(r, 't1'); perform tests.cnt_shift(r, 't2', false);
  return next is(tests.cnt_warn(r, k), 'TILLS MAIN1', 'an open shift that never uploaded; a closed one is not named');
  select l.counted_at into t from public.stock_count_lines l where l.count_id = k;
  update public.pos_terminals set last_sync_at = t - interval '1 second', last_seen_at = clock_timestamp() where id = tests.tr_k(r, 't1');
  return next is(tests.cnt_warn(r, k), 'TILLS MAIN1', 'uploaded before the last counted line (after the start or not): named, whatever it only read since');
  update public.pos_terminals set last_sync_at = t where id = tests.tr_k(r, 't1');
  return next is(tests.cnt_warn(r, k), 'none', 'uploaded since the last counted line: not named');
  update public.pos_terminals set last_sync_at = null, status = 'revoked' where id = tests.tr_k(r, 't1');
  return next is(tests.cnt_warn(r, k), 'none', 'a till that was stopped is not named');
  update public.pos_terminals set status = 'active' where id = tests.tr_k(r, 't1');

  -- a sale the server refused: a line that adds up to another total
  s := tests.cnt_sale(r, 7, 5, t - interval '1 minute') || '{"totals":{"total":1}}'::jsonb;
  return next is(tests.cnt_up(r, s) ->> 'status', 'rejected', 'a sale the server refuses');
  perform tests.as_postgres(); update public.pos_terminals set last_sync_at = null where id = tests.tr_k(r, 't1');
  return next is(tests.cnt_warn(r, k), 'TILLS MAIN1, SALES 1 ["MAIN1-000007"]', 'made before the last line and still waiting: named by its number');
  update public.sync_issues set payload = payload || jsonb_build_object('client_created_at', clock_timestamp()), created_at = clock_timestamp() where company_id = c;
  return next is(tests.cnt_warn(r, k), 'TILLS MAIN1', 'made after the last line: it will leave the stock rightly, not named');
  update public.sync_issues set payload = payload || jsonb_build_object('client_created_at', t - interval '1 minute') where company_id = c;

  -- who is told: the names of tills and sales are for who may post
  return next is(tests.cnt_warn(r, k, 'km_u'), 'none', 'a storekeeper sees the figures and no till');
  return next is(jsonb_array_length(tests.cnt_review(r, k, 'km_u') -> 'lines'), 1, '... the figures');
  return next is(tests.cnt_warn(r, k, 'mgr_u'), 'TILLS MAIN1, SALES 1 ["MAIN1-000007"]', 'the branch manager is told');
  -- a warehouse no till sells from
  perform tests.tr_stock(r, 'w2', 'x', 10, 10);
  k2 := tests.cn_start(r, 'user', 'w2', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, 'x')))); perform tests.cnt_rec(r, k2, 10);
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(c, k2);
  return next is(tests.cnt_warn(r, k2), 'none', 'another warehouse of the branch: no till sells from it');
  -- the post says the same and is not refused
  perform tests.as_user(tests.tr_k(r, 'user')); v := public.stock_count_post(c, k); perform tests.as_postgres();
  return next is(tests.cn_codes(v), 'TILL_NOT_SYNCED,TILL_SALES_WAITING', 'the post says them too, and posts');
  return next is(v ->> 'status', 'posted', '... posted');
  return next is(v -> 'warnings' -> 0 -> 'detail' -> 'terminals' -> 0 ->> 'code', 'MAIN1', '... with the till''s code');
end $t$;

-- ------------------------------------------------------------------ 07 a till sale that comes after the post
create or replace function tests.cnt_bell(r jsonb, p_user text, p_filters jsonb default '{}'::jsonb)
returns text language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.alerts_counts(tests.tr_k(r, 'company'), p_filters);
  perform tests.as_postgres();
  return coalesce(v ->> 'count_late_sales', 'absent');
end $$;
create or replace function tests.cnt_late(r jsonb, p_user text)
returns text language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.stock_count_late_sales(tests.tr_k(r, 'company'));
  perform tests.as_postgres();
  return coalesce((select string_agg((x ->> 'sales') || ' sale(s):' || (select string_agg(i.code || ' ' || (y ->> 'qty'), '+' order by i.code) from jsonb_array_elements(x -> 'items') y join public.items i on i.id = (y ->> 'item_id')::uuid), ', ')
                     from jsonb_array_elements(v -> 'counts') x), 'none');
end $$;
create or replace function tests.test_cnt_07_late_sale()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt07@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; k2 uuid; s1 jsonb; s2 jsonb; s3 jsonb; o jsonb; i public.sync_issues%rowtype;
begin
  k := tests.cnt_start(r, 'x', 'mgr_u'); s1 := tests.cnt_sale(r, 1, 5); s2 := tests.cnt_sale(r, 2, 1); perform tests.cnt_rec(r, k, 94);
  return next is(tests.cnt_end(r, k), '-6 / 94', 'two offline sales of 6 in all: the count finds 6 missing');
  perform tests.as_postgres(); update public.stock_counts set posted_by = tests.tr_k(r, 'mgr_u') where id = k;       -- the branch manager posted it
  return next is(tests.cnt_bell(r, 'user') || ' ' || tests.cnt_bell(r, 'mgr_u'), 'absent absent', 'nothing late yet: no key');
  o := tests.cnt_up(r, s1);
  return next is(o ->> 'status', 'posted', 'the late sale is accepted');
  return next is(tests.cn_codes(o), 'SALE_BEFORE_COUNT', '... and says it was made before the count');
  return next is(tests.cnt_bal(r), 89::numeric, '... it leaves the stock again');
  select * into i from public.sync_issues where company_id = c;
  return next is(i.kind || ' ' || i.status || ' ' || i.error_code, 'review open SALE_BEFORE_COUNT', 'an open review on the board');
  return next is(i.error_detail -> 'warnings' -> 0 -> 'detail' -> 'counts', jsonb_build_array(jsonb_build_object('count_id', k, 'number', (select number from public.stock_counts where id = k),
    'items', jsonb_build_array(jsonb_build_object('item_id', r -> 'x', 'qty', 5)))), '... naming the count, the item and the quantity');
  perform tests.cnt_up(r, s2);
  return next is(tests.cnt_late(r, 'user'), '2 sale(s):X1 6', 'the second joins: one count, two sales, six pieces');
  return next is(tests.cnt_bell(r, 'user'), '1', 'the bell of the owner: one count to correct');
  return next is(tests.cnt_bell(r, 'mgr_u') || ' ' || tests.cnt_late(r, 'mgr_u'), '1 2 sale(s):X1 6', 'who posted it');
  return next is(tests.cnt_bell(r, 'mgr2_u') || ' ' || tests.cnt_late(r, 'mgr2_u'), 'absent none', 'another manager: no key, no row');
  return next is(tests.cnt_bell(r, 'km_u') || ' ' || tests.cnt_late(r, 'km_u'), 'absent none', 'a storekeeper: no key, no row');
  return next is(tests.cnt_bell(r, 'user', jsonb_build_object('branch_ids', jsonb_build_array(r -> 'b'))), 'absent', 'asked for another branch: none there');
  return next is(tests.cnt_up(r, s1) ->> 'status', 'duplicate', 'sent again: a duplicate, no second alert');
  return next is(tests.cnt_late(r, 'user'), '2 sale(s):X1 6', '... the same figures');

  -- a sale made AFTER the counting that comes late is right as it is
  s3 := tests.cnt_sale(r, 3, 2);
  return next is(tests.cn_codes(tests.cnt_up(r, s3)), '', 'a sale after the counting: no alert');

  -- the correction: the shelf has 94 - 2 = 92, the book 100 - 6 - 6 - 2 + ... = 86
  return next is(tests.cnt_bal(r), 86::numeric, 'the book says 86, the shelf 92');
  k2 := tests.cnt_start(r); perform tests.cnt_rec(r, k2, 92);
  return next is(tests.cnt_bell(r, 'user'), '1', 'a new count that is not posted: still told');
  return next is(tests.cnt_end(r, k2), '6 / 92', 'the correction puts the six back');
  return next is(tests.cnt_bell(r, 'user') || ' ' || tests.cnt_bell(r, 'mgr_u') || ' ' || tests.cnt_late(r, 'user'), 'absent absent none', '... and ends the alert');
  return query select * from tests.stk_ties(c, 'corrected: ');
end $t$;

-- ------------------------------------------------------------------ 08 closing it without a new count
create or replace function tests.test_cnt_08_dismissal()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt08@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; s jsonb; s2 jsonb; i uuid; i2 uuid; acc uuid;
begin
  acc := tests.create_user('acc.cnt08@x.test'); perform tests.add_member(c, acc, 'accountant', null); r := r || jsonb_build_object('acc_u', acc);
  k := tests.cnt_start(r); s := tests.cnt_sale(r, 1, 5); s2 := tests.cnt_sale(r, 2, 1); perform tests.cnt_rec(r, k, 94); perform tests.cnt_end(r, k);
  i := (tests.cnt_up(r, s) ->> 'issue_id')::uuid; i2 := (tests.cnt_up(r, s2) ->> 'issue_id')::uuid;
  perform tests.as_user(acc);
  return next is(tests.inv_err(format('select public.sync_issue_resolve(%L, %L, ''accept'')', c, i)), '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.count.post"}}'::jsonb,
    'an accountant closes other reviews, not this one');
  perform tests.as_postgres();
  return next is(tests.cnt_late(r, 'user'), '2 sale(s):X1 6', '... it stays');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(public.sync_issue_resolve(c, i, 'accept', null, 'عُدّ باليد') ->> 'resolution', 'reviewed', 'a member who may post counts closes it');
  perform tests.as_postgres();
  return next is(tests.cnt_late(r, 'user'), '1 sale(s):X1 1', '... that sale is gone, the other stays');
  return next is((select a.new_data -> 'warnings' -> 0 ->> 'code' || ' ' || (a.new_data ->> 'action') || ' ' || (a.new_data ->> 'note') from audit.log a where a.company_id = c and a.record_id = i and a.action = 'sync_issue_resolve'),
    'SALE_BEFORE_COUNT accept عُدّ باليد', '... and it is in the audit, with what was closed and why');
  -- once a new count covers the item, whoever closes reviews may close this one
  k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 94); perform tests.cnt_end(r, k);
  perform tests.as_user(acc);
  return next is(public.sync_issue_resolve(c, i2, 'accept') ->> 'resolution', 'reviewed', 'corrected: the accountant may close it');
  perform tests.as_postgres();
end $t$;

-- ------------------------------------------------------------------ 09 what makes an alert
create or replace function tests.test_cnt_09_which_sales()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt09@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; k2 uuid; s jsonb; s2 jsonb; s3 jsonb; s4 jsonb; o jsonb; b1 uuid; b2 uuid;
begin
  s := tests.cnt_sale(r, 1, 1); s2 := tests.cnt_sale(r, 2, 1, clock_timestamp(), 'a'); s3 := tests.cnt_sale(r, 3, 1);
  -- another warehouse, a cancelled count, a line not counted
  perform tests.tr_stock(r, 'w2', 'x', 10, 10);
  k := tests.cn_start(r, 'user', 'w2', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, 'x')))); perform tests.cnt_rec(r, k, 10); perform tests.cnt_end(r, k);
  k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 99); perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_cancel(c, k);
  return next is(tests.cn_codes(tests.cnt_up(r, s)), '', 'a count of another warehouse and a cancelled one: no alert');
  k := tests.cn_start(r, 'user', 'w', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, 'x'), tests.tr_k(r, 'a')))); perform tests.cnt_rec(r, k, 98); perform tests.cnt_end(r, k);
  return next is(tests.cn_codes(tests.cnt_up(r, s2)), '', 'an item whose line was not counted: no alert');
  -- two posted counts: the latest is named
  k2 := tests.cnt_start(r); perform tests.cnt_rec(r, k2, 98); perform tests.cnt_end(r, k2);
  o := tests.cnt_up(r, s3); perform tests.as_postgres();
  return next is((select w -> 'detail' -> 'counts' -> 0 ->> 'count_id' from jsonb_array_elements(o -> 'warnings') w where w ->> 'code' = 'SALE_BEFORE_COUNT'), k2::text, 'the latest posted count is the one to correct');
  -- beside another review: a device day before a posted count's day moves the date (STOCK_DATE_MOVED), and the alert joins that issue
  s4 := tests.cnt_sale(r, 4, 1, clock_timestamp() - interval '1 day'); o := tests.cnt_up(r, s4); perform tests.as_postgres();
  return next is((select string_agg(w ->> 'code', ',' order by w ->> 'code') from public.sync_issues i, jsonb_array_elements(i.error_detail -> 'warnings') w where i.id = (o ->> 'issue_id')::uuid),
    'SALE_BEFORE_COUNT,STOCK_DATE_MOVED', 'one issue holds both codes');
  -- the batch the upload picks may be another than the one counted
  b1 := tests.stk_batch(c, tests.tr_k(r, 'y'), 'B1', '2091-01-01'); b2 := tests.stk_batch(c, tests.tr_k(r, 'y'), 'B2', '2092-01-01');
  perform tests.tr_stock(r, 'w', 'y', 3, 10, b1); perform tests.tr_stock(r, 'w', 'y', 20, 10, b2);
  s := tests.cnt_sale(r, 5, 2, clock_timestamp(), 'y'); k := tests.cnt_start(r, 'y'); perform tests.cnt_rec(r, k, 18, 'y', b2); perform tests.cnt_end(r, k);
  o := tests.cnt_up(r, s); perform tests.as_postgres();
  return next is((select b.batch_no from public.stock_moves m join public.batches b on b.id = m.batch_id where m.source_id = (o ->> 'id')::uuid), 'B1', 'two sold from B2 and counted there; the upload takes them from B1');
  return next is(tests.cn_codes(o), 'SALE_BEFORE_COUNT', '... told all the same: by item');
  -- a correction that leaves a batch uncounted does not end it
  k := tests.cnt_start(r, 'y'); perform tests.cnt_rec(r, k, 18, 'y', b2); perform tests.cnt_end(r, k);
  return next ok(tests.cnt_late(r, 'user') like '%Y1 2%', 'a new count of one batch only: still told');
  k := tests.cnt_start(r, 'y'); perform tests.cnt_rec(r, k, 18, 'y', b2); perform tests.cnt_rec(r, k, 3, 'y', b1); perform tests.cnt_end(r, k);
  return next ok(tests.cnt_late(r, 'user') not like '%Y1%', '... of every batch: over');
end $t$;

-- ------------------------------------------------------------------ 10 who may ask, and the functions
create or replace function tests.test_cnt_10_access()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt10@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb := tests.cnt_new('cnt10b@x.test'); k uuid; q text; f text;
begin
  k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 98);
  return next is(tests.cnt_review(r, k) - 'id', '{"status":"in_progress","lines":[],"warnings":[]}'::jsonb, 'a count in progress stays blind');
  q := format('select public.stock_count_review(%L, %L)', c, k);
  perform tests.as_user(tests.tr_k(r, 'kb_u')); return next is(tests.inv_err(q) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a member of another branch');
  perform tests.as_user(tests.tr_k(o, 'user')); return next is(tests.inv_err(q) ->> 'code', 'NOT_A_MEMBER', 'another company');
  return next is(tests.inv_err(format('select public.stock_count_review(%L, %L)', tests.tr_k(o, 'company'), k)) ->> 'code', 'NOT_FOUND', '... nor through his own');
  return next is(tests.inv_err(format('select public.stock_count_late_sales(%L)', c)) ->> 'code', 'NOT_A_MEMBER', 'the late sales of another company');
  perform tests.as_postgres();
  foreach f in array array['public.stock_count_review(uuid,uuid)', 'public.stock_count_late_sales(uuid)', 'private.stock_count_figures(uuid,uuid)', 'private.stock_count_late(uuid)'] loop
    return next is((select p.prosecdef || ' ' || p.provolatile::text || ' ' || array_to_string(p.proconfig, ',') || ' anon ' || has_function_privilege('anon', p.oid, 'execute') || ' user ' || has_function_privilege('authenticated', p.oid, 'execute')
                      from pg_proc p where p.oid = f::regprocedure), 'true s search_path="" anon false user ' || (f like 'public.%')::text, f || ': security definer, stable, its rights');
  end loop;
  -- quantities only
  perform tests.cnt_rec(r, k, 98); perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(c, k);
  return next ok(tests.cnt_review(r, k, 'km_u')::text !~ '(cost|amount|value|price)', 'no money in the review');
end $t$;

-- ------------------------------------------------------------------ 11 no count: nothing new
create or replace function tests.test_cnt_11_no_count()
returns setof text language plpgsql as $t$
declare r jsonb := tests.cnt_new('cnt11@x.test'); o jsonb;
begin
  o := tests.cnt_up(r, tests.cnt_sale(r, 1, 5));
  return next is(o - array['id', 'client_uuid'], '{"seq":3001,"kind":"invoice","status":"posted","number":"MAIN1-000001","warnings":[]}'::jsonb, 'the till''s answer is what it was');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where company_id = tests.tr_k(r, 'company')), 0, 'no review');
  return next is(tests.cnt_bell(r, 'user') || ' ' || tests.cnt_bell(r, 'cash_u') || ' ' || tests.cnt_late(r, 'user'), 'absent absent none', 'an empty bell');
end $t$;

-- ------------------------------------------------------------------ 12 a cancellation takes the clock of what it cancels
-- real documents, dated p_days ago: a purchase, a sale, a write-off (its approval by the manager), each with its cancellation
create or replace function tests.cnt_days(r jsonb, p_days int)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select ((now() at time zone c.timezone)::date - p_days)::text into strict v from public.companies c where c.id = tests.tr_k(r, 'company');
  return v;
end $$;
create or replace function tests.cnt_buy(r jsonb, p_qty numeric, p_days int default 0)
returns uuid language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); s uuid; d text := tests.cnt_days(r, p_days); v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := (public.supplier_upsert(c, jsonb_build_object('name', 'S ' || gen_random_uuid(), 'currency', 'SDG')) ->> 'id')::uuid;
  v := (tests.pin_posted(r || jsonb_build_object('s1', s), tests.pin_pl(r || jsonb_build_object('s1', s), 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), p_qty, 10)), jsonb_build_object('invoice_date', d))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.cnt_sell(r jsonb, p_qty numeric, p_days int default 0)
returns uuid language plpgsql as $$
declare d text := tests.cnt_days(r, p_days); v uuid;
begin
  v := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'x'), p_qty, 50)), null, jsonb_build_object('invoice_date', d)) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.cnt_off(r jsonb, p_qty numeric, p_days int default 0)
returns uuid language plpgsql as $$
declare d text := tests.cnt_days(r, p_days); v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v := (public.stock_adjustment_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('warehouse_id', r -> 'w', 'reason', 'expired', 'doc_date', d, 'lines', jsonb_build_array(jsonb_build_object('item_id', r -> 'x', 'unit_id', r -> 'piece', 'qty', p_qty)))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'mgr_u')); perform public.stock_adjustment_post(tests.tr_k(r, 'company'), v, jsonb_build_object('version', 1)); perform tests.as_postgres();
  return v;
end $$;
-- cancels a document of a kind
create or replace function tests.cnt_undo(r jsonb, p_kind text, p_id uuid)
returns void language plpgsql as $$
begin
  case p_kind when 'buy' then perform tests.pin_cancel(r, 'user', p_id); when 'sell' then perform tests.sinv_cancel(r, 'user', p_id);
              when 'off' then perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_adjustment_reverse(tests.tr_k(r, 'company'), p_id, 'خطأ'); when 'note' then perform tests.dld_rev(r, 'user', p_id);
              when 'send' then perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_transfer_cancel(tests.tr_k(r, 'company'), p_id, 'خطأ'); end case;
  perform tests.as_postgres();
end $$;
create or replace function tests.cnt_send(r jsonb, p_qty numeric)
returns uuid language plpgsql as $$
declare v uuid := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'x'), tests.tr_k(r, 'piece'), p_qty)));
begin
  perform public.stock_transfer_send(tests.tr_k(r, 'company'), v); perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.test_cnt_12_reversals()
returns setof text language plpgsql as $t$
declare r jsonb; k uuid; i uuid; n uuid; s jsonb; o jsonb; z record; v uuid;
begin
  -- R1: entered after the counting with an earlier date, and cancelled after it too
  r := tests.cnt_new('cnt12a@x.test'); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 110);
  perform tests.cnt_undo(r, 'buy', tests.cnt_buy(r, 100, 1)); perform tests.cnt_buy(r, 10, 1);
  return next is(tests.cnt_end(r, k), '0 / 110', 'R1. ten came yesterday and are counted; entered as 100 by mistake, cancelled, entered again as 10');
  return query select * from tests.stk_ties(tests.tr_k(r, 'company'), 'R1: ');
  for z in select * from (values ('buy', 'a purchase'), ('sell', 'a sales invoice'), ('off', 'a write-off')) x(kind, name) loop
    r := tests.cnt_new('cnt12b' || z.kind || '@x.test'); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100);
    execute format('select tests.cnt_%s($1, 10, 1)', z.kind) into v using r; perform tests.cnt_undo(r, z.kind, v);
    return next is(tests.cnt_end(r, k), '0 / 100', 'R1. ' || z.name || ' of ten dated yesterday, entered and cancelled after the counting');
    -- R2: in the book when the count started, wrong on paper only, cancelled after the counting
    r := tests.cnt_new('cnt12c' || z.kind || '@x.test'); execute format('select tests.cnt_%s($1, 10, 0)', z.kind) into v using r;
    k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, z.kind, v);
    return next is(tests.cnt_end(r, k), '0 / 100', 'R2. ' || z.name || ' of ten in the book before the start, cancelled after the counting');
    -- entered between the start and the line with an earlier date, cancelled after the line
    r := tests.cnt_new('cnt12d' || z.kind || '@x.test'); k := tests.cnt_start(r); execute format('select tests.cnt_%s($1, 10, 1)', z.kind) into v using r;
    perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, z.kind, v);
    return next is(tests.cnt_end(r, k), '0 / 100', 'R2. ' || z.name || ' dated yesterday, entered before the line and cancelled after it');
    -- both before the line; both after it
    r := tests.cnt_new('cnt12e' || z.kind || '@x.test'); k := tests.cnt_start(r); execute format('select tests.cnt_%s($1, 10, 0)', z.kind) into v using r; perform tests.cnt_undo(r, z.kind, v);
    perform tests.cnt_rec(r, k, 98);
    return next is(tests.cnt_end(r, k), '-2 / 98', z.name || ' entered and cancelled before the line');
    r := tests.cnt_new('cnt12f' || z.kind || '@x.test'); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 98);
    execute format('select tests.cnt_%s($1, 10, 0)', z.kind) into v using r; perform tests.cnt_undo(r, z.kind, v);
    return next is(tests.cnt_end(r, k), '-2 / 98', z.name || ' entered and cancelled after the line, dated today');
  end loop;

  -- T012: the notes, and the chain sold - delivered - reversed - delivered again
  r := tests.cnt_new('cnt12g@x.test'); i := (tests.dld_sell(r, '[["x",10,50]]', jsonb_build_object('invoice_date', tests.cnt_days(r, 2))) ->> 'id')::uuid; k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]', jsonb_build_object('note_date', tests.cnt_days(r, 1)))) ->> 'id')::uuid; perform tests.cnt_undo(r, 'note', n);
  return next is(tests.cnt_end(r, k), '0 / 100', 'R1. a delivery note of six dated yesterday, entered and reversed after the counting');
  r := tests.cnt_new('cnt12h@x.test'); i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; k := tests.cnt_start(r);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]')) ->> 'id')::uuid; perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, 'note', n);
  return next is(tests.cnt_end(r, k), '0 / 100', 'R2. a delivery note that was wrong on paper, reversed after the counting');
  r := tests.cnt_new('cnt12i@x.test'); i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; k := tests.cnt_start(r);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]')) ->> 'id')::uuid; perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, 'note', n);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]')) ->> 'id')::uuid;
  return next is(tests.cnt_end(r, k), '0 / 94', 'the chain: a note, reversed, delivered again after the counting: the new note has its own clock');
  r := tests.cnt_new('cnt12j@x.test'); i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; k := tests.cnt_start(r);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]')) ->> 'id')::uuid; perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, 'note', n);
  perform tests.cnt_undo(r, 'note', (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,6]]')) ->> 'id')::uuid); perform tests.cnt_undo(r, 'sell', i);
  return next is(tests.cnt_end(r, k), '0 / 100', '... the second note reversed too (each reversal with its own note), then the invoice cancelled: it moves no goods');

  -- a transfer that was sent and cancelled; one that was received is no cancellation
  r := tests.cnt_new('cnt12k@x.test'); i := tests.cnt_send(r, 10); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, 'send', i);
  return next is(tests.cnt_end(r, k), '0 / 100', 'a transfer sent on paper only, cancelled after the counting');
  -- the undo of an opening balance
  r := tests.cnt_new('cnt12l@x.test');
  perform tests.set_claims(tests.tr_k(r, 'user'));
  r := r || jsonb_build_object('z', tests.stk_item(tests.tr_k(r, 'company'), tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Z1'));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  i := (public.opening_stock_apply(tests.tr_k(r, 'company'), jsonb_build_array(jsonb_build_object('item_code', 'Z1', 'unit', 'حبة', 'warehouse_code', (select code from public.warehouses where id = tests.tr_k(r, 'w')), 'qty', 10, 'unit_cost', 10))) ->> 'id')::uuid;
  perform tests.as_postgres();
  k := tests.cnt_start(r, 'z'); perform tests.cnt_rec(r, k, 0, 'z');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.opening_stock_undo(tests.tr_k(r, 'company'), i, 'خطأ'); perform tests.as_postgres();
  return next is(tests.cnt_end(r, k), '0 / 0', 'an opening balance that was wrong, undone after the counting');

  -- a till sale: its cancellation takes the clock the sale has under the till's rule
  -- (one cancelled before 20270129000001 refused it: by the function without that refusal, which is put back after the two)
  execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if v_doc.origin = ''pos'' then', 'if false then');
  r := tests.cnt_new('cnt12m@x.test'); k := tests.cnt_start(r); s := tests.cnt_sale(r, 1, 5); perform tests.cnt_rec(r, k, 100);
  o := tests.cnt_up(r, s); perform tests.as_postgres(); perform tests.cnt_undo(r, 'sell', (o ->> 'id')::uuid);
  return next is(tests.cnt_end(r, k), '0 / 100', 'an offline till sale before the counting that came after it and was cancelled: both were seen');
  r := tests.cnt_new('cnt12n@x.test'); k := tests.cnt_start(r); s := tests.cnt_sale(r, 1, 5); perform tests.cnt_rec(r, k, 95); perform tests.cnt_end(r, k);
  o := tests.cnt_up(r, s); perform tests.as_postgres(); perform tests.cnt_undo(r, 'sell', (o ->> 'id')::uuid);
  return next is(tests.cnt_bal(r) || ' ' || tests.cnt_bell(r, 'user'), '95 1', 'late, and cancelled after the post: the book is back at the counted 95, and the alert stays until someone looks');
  perform tests.as_postgres(); execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if false then', 'if v_doc.origin = ''pos'' then');

  -- RETURN documents are goods that came back or went back: their own clock
  r := tests.cnt_new('cnt12o@x.test'); i := tests.cnt_sell(r, 10, 1); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 90);
  perform tests.sret_post(r, 'user', tests.sret_pl(i, jsonb_build_array(tests.sret_l(tests.sret_lid(i), 4)), jsonb_build_array(tests.sinv_p('cash', 200)))); perform tests.as_postgres();
  return next is(tests.cnt_end(r, k), '0 / 94', 'a sales return after the counting: four more on the shelf');
  r := tests.cnt_new('cnt12p@x.test'); i := tests.cnt_buy(r, 10, 1); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 110);
  select l.id into v from public.purchase_invoice_lines l where l.invoice_id = i;
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.purchase_return_post(tests.tr_k(r, 'company'), jsonb_build_object('invoice_id', i, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v, 'qty', 4))), gen_random_uuid()); perform tests.as_postgres();
  return next is(tests.cnt_end(r, k), '0 / 106', 'a purchase return after the counting: four fewer');
end $t$;

-- ------------------------------------------------------------------ 13 the accepted cost, and what the review says
create or replace function tests.cnt_said(r jsonb, p_count uuid)
returns text language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(tests.tr_k(r, 'company'), p_count);
  return (select (e ->> 'corrected_moves') || ' of ' || trim_scale((e ->> 'corrected_qty')::numeric) || ', after ' || trim_scale((e ->> 'after_qty')::numeric) || ', final ' || trim_scale((e ->> 'final_qty')::numeric)
            from jsonb_array_elements(tests.cnt_review(r, p_count) -> 'lines') e);
end $$;
create or replace function tests.test_cnt_13_accepted_cost()
returns setof text language plpgsql as $t$
declare r jsonb; k uuid; i uuid; n uuid; j uuid;
begin
  r := tests.cnt_new('cnt13a@x.test'); i := tests.cnt_sell(r, 10); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 90); perform tests.cnt_undo(r, 'sell', i);
  return next is(tests.cnt_said(r, k), '1 of 10, after 0, final 90', 'the review shows one cancellation of ten, apart from what moved');
  r := tests.cnt_new('cnt13b@x.test'); i := tests.cnt_sell(r, 10); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 90); perform tests.cnt_undo(r, 'sell', i);
  return next is(tests.cnt_end(r, k), '-10 / 90', 'ACCEPTED COST: an invoice cancelled after the counting whose ten really came back with no return document: 90, the shelf has 100');
  r := tests.cnt_new('cnt13c@x.test'); i := (tests.dld_sell(r, '[["x",10,50]]') ->> 'id')::uuid; k := tests.cnt_start(r);
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, i, '[[1,10]]')) ->> 'id')::uuid; perform tests.cnt_rec(r, k, 90); perform tests.cnt_undo(r, 'note', n);
  return next is(tests.cnt_said(r, k), '1 of 10, after 0, final 90', 'ACCEPTED COST: the same for a reversed delivery note (11c), and the review shows it');
  -- two that cancel each other out are still two
  r := tests.cnt_new('cnt13d@x.test'); i := tests.cnt_sell(r, 10); j := tests.cnt_buy(r, 10); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100);
  perform tests.cnt_undo(r, 'sell', i); perform tests.cnt_undo(r, 'buy', j);
  return next is(tests.cnt_said(r, k), '2 of 0, after 0, final 100', 'a sale and a purchase cancelled: two corrections, zero in all');
  -- made and cancelled after the counting, or both before it: nothing to look at
  r := tests.cnt_new('cnt13e@x.test'); k := tests.cnt_start(r); perform tests.cnt_undo(r, 'sell', tests.cnt_sell(r, 3)); perform tests.cnt_rec(r, k, 100); perform tests.cnt_undo(r, 'sell', tests.cnt_sell(r, 10));
  return next is(tests.cnt_said(r, k), '0 of 0, after 0, final 100', 'a sale the counter never saw, cancelled: no correction to show');
  -- KNOWN LIMIT: after the POST a count is closed; a cancellation then moves the stock as any document
  r := tests.cnt_new('cnt13f@x.test'); i := tests.cnt_buy(r, 10); k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100); perform tests.cnt_end(r, k); perform tests.cnt_undo(r, 'buy', i);
  return next is(tests.cnt_bal(r), 90::numeric, 'KNOWN LIMIT: a purchase wrong on paper, cancelled after the POST of the count that already took it off: 90, the shelf has 100');
end $t$;

-- ------------------------------------------------------------------ 14 a till whose clock runs behind
-- p_delays: uploads of the till before this moment, one a minute, each with what lay between the device's time and the arrival
create or replace function tests.cnt_past(r jsonb, p_delays interval[])
returns void language plpgsql as $$
declare v_id uuid; n int;
begin
  alter table public.sales_invoices disable trigger sales_invoices_guard;        -- the arrival of a posted sale never changes in life
  for n in 1 .. cardinality(p_delays) loop
    v_id := (tests.cnt_up(r, tests.cnt_sale(r, 900 + n, 1, clock_timestamp(), 'a')) ->> 'id')::uuid; perform tests.as_postgres();
    update public.sales_invoices set created_at = now() - make_interval(mins => 30 + n), client_created_at = now() - make_interval(mins => 30 + n) - p_delays[n] where id = v_id;
  end loop;
  alter table public.sales_invoices enable trigger sales_invoices_guard;
end $$;
create or replace function tests.cnt_lag(p_email text, p_delays interval[], p_sold interval)
returns text language plpgsql as $$
declare r jsonb := tests.cnt_new(p_email); k uuid; t timestamptz; o jsonb;
begin
  perform tests.cnt_past(r, p_delays);
  k := tests.cnt_start(r); perform tests.cnt_rec(r, k, 100); perform tests.cnt_end(r, k);
  select counted_at into t from public.stock_count_lines where count_id = k;
  o := tests.cnt_up(r, tests.cnt_sale(r, 1, 1, t + p_sold)); perform tests.as_postgres();
  return tests.cn_codes(o) || '|' || tests.cnt_bell(r, 'user');
end $$;
create or replace function tests.test_cnt_14_slow_clock()
returns setof text language plpgsql as $t$
declare ten interval[] := array['10 minutes 2 seconds', '14 minutes', '10 minutes 5 seconds', '10 minutes 9 seconds']::interval[];
begin
  return next is(tests.cnt_lag('cnt14a@x.test', ten, '-9 minutes'), '|absent', 'R3. a clock ten minutes behind, a sale one minute AFTER the counting: no alert');
  return next is(tests.cnt_lag('cnt14b@x.test', ten, '-11 minutes'), 'SALE_BEFORE_COUNT|1', '... a sale one minute BEFORE it on the same till: told');
  return next is(tests.cnt_lag('cnt14c@x.test', array['2 seconds', '3 seconds', '20 minutes', '4 seconds']::interval[], '-1 minute'), 'SALE_BEFORE_COUNT|1', 'a right clock: a sale one minute before the counting is told');
  return next is(tests.cnt_lag('cnt14d@x.test', array['5 minutes', '9 minutes', '14 minutes', '26 minutes']::interval[], '-1 minute'), 'SALE_BEFORE_COUNT|1', 'uploads that were late by different times say nothing of the clock: told');
  return next is(tests.cnt_lag('cnt14e@x.test', array['10 minutes', '10 minutes']::interval[], '-9 minutes'), 'SALE_BEFORE_COUNT|1', 'two uploads are not enough to know: told');
  return next is(tests.cnt_lag('cnt14f@x.test', array['40 minutes', '40 minutes', '40 minutes']::interval[], '-9 minutes'), 'SALE_BEFORE_COUNT|1', 'more than the thirty minutes the till allows is no slow clock: told');
  return next is(tests.cnt_lag('cnt14g@x.test', array['-10 minutes', '-10 minutes', '-10 minutes']::interval[], '-1 minute'), 'SALE_BEFORE_COUNT|1', 'a clock ahead: told');
end $t$;
