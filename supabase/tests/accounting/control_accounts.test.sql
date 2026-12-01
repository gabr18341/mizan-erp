-- T003 Task CA: control accounts (migration 20261218000002). 1141 / 1131 / 2111 (and 1133 for a wholesale company) take no
-- manual journal line and no direct opening balance; the engine and vouchers with a party are unaffected.
-- Uses tests.acc_new_company / acc_id / acc_err (accounts.test.sql), tests.jv_* (journals.test.sql), tests.jr_entry
-- (journal_request_id.test.sql), tests.ob_* (taxes_opening.test.sql), tests.vc_* / vr_receipt (vouchers.test.sql,
-- voucher_request_id.test.sql); all helper functions are created before any test runs.

create or replace function tests.ca_code(p_company uuid, p_code text)
returns uuid language sql stable as $$ select id from public.accounts where company_id = p_company and code = p_code $$;

-- the codes flagged in a company, sorted, comma separated
create or replace function tests.ca_flagged(p_company uuid)
returns text language sql stable as
$$ select coalesce(string_agg(code, ',' order by code), '') from public.accounts where company_id = p_company and is_control $$;

-- a manual entry: cash Dr / the given account Cr (line 2)
create or replace function tests.ca_entry(p_company uuid, p_branch uuid, p_line2 jsonb)
returns jsonb language plpgsql stable as $$
begin
  return jsonb_build_object('branch_id', p_branch, 'entry_date', tests.jv_today()::text, 'description', 'قيد يدوي',
           'lines', jsonb_build_array(tests.jv_line(tests.acc_id(p_company, 'cash'), 'debit', 10), p_line2));
end $$;

-- ------------------------------------------------------------------ the flag comes from the template
create or replace function tests.test_ctl_01_flags_from_template()
returns setof text language plpgsql as $$
declare
  v_s uuid := (tests.acc_new_company('ctl1s@x.test') ->> 'company')::uuid;
  v_o uuid := (tests.acc_new_company('ctl1o@x.test', 'other') ->> 'company')::uuid;
  v_w uuid := (tests.acc_new_company('ctl1w@x.test', 'wholesale') ->> 'company')::uuid;
begin
  return next is(tests.ca_flagged(v_s), '1131,1141,2111', 'supermarket: customers, inventory, suppliers');
  return next is(tests.ca_flagged(v_o), '1131,1141,2111', 'other: the supermarket chart, same flags');
  return next is(tests.ca_flagged(v_w), '1131,1133,1141,2111', 'wholesale: + 1133');
  return next is((select count(*)::int from public.accounts where company_id = v_o and code = '1133'), 0, 'a non-wholesale company has no 1133');
  return next is((select string_agg(activity_type || ':' || code, ',' order by activity_type, code)
                    from private.coa_templates where is_control),
                 'supermarket:1131,supermarket:1141,supermarket:2111,wholesale:1131,wholesale:1133,wholesale:1141,wholesale:2111',
                 'the template carries the flag on the same rows');
  return next is((select count(*)::int from public.accounts where company_id = v_s and is_control and (system_key is null or is_group)), 0,
                 'every control account of the supermarket chart is a system leaf');
end $$;

