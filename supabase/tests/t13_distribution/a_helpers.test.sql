-- T013 PR 4a: helpers of the tests of import invoices and of expenses distributed over a shipment (t13_import, t13_distribution, t13_distribution_undo, t13_distribution_rules); no test here.
-- the company of the tests: that of the histories (his_co), with the year before open, so that a document dated back stands in January too
create or replace function tests.dst_co(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.his_co(p_email);
begin perform tests.dd_cover(tests.tr_k(r, 'company'), tests.dd_pd()); perform tests.as_postgres(); return r; end $$;
create or replace function tests.dst_acc(r jsonb, p_code text) returns uuid language sql stable as $$ select id from public.accounts where company_id = tests.tr_k(r, 'company') and code = p_code $$;
create or replace function tests.dst_bal(r jsonb, p_code text, p_day date default null, p_branch text default null) returns numeric language sql stable as $$
  select trim_scale(coalesce(sum(l.debit - l.credit), 0)) from public.journal_lines l where l.account_id = tests.dst_acc(r, p_code) and (p_day is null or l.entry_date <= p_day) and (p_branch is null or l.branch_id = tests.tr_k(r, p_branch)) $$;
-- a journal by hand, [[code, debit, or credit when below zero], ...]; the other side on 3214 when they do not meet
create or replace function tests.dst_jv(r jsonb, p_lines jsonb, p_date date default null, p_branch text default 'main')
returns uuid language plpgsql as $$
declare v jsonb; d numeric; i uuid := gen_random_uuid();
begin
  perform tests.as_postgres();
  select jsonb_agg(jsonb_build_object('account_id', tests.dst_acc(r, e ->> 0), case when (e ->> 1)::numeric > 0 then 'debit' else 'credit' end, abs((e ->> 1)::numeric)) order by n), sum((e ->> 1)::numeric) into v, d from jsonb_array_elements(p_lines) with ordinality q(e, n);
  if d <> 0 then v := v || jsonb_build_object('account_key', 'opening_balance', case when d > 0 then 'credit' else 'debit' end, abs(d)); end if;
  insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id) values (i, tests.tr_k(r, 'company'), tests.tr_k(r, p_branch), coalesce(p_date, tests.dd_today()), 'draft', 'manual', i);
  return private.post_journal(tests.tr_k(r, 'company'), tests.tr_k(r, p_branch), coalesce(p_date, tests.dd_today()), 'manual', i, 'مصروف', v);
end $$;
create or replace function tests.dst_lid(p_entry uuid, p_code text) returns uuid language sql volatile as $$ select l.id from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = p_entry and a.code = p_code order by l.line_no limit 1 $$;
-- an expense of one line: the id of its line
create or replace function tests.dst_exp(r jsonb, p_code text, p_amount numeric, p_date date default null, p_branch text default 'main')
returns uuid language sql as $$ select tests.dst_lid(tests.dst_jv(r, jsonb_build_array(jsonb_build_array(p_code, p_amount)), p_date, p_branch), p_code) $$;
-- a payload: sources [[journal line, amount or null, basis, {more keys}?], ...]
create or replace function tests.dst_pl(p_inv uuid, p_sources jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv, 'sources', (select jsonb_agg(jsonb_build_object('journal_line_id', e -> 0, 'basis', e -> 2)
    || case when jsonb_typeof(e -> 1) = 'null' then '{}'::jsonb else jsonb_build_object('amount_base', e -> 1) end || coalesce(e -> 3, '{}'::jsonb) order by n) from jsonb_array_elements(p_sources) with ordinality q(e, n))) || p_extra $$;
