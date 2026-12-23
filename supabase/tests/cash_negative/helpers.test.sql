-- Helpers of the cash_checked_post tests (cash_negative, cash_negative_hr: two groups, for the size of a bundle).

-- the function as a user: its answer, or {code, detail}
create or replace function tests.ccp(r jsonb, p_user text, p_action text, p_args jsonb, p_options jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare v jsonb; v_detail text; v_msg text;
begin
  perform tests.as_user((r ->> p_user)::uuid);
  begin
    v := public.cash_checked_post((r ->> 'company')::uuid, p_action, p_args, p_options);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
    v := jsonb_build_object('code', v_msg, 'detail', nullif(v_detail, '')::jsonb);
  end;
  perform tests.as_postgres();
  return v;
end $$;

-- the options that confirm what a refusal showed
create or replace function tests.ccp_yes(p_refusal jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('confirm_negative_cash', true, 'accounts',
           (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('cash_account_id', e -> 'cash_account_id', 'balance_after', e -> 'balance_after')))
              from jsonb_array_elements(p_refusal #> '{detail,errors}') e)) $$;

-- [before, amount, after] of the refusal's first account
create or replace function tests.ccp_figs(p_refusal jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_array(e -> 'balance_before', e -> 'amount', e -> 'balance_after') from (select p_refusal #> '{detail,errors,0}' as e) x $$;

-- the ledger balance of a box in its own currency
create or replace function tests.ccp_bal(p_box uuid)
returns numeric language sql stable as $$
  select coalesce(sum(case when c.currency = 'SDG' then l.debit - l.credit when l.debit > 0 then l.amount_currency else - l.amount_currency end), 0)
    from public.cash_accounts c left join public.journal_lines l on l.company_id = c.company_id and l.account_id = c.account_id where c.id = p_box $$;

-- a draft expense (or another voucher) of the owner
create or replace function tests.ccp_draft(r jsonb, p_box text, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
declare v uuid; c uuid := (r ->> 'company')::uuid;
begin
  perform tests.as_user((r ->> 'user')::uuid);
  v := (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> p_box, 'amount', p_amount,
          'category_account_id', (select id from public.accounts where company_id = c and code = '5222')) || p_extra) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v;
end $$;

-- money into a box, by the engine
create or replace function tests.ccp_fund(r jsonb, p_box text, p_amount numeric)
returns void language plpgsql as $$
declare c uuid := (r ->> 'company')::uuid; b public.cash_accounts%rowtype;
begin
  select * into b from public.cash_accounts where id = (r ->> p_box)::uuid;
  perform tests.set_claims((r ->> 'user')::uuid);
  perform private.post_journal(c, b.branch_id, tests.jv_today(), 'test', gen_random_uuid(), 'x', jsonb_build_array(
    jsonb_build_object('account_id', b.account_id, 'debit', p_amount, 'currency', b.currency),
    jsonb_build_object('account_id', tests.rp_acc(c, '3111'), 'credit', p_amount, 'currency', b.currency)));
  perform tests.as_postgres();
end $$;

-- everything a posting writes in a company, counted
create or replace function tests.ccp_state(p_c uuid)
returns text language sql stable as $$
  select concat_ws('/', (select count(*) from public.journal_entries where company_id = p_c), (select count(*) from public.journal_lines where company_id = p_c),
    (select coalesce(sum(next_value), 0) from public.document_sequences where company_id = p_c), (select count(*) from audit.log where company_id = p_c),
    (select count(*) from public.vouchers where company_id = p_c), (select count(*) from public.voucher_allocations where company_id = p_c),
    (select count(*) from public.employee_advances where company_id = p_c), (select count(*) from public.stock_moves where company_id = p_c),
    (select coalesce(sum(paid_amount), 0) from public.payroll_lines where company_id = p_c), (select count(*) from public.sales_returns where company_id = p_c)) $$;

-- every action, on boxes that are empty: refused and undone, then confirmed
create or replace function tests.ccp_twice(r jsonb, p_user text, p_action text, p_args jsonb, p_figs jsonb, p_box text, p_cur text default 'SDG', p_key text default 'journal_entry_id')
returns setof text language plpgsql as $$
declare v jsonb; w jsonb; s text; c uuid := (r ->> 'company')::uuid; b numeric := tests.ccp_bal((r ->> p_box)::uuid);
begin
  s := tests.ccp_state(c);
  v := tests.ccp(r, p_user, p_action, p_args);
  return next is(tests.ccp_figs(v), p_figs, 'ccp_02: ' || p_action || ': refused with its figures');
  return next is(array[v #>> '{detail,errors,0,cash_account_id}', v #>> '{detail,errors,0,currency}', jsonb_array_length(v #> '{detail,errors}')::text], array[r ->> p_box, p_cur, '1'], 'ccp_02: ... of that box');
  return next is(tests.ccp_state(c), s, 'ccp_02: ... and undone whole');
  w := tests.ccp(r, p_user, p_action, p_args, tests.ccp_yes(v));
  return next ok(w ? p_key and w ->> p_key is not null and not w ? 'code', 'ccp_02: ... confirmed: posted, the function''s own answer');
  return next is(tests.ccp_bal((r ->> p_box)::uuid), b - (p_figs ->> 1)::numeric, 'ccp_02: ... and that much left the box');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'negative_cash_confirmed' and record_id = (w ->> p_key)::uuid), 1, 'ccp_02: ... with its audit row on the entry');
end $$;

-- po_new + an accountant of all branches `acc_u` and the pound box of branch B `boxb`
create or replace function tests.ccp_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.po_new(p_email); c uuid := (r ->> 'company')::uuid; v_a uuid;
begin
  perform tests.as_postgres();
  v_a := tests.create_user('acc.' || p_email); perform tests.add_member(c, v_a, 'accountant', null);
  return r || jsonb_build_object('acc_u', v_a,
    'boxb', (select id from public.cash_accounts where company_id = c and branch_id = (r ->> 'b')::uuid and kind = 'cash' and currency = 'SDG'));
end $$;

-- voucher_post called by itself, as the owner
create or replace function tests.ccp_direct(r jsonb, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user((r ->> 'user')::uuid);
  v := public.voucher_post((r ->> 'company')::uuid, p_id);
  perform tests.as_postgres();
  return v;
end $$;

-- the fiscal years that p_from .. p_to need and the company has not: for a test that runs beside the turn of a year
create or replace function tests.ccp_years(p_c uuid, p_from date, p_to date)
returns void language plpgsql as $$
declare y int; f uuid;
begin
  for y in extract(year from p_from)::int .. extract(year from p_to)::int loop
    continue when exists (select 1 from public.fiscal_years where company_id = p_c and make_date(y, 6, 15) between start_date and end_date);
    insert into public.fiscal_years (company_id, start_date, end_date) values (p_c, make_date(y, 1, 1), make_date(y, 12, 31)) returning id into f;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
      select p_c, f, make_date(y, m, 1), (make_date(y, m, 1) + interval '1 month')::date - 1 from generate_series(1, 12) m;
  end loop;
end $$;