-- ------------------------------------------------------------------ manual journal: save
create or replace function tests.test_ctl_02_journal_save_refuses()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_code text; v_before bigint;
begin
  select count(*) into v_before from public.journal_entries where company_id = v_c;
  foreach v_code in array array['1141', '1131', '2111'] loop
    return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
        tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, v_code), 'credit', 10)))),
      '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, v_code || ': control_account on line 2');
  end loop;
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.ca_entry(v_c, v_b, jsonb_build_object('account_key', 'ar', 'credit', 10)))),
    '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, 'an account_key line that resolves to a control account is refused too');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.ca_entry(v_c, v_b, jsonb_build_object('account_key', 'inventory', 'credit', 10)))) -> 0 ->> 'code', 'control_account', 'key inventory');
  -- every offending line is listed, with its own number
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('branch_id', v_b, 'entry_date', tests.jv_today()::text, 'lines', jsonb_build_array(
        tests.jv_line(tests.ca_code(v_c, '1131'), 'debit', 10), tests.jv_line(tests.acc_id(v_c, 'cash'), 'credit', 10),
        tests.jv_line(tests.ca_code(v_c, '2111'), 'credit', 5))))),
    '[{"field":"account_id","code":"control_account","line":1},{"field":"account_id","code":"control_account","line":3}]'::jsonb,
    'lines 1 and 3');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), v_before::int, 'nothing was saved');
  -- an update of an existing draft is checked as well
  perform public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 10)));
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1141'), 'credit', 10))
        || jsonb_build_object('id', (select id from public.journal_entries where company_id = v_c limit 1)))) -> 0 ->> 'code',
    'control_account', 'editing a draft to a control account is refused');
  -- a non-control account still saves and posts
  return next ok((public.journal_post(v_c, (public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b,
      tests.jv_line(tests.ca_code(v_c, '1132'), 'credit', 10))) ->> 'id')::uuid) ->> 'status') = 'posted', 'a non-control account (1132) is fine');
end $$;

-- ------------------------------------------------------------------ manual journal: a draft saved before the flag
create or replace function tests.test_ctl_03_journal_post_refuses_old_draft()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_d uuid; v_k uuid := gen_random_uuid(); v_req uuid := gen_random_uuid(); v_e uuid; a jsonb;
begin
  -- by account id: saved while 1152 is an ordinary account, then flagged
  v_d := (public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1152'), 'credit', 10))) ->> 'id')::uuid;
  update public.accounts set is_control = true where id = tests.ca_code(v_c, '1152');
  return next is(tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, v_c, v_d)),
    '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, 'post refuses a draft whose account became a control account');
  return next is((select status from public.journal_entries where id = v_d), 'draft', 'the draft stays a draft');
  update public.accounts set is_control = false where id = tests.ca_code(v_c, '1152');
  return next is(public.journal_post(v_c, v_d) ->> 'status', 'posted', 'unflagged: it posts');

  -- by key: a draft with an account_key line (inserted directly, as a draft saved by an older version could be)
  insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id, description, draft_lines, created_by)
  values (v_k, v_c, v_b, tests.jv_today(), 'draft', 'manual', v_k, 'قديم',
          jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 10), jsonb_build_object('account_key', 'ap', 'credit', 10)),
          (r ->> 'user')::uuid);
  return next is(tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, v_c, v_k)),
    '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, 'post refuses an account_key line on a control account');
  return next is((select count(*)::int from public.journal_lines where company_id = v_c and entry_id = v_k), 0, 'nothing was posted');

  -- the idempotent replay keeps working after the flag is set later
  a := public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1153'), 'credit', 10)) || jsonb_build_object('request_id', v_req));
  v_e := (a ->> 'id')::uuid;
  perform public.journal_post(v_c, v_e);
  update public.accounts set is_control = true where id = tests.ca_code(v_c, '1153');
  return next is(public.journal_post(v_c, v_e) ->> 'replayed', 'true', 'a replayed post of an already posted entry is returned as before');
  return next is(public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1153'), 'credit', 10)) || jsonb_build_object('request_id', v_req)),
    jsonb_build_object('id', v_e, 'status', 'posted', 'replayed', true), 'a replayed save of the same request is returned as before');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
      tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1153'), 'credit', 10)) || jsonb_build_object('request_id', gen_random_uuid()))) -> 0 ->> 'code',
    'control_account', 'a NEW request on it is refused');
end $$;

