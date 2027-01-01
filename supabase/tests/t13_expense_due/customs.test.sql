-- T013 PR 4b: the customs account.  exc_01 a new company, then the migration's own block over companies of before, twice
create or replace function tests.test_exc_01_customs()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exc01@x.test'); c uuid := tests.tr_k(r, 'company'); g uuid; n int; m int; f text;
begin
  return next is((select string_agg(code, ',') from public.accounts where company_id = c and import_customs), '5121', 'a new company: its customs account and no other');
  return next is((select string_agg(activity_type || ' ' || code, ',' order by activity_type) from private.coa_templates where import_customs), 'supermarket 5121,wholesale 5121', 'the two charts');
  -- a company of before, whose group stands elsewhere; and one whose customs account was given another code
  update public.accounts set import_customs = false, code = '514' || right(code, 1) where company_id = c and code ~ '^512.$'; update public.accounts set code = '514' where company_id = c and code = '512';
  select count(*) into n from audit.log; create temp table exc_before on commit drop as select id, to_jsonb(a) - 'import_customs' as j from public.accounts a;
  for m in 1 .. 2 loop
    alter table public.accounts disable trigger audit_accounts;
-- ==== BEGIN BACKFILL T13-CUSTOMS ====
update public.accounts a
   set import_customs = true
  from public.accounts g
 where g.company_id = a.company_id and g.id = a.parent_id and g.code ~ '^51[2-9]$' and g.name_ar = 'مصاريف الاستيراد'
   and a.code = g.code || '1' and a.import_basis is not null and not a.import_customs;
-- ==== END BACKFILL T13-CUSTOMS ====
    get diagnostics n = row_count; f := concat_ws(' ', f, n);
    alter table public.accounts enable trigger audit_accounts;
  end loop;
  return next is((f, (select string_agg(code, ',') from public.accounts where company_id = c and import_customs)), ('1 0'::text, '5141'::text), 'the block marks one account, and a second run none');
  return next is((select count(*)::int from public.accounts a join exc_before b on b.id = a.id where to_jsonb(a) - 'import_customs' <> b.j), 0, 'nothing else of any account moves');
  return next ok((select tgenabled = 'O' from pg_trigger where tgname = 'audit_accounts'), 'the log is on again');
  return next is(tests.lat_errs(tests.exp_err(r, tests.exp_pl(r, '5141', 1000, tests.exp_to(r, tests.tr_k(r, 's1')), '{"tax_amount": 170}'))), 'VALIDATION_FAILED tax_amount/not_for_customs', 'no service tax on it');
end $$;
