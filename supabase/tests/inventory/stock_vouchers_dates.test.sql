-- SD-a (owner decision O32, controller ruling S15): stock documents accept a past date, migration 20261219000001 (decision K). Manual vouchers (issue and
-- receipt), write-offs and their reversal, transfers (send date, receive date, cancel). The field is doc_date (payload and column; a transfer also has
-- receive_date). Rules tested per document type: default today, a future or malformed date refused, a closed period refused (PERIOD_CLOSED {date}),
-- receive before send refused, reversal / cancel before the original refused, the moves' move_date and the entry's entry_date carry the document date,
-- the real timestamps (posted_at, sent_at, stock_moves.created_at, audit) stay real, cost and balance are CURRENT, reports order and filter by the
-- business date. Uses tests.sv_* (stock_vouchers.test.sql), tests.ad_* (adjustments.test.sql), tests.tr_* (transfers.test.sql), tests.stk_* and
-- tests.ir_call; every helper below is plpgsql, so the file loads before those exist.
-- Numbers: A1 in W (tests.tr_stock_a): Q 12.5, V 197.10, A 15.768; one piece costs 15.77, two cost 31.54, three cost 47.30.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.dd_today()
returns date language sql stable as $$ select (now() at time zone 'Africa/Khartoum')::date $$;

-- the distinct move dates (company time) of a document's moves, comma separated, ascending
create or replace function tests.dd_mdates(p_company uuid, p_source text, p_doc uuid, p_type text default null)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select string_agg(distinct d::text, ',' order by d::text) into v
    from (select (m.move_date at time zone 'Africa/Khartoum')::date as d from public.stock_moves m
           where m.company_id = p_company and m.source_type = p_source and m.source_id = p_doc and (p_type is null or m.move_type = p_type)) q;
  return v;
end $$;