-- ------------------------------------------------------------------ the engine and vouchers with a party are unaffected
create or replace function tests.test_ctl_04_engine_and_vouchers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('ctl4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_cust uuid := gen_random_uuid(); v_id uuid; v_d uuid; v_code text; v_e uuid;
begin
  -- a receipt from a customer posts to ar
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust, 'amount', 100));
  return next is(tests.vc_lines(v_id), '1111:D:100 1131:C:100', 'a customer receipt posts to 1131 (ar)');
  return next is((select party_id from public.journal_lines l where l.entry_id = (select journal_entry_id from public.vouchers where id = v_id)
                    and l.account_id = tests.acc_id(v_c, 'ar')), v_cust, 'with the party');
  -- the engine posts to the control accounts for other source types
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(tests.acc_id(v_c, 'inventory'), 'debit', 50), tests.jv_line(tests.acc_id(v_c, 'ap'), 'credit', 50,
             jsonb_build_object('party_type', 'supplier', 'party_id', gen_random_uuid()))), null, 'purchase');
  return next ok(v_e is not null, 'private.post_journal posts to inventory / ap for a document');
  -- the counter-account rule
  foreach v_code in array array['1141', '1131', '2111'] loop
    return next is(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
        tests.vr_receipt(v_box, tests.ca_code(v_c, v_code), 5))),
      '[{"field":"counter_account_id","code":"not_allowed"}]'::jsonb, v_code || ' is not a free counter account');
  end loop;
  -- a draft saved before the flag is refused at post
  v_d := tests.vc_save(v_c, tests.vr_receipt(v_box, tests.ca_code(v_c, '1152'), 5));
  update public.accounts set is_control = true where id = tests.ca_code(v_c, '1152');
  return next is(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_d)),
    '[{"field":"counter_account_id","code":"not_allowed"}]'::jsonb, 'voucher_post refuses a counter account flagged after the save');
  update public.accounts set is_control = false where id = tests.ca_code(v_c, '1152');
  return next ok(public.voucher_post(v_c, v_d) ->> 'status' = 'posted', 'unflagged: it posts');
end $$;

-- ------------------------------------------------------------------ opening balances: legacy array and batch form
create or replace function tests.test_ctl_05_opening_refuses()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl5@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_rows jsonb; v_before text; v_res jsonb; v_import uuid := gen_random_uuid();
begin
  v_rows := jsonb_build_array(tests.ob_row('1111', 'debit', 1000), tests.ob_row('1141', 'debit', 100),
                              tests.ob_row('1131', 'debit', 200, '{"party_type":"customer","party_id":"00000000-0000-0000-0000-0000000000c1"}'),
                              tests.ob_row('2111', 'credit', 300), tests.ob_row('3111', 'credit', 1000),
                              jsonb_build_object('account_id', tests.ca_code(v_c, '1141'), 'debit', 1));
  v_before := tests.ob_counts(v_c);
  v_res := tests.ob_validate(v_c, v_rows);
  return next is(tests.ob_errs(v_res), '2:account:control_account,3:account:control_account,4:account:control_account,6:account:control_account',
                 'validate (array): each control row, by number, with the account field');
  return next is(v_res ->> 'valid', 'false', 'not valid');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L)$q$, v_c, v_rows)),
    '[{"row":2,"field":"account","code":"control_account"},{"row":3,"field":"account","code":"control_account"},{"row":4,"field":"account","code":"control_account"},{"row":6,"field":"account","code":"control_account"}]'::jsonb,
    'apply (array) refuses the same rows');
  return next is(tests.ob_counts(v_c), v_before, 'nothing written (entries, lines, years, periods, audit)');
  -- the batch form
  v_res := tests.ob_validate(v_c, tests.obb(v_import, 1, 2, jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('2111', 'credit', 5))));
  return next is(tests.ob_errs(v_res), '2:account:control_account', 'validate (batch): row 2');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L)$q$, v_c,
      tests.obb(v_import, 1, 2, jsonb_build_array(tests.ob_row('1141', 'debit', 5), tests.ob_row('3111', 'credit', 5))))),
    '[{"row":1,"field":"account","code":"control_account"}]'::jsonb, 'apply (batch) refuses it');
  return next is(tests.ob_counts(v_c), v_before, 'still nothing written, no import row');
  return next is((select count(*)::int from public.opening_import_batches where company_id = v_c), 0, 'no batch recorded');
  -- by code or by id, a non-control account is fine
  return next ok((tests.ob_apply(v_c, jsonb_build_array(tests.ob_row('1111', 'debit', 10), tests.ob_row('1132', 'debit', 5),
                                                         tests.ob_row('3111', 'credit', 15))) ->> 'lines')::int = 3, 'other accounts still apply');
