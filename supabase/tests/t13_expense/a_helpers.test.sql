-- T013 PR 4b: helpers of the tests of an import's expense recorded from the window (t13_expense, t13_expense_rules, t13_expense_due); no test here.
create or replace function tests.exp_rate(r jsonb, p_rate numeric, p_back int default null) returns void language plpgsql as $$ begin perform tests.as_postgres();
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (tests.tr_k(r, 'company'), 'USD', p_rate, case when p_back is null then clock_timestamp() else ((tests.dd_today() - p_back)::timestamp + time '09:00') at time zone 'Africa/Khartoum' end); end $$;
create or replace function tests.exp_sup(r jsonb, p_name text, p_cur text default 'SDG', p_terms int default null) returns uuid language plpgsql as $$ declare v uuid; begin perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.supplier_upsert(tests.tr_k(r, 'company'), jsonb_strip_nulls(jsonb_build_object('name', p_name, 'currency', p_cur, 'payment_terms_days', p_terms))) ->> 'id')::uuid; perform tests.as_postgres(); return v; end $$;
-- a member under the key p_k, in one branch or all
create or replace function tests.exp_who(r jsonb, p_k text, p_role text, p_branch text default null) returns jsonb language plpgsql as $$ declare u uuid; begin perform tests.as_postgres(); u := tests.create_user(p_k || '.' || (r ->> 'company') || '@x.test');
  perform tests.add_member(tests.tr_k(r, 'company'), u, p_role, case when p_branch is not null then array[(select code from public.branches where id = tests.tr_k(r, p_branch))] end); return r || jsonb_build_object(p_k, u); end $$;
create or replace function tests.exp_boxb(r jsonb) returns jsonb language sql volatile as $$ select r || jsonb_build_object('boxb', (select id from public.cash_accounts where branch_id = tests.tr_k(r, 'b') and currency = 'SDG')) $$;
-- the payee: a box by its key, or a supplier by his id
create or replace function tests.exp_box(r jsonb, k text) returns jsonb language sql immutable as $$ select jsonb_build_object('type', 'cash', 'cash_account_id', r ->> k) $$;
create or replace function tests.exp_to(r jsonb, p_sup uuid, p_branch text default 'main') returns jsonb language sql immutable as $$ select jsonb_build_object('type', 'supplier', 'supplier_id', p_sup, 'branch_id', r ->> p_branch) $$;
-- a payload in the currency of the payee
create or replace function tests.exp_pl(r jsonb, p_code text, p_amount numeric, p_payee jsonb, p_extra jsonb default '{}') returns jsonb language sql volatile as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'account_id', tests.dst_acc(r, p_code), 'amount', p_amount, 'payee', p_payee, 'currency',
    coalesce((select currency from public.cash_accounts where id = (p_payee ->> 'cash_account_id')::uuid), (select currency from public.suppliers where id = (p_payee ->> 'supplier_id')::uuid), 'SDG')) || p_extra $$;
create or replace function tests.exp_post(r jsonb, p_payload jsonb, p_user text default 'user') returns jsonb language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.import_expense_post(tests.tr_k(r, 'company'), p_payload); perform tests.as_postgres(); return v; end $$;
create or replace function tests.exp_new(r jsonb, p_code text, p_amount numeric, p_payee jsonb, p_extra jsonb default '{}') returns jsonb language plpgsql as $$ begin return tests.exp_post(r, tests.exp_pl(r, p_code, p_amount, p_payee, p_extra)); end $$;
create or replace function tests.exp_err(r jsonb, p_payload jsonb, p_user text default 'user') returns jsonb language plpgsql as $$ begin return tests.dst_call(r, p_user, format('select public.import_expense_post(%L, %L::jsonb)', r ->> 'company', p_payload)); end $$;
create or replace function tests.exp_cancel(r jsonb, p_id uuid, p_user text default 'user', p_reason text default 'سُجّل خطأ', p_req uuid default gen_random_uuid()) returns jsonb language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.import_expense_cancel(tests.tr_k(r, 'company'), p_id, p_reason, p_req); perform tests.as_postgres(); return v; end $$;
create or replace function tests.exp_cerr(r jsonb, p_id uuid, p_user text default 'user', p_reason text default 'سُجّل خطأ', p_req uuid default gen_random_uuid()) returns jsonb language plpgsql as $$
begin return tests.dst_call(r, p_user, format('select public.import_expense_cancel(%L, %L, %L, %L)', r ->> 'company', p_id, p_reason, p_req)); end $$;
-- the document of an answer, its entry, its line
create or replace function tests.exp_id(v jsonb) returns uuid language sql immutable as $$ select (v #>> '{document,id}')::uuid $$;
create or replace function tests.exp_e(v jsonb) returns text language sql stable as $$ select tests.clm_entry((v ->> 'entry_id')::uuid) $$;
-- the line that a payment names: the supplier's
create or replace function tests.exp_ap(v jsonb) returns uuid language sql stable as $$ select id from public.journal_lines where entry_id = (v ->> 'entry_id')::uuid and party_id is not null $$;
-- a payment; its named documents [[type, id, amount], ...] or the automatic plan
create or replace function tests.exp_ppl(r jsonb, p_sup uuid, p_amount numeric, p_box text default 'box', p_named jsonb default null, p_extra jsonb default '{}') returns jsonb language sql volatile as $$
  select jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', p_sup, 'cash_account_id', r ->> p_box, 'amount', p_amount) || case when p_named is null then '{}'::jsonb else jsonb_build_object('allocations',
    (select jsonb_agg(jsonb_build_object('document_type', e ->> 0, 'document_id', e ->> 1, 'amount', e -> 2)) from jsonb_array_elements(p_named) e)) end || p_extra $$;
