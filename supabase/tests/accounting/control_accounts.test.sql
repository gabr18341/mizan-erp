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
$$ select coalesce(string_agg(code, ',' order by code collate "C"), '') from public.accounts where company_id = p_company and is_control $$;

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
  return next is(tests.ca_flagged(v_s), '1131,1141,1143,1144,1156,2111', 'supermarket: customers, inventory, suppliers');
  return next is(tests.ca_flagged(v_o), '1131,1141,1143,1144,1156,2111', 'other: the supermarket chart, same flags');
  return next is(tests.ca_flagged(v_w), '1131,1133,1141,1143,1144,1156,2111', 'wholesale: + 1133');
  return next is((select count(*)::int from public.accounts where company_id = v_o and code = '1133'), 0, 'a non-wholesale company has no 1133');
  return next is((select string_agg(activity_type || ':' || code, ',' order by activity_type collate "C", code collate "C")
                    from private.coa_templates where is_control),
                 'supermarket:1131,supermarket:1141,supermarket:1143,supermarket:1144,supermarket:1156,supermarket:2111,wholesale:1131,wholesale:1133,wholesale:1141,wholesale:1143,wholesale:1144,wholesale:1156,wholesale:2111',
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
  v_cust uuid := tests.party(v_c, 'customer'); v_id uuid; v_d uuid; v_code text; v_e uuid;   -- T005-3: a real customer
begin
  -- a receipt from a customer posts to ar
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust, 'amount', 100));
  return next is(tests.vc_lines(v_id), '1111:D:100 1131:C:100', 'a customer receipt posts to 1131 (ar)');
  return next is((select party_id from public.journal_lines l where l.entry_id = (select journal_entry_id from public.vouchers where id = v_id)
                    and l.account_id = tests.acc_id(v_c, 'ar')), v_cust, 'with the party');
  -- the engine posts to the control accounts for other source types
  v_e := tests.jv_post(v_c, jsonb_build_array(
           tests.jv_line(tests.acc_id(v_c, 'inventory'), 'debit', 50), tests.jv_line(tests.acc_id(v_c, 'ap'), 'credit', 50,
             jsonb_build_object('party_type', 'supplier', 'party_id', tests.party(v_c, 'supplier')))), null, 'purchase');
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
                              tests.ob_row('1131', 'debit', 200, jsonb_build_object('party_type', 'customer', 'party_id', tests.party(v_c, 'customer'))),   -- T005-3: a real customer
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
  return next is(tests.acc_err(format($q$select public.account_upsert(%L, %L)$q$, v_x,
      jsonb_build_object('code', '1133', 'name_ar', 'x', 'type', 'asset', 'parent_id', tests.ca_code(v_x, '113')))) @> '[{"field":"code","code":"reserved"}]',
    true, 'account_upsert cannot create a 1133 in a non-wholesale company (code reserved for the wholesale template)');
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
  v_id := (public.account_upsert(v_c, jsonb_build_object('code', '1158', 'name_ar', 'حساب جديد', 'type', 'asset',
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
  v_n1 bigint; v_n2 bigint; v_upd bigint; v_up2 bigint; v_y uuid; v_z uuid;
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

  --  (d) R12: a company that re-mapped ar (company level) and inventory (one branch) to custom accounts before the migration
  perform tests.set_claims((w ->> 'user')::uuid);
  v_y := (public.account_upsert(v_w, jsonb_build_object('code', '1139', 'name_ar', 'عملاء مخصص', 'type', 'asset', 'parent_id', tests.ca_code(v_w, '113'))) ->> 'id')::uuid;
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (v_w, null, 'ar', v_y)
    on conflict (company_id, key) where branch_id is null do update set account_id = excluded.account_id;
  v_z := (select id from public.accounts where company_id = v_w and code = '1147');
  if v_z is null then
    insert into public.accounts (company_id, parent_id, code, name_ar, type, is_group, normal_balance)
    values (v_w, tests.ca_code(v_w, '114'), '1147', 'مخزن مخصص', 'asset', false, 'debit') returning id into v_z;
  end if;
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (v_w, (w ->> 'branch')::uuid, 'inventory', v_z);
  perform tests.set_claims(null);

  -- this statement is the one between the BEGIN / END BACKFILL T003-CA markers of 20261218000002 (a node test compares them)
  -- ==== BEGIN BACKFILL T003-CA ====
  update public.accounts a
     set is_control = true
   where not a.is_control
     and (a.system_key in ('inventory', 'ar', 'ap')
          -- R12: whatever account is TODAY the target of an ar / ap / inventory mapping (company or branch level), re-mapped before
          -- this migration or not; its history is the role's history
          or exists (select 1 from public.account_mappings m
                      where m.company_id = a.company_id and m.account_id = a.id and m.key in ('ar', 'ap', 'inventory'))
          or (not a.is_group
              and exists (select 1
                            from public.companies c
                            join private.coa_templates t on t.activity_type = 'wholesale' and t.code = a.code and t.is_control
                            join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id and p.code = t.parent_code
                           where c.id = a.company_id and c.activity_type = 'wholesale')));
  -- ==== END BACKFILL T003-CA ====
  get diagnostics v_upd = row_count;
  return next is(tests.ca_flagged(v_w), '1131,1133,1139,1141,1143,1144,1147,1156,2111', 'wholesale company: the four template rows + the accounts its ar / inventory mappings point at (R12)');
  return next is(tests.ca_flagged(v_s), '1131,1141,2111', 'non-wholesale: system accounts only; the hand-made 1133 is not touched');
  return next is(tests.ca_flagged(v_e), '1131,1141,1143,1144,1156,2111', 'wholesale with a moved 1133: that one is not flagged');
  -- a second run changes nothing and writes no audit row
  select count(*) into v_n1 from audit.log where company_id in (v_w, v_s, v_e);
  -- ==== BEGIN BACKFILL T003-CA ====
  update public.accounts a
     set is_control = true
   where not a.is_control
     and (a.system_key in ('inventory', 'ar', 'ap')
          -- R12: whatever account is TODAY the target of an ar / ap / inventory mapping (company or branch level), re-mapped before
          -- this migration or not; its history is the role's history
          or exists (select 1 from public.account_mappings m
                      where m.company_id = a.company_id and m.account_id = a.id and m.key in ('ar', 'ap', 'inventory'))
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
                 '1131,1133,1139,1141,1143,1144,1147,1156,2111|1131,1141,2111|1131,1141,1143,1144,1156,2111', 'flags unchanged');
  return next is((select is_control from public.accounts where id = tests.ca_code(v_w, '1132')), false, 'an edited ordinary account stays unflagged');
end $$;

-- ------------------------------------------------------------------ account_mapping_set: the rule follows the role (R11)
create or replace function tests.test_ctl_09_mapping_follows_role()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('ctl9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_k text; v_code text; v_par text; v_typ text; v_old uuid; v_new uuid; v_cust uuid := tests.party(v_c, 'customer'); v_id uuid;
  v_h uuid; v_dr uuid; v_b2 uuid; v_n bigint; v_w jsonb; v_wc uuid; v_1133 uuid;
begin
  -- ar / ap / inventory: a plain leaf without history is mapped AND flagged; the previous account stays flagged
  foreach v_k in array array['ar', 'ap', 'inventory'] loop
    v_code := case v_k when 'ar' then '1139' when 'ap' then '2113' else '1147' end;
    v_par := case v_k when 'ar' then '113' when 'ap' then '211' else '114' end;
    v_typ := case v_k when 'ap' then 'liability' else 'asset' end;
    v_old := tests.acc_id(v_c, v_k);
    v_new := (public.account_upsert(v_c, jsonb_build_object('code', v_code, 'name_ar', 'بديل ' || v_k, 'type', v_typ,
                'parent_id', tests.ca_code(v_c, v_par))) ->> 'id')::uuid;
    return next is((select is_control from public.accounts where id = v_new), false, v_k || ': the new account starts as an ordinary one');
    perform public.account_mapping_set(v_c, v_k, v_new);
    return next is((select account_id from public.account_mappings where company_id = v_c and key = v_k and branch_id is null), v_new, v_k || ': mapped');
    return next is((select is_control from public.accounts where id = v_new), true, v_k || ': the target is now a control account');
    return next is((select is_control from public.accounts where id = v_old), true, v_k || ': the previous account keeps its flag');
    return next is((select count(*)::int from audit.log where company_id = v_c and action = 'control_flag_set' and record_id = v_new), 1,
                   v_k || ': control_flag_set audited once');
    return next is(tests.acc_err(format($q$select public.journal_save_draft(%L, %L)$q$, v_c,
        tests.ca_entry(v_c, v_b, tests.jv_line(v_new, 'credit', 10)))), '[{"field":"account_id","code":"control_account","line":2}]'::jsonb,
      v_k || ': a manual line on the new account is refused');
    return next is(tests.ob_errs(tests.ob_validate(v_c, jsonb_build_array(tests.ob_row(v_code, 'debit', 5)))), '1:account:control_account',
      v_k || ': an opening row on it is refused');
    -- re-mapping to the account that is already control: fine, no second flag audit
    perform public.account_mapping_set(v_c, v_k, v_old);
    perform public.account_mapping_set(v_c, v_k, v_new);
    return next is((select count(*)::int from audit.log where company_id = v_c and action = 'control_flag_set' and record_id = v_new), 1,
                   v_k || ': re-mapping an already-control account adds no flag audit');
  end loop;
  -- a voucher with a party posts to the remapped ar account
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust, 'amount', 100));
  return next is(tests.vc_lines(v_id), '1111:D:100 1139:C:100', 'a customer receipt posts to the new ar account');
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_box, 'party_type', 'supplier', 'party_id', tests.party(v_c, 'supplier'), 'amount', 10));
  perform tests.vc_post_yes(v_c, v_id, 10);   -- T014-3: nothing is owed, his yes to 10
  return next is(tests.vc_lines(v_id), '2113:D:10 1111:C:10', 'a supplier payment posts to the new ap account');

  -- a target with history is refused: a posted line, a DRAFT line, a cash box
  v_h := (public.account_upsert(v_c, jsonb_build_object('code', '1138', 'name_ar', 'له حركة', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform tests.jv_post(v_c, jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 7), tests.jv_line(v_h, 'credit', 7)));
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_h)),
    '[{"field":"account_id","code":"control_account_required"}]'::jsonb, 'a target with a posted line is refused');
  v_dr := (public.account_upsert(v_c, jsonb_build_object('code', '1137', 'name_ar', 'مسودة', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(v_dr, 'credit', 10)));
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_dr)),
    '[{"field":"account_id","code":"control_account_required"}]'::jsonb, 'a target with only a DRAFT line is refused too');
  return next is((select count(*)::int from public.accounts where id in (v_h, v_dr) and is_control), 0, 'neither was flagged');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_c, tests.ca_code(v_c, '1121'))),
    '[{"field":"account_id","code":"control_account_required"}]'::jsonb, 'a bank / cash account cannot become the inventory account');

  -- any other key may not point at a control account
  foreach v_k in array array['sales_discount', 'cash_over_short', 'goods_in_transit'] loop
    return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, %L, %L)$q$, v_c, v_k, tests.ca_code(v_c, '1131'))),
      '[{"field":"account_id","code":"control_account"}]'::jsonb, v_k || ' => 1131 is refused');
  end loop;

  -- branch level obeys both rules
  v_b2 := tests.jv_branch(v_c, 'B2');
  v_new := (public.account_upsert(v_c, jsonb_build_object('code', '1136', 'name_ar', 'عملاء الفرع', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'ar', v_new, v_b2);
  return next is((select is_control from public.accounts where id = v_new), true, 'branch-level ar mapping flags the target');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'sales_discount', %L, %L)$q$, v_c, tests.ca_code(v_c, '1131'), v_b2)),
    '[{"field":"account_id","code":"control_account"}]'::jsonb, 'branch-level non-party key => control account refused');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L, %L)$q$, v_c, v_h, v_b2)),
    '[{"field":"account_id","code":"control_account_required"}]'::jsonb, 'branch-level ar => account with history refused');

  -- M3: tax accounts may not be control accounts (1133 has no system key)
  v_w := tests.acc_new_company('ctl9w@x.test', 'wholesale'); v_wc := (v_w ->> 'company')::uuid; v_1133 := tests.ca_code(v_wc, '1133');
  return next is(tests.acc_err(format($q$select public.tax_upsert(%L, %L)$q$, v_wc,
      jsonb_build_object('name_ar', 'ض', 'rate', 15, 'is_inclusive', false, 'account_in', v_1133))) @> '[{"field":"account_in","code":"not_allowed"}]',
    true, 'tax_upsert: a control account (1133) is not a tax account');