end $$;

-- ------------------------------------------------------------------ wholesale: 1133; non-wholesale: nothing breaks
create or replace function tests.test_ctl_06_wholesale_1133()
returns setof text language plpgsql as $$
declare
  w jsonb := tests.acc_new_company('ctl6w@x.test', 'wholesale'); v_w uuid := (w ->> 'company')::uuid; v_wb uuid := (w ->> 'branch')::uuid;
  x jsonb := tests.acc_new_company('ctl6x@x.test'); v_x uuid := (x ->> 'company')::uuid; v_box uuid;
begin
  perform tests.set_claims((w ->> 'user')::uuid);
  return next is((select is_control from public.accounts where id = tests.ca_code(v_w, '1133')), true, 'wholesale: 1133 is flagged');
  return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_w,
      tests.ca_entry(v_w, v_wb, tests.jv_line(tests.ca_code(v_w, '1133'), 'credit', 10)))),
    '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, 'wholesale: a manual line on 1133 is refused');
  return next is(tests.ob_errs(tests.ob_validate(v_w, jsonb_build_array(tests.ob_row('1133', 'debit', 5)))),
                 '1:account:control_account', 'wholesale: an opening row on 1133 is refused');
  v_box := (select id from public.cash_accounts where company_id = v_w limit 1);
  return next is(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_w,
      tests.vr_receipt(v_box, tests.ca_code(v_w, '1133'), 5))),
    '[{"field":"counter_account_id","code":"not_allowed"}]'::jsonb, 'wholesale: 1133 is not a free counter account');
  return next is(tests.ca_detail(format($q$select public.account_deactivate(%L, %L)$q$, v_w, tests.ca_code(v_w, '1133'))),
                 '{"reason": "system"}'::jsonb, 'wholesale: account_deactivate on 1133 => IN_USE system');
  return next is((select is_active from public.accounts where id = tests.ca_code(v_w, '1133')), true, 'still active');
  -- non-wholesale: no 1133, the control rule works, nothing else is flagged
  perform tests.set_claims((x ->> 'user')::uuid);
  return next is((select count(*)::int from public.accounts where company_id = v_x and code = '1133'), 0, 'non-wholesale: no 1133');
  return next is(tests.ob_errs(tests.ob_validate(v_x, jsonb_build_array(tests.ob_row('1133', 'debit', 5)))), '1:account:not_found', 'its opening row is simply not found');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_x, '{"code":"1133","name_ar":"x","type":"asset","parent_id":null}'))
                   -> 0 ->> 'field', 'code', 'the code stays reserved (no way to create a 1133 by hand)');
end $$;