-- the entry dates of a document's entries of a source type
create or replace function tests.dd_edates(p_company uuid, p_source text, p_doc uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select string_agg(distinct e.entry_date::text, ',' order by e.entry_date::text) into v
    from public.journal_entries e where e.company_id = p_company and e.source_type = p_source and e.source_id = p_doc;
  return v;
end $$;

-- the dates of the real timestamps of a document's moves (created_at, company time)
create or replace function tests.dd_mcreated(p_company uuid, p_source text, p_doc uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select string_agg(distinct d::text, ',' order by d::text) into v
    from (select (m.created_at at time zone 'Africa/Khartoum')::date as d from public.stock_moves m
           where m.company_id = p_company and m.source_type = p_source and m.source_id = p_doc) q;
  return v;
end $$;

-- the period of a date closed / opened again (the period is created first when the year is new)
create or replace function tests.dd_period(p_company uuid, p_date date, p_status text)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  perform private.ensure_fiscal_year(p_company, p_date);
  update public.fiscal_periods set status = p_status, closed_at = case when p_status = 'closed' then now() end
   where company_id = p_company and start_date <= p_date and end_date >= p_date;
end $$;

create or replace function tests.dd_send(r jsonb, p_user text, p_id uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_transfer_send(tests.tr_k(r, 'company'), p_id);
end $$;
create or replace function tests.dd_serr2(r jsonb, p_user text, p_id uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, tests.tr_k(r, 'company'), p_id));
end $$;
create or replace function tests.dd_recv(r jsonb, p_user text, p_id uuid, p_lines jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_transfer_receive(tests.tr_k(r, 'company'), p_id, p_lines);
end $$;
create or replace function tests.dd_rerr2(r jsonb, p_user text, p_id uuid, p_lines jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_id, p_lines));
end $$;
create or replace function tests.dd_cancel(r jsonb, p_user text, p_id uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L, 'سبب')$q$, tests.tr_k(r, 'company'), p_id));
end $$;
-- a draft with an error, the error
create or replace function tests.dd_trerr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- ------------------------------------------------------------------ 01 voucher issue: default today, a past date, validation
create or replace function tests.test_dd_01_voucher_issue()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_today() - 10; v_avg numeric; v_l jsonb; v_w text;
begin
  perform tests.tr_stock_a(r);
  v_avg := tests.stk_avg(a);
  -- no date: today
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(tests.sv_get(r, 'km_u', x) -> 'voucher' ->> 'doc_date', null, 'a draft without a date has no doc_date (null = the day it is posted)');
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'doc_date', v_t::text, 'posting without a date dates the voucher today');
  return next is(tests.dd_mdates(c, 'stock_voucher', x), v_t::text, '... the move');
  return next is(tests.dd_edates(c, 'stock_voucher', x), v_t::text, '... and the entry');

  -- a past date
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('doc_date', v_p)));
  return next is(tests.sv_get(r, 'km_u', y) -> 'voucher' ->> 'doc_date', v_p::text, 'a draft keeps its doc_date');
  v_l := tests.sv_list(r, 'km_u', jsonb_build_object('from', v_p, 'to', v_p));
  return next is(jsonb_array_length(v_l -> 'rows'), 1, 'the list filters by the business date: from = to = the past date finds the one voucher');
  return next is(v_l -> 'rows' -> 0 ->> 'doc_date', v_p::text, '... and returns its doc_date');
  return next is(jsonb_array_length(tests.sv_list(r, 'km_u', jsonb_build_object('from', v_t, 'to', v_t)) -> 'rows'), 1, '... today finds only the other one (a draft by its creation day, a posted one by doc_date)');
  res := tests.sv_post(r, 'km_u', y);
  return next is(res ->> 'doc_date', v_p::text, 'the post result carries the document date');
  return next is(tests.dd_mdates(c, 'stock_voucher', y), v_p::text, 'the move is dated the document date');
  return next is(tests.dd_edates(c, 'stock_voucher', y), v_p::text, 'the entry is dated the document date');
  return next is(tests.dd_mcreated(c, 'stock_voucher', y), v_t::text, 'the real timestamp of the move (created_at) is today');
  perform tests.as_postgres();
  return next is((select (posted_at at time zone 'Africa/Khartoum')::date from public.stock_vouchers where id = y), v_t, 'posted_at is the real posting time');
  return next is((select doc_date from public.stock_vouchers where id = y), v_p, '... and doc_date the business date');
  return next is(tests.ad_audit(c, 'stock_voucher_post', y) ->> 'doc_date', v_p::text, 'the audit event names the document date');
  return next is((select (occurred_at at time zone 'Africa/Khartoum')::date from audit.log where company_id = c and action = 'stock_voucher_post' and record_id = y), v_t,
                 '... and keeps the real time of the posting');
  -- current cost and balance
  return next ok(abs(tests.stk_avg(a) - v_avg) < 0.001, 'cost is current: the average did not move (but for the engine''s rounding of the value)');
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '5113:D:31.54:MAIN 1141:C:31.54:MAIN', '... two pieces at the current average: round(2 x 15.768, 2) = 31.54');
  return next is(tests.tr_bal(c, tests.tr_k(r, 'w'), a), 9.5::numeric, 'the balance is the current one less what was issued (12.5 - 1 - 2)');
  return query select * from tests.stk_ties(c, 'back-dated issue: ');
  -- the item card orders and filters by the business date
  v_l := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_item_card', jsonb_build_object('item_id', a, 'from', v_p, 'to', v_p));
  return next is(jsonb_array_length(v_l -> 'rows'), 1, 'the item card of the past day shows only the back-dated move');
  return next is(v_l -> 'rows' -> 0 ->> 'source_id', y::text, '... the voucher''s');
  return next is((v_l -> 'rows' -> 0 ->> 'move_date')::timestamptz at time zone 'Africa/Khartoum' < v_t::timestamp, true, '... dated before today although created after');

  -- validation: a future date, malformed values
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_t + 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"future"}]'::jsonb, 'a future date is refused at save: doc_date/future');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), '{"doc_date":"2026-02-30"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'an impossible date: doc_date/invalid');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), '{"doc_date":"yesterday"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'text: doc_date/invalid');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), '{"doc_date":20261201}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'a number: doc_date/invalid');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), '{"doc_date":null}'));
  return next is(e, null::jsonb, 'null = no date (accepted)');
  -- an edit replaces the date; no date clears it
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_p)));
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('id', y, 'doc_date', v_p - 1)));
  return next is(tests.sv_get(r, 'km_u', y) -> 'voucher' ->> 'doc_date', (v_p - 1)::text, 'an edit changes the date');
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('id', y)));
  return next is(tests.sv_get(r, 'km_u', y) -> 'voucher' ->> 'doc_date', null, '... an edit without a date clears it');
  -- a replay of the creation with another date conflicts
  v_w := gen_random_uuid()::text;
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('request_id', v_w, 'doc_date', v_p)));
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('request_id', v_w, 'doc_date', v_p - 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with another date: request_id/conflict');
end $$;

-- ------------------------------------------------------------------ 02 voucher: closed period, sufficiency, receipt
create or replace function tests.test_dd_02_voucher_period_stock_receipt()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_today() - 10; v_old date := tests.dd_today() - 70;
  v_w text; v_avg numeric;
begin
  perform tests.tr_stock_a(r);
  -- a closed period of the document's date
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_old)));
  perform tests.dd_period(c, v_old, 'closed');
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_old)), 'the period of the document date is closed: PERIOD_CLOSED {date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.sv_status(x), 'draft', '... still a draft');
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_p)));
  res := tests.sv_post(r, 'km_u', y);
  return next is(res ->> 'status', 'posted', 'a date in an open period still posts (only the period of the date matters)');
  perform tests.dd_period(c, v_old, 'open');
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'doc_date', v_old::text, 'the period reopened: the same draft posts');
  return next is(tests.dd_edates(c, 'stock_voucher', x), v_old::text, '... its entry dated that day');
  -- sufficiency is judged on the CURRENT balance whatever the date
  perform tests.stk_neg_off(c);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 11)), jsonb_build_object('doc_date', v_p)));
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'a back-dated issue larger than the current balance (10.5 - ...): INSUFFICIENT_STOCK');
  return next is(e -> 'detail' ->> 'available', '10.5', '... against the current balance');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- a back-dated receipt: current average, dated moves and entry
  perform tests.as_postgres();
  v_avg := tests.stk_avg(a);
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('doc_date', v_p)));
  res := tests.sv_post(r, 'km_u', y);
  return next is(res ->> 'doc_date', v_p::text, 'a back-dated receipt posts');
  return next is(tests.dd_mdates(c, 'stock_voucher', y), v_p::text, '... its move is dated the document date');
  return next is(tests.dd_edates(c, 'stock_voucher', y), v_p::text, '... its entry too');
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '1141:D:31.54:MAIN 5114:C:31.54:MAIN', '... at the current average (2 x 15.768)');
  return next ok(abs(tests.stk_avg(a) - v_avg) < 0.001, '... which does not move');
  return query select * from tests.stk_ties(c, 'back-dated receipt: ');
  -- the receipt into a closed period
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_old)));
  perform tests.dd_period(c, v_old, 'closed');
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a receipt into a closed period: PERIOD_CLOSED');
  perform tests.dd_period(c, v_old, 'open');