end $$;

-- ------------------------------------------------------------------ M6: a correction path stays open
create or replace function tests.test_ctl_10_reverse_old_entry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl10@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_e uuid; v_rev jsonb;
begin
  -- posted while 1152 is an ordinary account, flagged later: the reversal (engine path) still works
  v_e := (public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(tests.ca_code(v_c, '1152'), 'credit', 10))) ->> 'id')::uuid;
  perform public.journal_post(v_c, v_e);
  update public.accounts set is_control = true where id = tests.ca_code(v_c, '1152');
  v_rev := public.journal_reverse(v_c, v_e, 'تصحيح');
  return next is((select status from public.journal_entries where id = v_e), 'reversed', 'the old entry is reversed');
  return next is((select status from public.journal_entries where id = (v_rev ->> 'id')::uuid), 'posted', 'the reversal is posted on the control account');
end $$;

-- ------------------------------------------------------------------ I-A: every uuid form of a draft line
create or replace function tests.test_ctl_11_draft_uuid_forms()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl11@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_form text; v_n int := 0; v_x uuid; v_d uuid; v_id text;
begin
  foreach v_form in array array['braces', 'plain', 'upper'] loop
    v_n := v_n + 1;
    v_x := (public.account_upsert(v_c, jsonb_build_object('code', '113' || (v_n + 3), 'name_ar', 'حساب ' || v_n, 'type', 'asset',
              'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
    v_id := case v_form when 'braces' then '{' || v_x::text || '}' when 'plain' then replace(v_x::text, '-', '') else upper(v_x::text) end;
    v_d := (public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, jsonb_build_object('account_id', v_id, 'credit', 10))) ->> 'id')::uuid;
    return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_x)),
      '[{"field":"account_id","code":"control_account_required"}]'::jsonb, v_form || ': a draft line in that uuid form counts as history');
    -- the account flagged by other means afterwards: the post refuses that form too
    update public.accounts set is_control = true where id = v_x;
    return next is(tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, v_c, v_d)),
      '[{"field":"account_id","code":"control_account","line":2}]'::jsonb, v_form || ': journal_post refuses the draft');
  end loop;
