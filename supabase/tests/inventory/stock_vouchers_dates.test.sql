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

-- The dates of the tests do not depend on the calendar: v_p (a past date) is 20 December and v_old (another month, for the closed-period cases) 10 March of
-- the PREVIOUS year, both always before today, on any day including 1 January. A test company has only the current fiscal year, so tests.dd_cover creates
-- the earlier years the dates need (the situation of every run from 1 January to March, whatever the day of the run).
create or replace function tests.dd_pd() returns date language sql stable as $$ select make_date(extract(year from tests.dd_today())::int - 1, 12, 20) $$;
create or replace function tests.dd_od() returns date language sql stable as $$ select make_date(extract(year from tests.dd_today())::int - 1, 3, 10) $$;

create or replace function tests.dd_cover(p_company uuid, p_date date)
returns void language plpgsql as $$
declare v_min date; v_y int; v_id uuid;
begin
  perform tests.as_postgres();
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = p_company;
  while v_min > p_date loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (p_company, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_id;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select p_company, v_id, (make_date(v_y, 1, 1) + make_interval(months => m.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => m.n + 1))::date - 1)
      from generate_series(0, 11) as m(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
end $$;

-- T014: it is midday in the company, whatever the hour of the run: its time zone becomes the whole-hour one where it is now between 12:00 and 13:00, so the
-- test's documents of «today» and the moment they are entered never fall on two days, and the company's day is the UTC day (its periods cover it)
create or replace function tests.dd_noon(p_company uuid)
returns void language plpgsql as $$
declare v_off int := 12 - extract(hour from now() at time zone 'UTC')::int;
begin
  perform tests.dd_cover(p_company, (now() at time zone 'UTC')::date - 3);
  perform tests.as_postgres();
  update public.companies set timezone = case when v_off = 0 then 'Etc/GMT' when v_off > 0 then 'Etc/GMT-' || v_off else 'Etc/GMT+' || (- v_off) end where id = p_company;
end $$;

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

-- created_at of a stock move is the real clock (clock_timestamp()) while now() is frozen for the whole bundle, so "is today" is false across Khartoum midnight:
-- the real timestamp is asserted as a property instead (not before the transaction started, not after this instant, never before the move's own date)
create or replace function tests.dd_mreal(p_company uuid, p_source text, p_doc uuid)
returns boolean language plpgsql as $$
begin
  perform tests.as_postgres();
  return coalesce((select bool_and(m.created_at >= now() and m.created_at <= clock_timestamp() and m.created_at >= m.move_date)
                     from public.stock_moves m where m.company_id = p_company and m.source_type = p_source and m.source_id = p_doc), false);
end $$;

-- the period of a date closed / opened again (the period is created first when the year is new)
create or replace function tests.dd_period(p_company uuid, p_date date, p_status text)
returns void language plpgsql as $$
begin
  perform tests.dd_cover(p_company, p_date);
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
  x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_avg numeric; v_l jsonb; v_w text;
begin
  perform tests.dd_cover(c, v_p);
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
  return next ok(tests.dd_mreal(c, 'stock_voucher', y), 'the real timestamp of the move (created_at) is today');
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
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_old date := tests.dd_od();
  v_w text; v_avg numeric;
begin
  perform tests.dd_cover(c, v_old);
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
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; z uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_old date := tests.dd_od();
  v_w text; v_ver int; v_l jsonb; v_rev jsonb;
begin
  perform tests.dd_cover(c, v_old);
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
  return next ok(tests.dd_mreal(c, 'stock_adjustment', x), '... the move keeps its real creation time');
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
  x uuid; y uuid; res jsonb; e jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_old date := tests.dd_od(); v_w text; v_l jsonb;
begin
  perform tests.dd_cover(c, v_old);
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
  return next ok(tests.dd_mreal(c, 'stock_transfer', x), '... the moves keep the real creation time');
  perform tests.as_postgres();
  return next is((select (sent_at at time zone 'Africa/Khartoum')::date from public.stock_transfers where id = x), v_t, 'sent_at is real');
  return next is(tests.ad_audit(c, 'stock_transfer_send', x) ->> 'doc_date', v_p::text, 'the audit event names the send date');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_send', x)), '1142:D:157.68:MAIN 1141:C:157.68:MAIN', 'the cost is the current average (10 x 15.768)');
  v_l := tests.ir_call(tests.tr_k(r, 'km_u'), c, 'report_goods_in_transit', '{}'::jsonb);
  return next is((v_l -> 'transfers' -> 0 ->> 'days_in_transit')::int, v_t - v_p, 'goods in transit: days in transit from the send date (business date)');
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
  w2 uuid := tests.tr_k(r, 'w2'); x uuid; res jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd();
begin
  perform tests.dd_cover(c, v_p);
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 4)), jsonb_build_object('doc_date', v_p));
  res := tests.dd_send(r, 'km_u', x);
  return next is(res ->> 'status', 'received', 'a same-branch transfer receives at once');
  return next is(res ->> 'doc_date', v_p::text, '... the send date');
  perform tests.as_postgres();
  return next is((select receive_date from public.stock_transfers where id = x), v_p, '... and the receive date is the same');
  return next is(tests.dd_mdates(c, 'stock_transfer', x), v_p::text, 'both moves are dated the document date');
  return next is(tests.tr_bal(c, w2, a), 4::numeric, 'the balance moved');
  return next ok(tests.dd_mreal(c, 'stock_transfer', x), 'the real creation time is today');
  return query select * from tests.tr_ties(c, 'back-dated same-branch transfer: ');
  -- a stored receive date is never before the send date, a sent row always has its date (table checks)
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.stock_transfers'::regclass and conname in ('stock_transfers_doc_date_chk', 'stock_transfers_receive_date_chk')), 2,
                 'the transfer table carries its two date checks');
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.stock_adjustments'::regclass and conname = 'stock_adjustments_doc_date_chk'), 1,
                 '... and the write-off table its check');
