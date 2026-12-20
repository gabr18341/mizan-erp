-- T007 Task 4 (T7-A2, migration 20270122000003): the one audited correction of the kind of a legacy 0% tax (public.tax_kind_correct).
-- M1 made every existing tax 'standard' and locked the kind of a tax a document names; a merchant whose 0% tax meant «exempt» corrects it
-- once. No amount changes; report_tax (not redefined) reads the kind at report time, so the past and the future follow the new kind.
--   tkc_00 structure: the two columns, their pairing check and foreign key, the function's signature, security definer, search_path, grants
--   tkc_01 a 0% standard tax on a posted sales invoice and a posted purchase invoice, corrected to exempt: report_tax moves the figures from
--          standard to exempt for the same window, a sale posted after the correction is exempt too; rows, totals, every journal line, every
--          document and line and every stock move are unchanged
--   tkc_02 a second call => already_corrected (with not_standard); tax_upsert then refuses another kind (in_use), back to standard included
--   tkc_03 a tax at 15%% (used or not) => rate_not_zero, nothing written
--   tkc_04 a tax that is zero-rated already => not_standard
--   tkc_05 permissions: a cashier => INSUFFICIENT_PERMISSION; an accountant may; a non-member => NOT_A_MEMBER; anon has no grant
--   tkc_06 a tax of another company => NOT_FOUND, the same answer as an id that exists nowhere (no oracle)
--   tkc_07 a read-only company => SUBSCRIPTION_READ_ONLY, nothing written
--   tkc_08 the audit: one tax_kind_correct event with from, to and the reason, plus the row's update trail; a refusal writes none;
--          invalid input (kind, reason) is refused with every error at once
-- The two-sessions race (two corrections at the same moment) is scripts/db-concurrency.sh section 31.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- "field:code,..." of the VALIDATION_FAILED errors a statement raises, sorted; '' when it succeeds; the error code when it is another one
create or replace function tests.tkc_errs(p_sql text)
returns text language plpgsql as $$
declare v_msg text; v_detail text;
begin
  execute p_sql;
  return '';
exception when others then
  get stacked diagnostics v_msg = message_text, v_detail = pg_exception_detail;
  if v_msg <> 'VALIDATION_FAILED' then return v_msg; end if;
  return (select coalesce(string_agg((e ->> 'field') || ':' || (e ->> 'code'), ',' order by e ->> 'field' collate "C", e ->> 'code' collate "C"), '')
            from jsonb_array_elements(v_detail::jsonb -> 'errors') e);
end $$;

-- sqlstate|message|detail of a statement that must fail ('' when it succeeds)
create or replace function tests.tkc_raw(p_sql text)
returns text language plpgsql as $$
declare v_state text; v_msg text; v_detail text;
begin
  execute p_sql;
  return '';
exception when others then
  get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_detail = pg_exception_detail;
  return v_state || '|' || v_msg || '|' || coalesce(v_detail, '');
end $$;

-- the call as text, for tests.tkc_errs / tkc_raw
create or replace function tests.tkc_sql(c uuid, t uuid, k text, rs text)
returns text language sql immutable as $$ select format('select public.tax_kind_correct(%L, %L, %L, %L)', c, t, k, rs) $$;

-- a tax written directly (as postgres)
create or replace function tests.tkc_tax(c uuid, p_name text, p_rate numeric, p_kind text default 'standard')
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  insert into public.taxes (company_id, name_ar, rate, kind) values (c, p_name, p_rate, p_kind) returning id into v;
  return v;
end $$;

-- the stored tax as "kind rate corrected?" (as postgres)
create or replace function tests.tkc_state(t uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select kind || ' ' || trim_scale(rate)::text || ' ' || case when kind_corrected_at is null then 'open' else 'corrected' end
            from public.taxes where id = t);
end $$;