end $$;

-- ------------------------------------------------------------------ I-B / m4 / m5: eligibility of the target
create or replace function tests.test_ctl_12_mapping_eligibility()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl12@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_x uuid; v_t uuid; v_box uuid; v_w uuid; v_ctl constant jsonb := '[{"field":"account_id","code":"control_account_required"}]';
begin
  perform tests.vc_new('ctl12v@x.test');   -- (own company; keeps the helper exercised)
  perform tests.set_claims((r ->> 'user')::uuid);
  -- another key already points at the target
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1139', 'name_ar', 'س', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'sales_discount', v_x);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_x)), v_ctl, 'sales_discount first, then ar on it: refused');
  return next is((select is_control from public.accounts where id = v_x), false, 'not flagged');
  -- also at branch level, on a leaf that has no company-level mapping at all (the branch row alone decides)
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1137', 'name_ar', 'ف', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'cash_over_short', v_x, v_b);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_c, v_x)), v_ctl, 'a branch-level mapping of another key counts too');
  -- n3: a DRAFT voucher's counter account is history too
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1135', 'name_ar', 'ق', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.voucher_save_draft(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id',
    (select id from public.cash_accounts where company_id = v_c and branch_id = v_b), 'counter_account_id', v_x, 'amount', 5, 'note', 'قبض'));
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_x)), v_ctl, 'a draft voucher counter account cannot become ar');
  -- a tax account
  v_t := (public.account_upsert(v_c, jsonb_build_object('code', '1138', 'name_ar', 'ض', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.tax_upsert(v_c, jsonb_build_object('name_ar', 'ضريبة', 'rate', 15, 'is_inclusive', false, 'account_in', v_t));
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_c, v_t)), v_ctl, 'a tax account cannot become inventory');
  -- n4: the output side of a tax names the account too
  v_t := (public.account_upsert(v_c, jsonb_build_object('code', '2114', 'name_ar', 'ض2', 'type', 'liability', 'parent_id', tests.ca_code(v_c, '211'))) ->> 'id')::uuid;
  perform public.tax_upsert(v_c, jsonb_build_object('name_ar', 'ضريبة2', 'rate', 5, 'is_inclusive', false, 'account_out', v_t));
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ap', %L)$q$, v_c, v_t)), v_ctl, 'an account_out tax account cannot become ap');
  -- a non-system cash box (separates the box rule from the system-key rule)
  v_box := (public.account_upsert(v_c, jsonb_build_object('code', '1123', 'name_ar', 'محفظة', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '112'))) ->> 'id')::uuid;
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency) values (v_c, v_b, v_box, 'bank', 'محفظة', 'SDG');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_box)), v_ctl, 'a non-system cash / bank box cannot become ar');
  -- m4: the side of the key
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '2113', 'name_ar', 'التزام', 'type', 'liability', 'parent_id', tests.ca_code(v_c, '211'))) ->> 'id')::uuid;
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_x)), v_ctl, 'a liability leaf cannot become ar');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ap', %L)$q$, v_c, tests.ca_code(v_c, '1131'))), v_ctl, 'an asset cannot be ap (even the control 1131)');
  -- m4: one control account, one party role
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1148', 'name_ar', 'مخزن', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '114'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'inventory', v_x);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_x)), v_ctl, 'inventory and ar cannot share one account');
  -- nothing was flagged by the refusals
  return next is(tests.ca_flagged(v_c), '1131,1141,1143,1144,1148,1156,2111', 'only the successful inventory mapping flagged an account');