end $$;

-- ------------------------------------------------------------------ O33 / I-2 helpers
-- a POSTED count of a warehouse (all as the owner), its posting shifted to p_day (counts post "now"; the test moves it to the day the case needs, noon of the
-- company day). p_scope as stock_count_start takes it; p_lines the record lines {item_id, counted_qty}. Returns the count id.
create or replace function tests.dd_count(r jsonb, p_wh text, p_scope jsonb, p_lines jsonb, p_day date)
returns uuid language plpgsql as $$
declare x uuid; c uuid := tests.tr_k(r, 'company');
begin
  x := tests.cn_start(r, 'user', p_wh, p_scope);
  perform tests.cn_rec(r, 'user', x, p_lines);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_submit(c, x);
  perform public.stock_count_post(c, x);
  perform tests.as_postgres();
  update public.stock_counts set posted_at = (p_day + time '12:00') at time zone 'Africa/Khartoum' where id = x;
  return x;
end $$;

-- the VALIDATION_FAILED errors of the post of a voucher / write-off, or null
create or replace function tests.dd_cerr(p_result jsonb)
returns jsonb language sql immutable as $$ select case when p_result ->> 'code' = 'VALIDATION_FAILED' then p_result -> 'detail' -> 'errors' else p_result end $$;

-- the before_count error of a line
create or replace function tests.dd_bc(p_line int, p_count uuid, p_day date)
returns jsonb language plpgsql as $$
declare v_no text;
begin
  perform tests.as_postgres();
  select number into v_no from public.stock_counts where id = p_count;
  return jsonb_build_object('line', p_line, 'field', 'doc_date', 'code', 'before_count', 'count_id', p_count, 'count_number', v_no, 'count_date', p_day);
end $$;

-- ------------------------------------------------------------------ 06 I-2: a back-dated move is stamped at the END of its day; order and transit balance
create or replace function tests.test_dd_06_end_of_day_ordering()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); x uuid; y uuid; res jsonb; v_t date := tests.dd_today(); v_p date := tests.dd_pd();
  v_y date := tests.dd_today() - 1; v_l jsonb; v_end timestamptz := ((tests.dd_pd() + 1)::timestamp at time zone 'Africa/Khartoum') - interval '1 microsecond';
