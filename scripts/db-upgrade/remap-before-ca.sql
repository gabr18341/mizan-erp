-- CI job db-upgrade: the state a company can be in BEFORE migration 20261218000002 (T003 Task CA): it re-mapped ar, ap and (for its
-- main branch) inventory to custom accounts through the account_mapping_set that exists at that point (no control flag yet).
-- Applied between 20261218000001 and 20261218000002, as the owner of the wholesale company (request b2). The backfill of the
-- migration must flag exactly these three accounts (ruling R12); scripts/db-upgrade/assert.sql checks it.
\set ON_ERROR_STOP 1
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', false);
do $$
declare
  v_c uuid := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b2');
  v_main uuid := (select branch_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b2');
  v_ar uuid; v_ap uuid; v_inv uuid;
begin
  v_ar := (public.account_upsert(v_c, jsonb_build_object('code', '1139', 'name_ar', 'عملاء مخصص', 'type', 'asset',
             'parent_id', (select id from public.accounts where company_id = v_c and code = '113'))) ->> 'id')::uuid;
  v_ap := (public.account_upsert(v_c, jsonb_build_object('code', '2113', 'name_ar', 'موردون مخصص', 'type', 'liability',
             'parent_id', (select id from public.accounts where company_id = v_c and code = '211'))) ->> 'id')::uuid;
  v_inv := (public.account_upsert(v_c, jsonb_build_object('code', '1143', 'name_ar', 'مخزن مخصص', 'type', 'asset',
             'parent_id', (select id from public.accounts where company_id = v_c and code = '114'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'ar', v_ar);
  perform public.account_mapping_set(v_c, 'ap', v_ap);
  perform public.account_mapping_set(v_c, 'inventory', v_inv, v_main);
end $$;
select set_config('request.jwt.claims', '', false);