-- every stored amount of a company in one hash: journal entries and lines, sales and purchase documents and their lines, stock moves
-- and the taxes' rates (as postgres)
create or replace function tests.tkc_amounts(c uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return md5(concat_ws('#',
    (select string_agg(x::text, ';' order by x.id) from public.journal_entries x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.journal_lines x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.sales_invoices x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.sales_invoice_lines x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.purchase_invoices x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.purchase_invoice_lines x where x.company_id = c),
    (select string_agg(x::text, ';' order by x.id) from public.stock_moves x where x.company_id = c),
    (select string_agg(x.id::text || '=' || x.rate::text, ';' order by x.id) from public.taxes x where x.company_id = c)));
end $$;

-- report_tax as the owner, 1 January of this year to today (Khartoum), and one of its figures
create or replace function tests.tkc_rep(r jsonb)
returns jsonb language plpgsql as $$
declare v_t date := (now() at time zone 'Africa/Khartoum')::date;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return public.report_tax(tests.tr_k(r, 'company'),
                           jsonb_build_object('from', make_date(extract(year from v_t)::int, 1, 1), 'to', v_t));
end $$;
create or replace function tests.tkc_sup(j jsonb, p_side text, p_kind text)
returns numeric language sql immutable as $$ select (j -> 'supplies' -> p_side ->> p_kind)::numeric $$;

-- ------------------------------------------------------------------ tkc_00 structure
create or replace function tests.test_tkc_00_structure()
returns setof text language plpgsql as $$
declare v_f regprocedure := 'public.tax_kind_correct(uuid, uuid, text, text)'::regprocedure;
begin
  return next has_column('public', 'taxes', 'kind_corrected_at', 'taxes.kind_corrected_at exists');
  return next col_type_is('public', 'taxes', 'kind_corrected_at', 'timestamp with time zone', '... timestamptz');
  return next col_is_null('public', 'taxes', 'kind_corrected_at', '... nullable');
  return next has_column('public', 'taxes', 'kind_corrected_by', 'taxes.kind_corrected_by exists');
  return next col_type_is('public', 'taxes', 'kind_corrected_by', 'uuid', '... uuid');
  return next col_is_null('public', 'taxes', 'kind_corrected_by', '... nullable');
  return next ok(exists (select 1 from pg_constraint where conrelid = 'public.taxes'::regclass and conname = 'taxes_kind_corrected_check'
                           and contype = 'c'), 'the pair is set together (taxes_kind_corrected_check)');
  return next ok(exists (select 1 from pg_constraint where conrelid = 'public.taxes'::regclass and conname = 'taxes_kind_corrected_by_fkey'
                           and contype = 'f' and confrelid = 'public.company_members'::regclass), 'kind_corrected_by is a member of the company');
  return next is((select pg_get_function_result(v_f)), 'jsonb', 'tax_kind_correct returns jsonb');
  return next ok((select prosecdef from pg_proc where oid = v_f), 'security definer');
  return next ok((select proconfig @> array['search_path=""'] from pg_proc where oid = v_f), 'search_path is empty');
  return next ok(has_function_privilege('authenticated', v_f, 'execute'), 'authenticated may execute');
  return next ok(not has_function_privilege('anon', v_f, 'execute'), 'anon may not');
  return next ok(not exists (select 1 from pg_proc p, aclexplode(p.proacl) a where p.oid = v_f and a.grantee = 0), 'public may not');
  return next is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname = 'tax_kind_correct'), 1, 'one overload only');
end $$;