begin
  perform tests.dd_cover(c, v_p);
  perform tests.tr_stock_a(r);
  -- the stamp: the end of the document's day minus one microsecond
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_p)));
  perform tests.sv_post(r, 'km_u', x);
  perform tests.as_postgres();
  return next is((select min(m.move_date) from public.stock_moves m where m.source_type = 'stock_voucher' and m.source_id = x), v_end,
                 'a back-dated voucher''s move is stamped at the end of its day minus one microsecond');
  -- a document dated today keeps its real timestamp
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_t)));
  perform tests.sv_post(r, 'km_u', x);
  perform tests.as_postgres();
  return next is((select (m.move_date at time zone 'Africa/Khartoum')::date = v_t and m.move_date <> ((v_t + 1)::timestamp at time zone 'Africa/Khartoum') - interval '1 microsecond'
                     from public.stock_moves m where m.source_type = 'stock_voucher' and m.source_id = x),
                 true, 'a document dated today keeps the real timestamp (today, not the end-of-day stamp)');
  -- the transfer of the review: sent on the previous day at 18:00 (real), received the next day back-dated to the send day.
  -- A transfer posted today is shifted to yesterday 18:00 as the test's clock (moves, send time, document date), then received with receive_date = that day.
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.dd_send(r, 'km_u', y);
  perform tests.as_postgres();
  alter table public.stock_moves disable trigger user;
  update public.stock_moves set move_date = (v_y + time '18:00') at time zone 'Africa/Khartoum', created_at = (v_y + time '18:00') at time zone 'Africa/Khartoum'
   where company_id = c and source_type = 'stock_transfer' and source_id = y;
  alter table public.stock_moves enable trigger user;
  alter table public.stock_transfers disable trigger user;
  update public.stock_transfers set doc_date = v_y, sent_at = (v_y + time '18:00') at time zone 'Africa/Khartoum' where id = y;
  alter table public.stock_transfers enable trigger user;
  res := tests.dd_recv(r, 'kb_u', y, jsonb_build_object('doc_date', v_y, 'lines', jsonb_build_array(tests.tr_rl(y, 1, 10))));
  return next is(res ->> 'receive_date', v_y::text, 'received today with the send day as the receive date');
  perform tests.as_postgres();
  return next is((select min(m.move_date) from public.stock_moves m where m.source_type = 'stock_transfer' and m.source_id = y and m.created_at > now() - interval '1 hour'
                   and m.move_date > (v_y + time '18:00') at time zone 'Africa/Khartoum'),
                 ((v_y + 1)::timestamp at time zone 'Africa/Khartoum') - interval '1 microsecond',
                 'the back-dated receive is stamped at the end of the send day, after the 18:00 send');
  return next is((select min(run) >= 0 from (select sum(m.qty) over (partition by m.warehouse_id order by m.move_date, m.created_at, m.id) as run
                                              from public.stock_moves m where m.company_id = c and m.source_type = 'stock_transfer' and m.source_id = y and m.warehouse_id <> w) q),
                 true, 'the running balance of the transit and the destination never goes negative in the order of the item card');
  v_l := tests.ir_call(tests.tr_k(r, 'user'), c, 'report_item_card', jsonb_build_object('item_id', a, 'from', v_y, 'to', v_y));
  return next is((select string_agg(e ->> 'warehouse_code' || ':' || (e ->> 'qty')::numeric::text, ',' order by ord)
                    from jsonb_array_elements(v_l -> 'rows') with ordinality as t(e, ord) where e ->> 'source_id' = y::text),
                 (select code from public.warehouses where id = w) || ':-10.000000,WB:10.000000',
                 'the item card lists the send out of the source (18:00) before the destination''s receipt (back-dated, end of the day)');
  return query select * from tests.tr_ties(c, 'end-of-day ordering: ');
end $$;

-- ------------------------------------------------------------------ 07 O33: refused on or before a posted count (voucher issue / receipt, write-off)
-- Dates: the count is posted on 1 December of the previous year (v_c); every case is relative to that day, so nothing depends on the day of the run.
create or replace function tests.test_dd_07_before_count_vouchers_and_write_offs()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; k1 uuid; k2 uuid; res jsonb; e jsonb; v_w text; v_t date := tests.dd_today();
  v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1);
