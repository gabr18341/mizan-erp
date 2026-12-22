-- Migrations 20270122000007 and 20270122000008: a request id for the creates that had none, the drafts' expected version, onboarding's `replayed`.
--   rqi_01 every function, one by one: no id = as before; replay (first answer, nothing written or audited); conflict (names the record); another
--          user; another company; a refused call keeps nothing; the permission lost since; a bad id; what is kept holds no amount
--   rqi_02 an update with a request id is an update; a payload's unknown keys are still refused
--   rqi_03 a branch or the prices' permission lost since the first call: the replay is refused as the call would be
--   rqi_04 an addition removed since says so; a barcode removed since is made anew; a run approved since still answers
--   rqi_05 the extension: one id extends once, a new id extends again; another company or other months under one id: conflict
--   rqi_06 the drafts: a colleague's change is refused under expected_updated_at and named with its version; his own is not; absent = as before
--   rqi_07 the table and the helpers are out of reach; onboarding says `replayed`
--   rqi_08 the same content for another employee or another payslip line under one id: a conflict, never the first one's answer
--   rqi_09 a warning's other party is neither kept nor said again; a claim is kept once
-- Two sessions at once: scripts/db-concurrency.sh, sections 32 and 33.

create or replace function tests.rqi_err(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  return jsonb_build_object('code', v_msg, 'detail', case when v_detail like '{%' then v_detail::jsonb end);
end $$;

-- an expression as a user (two-step session): its value, or {code, detail} of its refusal under `error`
create or replace function tests.rqi_as(p_user uuid, p_expr text)
returns jsonb language plpgsql as $$
declare v jsonb; v_detail text; v_msg text;
begin
  perform tests.as_admin(p_user);
  begin
    execute 'select to_jsonb(' || p_expr || ')' into v;
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
    v := jsonb_build_object('error', jsonb_build_object('code', v_msg, 'detail', case when v_detail like '{%' then v_detail::jsonb end));
  end;
  perform tests.as_postgres();
  return v;
end $$;

-- a company through onboarding: owner o, a second owner-like member p, both platform admins; a branch B, an employee with a salary, a draft
-- payroll run with his line, a stocked unit, an item with one unit
create or replace function tests.rqi_world(p_tag text, p_o uuid default null, p_p uuid default null)
returns jsonb language plpgsql as $$
declare
  o uuid := coalesce(p_o, tests.create_user('rqi-o-' || p_tag || '@x.test'));
  p uuid := coalesce(p_p, tests.create_user('rqi-p-' || p_tag || '@x.test'));
  c uuid; m uuid; b uuid; u uuid; e uuid; ln uuid; i uuid; r jsonb; v_month date; v_g uuid;
begin
  perform tests.as_admin(o);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'rqi ' || p_tag, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  insert into public.platform_admins (user_id) values (o), (p) on conflict do nothing;
  insert into public.branches (company_id, code, name_ar) values (c, 'B', 'فرع ب') returning id into b;
  update public.companies set plan_code = (select code from public.plans order by code limit 1), max_branches = 50 where id = c;
  perform tests.add_member(c, p, 'owner');
  perform tests.as_admin(o);
  select id into u from public.units where company_id = c order by name_ar limit 1;
  i := (public.item_upsert(c, jsonb_build_object('code', 'BASE', 'name_ar', 'صنف', 'base_unit_id', u, 'units', jsonb_build_array(jsonb_build_object('unit_id', u, 'factor', 1)))) ->> 'id')::uuid;
  e := (public.employee_upsert(c, jsonb_build_object('full_name', 'موظف', 'branch_id', m, 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  perform public.employee_salary_set(c, e, jsonb_build_object('effective_from', '2020-01-01', 'basic', 1000));
  v_month := date_trunc('month', now() at time zone 'Africa/Khartoum')::date;
  r := public.payroll_run_create(c, v_month, null);
  perform tests.as_postgres();
  select l.id into ln from public.payroll_lines l where l.company_id = c;
  select a.id into v_g from public.accounts a where a.company_id = c and a.code = '52';
  return jsonb_build_object('o', o, 'p', p, 'c', c, 'main', m, 'b', b, 'unit', u, 'employee', e, 'line', ln, 'run', r ->> 'id', 'item', i,
    'iu', (select id from public.item_units where company_id = c and item_id = i), 'group', v_g, 'tag', p_tag, 'month', v_month,
    'list', (select id from public.price_lists where company_id = c and is_default),
    'component', (select id from public.pay_components where company_id = c and code = 'HOUSING'));
end $$;

-- the call of each function: content `v` (a, b: two contents of one record's screen; bad: refused), with the request id (null: none)
create or replace function tests.rqi_call(w jsonb, p_fn text, v text, p_req uuid)
returns text language plpgsql as $$
declare
  c text := w ->> 'c'; b boolean := v = 'b'; bad boolean := v = 'bad'; x text := v || (w ->> 'tag');
  p jsonb; q text := case when p_req is null then 'null' else quote_literal(p_req) || '::uuid' end;
begin
  if p_fn = 'barcode_generate_v2' then
    return format('public.barcode_generate_v2(%L::uuid, %L::uuid, %s)', c, case when bad then gen_random_uuid()::text when b then w ->> 'iu2' else w ->> 'iu' end, q);
  elsif p_fn = 'admin_subscription_extend_v2' then
    return format('public.admin_subscription_extend_v2(%L::uuid, %L::jsonb)', c, jsonb_build_object('months', case when bad then 99 when b then 2 else 1 end, 'payment_note', 'n', 'request_id', p_req));
  end if;
  p := case p_fn
    when 'customer_upsert' then jsonb_build_object('name', 'عميل ' || x, 'branch_ids', jsonb_build_array(w ->> 'main'), 'phone', case when bad then 'x' else '0912345678' end)
    when 'supplier_upsert' then jsonb_build_object('name', 'مورد ' || x, 'phone', case when bad then 'x' else '0912345678' end)
    when 'employee_upsert' then jsonb_build_object('full_name', case when bad then '' else 'موظف ' || x end, 'branch_id', w ->> 'main', 'hired_on', '2026-01-01')
    when 'employee_salary_set' then jsonb_build_object('effective_from', '2026-02-01', 'basic', case when bad then -1 when b then 7654 else 4567 end)
    when 'employee_component_set' then jsonb_build_object('component_id', w ->> 'component', 'effective_from', '2026-02-01', 'rate', case when bad then -1 when b then 22 else 11 end)
    when 'item_upsert' then jsonb_build_object('code', 'I-' || x, 'name_ar', case when bad then '' else 'صنف' end, 'base_unit_id', w ->> 'unit',
                                               'units', jsonb_build_array(jsonb_build_object('unit_id', w ->> 'unit', 'factor', 1)),
                                               'prices', jsonb_build_array(jsonb_build_object('price_list_id', w ->> 'list', 'unit_id', w ->> 'unit', 'price', 5)))
    when 'unit_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'وحدة ' || x end)
    when 'stock_voucher_reason_upsert' then jsonb_build_object('direction', case when bad then 'x' else 'issue' end, 'name_ar', 'سبب ' || x)
    when 'item_category_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'فئة ' || x end)
    when 'price_list_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'قائمة ' || x end)
    when 'account_upsert' then jsonb_build_object('code', case when bad then '#' when b then '529' else '528' end, 'name_ar', 'حساب', 'type', 'expense', 'parent_id', w ->> 'group')
    when 'cash_account_upsert' then jsonb_build_object('kind', case when bad then 'x' else 'cash' end, 'name', 'خزينة ' || x, 'branch_id', w ->> 'main')
    when 'tax_upsert' then jsonb_build_object('name_ar', 'ضريبة ' || x, 'rate', case when bad then -1 else 5 end)
    when 'branch_upsert' then jsonb_build_object('code', case when bad then '#' else 'N' || v end, 'name_ar', 'فرع ' || x)
    when 'warehouse_upsert' then jsonb_build_object('code', case when bad then '#' else 'W' || v end, 'name_ar', 'مخزن ' || x, 'branch_id', w ->> 'main')
    when 'department_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'قسم ' || x end)
    when 'leave_type_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'إجازة ' || x end, 'paid', false)
    when 'payroll_line_adjust' then jsonb_build_object('kind', 'bonus', 'amount', case when bad then -5 when b then 7654 else 4567 end, 'reason', 'عيد')
    when 'admin_plan_upsert' then jsonb_build_object('code', case when bad then '#' else 'plan_' || v || '_' || lower(w ->> 'tag') end, 'name', 'خطة', 'max_branches', 1, 'price_monthly', 4567)
    when 'admin_payment_method_upsert' then jsonb_build_object('name_ar', case when bad then '' else 'طريقة ' || x end, 'account_number', '4567')
  end || case when p_req is null then '{}'::jsonb else jsonb_build_object('request_id', p_req) end;
  return case
    when p_fn like 'admin%' then format('public.%I(%L::jsonb)', p_fn, p)
    when p_fn in ('employee_salary_set', 'employee_component_set') then format('public.%I(%L::uuid, %L::uuid, %L::jsonb)', p_fn, c, w ->> 'employee', p)
    when p_fn = 'payroll_line_adjust' then format('public.%I(%L::uuid, %L::uuid, %L::jsonb)', p_fn, c, w ->> 'line', p)
    else format('public.%I(%L::uuid, %L::jsonb)', p_fn, c, p) end;
end $$;

-- the table each writes, the permission it asks; `twice`: what a second call without an id does (adds, DUPLICATE, or writes the same row)
create or replace function tests.rqi_fns()
returns table (fn text, tbl text, perm text, twice text) language sql as $$
  values ('customer_upsert', 'public.customers', 'sales.customers.manage', 'adds'), ('supplier_upsert', 'public.suppliers', 'purchases.suppliers.manage', 'adds'),
    ('employee_upsert', 'public.employees', 'hr.employees.manage', 'adds'), ('employee_salary_set', 'public.employee_salary', 'hr.employees.manage', 'same'),
    ('employee_component_set', 'public.employee_components', 'hr.payroll.view', 'same'), ('item_upsert', 'public.items', 'inventory.items.manage', 'DUPLICATE'),
    ('unit_upsert', 'public.units', 'inventory.items.manage', 'DUPLICATE'), ('stock_voucher_reason_upsert', 'public.stock_voucher_reasons', 'accounting.settings.manage', 'DUPLICATE'),
    ('item_category_upsert', 'public.item_categories', 'inventory.items.manage', 'DUPLICATE'), ('price_list_upsert', 'public.price_lists', 'inventory.prices.manage', 'DUPLICATE'),
    ('account_upsert', 'public.accounts', 'accounting.accounts.manage', 'DUPLICATE'), ('cash_account_upsert', 'public.cash_accounts', 'accounting.accounts.manage', 'adds'),
    ('tax_upsert', 'public.taxes', 'accounting.settings.manage', 'adds'), ('branch_upsert', 'public.branches', 'settings.manage', 'DUPLICATE'),
    ('warehouse_upsert', 'public.warehouses', 'settings.manage', 'DUPLICATE'), ('department_upsert', 'public.departments', 'hr.employees.manage', 'DUPLICATE'),
    ('leave_type_upsert', 'public.leave_types', 'hr.employees.manage', 'adds'), ('payroll_line_adjust', 'public.payroll_adjustments', 'hr.payroll.prepare', 'adds'),
    ('admin_plan_upsert', 'public.plans', null, 'same'), ('admin_payment_method_upsert', 'private.payment_methods', null, 'adds'),
    ('barcode_generate_v2', 'public.item_barcodes', 'inventory.items.manage', 'adds'), ('admin_subscription_extend_v2', 'public.subscription_events', null, 'adds')
$$;
create or replace function tests.rqi_n(p_tbl text) returns bigint language plpgsql as $$ declare n bigint; begin execute 'select count(*) from ' || p_tbl into n; return n; end $$;
-- the record an answer names, whatever the function calls it
create or replace function tests.rqi_id(a jsonb) returns text language sql immutable as $$
  select case jsonb_typeof(a) when 'string' then a #>> '{}' else coalesce(a ->> 'adjustment_id', a ->> 'id', a ->> 'code', a ->> 'subscription_ends_at') end $$;

-- a second unit of the item, for the barcode of another content
create or replace function tests.rqi_iu2(w jsonb) returns jsonb language plpgsql as $$
declare v_u uuid; v_iu uuid;
begin
  insert into public.units (company_id, name_ar) values ((w ->> 'c')::uuid, 'ثانية') returning id into v_u;
  insert into public.item_units (company_id, item_id, unit_id, factor) values ((w ->> 'c')::uuid, (w ->> 'item')::uuid, v_u, 12) returning id into v_iu;
  return w || jsonb_build_object('iu2', v_iu);
end $$;

-- ------------------------------------------------------------------ rqi_01 every function
create or replace function tests.test_rqi_01_every_function()
returns setof text language plpgsql as $$
declare
  w jsonb; w2 jsonb; f record; q uuid; a jsonb; r jsonb; n bigint; v_log bigint; o uuid; p uuid; c uuid; v_kept text;
begin
  w := tests.rqi_iu2(tests.rqi_world('A'));
  o := (w ->> 'o')::uuid; p := (w ->> 'p')::uuid; c := (w ->> 'c')::uuid;
  w2 := tests.rqi_iu2(tests.rqi_world('Z', o, p));
  for f in select * from tests.rqi_fns() loop
    -- no id: as before
    a := tests.rqi_as(o, tests.rqi_call(w || '{"tag": "first"}', f.fn, 'a', null));
    return next ok(a -> 'error' is null and not (coalesce(a, '{}') ? 'replayed'), f.fn || ': without a request id it works as before ' || coalesce((a -> 'error')::text, ''));
    n := tests.rqi_n(f.tbl);
    r := tests.rqi_as(o, tests.rqi_call(w || '{"tag": "first"}', f.fn, 'a', null));
    return next ok(case f.twice when 'adds' then tests.rqi_n(f.tbl) = n + 1 when 'same' then tests.rqi_n(f.tbl) = n and r -> 'error' is null
                                else r #>> '{error,code}' = 'DUPLICATE' end, f.fn || ': without a request id a second call ' || f.twice);
    if f.fn = 'account_upsert' then delete from public.accounts where company_id = c and code = '528'; end if;
    if f.fn = 'branch_upsert' then update public.branches set code = 'OLD' where company_id = c and code = 'Na'; update public.warehouses set code = 'OLDW' where company_id = c and code = 'Na'; end if;
    if f.fn = 'warehouse_upsert' then update public.warehouses set code = 'OLDX' where company_id = c and code = 'Wa'; end if;

    -- a refused call keeps nothing: the same id then records
    q := gen_random_uuid();
    r := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'bad', q));
    return next ok(r #>> '{error,code}' in ('VALIDATION_FAILED', 'NOT_FOUND') and not exists (select 1 from private.create_requests x where x.request_id = q),
      f.fn || ': a refused call keeps nothing ' || r::text);
    n := tests.rqi_n(f.tbl);
    a := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'a', q));
    return next ok(a -> 'error' is null and not (case when jsonb_typeof(a) = 'object' then a ? 'replayed' else false end), f.fn || ': the same id then records ' || coalesce((a -> 'error')::text, ''));
    return next ok(tests.rqi_n(f.tbl) = n + case when f.fn in ('employee_salary_set', 'employee_component_set') then 0 else 1 end, f.fn || ': one record');

    -- the replay
    n := tests.rqi_n(f.tbl); v_log := tests.rqi_n('audit.log');
    r := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'a', q));
    return next ok(r -> 'error' is null and tests.rqi_id(r) = tests.rqi_id(a) and (jsonb_typeof(r) = 'string' or r -> 'replayed' = 'true'::jsonb),
      f.fn || ': the repeat gives the first answer, replayed ' || r::text);
    return next ok(tests.rqi_n(f.tbl) = n and tests.rqi_n('audit.log') = v_log, f.fn || ': the repeat writes nothing and audits nothing');
    select response::text into v_kept from private.create_requests where request_id = q;
    return next ok(v_kept !~ '4567', f.fn || ': no amount or account number is kept ' || v_kept);

    -- other content under it
    r := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'b', q));
    return next ok(r #> '{error,detail,errors}' = '[{"field": "request_id", "code": "conflict"}]'::jsonb and r #>> '{error,code}' = 'VALIDATION_FAILED'
                   and (f.fn = 'barcode_generate_v2' or tests.rqi_id(r #> '{error,detail,kept}') = tests.rqi_id(a)), f.fn || ': other content is a conflict that names the record ' || r::text);
    -- another user, the same content
    r := tests.rqi_as(p, tests.rqi_call(w, f.fn, 'a', q));
    return next is(r, '{"error": {"code": "DUPLICATE", "detail": {"field": "request_id"}}}'::jsonb, f.fn || ': another user is refused');
    return next is(tests.rqi_n(f.tbl), n, f.fn || ': neither wrote anything');

    -- another company of his under the same id is a call of its own (a platform function: a conflict, one id for the platform)
    r := tests.rqi_as(o, tests.rqi_call(w2, f.fn, 'a', q));
    if f.fn like 'admin%' then
      return next ok(r #>> '{error,detail,errors,0,code}' = 'conflict', f.fn || ': one id, one record of the platform');
    else
      return next ok(r -> 'error' is null and not (case when jsonb_typeof(r) = 'object' then r ? 'replayed' else false end) and tests.rqi_id(r) <> tests.rqi_id(a), f.fn || ': the same id in another company is its own ' || r::text);
    end if;

    -- the permission lost since
    if f.perm is not null then
      update public.company_members set role = 'cashier' where company_id = c and user_id = o;
      r := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'a', q));
      return next is(r #>> '{error,code}', 'INSUFFICIENT_PERMISSION', f.fn || ': who lost the permission is refused');
      update public.company_members set role = 'owner' where company_id = c and user_id = o;
    else
      delete from public.platform_admins where user_id = o;
      r := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'a', q));
      return next is(r #>> '{error,code}', 'INSUFFICIENT_PERMISSION', f.fn || ': who is no admin any more is refused');
      insert into public.platform_admins (user_id) values (o);
      perform tests.as_user(o); -- a session with the password alone: the repeat, and other content under the id
      return next is(tests.rqi_err('select ' || tests.rqi_call(w, f.fn, 'a', q)) ->> 'code', 'MFA_REQUIRED', f.fn || ': the repeat asks for two-step too');
      return next is(tests.rqi_err('select ' || tests.rqi_call(w, f.fn, 'b', q)), '{"code": "MFA_REQUIRED", "detail": null}'::jsonb, f.fn || ': and says nothing of the record before it');
      perform tests.as_postgres();
    end if;
    -- a bad id, where it is text
    if f.fn <> 'barcode_generate_v2' then
      r := tests.rqi_as(o, replace(tests.rqi_call(w, f.fn, 'a', q), q::text, 'not-a-uuid'));
      return next is(r #> '{error,detail,errors}', '[{"field": "request_id", "code": "invalid"}]'::jsonb, f.fn || ': a request id that is no uuid is refused');
    end if;
  end loop;
end $$;

-- ------------------------------------------------------------------ rqi_02 updates and unknown keys
create or replace function tests.test_rqi_02_updates()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('U'); o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; v uuid; r jsonb; q uuid := gen_random_uuid(); s text;
begin
  for s in select unnest(array['supplier_upsert', 'employee_upsert', 'unit_upsert']) loop
    v := (tests.rqi_as(o, tests.rqi_call(w, s, 'a', null)) ->> 'id')::uuid;
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', s, c, jsonb_build_object('id', v, 'request_id', q, case when s = 'employee_upsert' then 'full_name' when s = 'unit_upsert' then 'name_ar' else 'name' end, 'جديد')));
    return next ok(r ->> 'id' = v::text and r -> 'created' = 'false'::jsonb and not r ? 'replayed', s || ': an update with a request id is an update ' || r::text);
  end loop;
  return next ok(not exists (select 1 from private.create_requests where request_id = q), 'an update keeps no request id');
  r := tests.rqi_as(o, format('public.supplier_upsert(%L, %L::jsonb)', c, jsonb_build_object('name', 'x', 'request_id', q, 'colour', 'red')));
  return next is(r #> '{error,detail,errors}', '[{"field": "colour", "code": "unknown"}]'::jsonb, 'an unknown key is refused as before, the request id is not one');
  r := tests.rqi_as(o, format('public.supplier_upsert(%L, %L::jsonb)', c, jsonb_build_object('name', 'x', 'request_id', null)));
  return next ok(r ->> 'id' is not null and not r ? 'replayed', 'a null request id is none');
end $$;

-- ------------------------------------------------------------------ rqi_03 a branch or a second permission lost since
create or replace function tests.test_rqi_03_scope_lost()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('S'); o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; m uuid; f text; q jsonb := '{}'; r jsonb;
begin
  foreach f in array array['customer_upsert', 'employee_upsert', 'cash_account_upsert', 'warehouse_upsert', 'employee_salary_set', 'employee_component_set', 'payroll_line_adjust', 'item_upsert', 'leave_type_upsert'] loop
    q := q || jsonb_build_object(f, gen_random_uuid());
    r := tests.rqi_as(o, tests.rqi_call(w, f, 'a', (q ->> f)::uuid));
    return next ok(r -> 'error' is null, f || ' records ' || r::text);
  end loop;
  select id into m from public.company_members where company_id = c and user_id = o;
  update public.company_members set all_branches = false where id = m;
  insert into public.member_branches (company_id, member_id, branch_id) values (c, m, (w ->> 'b')::uuid);
  foreach f in array array['customer_upsert', 'employee_upsert', 'cash_account_upsert', 'warehouse_upsert', 'employee_salary_set', 'employee_component_set', 'payroll_line_adjust'] loop
    return next is(tests.rqi_as(o, tests.rqi_call(w, f, 'a', (q ->> f)::uuid)) #>> '{error,code}', 'BRANCH_OUT_OF_SCOPE', f || ': the branch lost since');
    r := tests.rqi_as(o, tests.rqi_call(w, f, 'b', (q ->> f)::uuid));
    return next ok(r #>> '{error,code}' = 'BRANCH_OUT_OF_SCOPE' and not r #> '{error,detail}' ? 'kept', f || ': and other content is refused so too, before the record is named ' || r::text);
  end loop;
  update public.company_members set all_branches = true where id = m;
  r := tests.rqi_as(o, format('public.employee_upsert(%L, %L::jsonb)', c, jsonb_build_object('full_name', 'x', 'branch_id', 'x', 'request_id', q ->> 'employee_upsert')));
  return next ok(r #>> '{error,detail,errors,0,code}' = 'conflict', 'a branch that is no uuid under a used id: the conflict, no raw error ' || r::text);
  update public.company_members set role = 'accountant' where id = m;
  delete from public.member_branches where member_id = m;
  -- the accountant keeps items (or not) and prices as the overrides below say
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.items.manage', true), (c, 'accountant', 'inventory.prices.manage', false),
    (c, 'accountant', 'hr.employees.manage', true), (c, 'accountant', 'hr.payroll.view', false) on conflict (company_id, role_code, permission) do update set granted = excluded.granted;
  return next is(tests.rqi_as(o, tests.rqi_call(w, 'item_upsert', 'a', (q ->> 'item_upsert')::uuid)) #> '{error,detail}', '{"permission": "inventory.prices.manage"}'::jsonb, 'an item with prices: the prices'' permission lost since');
  return next is(tests.rqi_as(o, tests.rqi_call(w, 'item_upsert', 'b', (q ->> 'item_upsert')::uuid)) #> '{error,detail}', '{"permission": "inventory.prices.manage"}'::jsonb, 'other content under its id: the same, before the item is named');
  return next is(tests.rqi_as(o, tests.rqi_call(w, 'leave_type_upsert', 'a', (q ->> 'leave_type_upsert')::uuid)) #> '{error,detail}', '{"permission": "hr.payroll.view"}'::jsonb, 'an unpaid leave type: the payroll''s permission lost since');
end $$;

-- ------------------------------------------------------------------ rqi_04 what was removed or closed since
create or replace function tests.test_rqi_04_removed_since()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('R'); o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; q uuid := gen_random_uuid(); a jsonb; r jsonb; n bigint;
begin
  a := tests.rqi_as(o, tests.rqi_call(w, 'payroll_line_adjust', 'a', q));
  update public.payroll_runs set status = 'approved', approved_at = now(), approved_by = o where company_id = c and id = (w ->> 'run')::uuid;
  r := tests.rqi_as(o, tests.rqi_call(w, 'payroll_line_adjust', 'a', q));
  return next ok(r -> 'replayed' = 'true'::jsonb and not r ? 'gone', 'the run approved since: the addition is still said to be recorded ' || r::text);
  update public.payroll_runs set status = 'draft', approved_at = null, approved_by = null where company_id = c and id = (w ->> 'run')::uuid;
  delete from public.payroll_adjustments where company_id = c and id = (a ->> 'adjustment_id')::uuid;
  r := tests.rqi_as(o, tests.rqi_call(w, 'payroll_line_adjust', 'a', q));
  return next ok(r -> 'gone' = 'true'::jsonb and not exists (select 1 from public.payroll_adjustments where company_id = c), 'an addition removed since is said, and not added again');

  q := gen_random_uuid();
  a := tests.rqi_as(o, tests.rqi_call(w, 'barcode_generate_v2', 'a', q));
  delete from public.item_barcodes where company_id = c and barcode = a #>> '{}';
  r := tests.rqi_as(o, tests.rqi_call(w, 'barcode_generate_v2', 'a', q));
  return next ok(exists (select 1 from public.item_barcodes where company_id = c and barcode = r #>> '{}'), 'a barcode removed since is made anew: the answer is one the unit has');
  n := tests.rqi_n('public.item_barcodes');
  return next is(tests.rqi_as(o, tests.rqi_call(w, 'barcode_generate_v2', 'a', q)), r, 'and the next repeat gives that one');
  return next is(tests.rqi_n('public.item_barcodes'), n, 'without another');
end $$;

-- ------------------------------------------------------------------ rqi_05 the extension
create or replace function tests.test_rqi_05_extension()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('E'); o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; q uuid := gen_random_uuid(); a jsonb; r jsonb; v_end timestamptz;
begin
  a := tests.rqi_as(o, tests.rqi_call(w, 'admin_subscription_extend_v2', 'a', q));
  select subscription_ends_at into v_end from public.companies where id = c;
  r := tests.rqi_as(o, tests.rqi_call(w, 'admin_subscription_extend_v2', 'a', q));
  return next is(r, a || '{"replayed": true}', 'the repeat gives the first end date');
  return next is((select subscription_ends_at from public.companies where id = c), v_end, 'and adds no month');
  r := tests.rqi_as(o, tests.rqi_call(w, 'admin_subscription_extend_v2', 'a', gen_random_uuid()));
  return next is((select subscription_ends_at from public.companies where id = c), v_end + interval '1 month', 'a new id extends again');
  return next is((select count(*) from public.subscription_events where company_id = c and event = 'extended'), 2::bigint, 'two extensions, two events');
  -- the end he saw: under the same id the repeat is still the repeat; a new press on an old page is told, and adds nothing
  r := tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', c, jsonb_build_object('months', 1, 'payment_note', 'n', 'request_id', q, 'expected_ends_at', null)));
  return next is(r -> 'replayed', 'true'::jsonb, 'the end he saw is no part of the request');
  select subscription_ends_at into v_end from public.companies where id = c;
  r := tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', c, jsonb_build_object('months', 1, 'request_id', gen_random_uuid(), 'expected_ends_at', v_end - interval '1 month')));
  return next is(r #> '{error,detail,errors}', jsonb_build_array(jsonb_build_object('field', 'expected_ends_at', 'code', 'changed', 'ends_at', v_end)), 'extended since the page was read: refused with the end now');
  r := tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', c, jsonb_build_object('months', 1, 'expected_ends_at', v_end)));
  return next is((r ->> 'subscription_ends_at')::timestamptz, v_end + interval '1 month', 'the end he saw is the end now: extended');
  return next is(tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', c, '{"months": 1.5}')) #> '{error,detail,errors}', '[{"field": "months", "code": "invalid"}]'::jsonb, 'months: a whole number');
  return next is(tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', c, '{"months": 1, "x": 1}')) #> '{error,detail,errors}', '[{"field": "x", "code": "unknown"}]'::jsonb, 'an unknown key');
  return next is(tests.rqi_as(o, format('public.admin_subscription_extend_v2(%L, %L::jsonb)', gen_random_uuid(), '{"months": 1, "expected_ends_at": null}')) #>> '{error,code}', 'NOT_FOUND', 'no such company');
  perform tests.as_user(o); -- a session with the password alone
  return next is(tests.rqi_err('select ' || tests.rqi_call(w, 'admin_subscription_extend_v2', 'a', q)) ->> 'code', 'MFA_REQUIRED', 'the repeat asks for two-step too');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ rqi_06 the drafts' expected version
create or replace function tests.test_rqi_06_expected_version()
returns setof text language plpgsql as $$
declare
  w jsonb := tests.rqi_world('D'); o uuid := (w ->> 'o')::uuid; p uuid := (w ->> 'p')::uuid; c uuid := (w ->> 'c')::uuid;
  wh uuid; sup uuid; acc uuid; acc2 uuid; box uuid; d jsonb; fn text; tbl text; base jsonb; a jsonb; r jsonb; v0 text; v1 text; id text;
begin
  select x.id into wh from public.warehouses x where x.company_id = c and x.code = 'MAIN';
  select x.id into box from public.cash_accounts x where x.company_id = c limit 1;
  select x.id into acc from public.accounts x where x.company_id = c and x.type = 'expense' and not x.is_group and x.system_key is null and not x.is_cost_sensitive and not x.is_control order by x.code limit 1;
  select x.id into acc2 from public.accounts x where x.company_id = c and x.type = 'expense' and not x.is_group and x.system_key is null and not x.is_cost_sensitive and not x.is_control order by x.code offset 1 limit 1;
  sup := (tests.rqi_as(o, format('public.supplier_upsert(%L, ''{"name": "م"}'')', c)) ->> 'id')::uuid;
  for fn, tbl, base in values
    ('sales_invoice_save_draft', 'public.sales_invoices', jsonb_build_object('warehouse_id', wh, 'lines', jsonb_build_array(jsonb_build_object('item_id', w ->> 'item', 'item_unit_id', w ->> 'iu', 'qty', '1', 'unit_price', '5')))),
    ('purchase_invoice_save_draft', 'public.purchase_invoices', jsonb_build_object('warehouse_id', wh, 'supplier_id', sup, 'lines', jsonb_build_array(jsonb_build_object('item_id', w ->> 'item', 'unit_id', w ->> 'unit', 'qty', '1', 'unit_cost', '5')))),
    ('voucher_save_draft', 'public.vouchers', jsonb_build_object('type', 'payment', 'cash_account_id', box, 'counter_account_id', acc, 'amount', 5)),
    ('journal_save_draft', 'public.journal_entries', jsonb_build_object('branch_id', w ->> 'main', 'entry_date', to_char(now(), 'YYYY-MM-DD'), 'lines', jsonb_build_array(jsonb_build_object('account_id', acc, 'debit', 5), jsonb_build_object('account_id', acc2, 'credit', 5))))
  loop
    a := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, base || '{"expected_updated_at": "2020-01-01T00:00:00+00:00"}'));
    id := a ->> 'id'; v0 := a ->> 'updated_at';
    return next ok(id is not null and v0 is not null, fn || ': a new draft has no version to compare, and answers its own ' || a::text);
    -- the test runs in one transaction, so now() stands still: another save is given a time of its own
    d := base || jsonb_build_object('id', id);
    r := tests.rqi_as(p, format('public.%I(%L, %L::jsonb)', fn, c, d || jsonb_build_object('expected_updated_at', v0)));
    return next ok(r -> 'error' is null, fn || ': a colleague who saw the last version saves ' || r::text);
    execute format('update %s set updated_at = now() + interval ''1 second'' where id = %L', tbl, id);
    execute format('select to_jsonb(updated_at) #>> ''{}'' from %s where id = %L', tbl, id) into v1;
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, d || jsonb_build_object('expected_updated_at', v0)));
    return next is(r, jsonb_build_object('error', jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(
      jsonb_build_object('field', 'expected_updated_at', 'code', 'changed', 'updated_at', v1))))), fn || ': a colleague''s change is refused with its version');
    execute format('select to_jsonb(updated_at) #>> ''{}'' from %s where id = %L', tbl, id) into v1;
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, d || jsonb_build_object('expected_updated_at', v1)));
    return next ok(r -> 'error' is null, fn || ': sent again with that version it is saved ' || r::text);
    execute format('update %s set updated_at = now() + interval ''2 seconds'' where id = %L', tbl, id);
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, d || jsonb_build_object('expected_updated_at', v1)));
    return next ok(r -> 'error' is null, fn || ': his own later change (an answer that was lost) is not a colleague''s ' || r::text);
    execute format('update %s set updated_by = %L, updated_at = now() + interval ''3 seconds'' where id = %L', tbl, p, id);
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, d));
    return next ok(r -> 'error' is null, fn || ': without expected_updated_at, as before ' || r::text);
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, d || '{"expected_updated_at": "soon"}'));
    return next is(r #> '{error,detail,errors}', '[{"field": "expected_updated_at", "code": "invalid"}]'::jsonb, fn || ': not a time');
  end loop;
  -- it is no part of the content a request id is compared by
  base := jsonb_build_object('warehouse_id', wh, 'request_id', gen_random_uuid(), 'lines', jsonb_build_array(jsonb_build_object('item_id', w ->> 'item', 'item_unit_id', w ->> 'iu', 'qty', '1', 'unit_price', '5')));
  a := tests.rqi_as(o, format('public.sales_invoice_save_draft(%L, %L::jsonb)', c, base));
  r := tests.rqi_as(o, format('public.sales_invoice_save_draft(%L, %L::jsonb)', c, base || jsonb_build_object('expected_updated_at', a ->> 'updated_at')));
  return next ok(r ->> 'id' = a ->> 'id' and r -> 'replayed' = 'true'::jsonb, 'a new draft''s repeat with an expected version is still the same request');
end $$;

-- ------------------------------------------------------------------ rqi_07 out of reach; onboarding
create or replace function tests.test_rqi_07_private_and_onboarding()
returns setof text language plpgsql as $$
declare u uuid := tests.create_user('rqi-on@x.test'); q text := gen_random_uuid(); a jsonb; r jsonb; v_role text;
begin
  foreach v_role in array array['anon', 'authenticated'] loop
    return next ok(not has_table_privilege(v_role, 'private.create_requests', 'select, insert, update, delete'), v_role || ' has no right on create_requests');
    return next ok(not has_function_privilege(v_role, 'private.create_claim(uuid, text, jsonb, text, jsonb)', 'execute')
      and not has_function_privilege(v_role, 'private.create_keep(jsonb, jsonb, text[])', 'execute')
      and not has_function_privilege(v_role, 'private.draft_unchanged(jsonb, timestamptz, uuid)', 'execute'), v_role || ' cannot call the helpers');
  end loop;
  return next ok((select relrowsecurity from pg_class where oid = 'private.create_requests'::regclass), 'row level security is on');
  return next ok(not has_function_privilege('anon', 'public.barcode_generate_v2(uuid, uuid, uuid)', 'execute') and not has_function_privilege('anon', 'public.admin_subscription_extend_v2(uuid, jsonb)', 'execute')
    and has_function_privilege('authenticated', 'public.barcode_generate_v2(uuid, uuid, uuid)', 'execute') and has_function_privilege('authenticated', 'public.admin_subscription_extend_v2(uuid, jsonb)', 'execute'), 'the two _v2 have the grants of the old ones');
  a := tests.rqi_as(u, format('public.onboarding_create_company(%L::jsonb)', jsonb_build_object('request_id', q, 'name', 'x', 'branch_name', 'y')));
  r := tests.rqi_as(u, format('public.onboarding_create_company(%L::jsonb)', jsonb_build_object('request_id', q, 'name', 'other', 'branch_name', 'y')));
  return next ok(not a ? 'replayed' and r = a || '{"replayed": true}', 'onboarding: a company given back says so');
end $$;

-- ------------------------------------------------------------------ rqi_08 whose record it is, is part of what is asked
create or replace function tests.test_rqi_08_another_owner_of_the_record()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('W'); w2 jsonb; o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; f record; q uuid; e2 uuid; l2 uuid; a jsonb; r jsonb; n bigint;
begin
  e2 := (tests.rqi_as(o, tests.rqi_call(w || '{"tag": "two"}', 'employee_upsert', 'a', null)) ->> 'id')::uuid;
  r := tests.rqi_as(o, format('public.employee_salary_set(%L, %L, ''{"effective_from": "2026-01-01", "basic": 900}'')', c, e2));
  r := tests.rqi_as(o, format('public.payroll_run_recalculate(%L, %L)', c, w ->> 'run'));
  select id into l2 from public.payroll_lines where company_id = c and employee_id = e2;
  return next ok(l2 is not null, 'a second employee has a line of his own ' || r::text);
  w2 := w || jsonb_build_object('employee', e2, 'line', l2);
  w := w || jsonb_build_object('line', (select id from public.payroll_lines where company_id = c and employee_id = (w ->> 'employee')::uuid));
  for f in select * from tests.rqi_fns() x where x.fn in ('employee_salary_set', 'employee_component_set', 'payroll_line_adjust') loop
    q := gen_random_uuid();
    a := tests.rqi_as(o, tests.rqi_call(w, f.fn, 'a', q));
    return next ok(a -> 'error' is null, f.fn || ': recorded for the first ' || a::text);
    n := tests.rqi_n(f.tbl);
    r := tests.rqi_as(o, tests.rqi_call(w2, f.fn, 'a', q));
    return next ok(r #>> '{error,detail,errors,0,code}' = 'conflict' and tests.rqi_id(r #> '{error,detail,kept}') = tests.rqi_id(a), f.fn || ': the same content for the second under its id is a conflict that names the first ' || r::text);
    return next is(tests.rqi_n(f.tbl), n, f.fn || ': and nothing is recorded');
  end loop;
end $$;

-- ------------------------------------------------------------------ rqi_09 the other party of a warning; one claim, one row
create or replace function tests.test_rqi_09_warnings_and_one_row()
returns setof text language plpgsql as $$
declare w jsonb := tests.rqi_world('N'); o uuid := (w ->> 'o')::uuid; c uuid := (w ->> 'c')::uuid; fn text; q uuid; a jsonb; r jsonb; k jsonb; v_claim text;
begin
  foreach fn in array array['customer_upsert', 'supplier_upsert'] loop
    q := gen_random_uuid();
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, jsonb_build_object('name', 'الطرف الآخر', 'tax_number', '300000000000003')));
    k := jsonb_build_object('name', 'جديد', 'tax_number', '300000000000003', 'request_id', q);
    a := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, k));
    return next is(jsonb_build_array(a #> '{warnings,0,code}', a #> '{warnings,0,party_id}', a #> '{warnings,0,party_name}'), jsonb_build_array('TAX_NUMBER_IN_USE', r -> 'id', 'الطرف الآخر'), fn || ': the first answer names the other party, as before');
    r := tests.rqi_as(o, format('public.%I(%L, %L::jsonb)', fn, c, k));
    return next is(r, a || '{"replayed": true, "warnings": [{"code": "TAX_NUMBER_IN_USE", "field": "tax_number"}]}', fn || ': the repeat says a number is in use, not whose');
    return next is((select x.response -> 'warnings' from private.create_requests x where x.request_id = q), '[{"code": "TAX_NUMBER_IN_USE", "field": "tax_number"}]'::jsonb, fn || ': nor is it kept');
  end loop;

  v_claim := format('select private.create_keep(%L::jsonb, ''{"id": 1}'')', jsonb_build_object('company_id', c, 'request_id', gen_random_uuid(), 'rpc', 'x', 'request_hash', 'h'));
  perform set_config('request.jwt.claims', jsonb_build_object('sub', o, 'role', 'authenticated')::text, true);
  return next is(tests.rqi_err(v_claim), null::jsonb, 'a claim is kept');
  return next ok(tests.rqi_err(v_claim) ->> 'code' like '%create_requests_company_request_uq%', 'the same claim kept again is refused by the table itself, never written over');
  perform tests.as_postgres();
end $$;
