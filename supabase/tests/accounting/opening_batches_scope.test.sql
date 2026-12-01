-- T002 follow-up D2: opening_import_batches is read only by members with accounting.opening whose scope covers the whole
-- company (owner or all branches) -- migration 20261217000001. Uses tests.obb / obb_rows (opening_batches.test.sql).
create or replace function tests.test_opening_batches_scope_01()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('obs1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_cb uuid := (tests.acc_new_company('obs1b@x.test') ->> 'company')::uuid;
  v_all uuid := tests.create_user('obs1a@x.test'); v_lim uuid := tests.create_user('obs1l@x.test');
  v_owner_n bigint; v_all_n bigint; v_lim_n bigint; v_other_n bigint; v_ins text; v_res jsonb;
begin
  perform tests.set_claims(v_owner);
  perform tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_all, 'accountant', null);
  perform tests.add_member(v_c, v_lim, 'accountant', array['MAIN']);
  perform tests.set_claims(v_owner);
  perform tests.ob_apply(v_c, tests.obb(gen_random_uuid(), 1, 2, tests.obb_rows(1)));
  perform tests.as_user(v_owner);
  select count(*) into v_owner_n from public.opening_import_batches where company_id = v_c;
  select count(*) into v_other_n from public.opening_import_batches where company_id = v_cb;
  perform tests.as_user(v_all);
  select count(*) into v_all_n from public.opening_import_batches where company_id = v_c;
  perform tests.as_user(v_lim);
  select count(*) into v_lim_n from public.opening_import_batches where company_id = v_c;
  begin
    insert into public.opening_import_batches (company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count, rows_md5, entry_id, result, created_by)
    values (v_c, gen_random_uuid(), gen_random_uuid(), 1, 1, 1, md5('x'), gen_random_uuid(), '{}', v_lim);
    v_ins := 'inserted';
  exception when others then
    v_ins := sqlstate;
  end;
  perform tests.as_postgres();
  return next is(v_owner_n, 1::bigint, 'the owner sees the import state');
  return next is(v_all_n, 1::bigint, 'an all-branches accountant sees it');
  return next is(v_lim_n, 0::bigint, 'a branch-limited accountant (with accounting.opening) sees nothing');
  return next is(v_other_n, 0::bigint, 'nothing of another company');
  return next is(v_ins, '42501', 'API roles still cannot write');
  -- the branch-limited member still gets the blocked states from validate (the RPC does not read through RLS)
  perform tests.set_claims(v_lim);
  v_res := tests.ob_validate(v_c, tests.obb_rows(2));
  return next is(v_res -> 'already_applied', 'true'::jsonb, 'validate still tells a branch-limited member that an import exists');
end $$;