begin
  perform tests.dd_cover(c, v_c - 5);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 20, 2);
  -- the count of 1 December finds 2 pieces of A1 missing (counted 10.5 of 12.5)
  k1 := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(a, 10.5)), v_c);
  return next is(tests.tr_bal(c, w, a), 10.5::numeric, 'the count adjusted A1 to 10.5 (-2)');
  -- an issue back-dated to the day of the count is refused (the count already took that day's stock into account)
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('doc_date', v_c)));
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, k1, v_c)), 'an issue dated the day of the count is refused: doc_date/before_count {count_id, count_number, count_date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.sv_status(x), 'draft', '... still a draft');
  -- before the count day: refused too; a save is NOT refused (the draft saved above), only the post
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', x, 'doc_date', v_c - 3)));
  return next is(tests.sv_get(r, 'km_u', x) -> 'voucher' ->> 'doc_date', (v_c - 3)::text, 'the check is at post only: a draft dated before the count saves');
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', x)), jsonb_build_array(tests.dd_bc(1, k1, v_c)), 'a date before the count day is refused too (count_date is the count''s day)');
  -- the day after the count: allowed
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', x, 'doc_date', v_c + 1)));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'doc_date', (v_c + 1)::text, 'dated the day after the count: posts');
  return next is(tests.tr_bal(c, w, a), 8.5::numeric, '... the balance moved by the issue (10.5 - 2)');
  -- a receipt is refused the same way
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_c)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', y)), jsonb_build_array(tests.dd_bc(1, k1, v_c)), 'a receipt dated the count day: doc_date/before_count');
  -- a second, later count: the error names the LATEST posted count; per line
  k2 := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(a, 8.5)), v_c + 3);
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 1), tests.sv_l(bi, p, 1)), jsonb_build_object('doc_date', v_c + 2)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', y)), jsonb_build_array(tests.dd_bc(1, k2, v_c + 3)),
                 'two counts: the later one is named (v_c + 3), and only the line of the counted item (line 1)');
  -- a partial count (items scope) that does not cover the item never blocks it
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(bi, p, 1)), jsonb_build_object('id', y, 'doc_date', v_c - 2)));
  res := tests.sv_post(r, 'km_u', y);
  return next is(res ->> 'doc_date', (v_c - 2)::text, 'B1 was in no count (the sheet had an uncounted line or none): a back-dated receipt of B1 posts');
  -- today-dated documents are never blocked, with or without the date
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_t)));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'doc_date', v_t::text, 'a document dated today posts after a count');
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(tests.sv_post(r, 'km_u', x) ->> 'doc_date', v_t::text, '... and one with no date');
  -- a write-off: the same rule
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('doc_date', v_c + 3)));
  return next is(tests.dd_cerr(tests.ad_perr(r, 'mgr_u', x)), jsonb_build_array(tests.dd_bc(1, k2, v_c + 3)), 'a write-off dated the count day: doc_date/before_count');
  perform tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('id', x, 'doc_date', v_c + 4)));
  return next is(tests.ad_postd(r, 'mgr_u', x) ->> 'doc_date', (v_c + 4)::text, '... the day after: posts');
end $$;

-- ------------------------------------------------------------------ 08 O33: transfers (send = source, receive = destination), opening stock
create or replace function tests.test_dd_08_before_count_transfers_and_opening()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); x uuid; y uuid; k1 uuid; k2 uuid; res jsonb; e jsonb; v_w text; m jsonb;
  v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1); v_o date := make_date(extract(year from tests.dd_today())::int - 1, 11, 10);