end $$;

-- ------------------------------------------------------------------ R12 guard (the statement between the GUARD markers of the migration)
-- The statement below is a COPY that scripts/__tests__/coa-template-drift.test.mjs compares with the migration block, so this test
-- cannot pass against a different guard; it does not run the migration file itself.
create or replace function tests.test_ctl_14_backfill_guard_conflict()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('ctl14@x.test'); v_c uuid := (r ->> 'company')::uuid; v_sql text; v_n bigint; v_x uuid; v_box uuid;
begin
  v_sql := $g$
  -- ==== BEGIN GUARD T003-CA ====
  do $$
  declare
    v_msg text;
  begin
    select string_agg(format('company %s, account %s, also used as %s', x.company_id, x.code, x.what), '; ' order by x.company_id, x.code)
      into v_msg
      from (select y.company_id, y.code, string_agg(distinct y.item, ', ') as what
              from (select a.company_id, a.code,
                           case when m.key not in ('ar', 'ap', 'inventory') then m.key
                                when (select count(distinct m2.key) from public.account_mappings m2
                                       where m2.company_id = a.company_id and m2.account_id = a.id and m2.key in ('ar', 'ap', 'inventory')) > 1 then m.key
                                when m.key = 'ap' and (a.type <> 'liability' or a.normal_balance <> 'credit') then m.key || ' on an account of the wrong type or side'
                                when m.key <> 'ap' and (a.type <> 'asset' or a.normal_balance <> 'debit') then m.key || ' on an account of the wrong type or side'
                                when exists (select 1 from public.cash_accounts c where c.company_id = a.company_id and c.account_id = a.id) then m.key || ' on a cash box'
                                when a.system_key is not null and a.system_key <> m.key then m.key || ' on an account with system key ' || a.system_key
                           end as item
                      from public.accounts a
                      join public.account_mappings m on m.company_id = a.company_id and m.account_id = a.id
                     where a.is_control
                    union all
                    select a.company_id, a.code, 'tax ' || t.id::text
                      from public.accounts a
                      join public.taxes t on t.company_id = a.company_id and a.id in (t.account_in, t.account_out)
                     where a.is_control) y
             where y.item is not null
             group by y.company_id, y.code) x;
    if v_msg is not null then
      raise exception 'control account conflict: %', v_msg;
    end if;
  end $$;
  -- ==== END GUARD T003-CA ====
  $g$;
  delete from public.account_mappings where company_id = v_c and key in ('sales_discount', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims');   -- 1143 (T012), 1144 and 1156 (T013) are control accounts of their own keys, younger than this guard
  select count(*) into v_n from audit.log where company_id = v_c;
  execute v_sql;
  return next is((select count(*) from audit.log where company_id = v_c), v_n, 'clean data: the guard passes and writes nothing');
  -- n1: exact message, naming the intruding key and not the legitimate one
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (v_c, null, 'sales_discount', tests.ca_code(v_c, '1131'));
  return next throws_ok(v_sql, 'P0001', format('control account conflict: company %s, account 1131, also used as sales_discount', v_c),
    'another key on a control account aborts and names that key');
  delete from public.account_mappings where company_id = v_c and key = 'sales_discount';
  insert into public.taxes (company_id, name_ar, rate, is_inclusive, account_in) values (v_c, 'ض', 15, false, tests.ca_code(v_c, '1141'));
  return next throws_like(v_sql, format('control account conflict: company %s, account 1141, also used as tax %%', v_c), 'a tax on a control account aborts');
  delete from public.taxes where company_id = v_c;
  update public.account_mappings set account_id = tests.ca_code(v_c, '1131') where company_id = v_c and key = 'ap';
  return next throws_ok(v_sql, 'P0001', format('control account conflict: company %s, account 1131, also used as ap, ar', v_c),
    'two party keys on one control account abort and name both');
  update public.account_mappings set account_id = tests.ca_code(v_c, '2111') where company_id = v_c and key = 'ap';
  -- n2: what account_mapping_set would refuse. A flagged liability leaf as ar (wrong type / side)
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '2115', 'name_ar', 'ل', 'type', 'liability', 'parent_id', tests.ca_code(v_c, '211'))) ->> 'id')::uuid;
  update public.accounts set is_control = true where id = v_x;
  update public.account_mappings set account_id = v_x where company_id = v_c and key = 'ar';
  return next throws_ok(v_sql, 'P0001', format('control account conflict: company %s, account 2115, also used as ar on an account of the wrong type or side', v_c),
    'ar on a liability account aborts');
  update public.account_mappings set account_id = tests.ca_code(v_c, '1131') where company_id = v_c and key = 'ar';
  -- a cash box as inventory
  v_box := (public.account_upsert(v_c, jsonb_build_object('code', '1123', 'name_ar', 'محفظة', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '112'))) ->> 'id')::uuid;
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency) values (v_c, (r ->> 'branch')::uuid, v_box, 'bank', 'محفظة', 'SDG');
  update public.accounts set is_control = true where id = v_box;
  update public.account_mappings set account_id = v_box where company_id = v_c and key = 'inventory';
  return next throws_ok(v_sql, 'P0001', format('control account conflict: company %s, account 1123, also used as inventory on a cash box', v_c),
    'inventory on a cash box aborts');
  update public.account_mappings set account_id = tests.ca_code(v_c, '1141') where company_id = v_c and key = 'inventory';
  -- a different system key: ar on the inventory system account (inventory itself moved off it)
  update public.account_mappings set account_id = tests.ca_code(v_c, '1132') where company_id = v_c and key = 'inventory';
  update public.account_mappings set account_id = tests.ca_code(v_c, '1141') where company_id = v_c and key = 'ar';
  return next throws_ok(v_sql, 'P0001', format('control account conflict: company %s, account 1141, also used as ar on an account with system key inventory', v_c),
    'ar on the inventory system account aborts');