create or replace function tests.exp_pay(r jsonb, p_sup uuid, p_amount numeric, p_box text default 'box', p_named jsonb default null, p_extra jsonb default '{}', p_user text default 'user') returns jsonb language plpgsql as $$
declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.supplier_payment_post(tests.tr_k(r, 'company'), tests.exp_ppl(r, p_sup, p_amount, p_box, p_named, p_extra)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.exp_perr(r jsonb, p_sup uuid, p_amount numeric, p_box text default 'box', p_named jsonb default null, p_extra jsonb default '{}', p_user text default 'user') returns jsonb language plpgsql as $$
begin return tests.dst_call(r, p_user, format('select public.supplier_payment_post(%L, %L::jsonb)', r ->> 'company', tests.exp_ppl(r, p_sup, p_amount, p_box, p_named, p_extra))); end $$;
-- what a payment named, «number amount», invoices first, and what stayed on account
create or replace function tests.exp_named(v jsonb) returns text language sql immutable as $$ select concat_ws(' ', (select string_agg((a ->> 'number') || ':' || trim_scale((a ->> 'amount')::numeric), ' ' order by a ->> 'document_type', a ->> 'number') from jsonb_array_elements(v -> 'allocations') a), 'on account:' || trim_scale((v ->> 'unallocated')::numeric)) $$;
create or replace function tests.exp_vcancel(r jsonb, p_id uuid) returns void language plpgsql as $$ begin perform tests.as_user(tests.tr_k(r, 'user')); perform public.voucher_cancel(tests.tr_k(r, 'company'), p_id, 'خطأ'); perform tests.as_postgres(); end $$;
create or replace function tests.exp_opening(r jsonb, p_sup uuid, p_amount numeric) returns void language plpgsql as $$ begin perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_opening_set(tests.tr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', p_sup, 'branch_id', r ->> 'main', 'lines', jsonb_build_array(jsonb_build_object('amount', p_amount)))); perform tests.as_postgres(); end $$;
-- a debt of today that is no bill and no invoice, as an opening balance is; the opening of the function above stands on the first day of the fiscal year, which is today on one day a year
create or replace function tests.exp_debt(r jsonb, p_sup uuid, p_amount numeric) returns void language plpgsql as $$ begin perform tests.as_postgres(); perform private.post_journal(tests.tr_k(r, 'company'), tests.tr_k(r, 'main'), tests.dd_today(), 'supplier_opening', gen_random_uuid(), 'دين سابق',
  jsonb_build_array(jsonb_build_object('account_key', 'opening_balance', 'debit', p_amount), jsonb_build_object('account_key', 'ap', 'party_type', 'supplier', 'party_id', p_sup, 'credit', p_amount))); end $$;
-- a purchase received at once, all of it owed
create or replace function tests.exp_inv(r jsonb, p_sup uuid, p_amount numeric, p_back int, p_extra jsonb default '{}') returns uuid language plpgsql as $$
begin return (tests.pin_posted(r || jsonb_build_object('q', p_sup), tests.pin_pl(r || jsonb_build_object('q', p_sup), 'q', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, p_amount)), jsonb_build_object('invoice_date', tests.dd_today() - p_back) || p_extra)) ->> 'id')::uuid; end $$;
-- what he is owed, in the order of the list: amounts; and in his account, dollars and pounds
create or replace function tests.exp_list(r jsonb, p_sup uuid) returns text language sql stable as $$ select coalesce(string_agg(case o.kind when 'advance' then 'advance ' else '' end || trim_scale(o.owed), ' ' order by o.n), '') from private.supplier_open_items(tests.tr_k(r, 'company'), p_sup) with ordinality o(supplier_id, kind, doc_id, doc_date, due_date, branch_id, amount, owed, n) where o.owed > 0 $$;
create or replace function tests.exp_ledger(r jsonb, p_sup uuid) returns text language sql stable as $$ select trim_scale(coalesce(sum(case when l.currency = 'USD' then case when l.credit > 0 then l.amount_currency else - l.amount_currency end end), 0)) || ' USD, ' || trim_scale(coalesce(sum(l.credit - l.debit), 0)) || ' SDG'
  from public.journal_lines l where l.company_id = tests.tr_k(r, 'company') and l.party_type = 'supplier' and l.party_id = p_sup $$;
