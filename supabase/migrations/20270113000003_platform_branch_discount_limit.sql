-- N5 item 3: the branch discount limit gets a writer. branches.settings.max_discount_pct is read by the sales and POS posting (20270112000002 and
-- 20270112000006: `(b.settings ->> 'max_discount_pct')` matching ^[0-9]{1,3}(\.[0-9]{1,4})?$ and <= 100, else 0) and by the till
-- (src/pos/client-service.ts maxDiscountPct, from the bootstrap/delta `branch.settings`), but branch_upsert ignored settings, so the limit was always 0.
-- branch_upsert (latest body 20261215000005; same signature, grants, permission settings.manage, security definer, search_path) now accepts
-- `max_discount_pct` in p_branch: a JSON number 0..100 with at most 2 decimals, stored as that number in branches.settings.max_discount_pct; JSON null
-- removes the key (limit 0); absent = unchanged; stored with trim_scale so 5.00 is 5 (the readers match ^[0-9]{1,3}(\.[0-9]{1,4})?$); anything else = VALIDATION_FAILED {field:'max_discount_pct', code:'invalid'}. Other keys of
-- branches.settings are kept. The change reaches devices through pos_bootstrap / pos_delta, which send branch.settings in full (unchanged).
-- Changes marked "N5". Audited by the branches row trigger as every branch edit.
set local lock_timeout = '5s';

-- ================================================================ branch_upsert (latest earlier body: 20261215000005)
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
  v_phone text;
  v_active boolean;
  v_max int;
  v_disc numeric;              -- N5: settings.max_discount_pct
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;

  if p_branch ? 'id' then
    begin
      if jsonb_typeof(p_branch -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_branch ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.branches b where b.id = v_id and b.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- code
  if p_branch ? 'code' or v_id is null then
    if jsonb_typeof(p_branch -> 'code') = 'string'
       and (p_branch ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_branch ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  -- name_ar
  if p_branch ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_branch -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_branch ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- optional text fields (json null clears)
  if p_branch ? 'name_en' then
    if jsonb_typeof(p_branch -> 'name_en') = 'string' and char_length(p_branch ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_branch ->> 'name_en'), '');
    elsif jsonb_typeof(p_branch -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'address' then
    if jsonb_typeof(p_branch -> 'address') = 'string' and char_length(p_branch ->> 'address') <= 300 then
      v_address := nullif(btrim(p_branch ->> 'address'), '');
    elsif jsonb_typeof(p_branch -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'phone' then
    if jsonb_typeof(p_branch -> 'phone') = 'string' and char_length(p_branch ->> 'phone') <= 40 then
      v_phone := nullif(btrim(p_branch ->> 'phone'), '');
    elsif jsonb_typeof(p_branch -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'is_active' then
    if jsonb_typeof(p_branch -> 'is_active') = 'boolean' then
      v_active := (p_branch ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- N5: the branch discount limit (percent, 0..100, at most 2 decimals; json null removes it = 0, every discount needs approval)
  if p_branch ? 'max_discount_pct' and jsonb_typeof(p_branch -> 'max_discount_pct') <> 'null' then
    if jsonb_typeof(p_branch -> 'max_discount_pct') = 'number'
       and (p_branch ->> 'max_discount_pct')::numeric between 0 and 100
       and (p_branch ->> 'max_discount_pct')::numeric = round((p_branch ->> 'max_discount_pct')::numeric, 2) then
      v_disc := trim_scale((p_branch ->> 'max_discount_pct')::numeric);   -- review m-3: 5.0000000 is stored as 5 (the readers' pattern)
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_discount_pct', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise branch creation/activation per company so the limit cannot be raced.
  -- FOR NO KEY UPDATE (final review I7): create_cash_account below takes the per-company accounts advisory lock, while
  -- account_upsert holds that lock and then needs FOR KEY SHARE on this companies row (the accounts -> companies FK).
  -- FOR UPDATE would conflict with KEY SHARE and the two orders would deadlock; NO KEY UPDATE still serialises
  -- branch_upsert calls among themselves but lets the FK checks of account_upsert / create_cash_account through.
  select c.max_branches into v_max from public.companies c where c.id = p_company_id for no key update;

  if v_code is not null
     and exists (select 1 from public.branches b
                  where b.company_id = p_company_id and b.code = v_code and b.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if v_id is null then
    -- the branch's default sales warehouse reuses the code, and warehouse codes are company-unique
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.code = v_code) then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'code')::text;
    end if;
    if coalesce(v_active, true)
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;

    v_id := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar, name_en, address, phone, is_active, settings, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address, v_phone, coalesce(v_active, true),
            case when v_disc is not null then jsonb_build_object('max_discount_pct', v_disc) else '{}'::jsonb end, auth.uid());   -- N5
    insert into public.warehouses (company_id, branch_id, code, name_ar, name_en, kind, is_default_sales, created_by)
    values (p_company_id, v_id, v_code, v_name_ar, v_name_en, 'normal', true, auth.uid());

    -- T002 Task 5: a cash box per branch (a leaf under 111 with its own branch-level 'cash' mapping). Every company has
    -- a chart (onboarding, or the backfill 20261215000008 for older companies); a company without group 111 is a
    -- broken setup and the branch is refused (create_cash_account: VALIDATION_FAILED {field: chart, code: missing_group}).
    perform private.create_cash_account(p_company_id, v_id, 'cash', 'SDG', left('خزينة ' || v_name_ar, 120),
                                        left('Cash Box – ' || coalesce(v_name_en, v_name_ar), 120), true);
    -- end T002 Task 5
  else
    if v_active is true and not v_cur.is_active
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           -- N5: only the key named; every other branch setting is kept
           settings = case when not (p_branch ? 'max_discount_pct') then b.settings
                           when v_disc is null then b.settings - 'max_discount_pct'
                           else b.settings || jsonb_build_object('max_discount_pct', v_disc) end,
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;
revoke execute on function public.branch_upsert(uuid, jsonb) from public, anon;
grant execute on function public.branch_upsert(uuid, jsonb) to authenticated;