create or replace function tests.dst_post(r jsonb, p_payload jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.expense_distribution_post(tests.tr_k(r, 'company'), p_payload); perform tests.as_postgres(); return v; end $$;
create or replace function tests.dst_new(r jsonb, p_inv uuid, p_sources jsonb, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$ begin return (tests.dst_post(r, tests.dst_pl(p_inv, p_sources, p_extra)) ->> 'id')::uuid; end $$;
create or replace function tests.dst_err(r jsonb, p_payload jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.expense_distribution_post(%L, %L::jsonb)', r ->> 'company', p_payload)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.dst_cancel(r jsonb, p_id uuid, p_user text default 'user', p_reason text default 'سُجّل خطأ', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.expense_distribution_cancel(tests.tr_k(r, 'company'), p_id, p_reason, p_req); perform tests.as_postgres(); return v; end $$;
create or replace function tests.dst_cerr(r jsonb, p_id uuid, p_user text default 'user', p_reason text default 'سُجّل خطأ', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.expense_distribution_cancel(%L, %L, %L, %L)', r ->> 'company', p_id, p_reason, p_req)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.dst_rep(r jsonb, p_filters jsonb default '{}', p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_unallocated_import_expenses(tests.tr_k(r, 'company'), p_filters); perform tests.as_postgres(); return v; end $$;
create or replace function tests.dst_read(r jsonb, p_filters jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.expense_distributions_read(tests.tr_k(r, 'company'), p_filters); perform tests.as_postgres(); return v; end $$;
-- any call as a user: its refusal {code, detail}, or null
create or replace function tests.dst_call(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(p_sql); perform tests.as_postgres(); return v; end $$;
-- the lines of a document's entry, as clm_entry
create or replace function tests.dst_e(p_id uuid) returns text language sql stable as $$ select tests.clm_entry(journal_entry_id) from private.expense_distributions where id = p_id $$;
-- «net remaining other» of the report
create or replace function tests.dst_tot(v jsonb) returns text language sql immutable as $$ select concat_ws(' ', trim_scale((v ->> 'remaining')::numeric), trim_scale((v ->> 'other')::numeric), trim_scale((v ->> 'net')::numeric)) $$;
-- what a refusal must leave as it was
create or replace function tests.dst_print(r jsonb)
returns text language plpgsql as $$
declare t text; o text := tests.clm_print(r); v text;
begin
  foreach t in array array['private.expense_distributions', 'private.expense_distribution_sources', 'private.expense_distribution_shares', 'audit.log', 'public.accounts', 'public.purchase_invoices', 'public.purchase_line_receipts'] loop
    execute format('select count(*) || md5(coalesce(string_agg(x::text, '','' order by x::text), '''')) from %s x where company_id = $1', t) into v using tests.tr_k(r, 'company');
    o := o || ' ' || t || ':' || v;
  end loop;
  return o;
end $$;
-- the lowest balance of an account by code over all days from p_from on (year-closing entries left out)
create or replace function tests.dst_low(r jsonb, p_code text, p_from date default '2000-01-01')
returns numeric language sql stable as $$
  select trim_scale(min(q.b)) from (select l.entry_date as d, lead(l.entry_date) over (order by l.entry_date) as nx, sum(sum(l.debit - l.credit)) over (order by l.entry_date) as b from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
    where l.account_id = tests.dst_acc(r, p_code) and e.source_type <> 'year_close' group by l.entry_date) q where q.d >= p_from or q.nx > p_from or q.nx is null $$;
-- ---------------------------------------------------------------- the invariants: PR 3's, and those of distributions
create or replace function tests.dst_broken(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v text; z record;
begin
  v := tests.clm_broken(r);
  if v is not null then return v; end if;
  select 'D: the parts of ' || d.number into v from private.expense_distributions d where d.company_id = c and (d.amount_base <> d.transit_amount + d.inventory_amount + d.cogs_amount + d.loss_amount
      or d.amount_base <> (select sum(s.amount_base) from private.expense_distribution_sources s where s.distribution_id = d.id)
      or (d.transit_amount, d.inventory_amount, d.cogs_amount) <> (select coalesce(sum(p.transit_amount), 0), coalesce(sum(p.received_amount - p.cogs_amount), 0), coalesce(sum(p.cogs_amount), 0) from public.purchase_cost_spreads p where p.source_type = 'expense_distribution' and p.source_id = d.id and not p.undo)) limit 1;
  if v is not null then return v; end if;
  if exists (select 1 from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id where d.company_id = c and d.loss_amount = 0 and s.amount_base <> coalesce((select sum(x.amount) from private.expense_distribution_shares x where x.source_id = s.id), 0)) then return 'D: shares and their source'; end if;
  if exists (select 1 from (select s.distribution_id, x.invoice_line_id, sum(x.amount) as a from private.expense_distribution_shares x join private.expense_distribution_sources s on s.id = x.source_id where s.company_id = c group by 1, 2) q
              where q.a <> coalesce((select p.amount from public.purchase_cost_spreads p where p.source_type = 'expense_distribution' and p.source_id = q.distribution_id and p.line_id = q.invoice_line_id and not p.undo), 0)) then return 'D: shares and the spread'; end if;
  select 'D: over-distributed ' || l.id into v from public.journal_lines l join private.expense_distribution_sources s on s.journal_line_id = l.id join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted'
   where l.company_id = c group by l.id, l.debit having sum(s.amount_base) > l.debit limit 1;
  if v is not null then return v; end if;
  if exists (select 1 from private.expense_distributions d join public.journal_entries e on e.id = d.journal_entry_id where d.company_id = c and ((d.status = 'cancelled') <> (e.status = 'reversed') or (d.status = 'cancelled' and d.loss_amount = 0) <> exists (select 1 from public.purchase_cost_spreads p where p.source_id = d.id and p.undo))) then return 'D: a cancelled one and its trace'; end if;
  if exists (select 1 from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id and d.status = 'posted' join public.journal_entries e on e.id = s.entry_id where d.company_id = c and e.status <> 'posted') then return 'D: an expense taken back under a standing distribution'; end if;
  -- the report's proof, its «other» reckoned apart: every movement of the accounts in the span that is no open part of an expense dated in it
  for z in select least(a, b) as f, greatest(a, b) as t from (select tests.dd_today() - floor(random() * 25)::int as a, tests.dd_today() - floor(random() * 25)::int as b from generate_series(1, 2)) q loop
    v := tests.dst_proof(r, z.f, z.t);
    if v is not null then return v; end if;
  end loop;
  return null;
end $$;
create or replace function tests.dst_proof(r jsonb, p_from date, p_to date)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); o numeric; v jsonb := tests.dst_rep(r, jsonb_strip_nulls(jsonb_build_object('date_from', p_from, 'date_to', p_to, 'limit', 200))); rem numeric; n numeric;
begin
  with e as (select l.id, l.debit, l.credit, l.entry_date, e.source_type, e.id as entry, (select min(x.entry_date) from public.journal_entries x where x.reversal_of = e.id) as back from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
               join public.accounts a on a.id = l.account_id and a.import_basis is not null where l.company_id = c and e.source_type <> 'year_close' and l.entry_date <= p_to),
       t as (select s.journal_line_id as id, s.amount_base as a, d.distribution_date as at, d.cancel_date as off from private.expense_distribution_sources s join private.expense_distributions d on d.id = s.distribution_id where d.company_id = c)
  select coalesce((select sum(e.debit - e.credit) from e where e.entry_date >= coalesce(p_from, '2000-01-01')), 0),
         coalesce((select sum(e.debit - coalesce((select sum(t.a) from t where t.id = e.id and t.at <= p_to and (t.off is null or t.off > p_to)), 0)) from e where e.debit > 0 and e.source_type in ('manual', 'voucher', 'purchase_expense') and (e.back is null or e.back > p_to) and e.entry_date >= coalesce(p_from, '2000-01-01')), 0)
    into n, rem;
  if (rem, n - rem, n) is distinct from ((v ->> 'remaining')::numeric, (v ->> 'other')::numeric, (v ->> 'net')::numeric) then return format('D: the report %s .. %s says %s, not %s %s %s', p_from, p_to, tests.dst_tot(v), rem, n - rem, n); end if;
  if (select coalesce(sum((x ->> 'remaining')::numeric), 0) from jsonb_array_elements(v -> 'rows') x) <> rem and (v ->> 'count')::int <= 200 then return 'D: the rows and their sum'; end if;
  return null;
end $$;
create or replace function tests.dst_tax(r jsonb) returns uuid language plpgsql as $$
declare v uuid; begin perform tests.as_user(tests.tr_k(r, 'user')); v := (public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "ضريبة 17", "rate": 0.17, "is_inclusive": false}') ->> 'id')::uuid; perform tests.as_postgres(); return v; end $$;
-- a shipment of 10 at 100 dated p_days back, p_q of it arrived that day
create or replace function tests.dsr_ship(r jsonb, p_days int default 0, p_q numeric default 10) returns uuid language plpgsql as $$
declare v uuid := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', tests.dd_today() - p_days));
begin if p_q > 0 then perform tests.lat_note(r, v, jsonb_build_array(jsonb_build_array(1, p_q)), jsonb_build_object('note_date', tests.dd_today() - p_days)); end if; return v; end $$;