-- the pg_exception_detail of a failing statement (null when it succeeds)
create or replace function tests.ca_detail(p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return v_detail::jsonb;
end $$;

-- ------------------------------------------------------------------ account_upsert / account_deactivate
create or replace function tests.test_ctl_07_account_upsert_deactivate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl7@x.test'); v_c uuid := (r ->> 'company')::uuid;
  w jsonb := tests.acc_new_company('ctl7w@x.test', 'wholesale'); v_w uuid := (w ->> 'company')::uuid;
  v_inv uuid; v_g uuid; v_id uuid; v_co uuid; v_k text; v_cc uuid; v_flags text := '';
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_inv := tests.ca_code(v_c, '1141');
  -- the flag is not user-editable: clear / set / ignore
  perform public.account_upsert(v_c, jsonb_build_object('id', v_inv, 'is_control', false, 'name_ar', 'المخزن'));
  return next is((select is_control from public.accounts where id = v_inv), true, 'is_control:false in the payload is ignored');
  return next is((select name_ar from public.accounts where id = v_inv), 'المخزن', 'the name is still editable');
  v_id := (public.account_upsert(v_c, jsonb_build_object('code', '1156', 'name_ar', 'حساب جديد', 'type', 'asset',
            'parent_id', tests.ca_code(v_c, '115'), 'is_control', true)) ->> 'id')::uuid;
  return next is((select is_control from public.accounts where id = v_id), false, 'is_control:true on create is ignored');
  perform public.account_upsert(v_c, jsonb_build_object('id', v_id, 'is_control', true));
  return next is((select is_control from public.accounts where id = v_id), false, 'and on update');
  -- no children
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c,
      jsonb_build_object('code', '11411', 'name_ar', 'فرعي', 'type', 'asset', 'parent_id', v_inv))) -> 0,
    '{"field":"parent_id","code":"not_group"}'::jsonb, 'a control account cannot get children');
  -- type / group / currency / code / parent: the refusals system accounts give
  foreach v_k in array array['1141', '1131', '2111'] loop
    v_cc := tests.ca_code(v_c, v_k);
    return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c,
        jsonb_build_object('id', v_cc, 'type', case when v_k = '2111' then 'asset' else 'liability' end)))
        @> '[{"field":"type","code":"immutable"}]'::jsonb,
      true, v_k || ': no re-type');
  end loop;
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c, jsonb_build_object('id', v_inv, 'is_group', true))) -> 0,
    '{"field":"is_group","code":"immutable"}'::jsonb, 'no turning into a group');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c, jsonb_build_object('id', v_inv, 'currency', 'USD'))) -> 0,
    '{"field":"currency","code":"immutable"}'::jsonb, 'no currency change');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c, jsonb_build_object('id', v_inv, 'code', '1149'))) -> 0,
    '{"field":"code","code":"system"}'::jsonb, 'no re-coding');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_c, jsonb_build_object('id', v_inv, 'parent_id', tests.ca_code(v_c, '115')))) @> '[{"field":"code","code":"system"}]',
    true, 'no moving');
  -- 1133 has no system key: the flag alone gives it the same protection
  perform tests.set_claims((w ->> 'user')::uuid);
  v_co := tests.ca_code(v_w, '1133');
  return next is((select system_key from public.accounts where id = v_co), null, '1133 has no system key');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_w, jsonb_build_object('id', v_co, 'type', 'liability')))
    @> '[{"field":"type","code":"immutable"}]'::jsonb,
      true, '1133: no re-type');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_w, jsonb_build_object('id', v_co, 'is_group', true))) -> 0,
    '{"field":"is_group","code":"immutable"}'::jsonb, '1133: no group');
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_w, jsonb_build_object('id', v_co, 'code', '1139'))) -> 0,
    '{"field":"code","code":"system"}'::jsonb, '1133: no re-coding');
  perform public.account_upsert(v_w, jsonb_build_object('id', v_co, 'is_control', false, 'name_ar', 'عملاء الجملة والموزعون'));
  return next is((select is_control from public.accounts where id = v_co), true, '1133: the flag cannot be cleared');
  -- deactivate (as the first company's owner again)
  perform tests.set_claims((r ->> 'user')::uuid);
  foreach v_k in array array['1141', '1131', '2111'] loop
    v_flags := v_flags || coalesce(tests.ca_detail(format($q$select public.account_deactivate(%L, %L)$q$, v_c, tests.ca_code(v_c, v_k))) ->> 'reason', '-') || ',';
  end loop;
  return next is(v_flags, 'system,system,system,', 'deactivate on a control account => IN_USE system');
  return next is((select count(*)::int from public.accounts where company_id = v_c and is_control and not is_active), 0, 'none was deactivated');
end $$;

-- ------------------------------------------------------------------ backfill: template rows only, idempotent
create or replace function tests.test_ctl_08_backfill()
returns setof text language plpgsql as $$
declare
  w jsonb := tests.acc_new_company('ctl8w@x.test', 'wholesale'); v_w uuid := (w ->> 'company')::uuid;
  s jsonb := tests.acc_new_company('ctl8s@x.test'); v_s uuid := (s ->> 'company')::uuid;
  e jsonb := tests.acc_new_company('ctl8e@x.test', 'wholesale'); v_e uuid := (e ->> 'company')::uuid;
  v_n1 bigint; v_n2 bigint; v_upd bigint; v_up2 bigint;
begin
  perform tests.set_claims(null);
  -- the state before the migration: nothing flagged
  update public.accounts set is_control = false where company_id in (v_w, v_s, v_e);
  -- company-edited accounts that merely look like a template row:
  --  (a) wholesale company e: its 1133 moved under another group (same code, not the template position)
  update public.accounts set parent_id = tests.ca_code(v_e, '115') where id = tests.ca_code(v_e, '1133');
  --  (b) a NON-wholesale company with an account coded 1133 under 113 (as a switched activity could leave behind)
  insert into public.accounts (company_id, parent_id, code, name_ar, type, is_group, normal_balance)
  values (v_s, tests.ca_code(v_s, '113'), '1133', 'حساب خاص', 'asset', false, 'debit');
  --  (c) an ordinary account of company w that the owner edited (name, parent unchanged) stays unflagged
  update public.accounts set name_ar = 'ذمم الموزعين' where id = tests.ca_code(v_w, '1132');

  -- this statement is the one between the BEGIN / END BACKFILL T003-CA markers of 20261218000002 (a node test compares them)
  -- ==== BEGIN BACKFILL T003-CA ====
  update public.accounts a
     set is_control = true
   where not a.is_control
     and (a.system_key in ('inventory', 'ar', 'ap')
          or (not a.is_group
              and exists (select 1
                            from public.companies c
                            join private.coa_templates t on t.activity_type = 'wholesale' and t.code = a.code and t.is_control
                            join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id and p.code = t.parent_code
                           where c.id = a.company_id and c.activity_type = 'wholesale')));
  -- ==== END BACKFILL T003-CA ====
  get diagnostics v_upd = row_count;
  return next is(tests.ca_flagged(v_w), '1131,1133,1141,2111', 'wholesale company: the four template rows');
  return next is(tests.ca_flagged(v_s), '1131,1141,2111', 'non-wholesale: system accounts only; the hand-made 1133 is not touched');
  return next is(tests.ca_flagged(v_e), '1131,1141,2111', 'wholesale with a moved 1133: that one is not flagged');
  -- a second run changes nothing and writes no audit row
  select count(*) into v_n1 from audit.log where company_id in (v_w, v_s, v_e);
  -- ==== BEGIN BACKFILL T003-CA ====
  update public.accounts a
     set is_control = true
   where not a.is_control
     and (a.system_key in ('inventory', 'ar', 'ap')
          or (not a.is_group
              and exists (select 1
                            from public.companies c
                            join private.coa_templates t on t.activity_type = 'wholesale' and t.code = a.code and t.is_control
                            join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id and p.code = t.parent_code
                           where c.id = a.company_id and c.activity_type = 'wholesale')));
  -- ==== END BACKFILL T003-CA ====
  get diagnostics v_up2 = row_count;
  select count(*) into v_n2 from audit.log where company_id in (v_w, v_s, v_e);
  return next is(v_up2, 0::bigint, 'the second run updates no row');
  return next is(v_n2, v_n1, 'and writes no audit row');
  return next is(tests.ca_flagged(v_w) || '|' || tests.ca_flagged(v_s) || '|' || tests.ca_flagged(v_e),
                 '1131,1133,1141,2111|1131,1141,2111|1131,1141,2111', 'flags unchanged');
  return next is((select is_control from public.accounts where id = tests.ca_code(v_w, '1132')), false, 'an edited ordinary account stays unflagged');
end $$;