-- ------------------------------------------------------------------ tkc_01 the correction moves the report, and no amount
create or replace function tests.test_tkc_01_report_follows_no_amount_moves()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('tkc1@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_t0 uuid; v_t15 uuid; j0 jsonb; j1 jsonb; j2 jsonb; v_h text; v_res jsonb; v_row public.taxes;
begin
  -- the legacy tax: «معفاة» typed as a 0% tax before M1, so standard today; and a real 15% tax
  v_t0 := tests.tkc_tax(c, 'معفاة 0%', 0);
  v_t15 := tests.tkc_tax(c, 'ضريبة 15', 15);
  -- S1 (posted before the correction): A 2 x 25 under the 0% tax (50) + B 1 x 40 at 15% (40, tax 6)
  perform tests.sinv_itax(r, 'a', v_t0);
  perform tests.sinv_itax(r, 'bi', v_t15);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 1, 40)), jsonb_build_array(tests.sinv_p('cash', 96)));
  -- P1 (posted before the correction): A 10 x 3 under the 0% tax (30)
  perform tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(a, 10, 3, jsonb_build_object('tax_id', v_t0))));

  j0 := tests.tkc_rep(r);
  return next is(tests.tkc_sup(j0, 'sales', 'standard'), 90::numeric, 'before: sales standard = 50 (the 0% tax) + 40');
  return next is(tests.tkc_sup(j0, 'sales', 'exempt'), 0::numeric, 'before: sales exempt = 0');
  return next is(tests.tkc_sup(j0, 'purchases', 'standard'), 30::numeric, 'before: purchases standard = 30');
  return next is(tests.tkc_sup(j0, 'purchases', 'exempt'), 0::numeric, 'before: purchases exempt = 0');
  v_h := tests.tkc_amounts(c);

  perform tests.as_user(tests.tr_k(r, 'user'));
  v_res := public.tax_kind_correct(c, v_t0, 'exempt', '  كانت تعني معفاة منذ البداية  ');
  perform tests.as_postgres();
  select * into v_row from public.taxes where id = v_t0;
  return next is(v_res ->> 'id', v_t0::text, 'the result names the tax');
  return next is(v_res ->> 'kind', 'exempt', '... its new kind');
  return next is((v_res ->> 'kind_corrected_at')::timestamptz, v_row.kind_corrected_at, '... and when');
  return next is((select array_agg(k order by k) from jsonb_object_keys(v_res) k), array['id', 'kind', 'kind_corrected_at'], '... and nothing else');
  return next is(v_row.kind, 'exempt', 'the kind is exempt');
  return next is(v_row.rate, 0::numeric, 'the rate stays 0');
  return next is(v_row.kind_corrected_at, now(), 'kind_corrected_at = now()');
  return next is(v_row.kind_corrected_by, tests.tr_k(r, 'owner_m'), 'kind_corrected_by = the member who corrected');
  return next is(v_row.updated_by, tests.tr_k(r, 'user'), 'updated_by = the user');
  return next is(v_row.updated_at, now(), 'updated_at = now()');
  return next is(tests.tkc_amounts(c), v_h, 'no stored amount changed: entries, lines, documents, document lines, stock moves, rates');

  j1 := tests.tkc_rep(r);
  return next is(tests.tkc_sup(j1, 'sales', 'standard'), 40::numeric, 'after: the posted sale''s 0% line left standard (40 left)');
  return next is(tests.tkc_sup(j1, 'sales', 'exempt'), 50::numeric, '... and is exempt (50)');
  return next is(tests.tkc_sup(j1, 'purchases', 'standard'), 0::numeric, 'after: the posted purchase left standard');
  return next is(tests.tkc_sup(j1, 'purchases', 'exempt'), 30::numeric, '... and is exempt (30)');
  return next is(tests.tkc_sup(j1, 'sales', 'zero') + tests.tkc_sup(j1, 'purchases', 'zero'), 0::numeric, 'nothing is zero-rated');
  return next is(j1 -> 'rows', j0 -> 'rows', 'the account rows are unchanged');
  return next is(j1 -> 'totals', j0 -> 'totals', 'the totals are unchanged');

  -- a sale posted after the correction under the same tax is exempt too
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)));
  j2 := tests.tkc_rep(r);
  return next is(tests.tkc_sup(j2, 'sales', 'exempt'), 75::numeric, 'a later sale under the corrected tax: exempt 50 + 25');
  return next is(tests.tkc_sup(j2, 'sales', 'standard'), 40::numeric, '... standard unchanged');
end $$;

-- ------------------------------------------------------------------ tkc_02 once: a second call, then tax_upsert
create or replace function tests.test_tkc_02_once()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('tkc2@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_t uuid; v_at timestamptz;
begin
  v_t := tests.tkc_tax(c, 'صفر', 0);
  perform tests.sinv_itax(r, 'a', v_t);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.tax_kind_correct(c, v_t, 'zero', 'تصدير');
  perform tests.as_postgres();
  v_at := (select kind_corrected_at from public.taxes where id = v_t);

  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'zero', 'مرة ثانية')), 'kind:already_corrected,kind:not_standard',
    'a second call (the same kind) => already_corrected and not_standard');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', 'مرة ثانية')), 'kind:already_corrected,kind:not_standard',
    'a second call (another kind) => the same');
  return next is(tests.tkc_state(v_t), 'zero 0 corrected', 'the tax keeps the first correction');
  return next is((select kind_corrected_at from public.taxes where id = v_t), v_at, '... and its time');

  -- the kind of a used tax stays locked for the general editor, back to standard included
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.tkc_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_t)),
    'kind:in_use', 'tax_upsert: another kind after the correction => in_use');
  return next is(tests.tkc_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'standard'))$q$, c, v_t)),
    'kind:in_use', 'tax_upsert: back to standard => in_use');
  return next is(tests.tkc_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'name_ar', 'صفرية'))$q$, c, v_t)),
    '', 'tax_upsert: the other keys still save');
  return next is(tests.tkc_state(v_t), 'zero 0 corrected', 'the tax_upsert save keeps the kind and the correction mark');
end $$;