end $t$;

-- ------------------------------------------------------------------ R13: an already-control target serves only its own role
create or replace function tests.test_ctl_15_own_role()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl15@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  w jsonb := tests.acc_new_company('ctl15w@x.test', 'wholesale'); v_w uuid := (w ->> 'company')::uuid;
  v_x uuid; v_y uuid; v_h uuid; v_ctl constant jsonb := '[{"field":"account_id","code":"control_account_required"}]';
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  -- the reviewer's reproduction: ar moves off 1131 (which keeps its flag and its ar history), then inventory (branch) onto it
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1139', 'name_ar', 'س', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '113'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'ar', v_x);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L, %L)$q$, v_c, tests.ca_code(v_c, '1131'), v_b)), v_ctl,
    '1131 (system key ar) cannot become inventory at branch level once ar moved away');
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_c, tests.ca_code(v_c, '1131'))), v_ctl, '... nor at company level');
  -- a second branch mapping of ar to the account that already serves ar (a promoted leaf without a system key)
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'ar', %L, %L)$q$, v_c, v_x, v_b), 'ar at branch level onto the account that serves ar: accepted');
  -- re-mapping ar back to its system account
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, tests.ca_code(v_c, '1131')), 'ar back to 1131 (system key ar): accepted');
  -- the mirror: inventory moves off 1141, then ar onto 1141
  v_y := (public.account_upsert(v_c, jsonb_build_object('code', '1147', 'name_ar', 'م', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '114'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'inventory', v_y);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, tests.ca_code(v_c, '1141'))), v_ctl,
    '1141 (system key inventory) cannot become ar once inventory moved away');
  -- a control leaf that is still empty (flagged, no system key, no mapping, no history) may take a role; one with history may not
  v_x := (public.account_upsert(v_c, jsonb_build_object('code', '1145', 'name_ar', 'فارغ', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '114'))) ->> 'id')::uuid;
  update public.accounts set is_control = true where id = v_x;
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_c, v_x), 'an empty control leaf takes inventory');
  v_h := (public.account_upsert(v_c, jsonb_build_object('code', '1146', 'name_ar', 'له تاريخ', 'type', 'asset', 'parent_id', tests.ca_code(v_c, '114'))) ->> 'id')::uuid;
  perform public.journal_save_draft(v_c, tests.ca_entry(v_c, v_b, tests.jv_line(v_h, 'credit', 10)));
  update public.accounts set is_control = true where id = v_h;
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, v_h)), v_ctl, 'a flagged leaf with a draft line cannot take a role');
  -- wholesale: 1133 serves ar only
  perform tests.set_claims((w ->> 'user')::uuid);
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, v_w, tests.ca_code(v_w, '1133'))), v_ctl, 'wholesale: 1133 cannot be inventory');
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_w, tests.ca_code(v_w, '1133')), 'wholesale: ar onto 1133 accepted');
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_w, tests.ca_code(v_w, '1131')), 'wholesale: ar back onto 1131 accepted');
end $$;