end $$;

-- ------------------------------------------------------------------ 03 write-off and its reversal
create or replace function tests.test_dd_03_write_off_and_reversal()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; z uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_today() - 10; v_old date := tests.dd_today() - 70;
  v_w text; v_ver int; v_l jsonb; v_rev jsonb;
begin
  perform tests.tr_stock_a(r);
  -- no date: today
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(res ->> 'doc_date', v_t::text, 'a write-off without a date is dated today');
  return next is(tests.dd_mdates(c, 'stock_adjustment', (res ->> 'id')::uuid), v_t::text, '... its move');
  return next is(tests.dd_edates(c, 'stock_adjustment', (res ->> 'id')::uuid), v_t::text, '... its entry');
  -- a past date: the draft holds it, a changed date is a new version, an identical save changes nothing
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2)), jsonb_build_object('doc_date', v_p)));
  v_ver := tests.ad_ver(x);
  perform tests.as_postgres();
  return next is((select doc_date from public.stock_adjustments where id = x), v_p, 'the draft stores doc_date');
  perform tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2)), jsonb_build_object('id', x, 'doc_date', v_p)));
  return next is(tests.ad_ver(x), v_ver, 'an identical save (same date) keeps the version');
  perform tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2)), jsonb_build_object('id', x, 'doc_date', v_p - 1)));
  return next is(tests.ad_ver(x), v_ver + 1, 'a changed date is a new version (an approval of the old one no longer applies)');
  perform tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2)), jsonb_build_object('id', x, 'doc_date', v_p)));
  -- a future / malformed date
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('doc_date', v_t + 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"future"}]'::jsonb, 'a future date: doc_date/future');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1)), '{"doc_date":"31/12/2026"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'a wrong format: doc_date/invalid');
  -- the post: dated move and entry, real timestamps, current cost
  res := tests.ad_postd(r, 'mgr_u', x);
  return next is(res ->> 'doc_date', v_p::text, 'the post result carries the document date');
  return next is(tests.dd_mdates(c, 'stock_adjustment', x), v_p::text, 'the write-off move is dated the document date');
  return next is(tests.dd_edates(c, 'stock_adjustment', x), v_p::text, '... and its entry');
  return next is(tests.dd_mcreated(c, 'stock_adjustment', x), v_t::text, '... the move keeps its real creation time');
  perform tests.as_postgres();
  return next is((select (posted_at at time zone 'Africa/Khartoum')::date from public.stock_adjustments where id = x), v_t, 'posted_at is real');
  return next is(tests.ad_audit(c, 'stock_adjustment_post', x) ->> 'doc_date', v_p::text, 'the audit event names the document date');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:31.54:MAIN 1141:C:31.54:MAIN', 'two pieces at the current average: 31.54');
  return query select * from tests.stk_ties(c, 'back-dated write-off: ');
  -- the reports filter by the move's business date
  v_l := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_write_offs', jsonb_build_object('from', v_p, 'to', v_p));
  return next is(jsonb_array_length(v_l -> 'rows'), 1, 'the write-off report of the past day lists the back-dated write-off');
  return next is(v_l -> 'rows' -> 0 ->> 'date', v_p::text, '... under its document date');
  v_l := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_write_offs', jsonb_build_object('from', v_t, 'to', v_t));
  return next is(jsonb_array_length(v_l -> 'rows'), 1, '... and today lists only the other one');
  -- a closed period of the document date
  z := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('doc_date', v_old)));
  perform tests.dd_period(c, v_old, 'closed');
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', z);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_old)), 'the period of the document date is closed: PERIOD_CLOSED {date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.ad_status(z), 'draft', '... still a draft');
  perform tests.dd_period(c, v_old, 'open');
  -- the reversal is dated today (the original is in the past)
  res := tests.ad_rev(r, 'user', x, 'إلغاء');
  return next is(res ->> 'doc_date', v_t::text, 'the reversal of a back-dated write-off is dated today');
  return next is(tests.dd_mdates(c, 'stock_adjustment_reversal', (res ->> 'id')::uuid), v_t::text, '... its move');
  return next is(tests.dd_edates(c, 'stock_adjustment_reversal', (res ->> 'id')::uuid), v_t::text, '... its entry');
  return query select * from tests.stk_ties(c, 'reversal: ');
  -- a reversal is never dated before the original
  y := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.stock_adjustments set doc_date = v_t + 1 where id = y;
  v_w := tests.tr_written(c);
  e := tests.ad_rerr(r, 'user', y, 'إلغاء');
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"before_original"}]'::jsonb, 'a reversal before the original: doc_date/before_original');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.ad_status(y), 'posted', '... the original stays posted');
  -- the reversal in a closed period of today
  perform tests.as_postgres();
  update public.stock_adjustments set doc_date = v_t where id = y;
  perform tests.dd_period(c, v_t, 'closed');
  e := tests.ad_rerr(r, 'user', y, 'إلغاء');
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'the reversal into a closed period: PERIOD_CLOSED');
  perform tests.dd_period(c, v_t, 'open');