begin
  perform tests.dd_cover(c, v_o - 5);
  perform tests.tr_stock_a(r);
  -- the SOURCE warehouse counted on the 1st: a send dated that day is refused, the day after it goes
  k1 := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 12.5)), v_c);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_c));
  v_w := tests.tr_written(c);
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, k1, v_c)), 'a send dated the count day of the SOURCE warehouse: doc_date/before_count');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.tr_status(x), 'draft', '... still a draft');
  perform tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', x, 'doc_date', v_c + 1));
  res := tests.dd_send(r, 'km_u', x);
  return next is(res ->> 'doc_date', (v_c + 1)::text, 'the day after the count: the send goes');
  -- the DESTINATION warehouse counted on the 5th (a counted line of 0 for A1 there): a receive dated on or before that day is refused
  k2 := tests.dd_count(r, 'wb', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 0)), v_c + 5);
  v_w := tests.tr_written(c);
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', v_c + 5, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 1))));
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, k2, v_c + 5)), 'a receive dated the count day of the DESTINATION warehouse: doc_date/before_count');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  res := tests.dd_recv(r, 'kb_u', x, jsonb_build_object('doc_date', v_c + 6, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 1))));
  return next is(res ->> 'receive_date', (v_c + 6)::text, 'a receive the day after the destination''s count goes');
  -- the receive of an array-form payload is dated today and never blocked
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform tests.dd_send(r, 'km_u', y);
  res := tests.dd_recv(r, 'kb_u', y, jsonb_build_array(tests.tr_rl(y, 1, 1)));
  return next is(res ->> 'receive_date', tests.dd_today()::text, 'a today-dated send and receive are never blocked by a count');

  -- opening stock: a document dated before the item's opening date in the warehouse is refused (before_opening {opening_date})
  m := tests.stk_move(c, tests.tr_k(r, 'main'), w, ci, null, 5, 3, 'opening', (v_o + time '12:00') at time zone 'Africa/Khartoum', null);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1)), jsonb_build_object('doc_date', v_o - 1)));
  e := tests.sv_perr(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(jsonb_build_object('line', 1, 'field', 'doc_date', 'code', 'before_opening', 'opening_date', v_o)),
                 'a document dated before the opening-stock date: doc_date/before_opening {opening_date}');
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1)), jsonb_build_object('id', x, 'doc_date', v_o)));
  return next is(tests.sv_post(r, 'km_u', x) ->> 'doc_date', v_o::text, 'dated the opening day itself: posts (the opening is not after it)');
  -- an opening that was undone no longer counts
  perform tests.stk_undo(c, tests.tr_k(r, 'main'), w, ci, 5, m);
  y := tests.sv_draft(r, 'user', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1, '{"unit_cost":3}')), jsonb_build_object('doc_date', v_o - 1)));
  return next is(tests.sv_post(r, 'user', y) ->> 'doc_date', (v_o - 1)::text, 'after the opening was reversed, a document dated before it posts');
end $$;

-- ------------------------------------------------------------------ 09 no_fiscal_period, zero-value transfer in a closed period, company time zone, receive replay
create or replace function tests.test_dd_09_period_zone_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); x uuid; y uuid; res jsonb; res2 jsonb; e jsonb; v_w text; v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_old date := tests.dd_od();
  v_far date := make_date(extract(year from tests.dd_today())::int - 6, 6, 1); v_tz text; v_lt date; v_req text := gen_random_uuid()::text;
begin
  perform tests.dd_cover(c, v_old);
  perform tests.tr_stock_a(r);
  -- no fiscal period for the date (and none that can be created): doc_date/no_fiscal_period at the post
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_far)));
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(tests.dd_cerr(e), '[{"field":"doc_date","code":"no_fiscal_period"}]'::jsonb, 'a date with no fiscal period: doc_date/no_fiscal_period');
  return next is(tests.tr_written(c), v_w, '... nothing written');

  -- a ZERO-VALUE transfer is refused in a closed period too (it posts no entry, the period is judged all the same)
  perform tests.tr_stock(r, 'w', 'ci', 5, 0);
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(ci, p, 2)), jsonb_build_object('doc_date', v_old));
  perform tests.dd_period(c, v_old, 'closed');
  v_w := tests.tr_written(c);
  e := tests.dd_serr2(r, 'km_u', y);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_old)), 'a zero-value send into a closed period: PERIOD_CLOSED {date}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.dd_period(c, v_old, 'open');
  return next is(tests.dd_send(r, 'km_u', y) ->> 'doc_date', v_old::text, '... and it goes once the period is open');
  perform tests.dd_period(c, v_old, 'closed');
  e := tests.dd_rerr2(r, 'kb_u', y, jsonb_build_object('doc_date', v_old, 'lines', jsonb_build_array(tests.tr_rl(y, 1, 2))));
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_old)), 'a zero-value receive into a closed period: PERIOD_CLOSED {date}');
  perform tests.dd_period(c, v_old, 'open');

  -- the receive replay: the same request_id returns the original result, whatever date the repeat carries
  y := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)), jsonb_build_object('doc_date', v_p));
  perform tests.dd_send(r, 'km_u', y);
  res := tests.dd_recv(r, 'kb_u', y, jsonb_build_object('request_id', v_req, 'doc_date', v_p + 1, 'lines', jsonb_build_array(tests.tr_rl(y, 1, 2))));
  v_w := tests.tr_written(c);
  res2 := tests.dd_recv(r, 'kb_u', y, jsonb_build_object('request_id', v_req, 'doc_date', v_p + 2, 'lines', jsonb_build_array(tests.tr_rl(y, 1, 2))));
  return next is(res2 - 'replayed', res, 'the replay with a different date returns the original result unchanged (but for replayed: true)');
  return next is(res2 ->> 'replayed', 'true', '... flagged as a replay');
  return next is(tests.tr_written(c), v_w, '... and writes nothing');
  perform tests.as_postgres();
  return next is((select receive_date from public.stock_transfers where id = y), v_p + 1, '... receive_date is the first one');

  -- the company time zone: the document date is the company day, not the UTC day. A zone whose date differs from UTC's is picked, so the test holds at any hour.
  v_tz := case when (now() at time zone 'Pacific/Kiritimati')::date <> (now() at time zone 'UTC')::date then 'Pacific/Kiritimati' else 'Pacific/Pago_Pago' end;
  v_lt := (now() at time zone v_tz)::date;
  update public.companies set timezone = v_tz where id = c;
  perform tests.dd_cover(c, v_lt - 1);
  perform private.ensure_fiscal_year(c, v_lt);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'doc_date', v_lt::text, 'posting without a date: the company-local day (' || v_tz || '), not the UTC day');
  perform tests.as_postgres();
  return next is((select (min(m.move_date) at time zone v_tz)::date from public.stock_moves m where m.source_type = 'stock_voucher' and m.source_id = x), v_lt, '... the move is on that company day');
  return next is((select (e.entry_date) from public.journal_entries e where e.company_id = c and e.source_type = 'stock_voucher' and e.source_id = x limit 1), v_lt, '... and the entry');
  return next is(tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('doc_date', v_lt + 1))) -> 'detail' -> 'errors',
                 '[{"field":"doc_date","code":"future"}]'::jsonb, 'the day after the company-local day is a future date');