-- ------------------------------------------------------------------ tkc_03 a rate above 0
create or replace function tests.test_tkc_03_rate_not_zero()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('tkc3@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_used uuid; v_free uuid;
begin
  v_used := tests.tkc_tax(c, 'ضريبة 15', 15);
  v_free := tests.tkc_tax(c, 'ضريبة 5', 5);
  perform tests.sinv_itax(r, 'a', v_used);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 100)), jsonb_build_array(tests.sinv_p('cash', 115)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_used, 'exempt', 'خطأ')), 'kind:rate_not_zero', 'a used 15%% tax => rate_not_zero');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_free, 'zero', 'خطأ')), 'kind:rate_not_zero', 'an unused 5%% tax => rate_not_zero');
  return next is(tests.tkc_state(v_used) || ' / ' || tests.tkc_state(v_free), 'standard 15 open / standard 5 open', 'nothing is written');
end $$;

-- ------------------------------------------------------------------ tkc_04 a kind that is not standard
create or replace function tests.test_tkc_04_not_standard()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tkc4@x.test'); c uuid := (r ->> 'company')::uuid; v_z uuid; v_e uuid;
begin
  v_z := tests.tkc_tax(c, 'صفرية', 0, 'zero');
  v_e := tests.tkc_tax(c, 'معفاة', 0, 'exempt');
  perform tests.as_user((r ->> 'user')::uuid);
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_z, 'exempt', 'سبب')), 'kind:not_standard', 'a zero-rated tax => not_standard');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_e, 'zero', 'سبب')), 'kind:not_standard', 'an exempt tax => not_standard');
  return next is(tests.tkc_state(v_z) || ' / ' || tests.tkc_state(v_e), 'zero 0 open / exempt 0 open', 'nothing is written');
end $$;

-- ------------------------------------------------------------------ tkc_05 permissions
create or replace function tests.test_tkc_05_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tkc5@x.test'); c uuid := (r ->> 'company')::uuid;
  v_cash uuid := tests.create_user('tkc5c@x.test'); v_acct uuid := tests.create_user('tkc5a@x.test'); v_out uuid := tests.create_user('tkc5o@x.test');
  v_t uuid; v_t2 uuid;
begin
  v_t := tests.tkc_tax(c, 'صفر', 0);
  v_t2 := tests.tkc_tax(c, 'صفر 2', 0);
  perform tests.add_member(c, v_cash, 'cashier');
  perform tests.add_member(c, v_acct, 'accountant');
  perform tests.as_user(v_cash);
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', 'سبب')), 'INSUFFICIENT_PERMISSION', 'a cashier => INSUFFICIENT_PERMISSION');
  return next is(tests.tkc_errs(tests.tkc_sql(c, gen_random_uuid(), 'exempt', 'سبب')), 'INSUFFICIENT_PERMISSION',
    '... the same for an id that does not exist (the permission is judged first)');
  perform tests.as_user(v_out);
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', 'سبب')), 'NOT_A_MEMBER', 'a user of no company => NOT_A_MEMBER');
  return next is(tests.tkc_state(v_t), 'standard 0 open', 'nothing is written');
  perform tests.as_user(v_acct);
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t2, 'zero', 'سبب')), '', 'an accountant (accounting.settings.manage) may');
  return next is(tests.tkc_state(v_t2), 'zero 0 corrected', '... and the tax is corrected');
  perform tests.as_anon();
  return next throws_ok(tests.tkc_sql(c, v_t, 'exempt', 'سبب'), '42501', null, 'anon cannot call it');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ tkc_06 another company's tax (no oracle)
create or replace function tests.test_tkc_06_other_company()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tkc6@x.test'); c uuid := (r ->> 'company')::uuid;
  r2 jsonb := tests.acc_new_company('tkc6b@x.test'); c2 uuid := (r2 ->> 'company')::uuid;
  v_mine uuid; v_theirs uuid; v_foreign text; v_none text;