end $$;

-- ------------------------------------------------------------------ 04 transfers: send date, receive date, rules
create or replace function tests.test_dd_04_transfer_send_receive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('dd04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); t uuid := tests.tr_k(r, 'transit');
  x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_today() - 10; v_old date := tests.dd_today() - 70; v_w text; v_l jsonb;
begin
  perform tests.tr_stock_a(r);
  -- a draft carries the send date
  e := tests.dd_trerr(r, 'km_u', tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_t + 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"future"}]'::jsonb, 'a future send date is refused at save: doc_date/future');
  e := tests.dd_trerr(r, 'km_u', tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), '{"doc_date":"x"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'a malformed send date: doc_date/invalid');
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)), jsonb_build_object('doc_date', v_p));
  perform tests.as_postgres();
  return next is((select doc_date from public.stock_transfers where id = x), v_p, 'the draft stores the send date');
  -- send: the moves and the entry carry it; the real timestamps stay real
  res := tests.dd_send(r, 'km_u', x);
  return next is(res ->> 'doc_date', v_p::text, 'send: the result carries the send date');
  return next is(tests.dd_mdates(c, 'stock_transfer', x), v_p::text, '... both moves are dated the send date');
  return next is(tests.dd_edates(c, 'stock_transfer_send', x), v_p::text, '... and the entry');
  return next is(tests.dd_mcreated(c, 'stock_transfer', x), v_t::text, '... the moves keep the real creation time');
  perform tests.as_postgres();
  return next is((select (sent_at at time zone 'Africa/Khartoum')::date from public.stock_transfers where id = x), v_t, 'sent_at is real');
  return next is(tests.ad_audit(c, 'stock_transfer_send', x) ->> 'doc_date', v_p::text, 'the audit event names the send date');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_send', x)), '1142:D:157.68:MAIN 1141:C:157.68:MAIN', 'the cost is the current average (10 x 15.768)');
  v_l := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_goods_in_transit', '{}'::jsonb);
  return next is((v_l -> 'transfers' -> 0 ->> 'days_in_transit')::int, 10, 'goods in transit: days in transit from the send date (business date)');
  return next is(v_l -> 'transfers' -> 0 ->> 'doc_date', v_p::text, '... and the row carries doc_date');
  -- the receive date: not before the send date, not in the future, malformed
  v_w := tests.tr_written(c);
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', v_p - 1, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"before_send"}]'::jsonb, 'receive before the send date: doc_date/before_send');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.tr_status(x), 'sent', '... still sent');
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', v_t + 1, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"future"}]'::jsonb, 'a future receive date: doc_date/future');
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', 'soon', 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"invalid"}]'::jsonb, 'a malformed receive date: doc_date/invalid');
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('bogus', 1, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"bogus","code":"unknown"}]'::jsonb, 'an unknown key of the receive object is still refused');
  perform tests.dd_period(c, v_p + 3, 'closed');
  v_w := tests.tr_written(c);
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', v_p + 3, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_p + 3)), 'the period of the receive date is closed: PERIOD_CLOSED {date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.dd_period(c, v_p + 3, 'open');
  -- a good receive date
  res := tests.dd_recv(r, 'kb_u', x, jsonb_build_object('doc_date', v_p + 3, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(res ->> 'receive_date', (v_p + 3)::text, 'receive: the result carries receive_date');
  return next is(res ->> 'doc_date', v_p::text, '... and the send date');
  return next is(tests.dd_mdates(c, 'stock_transfer', x), v_p::text || ',' || (v_p + 3)::text, 'the moves: the send date for the first pair, the receive date for the second');
  return next is(tests.dd_mdates(c, 'stock_transfer', x, 'transfer_in'), v_p::text || ',' || (v_p + 3)::text, '... the receipt into the destination is on the receive date');
  return next is(tests.dd_edates(c, 'stock_transfer_receive', x), (v_p + 3)::text, 'the receive entry is dated the receive date');
  perform tests.as_postgres();
  return next is((select receive_date from public.stock_transfers where id = x), v_p + 3, 'receive_date is stored');
  return next is((select (received_at at time zone 'Africa/Khartoum')::date from public.stock_transfers where id = x), v_t, '... received_at stays real');
  return next is(tests.tr_bal(c, wb, a), 10::numeric, 'the destination holds what was received');
  return query select * from tests.tr_ties(c, 'back-dated transfer: ');
  -- the array form of the payload: today
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)));
  res := tests.dd_send(r, 'km_u', y);
  return next is(res ->> 'doc_date', v_t::text, 'a draft without a date is sent today');
  res := tests.dd_recv(r, 'kb_u', y, jsonb_build_array(tests.tr_rl(y, 1, 1)));
  return next is(res ->> 'receive_date', v_t::text, 'the array form of the receive payload = today');
  -- a send into a closed period
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_old));
  perform tests.dd_period(c, v_old, 'closed');
  v_w := tests.tr_written(c);
  e := tests.dd_serr2(r, 'km_u', y);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_old)), 'a send into a closed period: PERIOD_CLOSED {date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.tr_status(y), 'draft', '... still a draft');
  perform tests.dd_period(c, v_old, 'open');
  -- a cancel of a sent transfer is dated today, never before the send date
  res := tests.dd_send(r, 'km_u', y);
  return next is(res ->> 'doc_date', v_old::text, 'the same draft sends once the period is open again');
  e := tests.dd_cancel(r, 'km_u', y);
  return next is(e, null::jsonb, 'cancel of a sent transfer');
  return next is(tests.dd_mdates(c, 'stock_transfer_cancel', y), v_t::text, '... the goods come back dated today');
  return next is(tests.dd_edates(c, 'stock_transfer_cancel', y), v_t::text, '... and the entry');
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_p));
  perform tests.dd_send(r, 'km_u', y);
  perform tests.as_postgres();
  update public.stock_transfers set doc_date = v_t + 1 where id = y;
  v_w := tests.tr_written(c);
  e := tests.dd_cancel(r, 'km_u', y);
  return next is(e -> 'detail' -> 'errors', '[{"field":"doc_date","code":"before_send"}]'::jsonb, 'a cancel dated before the send date: doc_date/before_send');
  return next is(tests.tr_written(c), v_w, '... nothing written');
