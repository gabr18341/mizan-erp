-- CI job db-upgrade: the state a company can be in BEFORE migration 20261218000005 (T003 Task CC): it re-mapped cost keys to custom
-- accounts through the account_mapping_set that exists at that point (no cost flag yet). Applied between 20261218000004 and
-- 20261218000005, as the owner of the seeded companies. The backfill of the migration must flag exactly these accounts besides the
-- template rows of the five cost keys; scripts/db-upgrade/assert.sql checks it.
--   wholesale company (request b2):    goods_in_transit -> 1144 (company level)
--   supermarket company (request b3):  cogs -> 5119 (company level), inventory_adjust -> 5118 (MAIN branch level)
\set ON_ERROR_STOP 1
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', false);
do $$
declare
  v_w uuid := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b2');
  v_s uuid := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b3');
  v_sb uuid := (select branch_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b3');
  v_git uuid; v_cogs uuid; v_adj uuid;
begin
  v_git := (public.account_upsert(v_w, jsonb_build_object('code', '1144', 'name_ar', 'بضاعة في الطريق مخصص', 'type', 'asset',
             'parent_id', (select id from public.accounts where company_id = v_w and code = '114'))) ->> 'id')::uuid;
  v_cogs := (public.account_upsert(v_s, jsonb_build_object('code', '5119', 'name_ar', 'تكلفة مخصص', 'type', 'expense',
              'parent_id', (select id from public.accounts where company_id = v_s and code = '511'))) ->> 'id')::uuid;
  v_adj := (public.account_upsert(v_s, jsonb_build_object('code', '5118', 'name_ar', 'تسوية مخصص', 'type', 'expense',
             'parent_id', (select id from public.accounts where company_id = v_s and code = '511'))) ->> 'id')::uuid;
  perform public.account_mapping_set(v_w, 'goods_in_transit', v_git);
  perform public.account_mapping_set(v_s, 'cogs', v_cogs);
  perform public.account_mapping_set(v_s, 'inventory_adjust', v_adj, v_sb);
end $$;
select set_config('request.jwt.claims', '', false);