end $$;

-- ------------------------------------------------------------------ 10 O33 on the destination of an auto-received (same-branch) transfer; the helper is not callable
create or replace function tests.test_dd_10_auto_receive_destination_guard()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('dd10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); x uuid; kd uuid; ks uuid; k2 uuid; e jsonb; v_w text; m jsonb;
  v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1); v_o date := make_date(extract(year from tests.dd_today())::int - 1, 11, 10);
begin
  perform tests.dd_cover(c, v_o - 5);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'ci', 6, 3);
  -- the destination (W2, same branch) counted A1 on the 1st: a send dated that day is refused for the DESTINATION, the error names it
  kd := tests.dd_count(r, 'w2', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 0)), v_c);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_c));
  v_w := tests.tr_written(c);
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, kd, v_c) || jsonb_build_object('warehouse_id', w2)),
                 'a same-branch send dated the count day of the DESTINATION: before_count, with the destination''s warehouse_id');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- both warehouses refuse the same line: one entry, the later day (here the source's count, later: no warehouse_id)
  ks := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 12.5)), v_c + 2);
  perform tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', x, 'doc_date', v_c + 1));
  return next is(tests.dd_cerr(tests.dd_serr2(r, 'km_u', x)), jsonb_build_array(tests.dd_bc(1, ks, v_c + 2)),
                 'both refuse the same line (source count on the 3rd, destination count on the 1st): one entry, the later day, the source''s (no warehouse_id)');
  perform tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', x, 'doc_date', v_c + 3));
  return next is(tests.dd_send(r, 'km_u', x) ->> 'status', 'received', 'the day after both counts: the send goes (and receives at once)');
  -- opening stock at the destination: a send dated before it is refused for the destination
  m := tests.stk_move(c, tests.tr_k(r, 'main'), w2, ci, null, 2, 3, 'opening', (v_o + time '12:00') at time zone 'Africa/Khartoum', null);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(ci, p, 1)), jsonb_build_object('doc_date', v_o - 1));
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(jsonb_build_object('line', 1, 'field', 'doc_date', 'code', 'before_opening', 'opening_date', v_o, 'warehouse_id', w2)),
                 'a same-branch send dated before the DESTINATION''s opening: before_opening with the destination''s warehouse_id');
  perform tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(ci, p, 1)), jsonb_build_object('id', x, 'doc_date', v_o));
  return next is(tests.dd_send(r, 'km_u', x) ->> 'status', 'received', '... on the opening day it goes');

  -- a receive names the line by its position in the p_lines array (like its other errors), not by the transfer's line number
  perform tests.tr_stock(r, 'w', 'bi', 20, 2);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(ci, p, 1), tests.tr_line(tests.tr_k(r, 'bi'), p, 1)), jsonb_build_object('doc_date', v_c - 3));
  perform tests.dd_send(r, 'km_u', x);
  k2 := tests.dd_count(r, 'wb', jsonb_build_object('item_ids', jsonb_build_array(tests.tr_k(r, 'bi'))), jsonb_build_array(tests.cn_l(tests.tr_k(r, 'bi'), 0)), v_c);
  e := tests.dd_rerr2(r, 'kb_u', x, jsonb_build_object('doc_date', v_c, 'lines', jsonb_build_array(tests.tr_rl(x, 2, 1), tests.tr_rl(x, 1, 1))));
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, k2, v_c)),
                 'a receive: the before_count line is the array position (B1 is line 2 of the transfer but first in the array)');

  -- the helper is not executable by the application roles
  perform tests.as_postgres();
  return next is((select has_function_privilege('authenticated', 'private.stock_doc_date_errors(uuid, uuid, date, jsonb)', 'execute')), false, 'authenticated cannot execute private.stock_doc_date_errors');
  return next is((select has_function_privilege('anon', 'private.stock_doc_date_errors(uuid, uuid, date, jsonb)', 'execute')), false, '... nor anon');
  return next is((select count(*)::int from pg_proc pr, aclexplode(pr.proacl) ac where pr.oid = 'private.stock_doc_date_errors(uuid, uuid, date, jsonb)'::regprocedure and ac.grantee = 0), 0,
                 '... nor PUBLIC');