-- ------------------------------------------------------------------ O7 (final fix wave, DB I-3): re-mapping ar / ap / inventory is the owner's
-- The three party / stock keys decide where every customer, supplier and stock balance is kept: account_mapping_set refuses them to anyone
-- but the owner (INSUFFICIENT_PERMISSION {permission:'owner'}), at company and at branch level; every other key keeps accounting.accounts.manage.
create or replace function tests.ca_perm_err(p_sql text)
returns text language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlerrm || ' ' || coalesce(v_detail, '');
end $$;

create or replace function tests.test_ctl_16_party_keys_owner_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('ctl16@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('ctl16a@x.test'); v_ext uuid := tests.create_user('ctl16e@x.test');
  v_k text; v_u uuid; v_who text; v_before text; v_audit bigint;
begin
  perform tests.add_member(v_c, v_acct, 'accountant');
  perform tests.add_member(v_c, v_ext, 'external_accountant');
  select string_agg(key || coalesce(branch_id::text, '') || account_id::text, ',' order by key collate "C", branch_id) into v_before
    from public.account_mappings where company_id = v_c;
  foreach v_k in array array['ar', 'ap', 'inventory'] loop
    foreach v_u in array array[v_acct, v_ext] loop
      v_who := case when v_u = v_acct then 'accountant' else 'external accountant' end;
      perform tests.set_claims(v_u);
      return next is(tests.ca_perm_err(format($q$select public.account_mapping_set(%L, %L, %L)$q$, v_c, v_k, tests.acc_id(v_c, v_k))),
        'INSUFFICIENT_PERMISSION {"permission": "owner"}', v_who || ': ' || v_k || ' (company level) is the owner''s');
      return next is(tests.ca_perm_err(format($q$select public.account_mapping_set(%L, %L, %L, %L)$q$, v_c, v_k, tests.acc_id(v_c, v_k), v_b)),
        'INSUFFICIENT_PERMISSION {"permission": "owner"}', v_who || ': ' || v_k || ' (branch level) is the owner''s');
    end loop;
  end loop;
  perform tests.set_claims(v_owner);
  return next is((select string_agg(key || coalesce(branch_id::text, '') || account_id::text, ',' order by key collate "C", branch_id)
                    from public.account_mappings where company_id = v_c), v_before, 'the refusals changed no mapping');
  -- an ordinary key: the accountant and the external accountant keep it
  perform tests.set_claims(v_acct);
  return next is(tests.ca_perm_err(format($q$select public.account_mapping_set(%L, 'sales_discount', %L)$q$, v_c, tests.acc_id(v_c, 'sales_discount'))),
    'ok', 'accountant: sales_discount is still accounting.accounts.manage');
  perform tests.set_claims(v_ext);
  return next is(tests.ca_perm_err(format($q$select public.account_mapping_set(%L, 'fx_loss', %L, %L)$q$, v_c, tests.acc_id(v_c, 'fx_loss'), v_b)),
    'ok', 'external accountant: fx_loss (branch level) is still accounting.accounts.manage');
  -- the owner: all three, with the audit entry of the mapping as before, and the role-following rules still apply to him
  perform tests.set_claims(v_owner);
  foreach v_k in array array['ar', 'ap', 'inventory'] loop
    select count(*) into v_audit from audit.log where company_id = v_c and table_name = 'account_mappings';
    return next is(tests.ca_perm_err(format($q$select public.account_mapping_set(%L, %L, %L, %L)$q$, v_c, v_k, tests.acc_id(v_c, v_k), v_b)),
      'ok', 'owner: ' || v_k || ' at branch level accepted');
    return next ok((select count(*) from audit.log where company_id = v_c and table_name = 'account_mappings') > v_audit,
      'owner: ' || v_k || ' mapping is audited');
  end loop;
  return next is(tests.acc_err(format($q$select public.account_mapping_set(%L, 'ar', %L)$q$, v_c, tests.acc_id(v_c, 'sales'))),
    '[{"field":"account_id","code":"control_account_required"}]'::jsonb, 'owner: the control rule still applies (sales cannot become ar)');
end $$;