end $$;

-- ------------------------------------------------------------------ 05 same-branch transfer (receives at once) and the audit of a backfill
create or replace function tests.test_dd_05_transfer_auto_receive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('dd05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  w2 uuid := tests.tr_k(r, 'w2'); x uuid; res jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_today() - 10;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 4)), jsonb_build_object('doc_date', v_p));
  res := tests.dd_send(r, 'km_u', x);
  return next is(res ->> 'status', 'received', 'a same-branch transfer receives at once');
  return next is(res ->> 'doc_date', v_p::text, '... the send date');
  perform tests.as_postgres();
  return next is((select receive_date from public.stock_transfers where id = x), v_p, '... and the receive date is the same');
  return next is(tests.dd_mdates(c, 'stock_transfer', x), v_p::text, 'both moves are dated the document date');
  return next is(tests.tr_bal(c, w2, a), 4::numeric, 'the balance moved');
  return next is(tests.dd_mcreated(c, 'stock_transfer', x), v_t::text, 'the real creation time is today');
  return query select * from tests.tr_ties(c, 'back-dated same-branch transfer: ');
  -- a stored receive date is never before the send date, a sent row always has its date (table checks)
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.stock_transfers'::regclass and conname in ('stock_transfers_doc_date_chk', 'stock_transfers_receive_date_chk')), 2,
                 'the transfer table carries its two date checks');
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.stock_adjustments'::regclass and conname = 'stock_adjustments_doc_date_chk'), 1,
                 '... and the write-off table its check');
end $$;