begin
  v_mine := tests.tkc_tax(c, 'صفر', 0);
  v_theirs := tests.tkc_tax(c2, 'صفر', 0);
  perform tests.as_user((r ->> 'user')::uuid);
  v_foreign := tests.tkc_raw(tests.tkc_sql(c, v_theirs, 'exempt', 'سبب'));
  v_none := tests.tkc_raw(tests.tkc_sql(c, gen_random_uuid(), 'exempt', 'سبب'));
  return next is(split_part(v_foreign, '|', 2), 'NOT_FOUND', 'a tax of another company, named under my company => NOT_FOUND');
  return next is(v_foreign, v_none, '... exactly what an id that exists nowhere gets (state, message and detail)');
  return next is(tests.tkc_raw(tests.tkc_sql(c, null, 'exempt', 'سبب')), v_none, 'a null id => the same NOT_FOUND');
  return next is(tests.tkc_raw(tests.tkc_sql(c, v_theirs, 'other', '')), v_none, 'NOT_FOUND comes before the validation (nothing about the row leaks)');
  return next is(tests.tkc_errs(tests.tkc_sql(c2, v_theirs, 'exempt', 'سبب')), 'NOT_A_MEMBER', 'naming the other company => NOT_A_MEMBER');
  return next is(tests.tkc_state(v_theirs), 'standard 0 open', 'the other company''s tax is untouched');
  return next is(tests.tkc_state(v_mine), 'standard 0 open', 'mine too');
end $$;

-- ------------------------------------------------------------------ tkc_07 a read-only company
create or replace function tests.test_tkc_07_read_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tkc7@x.test'); c uuid := (r ->> 'company')::uuid; v_t uuid; s text;
begin
  v_t := tests.tkc_tax(c, 'صفر', 0);
  foreach s in array array['read_only', 'suspended'] loop
    perform tests.as_postgres();
    update public.companies set status = s where id = c;
    perform tests.as_user((r ->> 'user')::uuid);
    return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', 'سبب')), 'SUBSCRIPTION_READ_ONLY', format('a %s company => SUBSCRIPTION_READ_ONLY', s));
  end loop;
  return next is(tests.tkc_state(v_t), 'standard 0 open', 'nothing is written');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'tax_kind_correct'), 0, 'no audit event');
end $$;

-- ------------------------------------------------------------------ tkc_08 the audit, and the input rules
create or replace function tests.test_tkc_08_audit_and_input()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('tkc8@x.test'); c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid;
  v_t uuid; v_t2 uuid; v_ev audit.log; v_n int;
begin
  v_t := tests.tkc_tax(c, 'ضريبة صفر', 0);
  v_t2 := tests.tkc_tax(c, 'صفر ٢', 0);
  perform tests.as_user(u);
  -- the input rules, every error at once; nothing is written and nothing is audited
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'standard', 'سبب')), 'kind:invalid', 'kind standard => invalid (only zero or exempt)');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'Exempt', 'سبب')), 'kind:invalid', 'kinds are lower case');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, null, 'سبب')), 'kind:invalid', 'a null kind');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', null)), 'reason:invalid', 'a null reason');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', '   ')), 'reason:invalid', 'a blank reason');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', repeat('س', 401))), 'reason:invalid', 'a reason of 401 characters');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'bad', '')), 'kind:invalid,reason:invalid', 'every error at once');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and record_id = v_t), 1, 'a refusal audits nothing (the insert only)');
  return next is(tests.tkc_state(v_t), 'standard 0 open', '... and writes nothing');

  perform tests.as_user(u);
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t2, 'exempt', '  ' || repeat('س', 400) || '  ')), '', 'a reason of 400 characters, trimmed, saves');
  return next is(tests.tkc_errs(tests.tkc_sql(c, v_t, 'exempt', '  بضاعة معفاة بقرار  ')), '', 'the correction saves');
  perform tests.as_postgres();
  select count(*)::int into v_n from audit.log where company_id = c and action = 'tax_kind_correct' and record_id = v_t;
  return next is(v_n, 1, 'one tax_kind_correct event');
  select * into v_ev from audit.log where company_id = c and action = 'tax_kind_correct' and record_id = v_t;
  return next is(v_ev.table_name, 'taxes', '... on the taxes table');
  return next is(v_ev.document_number, 'ضريبة صفر', '... labelled with the tax''s name');
  return next is(v_ev.new_data, '{"from":"standard","to":"exempt","reason":"بضاعة معفاة بقرار"}'::jsonb, '... with from, to and the trimmed reason');
  return next is(v_ev.user_id, u, '... by the user');
  return next is(v_ev.member_id, (select id from public.company_members where company_id = c and user_id = u), '... and the member');
  return next ok(exists (select 1 from audit.log where company_id = c and table_name = 'taxes' and record_id = v_t and action = 'update'
                           and old_data ->> 'kind' = 'standard' and new_data ->> 'kind' = 'exempt' and new_data ->> 'kind_corrected_at' is not null),
    'the row''s update is in its trail too (old and new kind)');
  return next is((select length(new_data ->> 'reason') from audit.log where company_id = c and action = 'tax_kind_correct' and record_id = v_t2), 400,
    'the 400-character reason is kept whole');
end $$;