-- «input tax, standard purchases» of a span of the tax report
create or replace function tests.exp_tax(r jsonb, p_from date, p_to date, p_branch text default null) returns text language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.report_tax(tests.tr_k(r, 'company'), jsonb_build_object('from', p_from, 'to', p_to) || case when p_branch is null then '{}'::jsonb else jsonb_build_object('branch_ids', jsonb_build_array(r ->> p_branch)) end); perform tests.as_postgres();
  return trim_scale((v #>> '{totals,input}')::numeric) || ' ' || trim_scale((v #>> '{supplies,purchases,standard}')::numeric); end $$;
-- the age of what one supplier is owed
create or replace function tests.exp_age(r jsonb, p_sup uuid, p_user text default 'user') returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_ap_aging(tests.tr_k(r, 'company'), jsonb_build_object('supplier_id', p_sup)) #> '{rows,0}'; perform tests.as_postgres(); return v; end $$;
create or replace function tests.exp_bell(r jsonb) returns int language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, 'user')); v := public.alerts_counts(tests.tr_k(r, 'company')); perform tests.as_postgres(); return (v ->> 'ap_overdue')::int; end $$;
-- what a refusal must leave as it was
create or replace function tests.exp_print(r jsonb) returns text language plpgsql as $$ declare t text; o text := tests.dst_print(r); v text; begin
  foreach t in array array['purchase_expenses', 'voucher_allocations', 'fiscal_years', 'fiscal_periods', 'suppliers'] loop execute format('select count(*) || md5(coalesce(string_agg(x::text, '','' order by x::text), '''')) from public.%I x where company_id = $1', t) into v using tests.tr_k(r, 'company'); o := o || ' ' || t || ':' || v; end loop; return o; end $$;
-- the invariants of 4a, and: a bill = its entry; 1154 and the base of the tax report = the bills that stand (a company whose only tax is theirs); its number has no gap
create or replace function tests.exp_broken(r jsonb) returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v text := tests.dst_broken(r); t text; begin
  if v is not null then return v; end if;
  select 'B: ' || b.number into v from public.purchase_expenses b join public.journal_entries e on e.id = b.journal_entry_id cross join lateral (select sum(l.debit) filter (where l.account_id = b.account_id) as cost,
    coalesce(sum(l.debit) filter (where a.system_key = 'tax_input'), 0) as tax, sum(l.amount_currency) filter (where l.party_id = b.supplier_id and l.credit > 0 and l.currency = b.currency) as owed from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = e.id) q
   where b.company_id = c and ((b.status = 'posted') <> (e.status = 'posted') or e.entry_date <> b.expense_date or e.source_type <> 'purchase_expense' or e.source_id <> b.id
    or (b.amount_base, b.tax_base, b.amount + b.tax_amount) is distinct from (q.cost, q.tax, q.owed)) limit 1;
  if v is not null then return v; end if;
  select trim_scale(coalesce(sum(tax_base), 0)) || ' ' || trim_scale(coalesce(sum(amount_base) filter (where tax_base > 0), 0)) into t from public.purchase_expenses where company_id = c and status = 'posted';
  if tests.exp_tax(r, tests.dd_today() - 40, tests.dd_today()) <> t then return 'B: the tax report says ' || tests.exp_tax(r, tests.dd_today() - 40, tests.dd_today()) || ', the bills ' || t; end if;
  if exists (select 1 from (select count(*) as n, max(right(number, 6)::int) as m from public.purchase_expenses where company_id = c group by branch_id) q where q.n <> q.m) then return 'B: a gap in IEX'; end if;
  return null; end $$;
