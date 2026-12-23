-- T009 PR A, 1: categories of customers and suppliers (تصنيفات العملاء والموردين), a list the merchant manages.
--
-- Decisions
--   A. ONE table public.party_categories for both kinds ('customer' | 'supplier'), per company: name_ar (unique per kind, whatever the case and the
--      spaces at its ends), name_en, is_active. A category is never deleted: a stopped one stays on whom it was given to, and cannot be given anew.
--   B. Who reads: a customer category is read by every member (as customers' rows are), a supplier category by who reads the suppliers.
--      Who writes: who manages the parties of the kind, sales.customers.manage or purchases.suppliers.manage, through party_category_upsert.
--   C. The first values: customers جملة / تجزئة / حكومي, suppliers بضائع / خدمات / نقل وشحن. A company that has any category of a kind is never seeded
--      for it again, so its own edits stand; the trigger seeds a new company, the marked block every company there is (run twice: no change).
-- New: party_categories, private.seed_party_categories(uuid), private.tg_seed_party_categories(), public.party_category_upsert(uuid, jsonb)
--      (scripts/rpc-signatures.json). No new permission, no new error code.
set local lock_timeout = '5s';

create table public.party_categories (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  kind       text not null check (kind in ('customer', 'supplier')),
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 80 and name_ar !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'),
  name_en    text check (name_en is null or (btrim(name_en) <> '' and char_length(name_en) <= 80 and name_en !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id)
);
create unique index party_categories_name_uq on public.party_categories (company_id, kind, lower(btrim(name_ar)));

alter table public.party_categories enable row level security;
alter table public.party_categories force row level security;
revoke all on public.party_categories from public, anon, authenticated;
grant select on public.party_categories to authenticated;
create trigger audit_party_categories after insert or update or delete on public.party_categories
  for each row execute function private.audit_trigger();
-- B: the suppliers' five rights are those of suppliers_select
create policy party_categories_select on public.party_categories for select to authenticated
  using ((kind = 'customer' and (select private.is_member(company_id)))
         or (kind = 'supplier'
             and ((select private.has_permission(company_id, 'purchases.suppliers.manage'))
                  or (select private.has_permission(company_id, 'purchases.invoice.post'))
                  or (select private.has_permission(company_id, 'purchases.order.create'))
                  or (select private.has_permission(company_id, 'purchases.payment.post'))
                  or (select private.has_permission(company_id, 'purchases.return.post')))));
-- a two-step account reads it from a two-step session only (20270121000008; every table with RLS has it)
create policy mfa_aal2 on public.party_categories as restrictive for select to authenticated using ((select private.mfa_satisfied()));

-- ================================================================ the first values (C)
create or replace function private.seed_party_categories(p_company uuid)
returns void
language sql security definer set search_path = ''
as $$
  insert into public.party_categories (company_id, kind, name_ar, name_en)
  select c.id, s.kind, s.name_ar, s.name_en
    from public.companies c
   cross join (values ('customer', 'جملة', 'Wholesale'), ('customer', 'تجزئة', 'Retail'), ('customer', 'حكومي', 'Government'),
                      ('supplier', 'بضائع', 'Goods'), ('supplier', 'خدمات', 'Services'), ('supplier', 'نقل وشحن', 'Transport and shipping')) s(kind, name_ar, name_en)
   where c.id = p_company
     and not exists (select 1 from public.party_categories p where p.company_id = c.id and p.kind = s.kind);
$$;
revoke all on function private.seed_party_categories(uuid) from public, anon, authenticated;

create or replace function private.tg_seed_party_categories()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  perform private.seed_party_categories(new.id);
  return null;
end $$;
revoke all on function private.tg_seed_party_categories() from public, anon, authenticated;
create trigger companies_seed_party_categories after insert on public.companies
  for each row execute function private.tg_seed_party_categories();

-- ==== BEGIN BACKFILL T9A-CAT ====
do $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.id loop
    perform private.seed_party_categories(r.id);
  end loop;
end $$;
-- ==== END BACKFILL T9A-CAT ====

-- ================================================================ party_category_upsert
-- p_category = {id?, kind, name_ar, name_en?, is_active?, request_id?}. Creates (kind and name_ar required) or, with id, changes a category (an absent
-- key keeps its value, name_en null clears it, the kind never changes; is_active false stops it). Result {id, kind, name_ar, name_en, is_active,
-- created}. Errors: NOT_FOUND, DUPLICATE {field:'name_ar'}, VALIDATION_FAILED {errors:[{field, code}]}: category invalid, an unknown key unknown,
-- id invalid, kind required | invalid | immutable, name_ar required | invalid, name_en invalid, is_active invalid.
create or replace function public.party_category_upsert(p_company_id uuid, p_category jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  c_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';
  v_errors jsonb := '[]'::jsonb;
  v_rq jsonb;
  v_cur public.party_categories%rowtype;
  v_kind text;
  v_perm text;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_new boolean;
  v_k text;
begin
  perform private.authorize(p_company_id, null);   -- a member, his second factor, a company that may write; the right follows with the kind
  if p_category is null or jsonb_typeof(p_category) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'category', 'code', 'invalid')))::text;
  end if;

  -- the kind: the stored one of an existing category, else the one sent. Nothing is said of a category before its right is asked: with an id that is
  -- not there, the caller must hold one of the two rights to learn it
  if coalesce(jsonb_typeof(p_category -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_category -> 'id') = 'string' and (p_category ->> 'id') ~ c_uuid then
      select * into v_cur from public.party_categories c where c.company_id = p_company_id and c.id = (p_category ->> 'id')::uuid for no key update;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  v_kind := coalesce(v_cur.kind, case when p_category ->> 'kind' in ('customer', 'supplier') then p_category ->> 'kind' end);
  v_perm := case v_kind when 'supplier' then 'purchases.suppliers.manage' when 'customer' then 'sales.customers.manage'
                        else case when private.has_permission(p_company_id, 'purchases.suppliers.manage') then 'purchases.suppliers.manage'
                                  else 'sales.customers.manage' end end;
  perform private.authorize(p_company_id, v_perm);
  v_rq := private.create_claim(p_company_id, 'party_category_upsert', p_category, v_perm);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_category := p_category - 'request_id';

  for v_k in select k from jsonb_object_keys(p_category) k order by k collate "C" loop
    if v_k not in ('id', 'kind', 'name_ar', 'name_en', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_cur.id is null and jsonb_array_length(v_errors) = 0 and coalesce(jsonb_typeof(p_category -> 'id'), 'null') <> 'null' then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if coalesce(jsonb_typeof(p_category -> 'kind'), 'null') = 'null' then
    if v_cur.id is null then v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'required'); end if;
  elsif jsonb_typeof(p_category -> 'kind') <> 'string' or (p_category ->> 'kind') not in ('customer', 'supplier') then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
  elsif v_cur.id is not null and (p_category ->> 'kind') <> v_cur.kind then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'immutable');
  end if;

  v_new := v_cur.id is null;
  v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := coalesce(v_cur.is_active, true);
  if v_new or p_category ? 'name_ar' then
    v_name_ar := case when jsonb_typeof(p_category -> 'name_ar') = 'string' then nullif(private.trim_ws(p_category ->> 'name_ar'), '') end;
    if v_name_ar is null then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', case when coalesce(jsonb_typeof(p_category -> 'name_ar'), 'null') in ('null', 'string') then 'required' else 'invalid' end);
    elsif char_length(v_name_ar) > 80 or v_name_ar ~ c_ctl then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'name_en' then
    v_name_en := case when jsonb_typeof(p_category -> 'name_en') = 'string' then nullif(private.trim_ws(p_category ->> 'name_en'), '') end;
    if jsonb_typeof(p_category -> 'name_en') not in ('string', 'null') or char_length(v_name_en) > 80 or v_name_en ~ c_ctl then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'is_active' then
    if jsonb_typeof(p_category -> 'is_active') = 'boolean' then
      v_active := (p_category ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_new then
      insert into public.party_categories (company_id, kind, name_ar, name_en, is_active, created_by, updated_by)
      values (p_company_id, v_kind, v_name_ar, v_name_en, v_active, auth.uid(), auth.uid())
      returning id into v_cur.id;
    elsif (v_name_ar, v_name_en, v_active) is distinct from (v_cur.name_ar, v_cur.name_en, v_cur.is_active) then
      update public.party_categories c
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where c.company_id = p_company_id and c.id = v_cur.id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;
  return private.create_keep(v_rq, jsonb_build_object('id', v_cur.id, 'kind', v_kind, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active,
                                                      'created', v_new));
end $$;
revoke execute on function public.party_category_upsert(uuid, jsonb) from public, anon;
grant execute on function public.party_category_upsert(uuid, jsonb) to authenticated;