end $$;

-- ------------------------------------------------------------------ 11 O33: a batch-tracked item, two live opening moves
create or replace function tests.test_dd_11_batches_and_two_openings()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('dd11@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); l1 uuid; l2 uuid; x uuid; k uuid; m1 jsonb; m2 jsonb; e jsonb;
  v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1);
  v_o1 date := make_date(extract(year from tests.dd_today())::int - 1, 10, 5); v_o2 date := make_date(extract(year from tests.dd_today())::int - 1, 10, 20);
begin
  perform tests.dd_cover(c, v_o1 - 5);
  -- a batch-tracked item (two batches): the count covers the ITEM in the warehouse, whatever batch lines were counted
  l1 := tests.stk_batch(c, t, 'L1', tests.dd_today() + 90);
  l2 := tests.stk_batch(c, t, 'L2', tests.dd_today() + 120);
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, l1);
  perform tests.tr_stock(r, 'w', 't', 5, 4.4444, l2);
  k := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(t)), jsonb_build_array(tests.cn_l(t, 8, l1)), v_c);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1)), jsonb_build_object('doc_date', v_c)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', x)), jsonb_build_array(tests.dd_bc(1, k, v_c)), 'a batch-tracked item, FEFO issue dated the count day: before_count');
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1, jsonb_build_object('batch_id', l2))), jsonb_build_object('id', x, 'doc_date', v_c)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', x)), jsonb_build_array(tests.dd_bc(1, k, v_c)),
                 '... and a named batch the count did not record is refused too (the guard is per item and warehouse, not per batch)');
  perform tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1, jsonb_build_object('batch_id', l2))), jsonb_build_object('id', x, 'doc_date', v_c + 1)));
  return next is(tests.sv_post(r, 'km_u', x) ->> 'doc_date', (v_c + 1)::text, '... the day after it posts');

  -- two live opening moves of one item in one warehouse: the later opening date counts
  m1 := tests.stk_move(c, tests.tr_k(r, 'main'), w, ci, null, 5, 3, 'opening', (v_o1 + time '12:00') at time zone 'Africa/Khartoum', null);
  m2 := tests.stk_move(c, tests.tr_k(r, 'main'), w, ci, null, 4, 3, 'opening', (v_o2 + time '12:00') at time zone 'Africa/Khartoum', null);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1)), jsonb_build_object('doc_date', v_o2 - 3)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', x)), jsonb_build_array(jsonb_build_object('line', 1, 'field', 'doc_date', 'code', 'before_opening', 'opening_date', v_o2)),
                 'two live openings (5 Oct, 20 Oct): a date between them is refused with the LATER opening date');
  perform tests.stk_undo(c, tests.tr_k(r, 'main'), w, ci, 4, m2);
  perform tests.sv_post(r, 'km_u', x);
  return next is((select doc_date from public.stock_vouchers where id = x), v_o2 - 3, 'the later opening undone: the date between them now posts');
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1)), jsonb_build_object('doc_date', v_o1 - 1)));
  return next is(tests.dd_cerr(tests.sv_perr(r, 'km_u', x)), jsonb_build_array(jsonb_build_object('line', 1, 'field', 'doc_date', 'code', 'before_opening', 'opening_date', v_o1)),
                 '... and before the remaining opening it is refused with that one''s date');
end $$;

-- ------------------------------------------------------------------ 12 / 13 the merge of the source's and the destination's refusals of an auto-received send
-- W and W2 are both of the MAIN branch, so a send W -> W2 receives at once and is judged on both warehouses.
create or replace function tests.test_dd_12_merge_both_refuse_same_line()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('dd12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); x uuid; ks uuid; kd uuid; e jsonb;
  v_d date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1);
begin
  perform tests.dd_cover(c, v_d - 5);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'ci', 6, 3);
  -- the source counted A1 on day D, the destination on D + 2; a send dated D: both refuse line 1, ONE entry, the later day = the destination's (with warehouse_id)
  ks := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 12.5)), v_d);
  kd := tests.dd_count(r, 'w2', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 0)), v_d + 2);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('doc_date', v_d));
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(jsonb_array_length(tests.dd_cerr(e)), 1, 'both warehouses refuse the same line: exactly one entry for (line 1, before_count)');
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, kd, v_d + 2) || jsonb_build_object('warehouse_id', w2)),
                 '... it is the LATER day''s count: the destination''s (D + 2), carrying the destination''s warehouse_id');
  -- the opposite order: the source counted later: the source's entry, no warehouse_id
  perform tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', x, 'doc_date', v_d));
  -- a tie: both counted C1 on the same day D + 1 (source first): the source's entry, no warehouse_id
  ks := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(ci)), jsonb_build_array(tests.cn_l(ci, 6)), v_d + 1);
  kd := tests.dd_count(r, 'w2', jsonb_build_object('item_ids', jsonb_build_array(ci)), jsonb_build_array(tests.cn_l(ci, 0)), v_d + 1);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(ci, p, 1)), jsonb_build_object('doc_date', v_d));
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, ks, v_d + 1)), 'both counted on the same day (a tie): the source''s entry, no warehouse_id');
  -- the source's count later than the destination's: the source's entry
  perform tests.dd_count(r, 'w2', jsonb_build_object('item_ids', jsonb_build_array(ci)), jsonb_build_array(tests.cn_l(ci, 0)), v_d + 1);
  ks := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(ci)), jsonb_build_array(tests.cn_l(ci, 6)), v_d + 4);
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, ks, v_d + 4)), 'the source counted later than the destination: the source''s entry, no warehouse_id');
end $$;

create or replace function tests.test_dd_13_merge_different_lines()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('dd13@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece');
  w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); x uuid; ks uuid; kd uuid; e jsonb;
  v_d date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1);
begin
  perform tests.dd_cover(c, v_d - 5);
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 20, 2);
  -- only the destination refuses line 1 (A1), only the source refuses line 2 (B1): two entries, each naming the right warehouse
  kd := tests.dd_count(r, 'w2', jsonb_build_object('item_ids', jsonb_build_array(a)), jsonb_build_array(tests.cn_l(a, 0)), v_d);
  ks := tests.dd_count(r, 'w', jsonb_build_object('item_ids', jsonb_build_array(bi)), jsonb_build_array(tests.cn_l(bi, 20)), v_d);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1), tests.tr_line(bi, p, 1)), jsonb_build_object('doc_date', v_d));
  e := tests.dd_serr2(r, 'km_u', x);
  return next is(tests.dd_cerr(e), jsonb_build_array(tests.dd_bc(1, kd, v_d) || jsonb_build_object('warehouse_id', w2), tests.dd_bc(2, ks, v_d)),
                 'two lines, two warehouses: line 1 refused by the destination (warehouse_id), line 2 by the source (none), ordered by line');
end $$;
