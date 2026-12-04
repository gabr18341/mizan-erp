-- T003 Task CA (owner decision 2026-12-01): control accounts. 1141 (inventory), 1131 (customers / ar), 2111 (suppliers / ap)
-- and 1133 (wholesale customers, wholesale activity only) take no manual journal line and no direct opening balance: they are
-- fed by stock documents and by the customers / suppliers screens (documents and vouchers that carry a party). The SERVER
-- enforces it; the flag is accounts.is_control, copied from the chart template, never editable through account_upsert.
-- Redefinitions are the latest bodies (source file named at each) with the changes marked "CA"; signatures, security definer,
-- search_path, grants, authorization order, locks, rate-limit hooks and audit calls are unchanged. The engine
-- (private.post_journal) is NOT touched: entries it posts from documents / vouchers with a party / later stock documents are
-- not affected. Redefined: account_upsert, account_deactivate, account_mapping_set (the rule follows the role: ar / ap / inventory
-- go to control accounts, other keys never do), tax_upsert (no control tax account), journal_save_draft, journal_post, voucher_save_draft,
-- voucher_post, private.opening_rows (the row validator shared by opening_balances_validate and opening_balances_apply, so
-- both RPCs and both forms report / refuse a control account without touching their bodies), onboarding_create_company.
set local lock_timeout = '5s';

-- ================================================================ the flag
alter table public.accounts add column is_control boolean not null default false;
alter table private.coa_templates add column is_control boolean not null default false;

-- Generated from docs/accounting/chart-of-accounts.csv (column is_control); scripts/__tests__/coa-template-drift.test.mjs keeps
-- the two identical. 1133 exists only in the wholesale template.
update private.coa_templates set is_control = true where code in ('1131', '1141', '2111', '1133');

-- ================================================================ backfill of existing companies
-- Template rows only, never a company edit: the system accounts inventory / ar / ap (unique per company, so the key identifies
-- the template row), and 1133 of a wholesale company when it is the template row (same code, a leaf, under the account that
-- carries the template's parent code). Idempotent: only rows still false are updated, so a second run changes nothing and
-- writes no audit row (CI job db-upgrade runs exactly this statement again between the BEGIN / END markers). Runs without a
-- request: auth.uid() is null here, which private.audit_trigger records as null. updated_at is left as it was.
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

-- R12 guard: after the flags are set, no control account may ALSO serve another role (another key's mapping, or a tax account),
-- no control account may serve two party keys, and an ar / ap / inventory target must be what account_mapping_set would accept
-- (type and side of the key, not a cash box, no other system key). A conflict aborts the whole migration and names every
-- conflicting company, account and key(s); nothing is applied. Clean data changes nothing and writes nothing.
-- This guard relies on the file running as ONE transaction (supabase db push, apply_migration): the flags above must roll back with it.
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

-- ================================================================ account_upsert
create or replace function public.account_upsert(p_company_id uuid, p_account jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.accounts%rowtype;
  v_par public.accounts%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_type text;
  v_group boolean;
  v_currency text;
  v_normal text;
  v_parent uuid;
  v_activity text;
  v_ecode text;
  v_eparent uuid;
  v_pcode text;
  v_in_use boolean := false;
  v_etype text;
  v_ptype text;
  v_tgroup boolean := false;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  if p_account is null or jsonb_typeof(p_account) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account', 'code', 'invalid')))::text;
  end if;

  if p_account ? 'id' then
    begin
      if jsonb_typeof(p_account -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_account ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;

  -- one writer at a time per company's tree: parent/cycle checks below cannot be raced
  perform pg_advisory_xact_lock(hashtextextended('accounts:' || p_company_id::text, 0));

  if v_id is not null then
    select * into v_cur from public.accounts a where a.id = v_id and a.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  if p_account ? 'code' or v_id is null then
    if jsonb_typeof(p_account -> 'code') = 'string' and (p_account ->> 'code') ~ '^[A-Za-z0-9._-]{1,20}$' then
      v_code := p_account ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_account -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_account ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_en' then
    if jsonb_typeof(p_account -> 'name_en') = 'string' and char_length(p_account ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_account ->> 'name_en'), '');
    elsif jsonb_typeof(p_account -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'type' or v_id is null then
    if jsonb_typeof(p_account -> 'type') = 'string'
       and (p_account ->> 'type') in ('asset', 'liability', 'equity', 'revenue', 'expense') then
      v_type := p_account ->> 'type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'is_group' then
    if jsonb_typeof(p_account -> 'is_group') = 'boolean' then
      v_group := (p_account ->> 'is_group')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'currency' then
    if jsonb_typeof(p_account -> 'currency') = 'string' and (p_account ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_account ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'normal_balance' then
    if jsonb_typeof(p_account -> 'normal_balance') = 'string' and (p_account ->> 'normal_balance') in ('debit', 'credit') then
      v_normal := p_account ->> 'normal_balance';
    else
      v_errors := v_errors || jsonb_build_object('field', 'normal_balance', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'parent_id' and jsonb_typeof(p_account -> 'parent_id') <> 'null' then
    begin
      if jsonb_typeof(p_account -> 'parent_id') <> 'string' then raise exception 'x'; end if;
      v_parent := (p_account ->> 'parent_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
    end;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- parent: same company, a group account, and (on update) not the account itself or one of its descendants
  if v_parent is not null then
    select * into v_par from public.accounts a where a.id = v_parent and a.company_id = p_company_id for share;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_found');
    elsif not v_par.is_group or v_par.is_control then   -- CA: a control account never gets children
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_group');
    elsif v_id is not null and exists (
            with recursive anc as (
              select a.id, a.parent_id from public.accounts a where a.id = v_parent and a.company_id = p_company_id
              union all
              select a.id, a.parent_id from public.accounts a join anc on a.id = anc.parent_id
               where a.company_id = p_company_id)
            select 1 from anc where anc.id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'cycle');
    end if;
  end if;

  select case when c.activity_type = 'wholesale' then 'wholesale' else 'supermarket' end into v_activity
    from public.companies c where c.id = p_company_id;

  -- reserved codes: a code that only another activity's template uses (e.g. 1133 / 4123 for a non-wholesale company)
  -- cannot be created or renamed into here, so a later switch of template never collides with a user account
  if v_code is not null and (v_id is null or v_code is distinct from v_cur.code) then
    if exists (select 1 from private.coa_templates t where t.code = v_code and t.activity_type <> v_activity)
       and not exists (select 1 from private.coa_templates t where t.code = v_code and t.activity_type = v_activity) then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'reserved');
    end if;
  end if;

  -- code = level: digits only, the parent's code plus exactly one digit (a root has one digit);
  -- checked whenever the code or the parent changes (a parent that failed above is not re-reported)
  if v_code is not null or p_account ? 'parent_id' then
    v_ecode := coalesce(v_code, v_cur.code);
    v_eparent := case when p_account ? 'parent_id' then v_parent else v_cur.parent_id end;
    if v_eparent is not null then
      select a.code into v_pcode from public.accounts a where a.id = v_eparent and a.company_id = p_company_id;
    end if;
    if v_ecode is not null and not (v_eparent is not null and v_pcode is null)
       and not (v_ecode ~ '^[0-9]+$'
                and ((v_pcode is null and char_length(v_ecode) = 1)
                     or (v_pcode is not null and char_length(v_ecode) = char_length(v_pcode) + 1
                         and left(v_ecode, char_length(v_pcode)) = v_pcode))) then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'level_mismatch');
    end if;
  end if;

  -- a group with children keeps its code and parent: children's codes extend it, so re-coding or moving it
  -- would silently break the code = level rule below it (no cascade)
  if v_id is not null
     and (v_code is distinct from v_cur.code and v_code is not null
          or (p_account ? 'parent_id' and v_parent is distinct from v_cur.parent_id))
     and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
    v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'has_children');
  end if;

  -- final review I2: the reports and the engine read the chart by code (roll-up by code prefix, cost of sales = '51',
  -- 1155 under '21', boxes under '111' / '112'), so its shape must hold:
  --  (a) a child has its parent's type (assets roll up into assets only)
  v_etype := coalesce(v_type, v_cur.type);
  v_eparent := case when p_account ? 'parent_id' then v_parent else v_cur.parent_id end;
  if v_eparent is not null and (v_type is not null or p_account ? 'parent_id') then
    select a.type into v_ptype from public.accounts a where a.company_id = p_company_id and a.id = v_eparent;
    if v_ptype is not null and v_etype is not null and v_etype <> v_ptype then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'parent_mismatch');
    end if;
  end if;
  if v_id is not null and v_type is not null and v_type <> v_cur.type
     and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'has_children');
  end if;
  --  (S2) revenue and expense accounts are SDG: the year close nets them in SDG only
  if coalesce(v_currency, v_cur.currency, 'SDG') = 'USD' and v_etype in ('revenue', 'expense') then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'not_allowed');
  end if;

  if v_id is not null then
    --  (b) a system account keeps its code and parent (its name stays editable);
    --  (c) so does every group of the company's template (1, 11, 111, 112, 115, 2, 21, 5, 51, ...), even emptied, and
    --      it keeps its type and stays a group
    v_tgroup := v_cur.is_group and exists (select 1 from private.coa_templates t
                                            where t.activity_type = v_activity and t.code = v_cur.code and t.is_group);
    if v_cur.system_key is not null or v_cur.is_control or v_tgroup then   -- CA
      if (v_code is not null and v_code <> v_cur.code)
         or (p_account ? 'parent_id' and v_parent is distinct from v_cur.parent_id) then
        v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'system');
      end if;
    end if;
    if v_tgroup then
      if v_type is not null and v_type <> v_cur.type then
        v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'system');
      end if;
      if v_group is false then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'system');
      end if;
    end if;
    -- system accounts keep their nature: the engine posts to them with a fixed meaning (CA: so do control accounts)
    if v_cur.system_key is not null or v_cur.is_control then
      if v_type is not null and v_type <> v_cur.type then
        v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
      end if;
      if v_group is not null and v_group <> v_cur.is_group then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'immutable');
      end if;
      if v_currency is not null and v_currency <> v_cur.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'immutable');
      end if;
      if v_normal is not null and v_normal <> v_cur.normal_balance then
        v_errors := v_errors || jsonb_build_object('field', 'normal_balance', 'code', 'immutable');
      end if;
    end if;
    if v_group is false and v_cur.is_group
       and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'has_children');
    end if;
    -- leaf -> group: a mapped account, or one with entries, would let postings land on a group
    if v_group is true and not v_cur.is_group then
      if exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = v_id) then
        v_in_use := true;
      elsif exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = v_id) then
        v_in_use := true;
      end if;
      if v_in_use then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'in_use');
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_id is null then
      v_id := gen_random_uuid();
      -- absent normal_balance: the parent's, else the natural side of the type
      insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, currency,
                                   normal_balance, created_by)
      values (v_id, p_company_id, v_parent, v_code, v_name_ar, v_name_en, v_type,
              coalesce(v_group, false), coalesce(v_currency, 'SDG'),
              coalesce(v_normal, v_par.normal_balance,
                       case when v_type in ('asset', 'expense') then 'debit' else 'credit' end),
              auth.uid());
    else
      update public.accounts a
         set code = coalesce(v_code, a.code),
             name_ar = coalesce(v_name_ar, a.name_ar),
             name_en = case when p_account ? 'name_en' then v_name_en else a.name_en end,
             type = coalesce(v_type, a.type),
             is_group = coalesce(v_group, a.is_group),
             currency = coalesce(v_currency, a.currency),
             normal_balance = coalesce(v_normal, a.normal_balance),
             parent_id = case when p_account ? 'parent_id' then v_parent else a.parent_id end,
             updated_at = now(), updated_by = auth.uid()
       where a.id = v_id and a.company_id = p_company_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ account_deactivate
create or replace function public.account_deactivate(p_company_id uuid, p_account_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cur public.accounts%rowtype;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  select * into v_cur from public.accounts a where a.id = p_account_id and a.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if not v_cur.is_active then
    return jsonb_build_object('id', p_account_id, 'is_active', false);
  end if;

  -- system accounts, and the groups of the company's template the reports and the engine find by code (final review I2)
  if v_cur.system_key is not null or v_cur.is_control   -- CA: 1133 has no system key
     or (v_cur.is_group
         and exists (select 1 from private.coa_templates t join public.companies c on c.id = p_company_id
                      where t.activity_type = case when c.activity_type = 'wholesale' then 'wholesale' else 'supermarket' end
                        and t.code = v_cur.code and t.is_group)) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'system')::text;
  end if;
  if exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = p_account_id) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_entries')::text;
  end if;
  if exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = p_account_id) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'mapped')::text;
  end if;
  if exists (select 1 from public.accounts c
              where c.company_id = p_company_id and c.parent_id = p_account_id and c.is_active) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_children')::text;
  end if;

  update public.accounts a set is_active = false, updated_at = now(), updated_by = auth.uid()
   where a.id = p_account_id and a.company_id = p_company_id;
  return jsonb_build_object('id', p_account_id, 'is_active', false);
end $$;

-- ================================================================ account_mapping_set
create or replace function public.account_mapping_set(
  p_company_id uuid, p_key text, p_account_id uuid, p_branch_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_acc public.accounts%rowtype;
  v_id uuid;
  v_party boolean;   -- CA
  v_w boolean;       -- CA: the wholesale template row 1133
  v_member uuid;     -- O7
begin
  v_member := private.authorize(p_company_id, 'accounting.accounts.manage', p_branch_id);

  -- the valid keys are the system keys, which every company has
  if p_key is null
     or not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.system_key = p_key) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'key', 'code', 'invalid')))::text;
  end if;

  -- O7 (owner decision, final fix wave): re-mapping a party / stock key (ar, ap, inventory) moves where every customer, supplier and
  -- stock balance is kept: the owner only, at company and at branch level. Every other key keeps accounting.accounts.manage.
  if p_key in ('ar', 'ap', 'inventory')
     and not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  -- CA: row lock (was share): the history check below and the flag must not race a concurrent account_deactivate
  -- (row lock: it either finishes first or sees this mapping) or another mapping of the same account
  select * into v_acc from public.accounts a where a.id = p_account_id and a.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_acc.is_group or not v_acc.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', case when v_acc.is_group then 'group' else 'inactive' end)))::text;
  end if;
  -- Task 7b: the inter-branch account is the engine's own: key interbranch stays on it and it serves no other key
  if (p_key = 'interbranch') <> (v_acc.system_key is not distinct from 'interbranch') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;

  -- CA (owner decision 2026-12-01, rulings R11 / R12): the control rule follows the ROLE. The keys that carry a party (ar, ap)
  -- or stock (inventory) go to a control account: an existing one, or a plain leaf with no history at all, which becomes one
  -- here; every other key stays off control accounts. The previously mapped account keeps its flag.
  v_party := p_key in ('ar', 'ap', 'inventory');
  -- the wholesale template row 1133, identified exactly as the backfill does
  v_w := not v_acc.is_group and exists (select 1
                          from public.companies c
                          join private.coa_templates t on t.activity_type = 'wholesale' and t.code = v_acc.code and t.is_control
                          join public.accounts p on p.company_id = v_acc.company_id and p.id = v_acc.parent_id and p.code = t.parent_code
                         where c.id = v_acc.company_id and c.activity_type = 'wholesale');
  if not v_party and v_acc.is_control then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'control_account')))::text;
  end if;
  if v_party then
    if
       -- the side of the template rows: ar / inventory asset debit, ap liability credit
       v_acc.type is distinct from (case when p_key = 'ap' then 'liability' else 'asset' end)
       or v_acc.normal_balance is distinct from (case when p_key = 'ap' then 'credit' else 'debit' end)
       -- one control account serves one role: no other key (company or any branch level) already points at it
       or exists (select 1 from public.account_mappings m
                   where m.company_id = p_company_id and m.account_id = p_account_id and m.key <> p_key)
       -- R13: an account that is ALREADY control is accepted only for its own role: its system key, a mapping of this very key
       -- (company or any branch), 1133 for ar, or an account that is still empty (no system key, no mapping, no lines)
       or (v_acc.is_control and not (
         v_acc.system_key is not distinct from p_key
         or exists (select 1 from public.account_mappings m
                     where m.company_id = p_company_id and m.account_id = p_account_id and m.key = p_key)
         or (v_w and p_key = 'ar')
         or (not v_w and v_acc.system_key is null
             and not exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = p_account_id)
             and not exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = p_account_id)
             and not exists (select 1 from public.journal_entries e, jsonb_array_elements(coalesce(e.draft_lines, '[]'::jsonb)) dl
                              where e.company_id = p_company_id and jsonb_typeof(dl) = 'object' and jsonb_typeof(dl -> 'account_id') = 'string'
                                and replace(replace(replace(lower(dl ->> 'account_id'), '-', ''), '{', ''), '}', '')
                                    = replace(p_account_id::text, '-', ''))
             and not exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.status = 'draft' and v.counter_account_id = p_account_id))))
       or (not v_acc.is_control and (
         -- a tax account
         exists (select 1 from public.taxes t where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out))
         -- history: any journal line (posted or reversed), any DRAFT line (kept in journal_entries.draft_lines, whose account_id
         -- is compared in its hyphen-less lower-case form: uuid input also accepts braces and no hyphens), a draft voucher's
         -- counter account, a cash / bank box, or an account that already has another role (a system key). Every opening row is a
         -- journal line of an opening entry, so opening_import_batches adds nothing.
         or exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = p_account_id)
         or exists (select 1 from public.journal_entries e, jsonb_array_elements(coalesce(e.draft_lines, '[]'::jsonb)) dl
                     where e.company_id = p_company_id and jsonb_typeof(dl) = 'object' and jsonb_typeof(dl -> 'account_id') = 'string'
                       and replace(replace(replace(lower(dl ->> 'account_id'), '-', ''), '{', ''), '}', '')
                           = replace(p_account_id::text, '-', ''))
         or exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.status = 'draft' and v.counter_account_id = p_account_id)
         or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = p_account_id)
         or v_acc.system_key is not null)) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'account_id', 'code', 'control_account_required')))::text;
    end if;
    if not v_acc.is_control then
      update public.accounts a set is_control = true, updated_at = now(), updated_by = auth.uid()
       where a.id = p_account_id and a.company_id = p_company_id;
      perform private.audit_event(p_company_id, 'control_flag_set', 'accounts', p_account_id, v_acc.code,
        jsonb_build_object('key', p_key, 'account_id', p_account_id, 'branch_id', p_branch_id));
    end if;
  end if;

  if p_branch_id is null then
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    values (p_company_id, null, p_key, p_account_id, auth.uid())
    on conflict (company_id, key) where branch_id is null
    do update set account_id = excluded.account_id, updated_at = now(), updated_by = auth.uid()
    returning id into v_id;
  else
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    values (p_company_id, p_branch_id, p_key, p_account_id, auth.uid())
    on conflict (company_id, branch_id, key) where branch_id is not null
    do update set account_id = excluded.account_id, updated_at = now(), updated_by = auth.uid()
    returning id into v_id;
  end if;

  return jsonb_build_object('id', v_id, 'key', p_key, 'branch_id', p_branch_id, 'account_id', p_account_id);
end $$;

-- ================================================================ tax_upsert
create or replace function public.tax_upsert(p_company_id uuid, p_tax jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.taxes%rowtype;
  v_name text;
  v_rate numeric;
  v_incl boolean;
  v_active boolean;
  v_out uuid;
  v_in uuid;
  v_key text;
  v_type text;
  v_found boolean;
  v_box boolean;
  v_acc public.accounts%rowtype;
begin
  perform private.authorize(p_company_id, 'accounting.settings.manage');

  if p_tax is null or jsonb_typeof(p_tax) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'tax', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_tax -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_tax -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_tax ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.taxes t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- name_ar
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'name_ar'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'name_ar') = 'string' then
      v_name := btrim(p_tax ->> 'name_ar');
    end if;
    if v_name is null or v_name = '' or char_length(v_name) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- rate: a JSON number, 0 <= rate <= 100, numeric(7,4)
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'rate'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'rate') = 'number' then
      v_rate := (p_tax ->> 'rate')::numeric;
    end if;
    if v_rate is null or v_rate < 0 or v_rate > 100 or v_rate <> round(v_rate, 4) then
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  -- flags
  if coalesce(jsonb_typeof(p_tax -> 'is_inclusive'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_inclusive') = 'boolean' then
      v_incl := (p_tax ->> 'is_inclusive')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_inclusive', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_tax -> 'is_active'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_active') = 'boolean' then
      v_active := (p_tax ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- accounts: an active leaf account of this company
  foreach v_key in array array['account_out', 'account_in'] loop
    if coalesce(jsonb_typeof(p_tax -> v_key), 'null') = 'null' then
      continue;
    end if;
    begin
      if jsonb_typeof(p_tax -> v_key) <> 'string' then raise exception 'x'; end if;
      select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = (p_tax ->> v_key)::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      continue;
    end;
    v_found := found;
    v_type := 'asset';
    if v_key = 'account_out' then
      v_type := 'liability';
    end if;
    v_box := v_found and exists (select 1 from public.cash_accounts c
                                  where c.company_id = p_company_id and c.account_id = v_acc.id);
    if not v_found then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_found');
    elsif v_acc.is_group then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'group');
    elsif not v_acc.is_active then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'inactive');
    elsif v_acc.currency <> 'SDG' or v_acc.type <> v_type or v_box or v_acc.is_control   -- CA
          or (v_acc.system_key is not null
              and v_acc.system_key <> case when v_key = 'account_out' then 'tax_output' else 'tax_input' end) then
      -- final review I3: no control account (AR 1131, AP 2111, inter-branch 1155, ...): of the system accounts only the
      -- default tax account of the same direction may be named
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_allowed');
    elsif v_key = 'account_out' then
      v_out := v_acc.id;
    else
      v_in := v_acc.id;
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into public.taxes (company_id, name_ar, rate, is_inclusive, account_out, account_in, is_active, created_by, updated_by)
    values (p_company_id, v_name, v_rate, coalesce(v_incl, false), v_out, v_in, coalesce(v_active, true), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.taxes t
       set name_ar = coalesce(v_name, t.name_ar),
           rate = coalesce(v_rate, t.rate),
           is_inclusive = coalesce(v_incl, t.is_inclusive),
           account_out = case when p_tax ? 'account_out' then v_out else t.account_out end,
           account_in = case when p_tax ? 'account_in' then v_in else t.account_in end,
           is_active = coalesce(v_active, t.is_active),
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = v_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ journal_save_draft
create or replace function public.journal_save_draft(p_company_id uuid, p_entry jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_date date;
  v_desc text;
  v_lines jsonb := '[]'::jsonb;
  v_line jsonb;
  v_i int := 0;
  v_lb uuid;
  v_acc public.accounts%rowtype;
  v_branches uuid[] := '{}';
  v_cur public.journal_entries%rowtype;
  v_b uuid;
  v_req uuid;                        -- T002D
  v_replay boolean := false;         -- T002D
  v_soft int := 0;                   -- T002D: errors that only reflect today's state (account not found / group / inactive)
  v_cname text;                      -- T002D
  v_canon jsonb[] := '{}';           -- T002D: canonical lines, [1] = the payload, [2] = the stored entry
  v_arr jsonb;                       -- T002D
  v_n int;                           -- T002D
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  if p_entry is null or jsonb_typeof(p_entry) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'entry', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_entry ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002D: the request id (only for a new entry; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_entry -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_entry ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  begin
    if jsonb_typeof(p_entry -> 'branch_id') is distinct from 'string' then raise exception 'x'; end if;
    v_branch := (p_entry ->> 'branch_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
  end;
  begin
    if jsonb_typeof(p_entry -> 'entry_date') is distinct from 'string'
       or (p_entry ->> 'entry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'x';
    end if;
    v_date := (p_entry ->> 'entry_date')::date;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'entry_date', 'code', 'invalid');
  end;
  if coalesce(jsonb_typeof(p_entry -> 'description'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'description') = 'string' and char_length(btrim(p_entry ->> 'description')) <= 500 then
      v_desc := nullif(btrim(p_entry ->> 'description'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'description', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_entry -> 'lines'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'lines') <> 'array' or jsonb_array_length(p_entry -> 'lines') > 1000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    else
      v_lines := p_entry -> 'lines';
    end if;
  end if;

  for v_line in select e from jsonb_array_elements(v_lines) e loop
    v_i := v_i + 1;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'line', 'code', 'invalid', 'line', v_i);
      continue;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'branch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'branch_id') <> 'string' then raise exception 'x'; end if;
        v_lb := (v_line ->> 'branch_id')::uuid;
        v_branches := v_branches || v_lb;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'account_key'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'account_key') <> 'string' then
        v_errors := v_errors || jsonb_build_object('field', 'account_key', 'code', 'invalid', 'line', v_i);
      elsif v_line ->> 'account_key' in ('current_year_earnings', 'interbranch') then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
      -- CA: a key whose mapping (company-level or any branch's) is a control account (ar / ap / inventory by default)
      elsif exists (select 1 from public.account_mappings m
                      join public.accounts ca on ca.company_id = m.company_id and ca.id = m.account_id
                     where m.company_id = p_company_id and m.key = v_line ->> 'account_key' and ca.is_control) then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
        v_soft := v_soft + 1;
      end if;
    elsif coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company_id and a.id = (v_line ->> 'account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'not_found', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.system_key in ('current_year_earnings', 'interbranch') then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'group', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'inactive', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.is_control then
          -- CA: control accounts (1141 / 1131 / 2111 / 1133) take no manual line; today's state like the checks above,
          -- so a repeat of an earlier save of the same request is still answered by the replay
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
          v_soft := v_soft + 1;
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
  end loop;

  -- T002D: payload-shape errors refuse at once. Errors that only reflect today's state of an account do not refuse a repeat
  -- of an earlier save of the same request: it is looked up first, and they are raised only for a NEW entry.
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_id is null and v_req is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
    v_replay := found;
    if not v_replay and jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- an existing draft: the caller must also cover the branches it already has
  if v_id is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    v_branches := v_branches || v_cur.branch_id
      || array(select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
                where jsonb_typeof(e -> 'branch_id') = 'string');
  end if;
  for v_b in select distinct u from unnest(v_branches || v_branch) u loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;

  if v_id is null then
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id,
                                            description, draft_lines, created_by, client_request_id)
        values (v_id, p_company_id, v_branch, v_date, 'draft', 'manual', v_id, v_desc, v_lines, auth.uid(), v_req);
      exception when unique_violation then
        -- T002D: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'journal_entries_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002D: the caller must cover the stored entry's branches (its own, its draft lines', its posted lines'), as for an
      -- existing draft
      for v_b in
        select v_cur.branch_id
        union
        select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
         where jsonb_typeof(e -> 'branch_id') = 'string'
        union
        select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_cur.id
      loop
        perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
      end loop;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      -- the lines compared on what the books keep: account, branch (default the entry's), side, amount in the line
      -- currency, currency (default the account's) and party. A draft keeps its lines as sent; a posted entry keeps them as
      -- its first lines, followed only by the engine's rounding / inter-branch lines.
      v_n := jsonb_array_length(v_lines);
      foreach v_arr in array array[v_lines, coalesce(v_cur.draft_lines, '[]'::jsonb)] loop
        v_canon := v_canon || (
          select coalesce(jsonb_agg(jsonb_build_object(
                   'a', x.acc,
                   'b', coalesce(case when jsonb_typeof(x.l -> 'branch_id') = 'string' then (x.l ->> 'branch_id')::uuid::text end, v_branch::text),
                   's', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then 'd' else 'c' end,
                   'm', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then (x.l ->> 'debit')::numeric
                             when jsonb_typeof(x.l -> 'credit') = 'number' then (x.l ->> 'credit')::numeric else 0 end,
                   'c', coalesce(case when jsonb_typeof(x.l -> 'currency') = 'string' then x.l ->> 'currency' end,
                                 (select a.currency from public.accounts a where a.company_id = p_company_id and a.id::text = x.acc)),
                   'pt', x.l ->> 'party_type', 'pi', lower(x.l ->> 'party_id')) order by x.n), '[]'::jsonb)
            from (select t.l, t.n,
                         case when jsonb_typeof(t.l -> 'account_key') = 'string'
                              then private.mapped_account(p_company_id,
                                     coalesce(case when jsonb_typeof(t.l -> 'branch_id') = 'string' then (t.l ->> 'branch_id')::uuid end, v_branch),
                                     t.l ->> 'account_key')::text
                              else lower(t.l ->> 'account_id') end as acc
                    from jsonb_array_elements(v_arr) with ordinality t(l, n)) x);
      end loop;
      if v_cur.status <> 'draft' then
        v_canon[2] := (select coalesce(jsonb_agg(jsonb_build_object(
                          'a', l.account_id::text, 'b', l.branch_id::text, 's', case when l.debit > 0 then 'd' else 'c' end,
                          'm', l.amount_currency, 'c', l.currency, 'pt', l.party_type, 'pi', l.party_id::text) order by l.line_no), '[]'::jsonb)
                         from public.journal_lines l
                        where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no <= v_n);
      end if;
      if v_cur.status = 'reversed' or v_cur.entry_date is distinct from v_date or v_cur.branch_id is distinct from v_branch
         or v_canon[1] is distinct from v_canon[2]
         or (v_cur.status = 'posted' and exists (
               select 1 from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no > v_n
                  and l.counterparty_branch_id is null and a.system_key is distinct from 'rounding')) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.journal_entries e
       set branch_id = v_branch, entry_date = v_date, description = v_desc, draft_lines = v_lines,
           updated_at = now(), updated_by = auth.uid()
     where e.company_id = p_company_id and e.id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

-- ================================================================ journal_post
create or replace function public.journal_post(p_company_id uuid, p_entry_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_e public.journal_entries%rowtype;
  v_b uuid;
  v_warnings jsonb := '[]'::jsonb;
  v_cur text;
  v_age int;
  v_ctl jsonb;   -- CA
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- T002D: a repeat of an earlier post (lost answer): same authorization (the entry's branch and its lines'), no write
  if v_e.status = 'posted' and v_e.client_request_id is not null and v_e.posted_by = auth.uid() and v_e.source_type = 'manual' then
    for v_b in
      select v_e.branch_id
      union
      select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_e.id
    loop
      perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
    end loop;
    return jsonb_build_object('id', v_e.id, 'number', v_e.number, 'status', v_e.status, 'warnings', '[]'::jsonb, 'replayed', true);
  end if;
  if v_e.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_e.status)::text;
  end if;
  -- every branch of the entry: its own and each line's (B); draft branch ids were validated by journal_save_draft
  for v_b in
    select v_e.branch_id
    union
    select (l ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_e.draft_lines, '[]'::jsonb)) l
     where jsonb_typeof(l -> 'branch_id') = 'string'
  loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;

  -- CA: a draft saved before an account became a control account must not post a line on it (same line numbers and
  -- error shape as journal_save_draft; a line is read as the engine reads it: account_key first, else account_id)
  select jsonb_agg(jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', x.n) order by x.n) into v_ctl
    from jsonb_array_elements(coalesce(v_e.draft_lines, '[]'::jsonb)) with ordinality x(l, n)
   where jsonb_typeof(x.l) = 'object'
     and case
           when jsonb_typeof(x.l -> 'account_key') = 'string' then exists (
             select 1 from public.account_mappings m
               join public.accounts ca on ca.company_id = m.company_id and ca.id = m.account_id
              where m.company_id = p_company_id and m.key = x.l ->> 'account_key' and ca.is_control)
           when jsonb_typeof(x.l -> 'account_id') = 'string' then exists (
             select 1 from public.accounts ca
              where ca.company_id = p_company_id and ca.is_control
                and replace(ca.id::text, '-', '') = replace(replace(replace(lower(x.l ->> 'account_id'), '-', ''), '{', ''), '}', ''))
           else false end;
  if v_ctl is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_ctl)::text;
  end if;

  perform private.post_journal(p_company_id, v_e.branch_id, v_e.entry_date, 'manual', v_e.id, v_e.description,
                               coalesce(v_e.draft_lines, '[]'::jsonb));

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id;
  for v_cur in select distinct l.currency from public.journal_lines l
                where l.company_id = p_company_id and l.entry_id = p_entry_id and l.currency <> 'SDG' loop
    v_age := private.rate_age_minutes(p_company_id, v_cur, v_e.posted_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v_cur, 'age_minutes', v_age));
    end if;
  end loop;

  return jsonb_build_object('id', v_e.id, 'number', v_e.number, 'status', v_e.status, 'warnings', v_warnings);
end $$;

-- ================================================================ voucher_save_draft
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_type text;
  v_perm text;
  v_id uuid;
  v_cur public.vouchers%rowtype;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_cash_id uuid;
  v_to_id uuid;
  v_counter uuid;
  v_cfield text;
  v_acc public.accounts%rowtype;
  v_ptype text;
  v_pid uuid;
  v_amount numeric;
  v_date date;
  v_ref text;
  v_notes text;
  v_att text;
  v_allocs jsonb := null;
  v_a jsonb;
  v_i int := 0;
  v_sum numeric := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_did uuid;
  v_aamt numeric;
  v_old_to uuid;
  v_currency text;
  v_has_party boolean;
  v_req uuid;                      -- T002A
  v_replay boolean := false;       -- T002A
  v_date_given boolean := false;   -- T002A
  v_cname text;                    -- T002A
  v_cur_to uuid;                   -- T002A
  v_soft int := 0;                 -- T002D: errors that only reflect today's state
begin
  -- the type chooses the permission
  if p_voucher is not null and jsonb_typeof(p_voucher) = 'object' and jsonb_typeof(p_voucher -> 'type') = 'string'
     and (p_voucher ->> 'type') in ('receipt', 'payment', 'transfer', 'expense') then
    v_type := p_voucher ->> 'type';
  end if;
  v_perm := case when v_type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm);

  if p_voucher is null or jsonb_typeof(p_voucher) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'voucher', 'code', 'invalid')))::text;
  end if;
  if v_type is null then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
  end if;

  -- an existing draft: lock it, the caller must cover its branches, it must still be a draft, its type is fixed
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_voucher ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002A: the request id (only for a new voucher; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_voucher -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_voucher ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
    if v_cur.to_cash_account_id is not null then
      select c.branch_id into v_old_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
      perform private.authorize(p_company_id, 'cash.vouchers.post', v_old_to);
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_type is not null and v_type <> v_cur.type then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
    end if;
  end if;

  -- the boxes (scope is checked the moment a box is found)
  if coalesce(jsonb_typeof(p_voucher -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_voucher -> 'cash_account_id') <> 'string' then raise exception 'x'; end if;
      v_cash_id := (p_voucher ->> 'cash_account_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    end;
  end if;
  if v_cash_id is not null then
    select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cash_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_soft := v_soft + 1;   -- T002D
      v_cash_id := null;
    else
      perform private.authorize(p_company_id, v_perm, v_cash.branch_id);
      if not v_cash.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        v_soft := v_soft + 1;   -- T002D
      end if;
    end if;
  end if;

  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_voucher -> 'to_cash_account_id') <> 'string' then raise exception 'x'; end if;
        v_to_id := (p_voucher ->> 'to_cash_account_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'invalid');
      end;
    end if;
    if v_to_id is not null then
      select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_to_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_found');
        v_soft := v_soft + 1;   -- T002D
        v_to_id := null;
      else
        perform private.authorize(p_company_id, v_perm, v_to.branch_id);
        if v_to.id = v_cash_id then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'same_account');
        elsif v_cash_id is not null and v_to.currency <> v_cash.currency then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'currency_mismatch');
        elsif not v_to.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        end if;
      end if;
    end if;
  elsif coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_allowed');
  end if;
  v_currency := v_cash.currency;

  -- amount (JSON number, > 0; SDG 2 decimals, USD 4)
  if coalesce(jsonb_typeof(p_voucher -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_voucher -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_voucher ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_currency is not null and v_amount <> round(v_amount, case when v_currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  if coalesce(jsonb_typeof(p_voucher -> 'voucher_date'), 'null') = 'null' then
    select coalesce(v_cur.voucher_date, (now() at time zone c.timezone)::date) into v_date
      from public.companies c where c.id = p_company_id;
  else
    begin
      if jsonb_typeof(p_voucher -> 'voucher_date') <> 'string' or (p_voucher ->> 'voucher_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_voucher ->> 'voucher_date')::date;
      v_date_given := true;   -- T002A
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'voucher_date', 'code', 'invalid');
    end;
  end if;

  -- texts
  if coalesce(jsonb_typeof(p_voucher -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'reference') = 'string' and char_length(btrim(p_voucher ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_voucher ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_voucher -> 'notes'), 'null') <> 'null' or coalesce(jsonb_typeof(p_voucher -> 'note'), 'null') <> 'null' then
    if jsonb_typeof(coalesce(p_voucher -> 'notes', p_voucher -> 'note')) = 'string'
       and char_length(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note'))) <= 500 then
      v_notes := nullif(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note')), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  -- attachment: a path inside the company's own storage prefix (the string only; no bucket is touched here)
  if coalesce(jsonb_typeof(p_voucher -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'attachment_path') = 'string'
       and char_length(p_voucher ->> 'attachment_path') <= 500
       and (p_voucher ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_voucher ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_voucher ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- party
  v_has_party := coalesce(jsonb_typeof(p_voucher -> 'party_type'), 'null') <> 'null'
              or coalesce(jsonb_typeof(p_voucher -> 'party_id'), 'null') <> 'null';
  if v_has_party then
    if v_type in ('expense', 'transfer') then
      v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'not_allowed');
    else
      begin
        if jsonb_typeof(p_voucher -> 'party_type') is distinct from 'string'
           or (p_voucher ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(p_voucher -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := p_voucher ->> 'party_type';
        v_pid := (p_voucher ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'invalid');
      end;
    end if;
  end if;

  -- the counter account: an expense category, or the other side of a party-less receipt / payment
  v_cfield := case when v_type = 'expense' then 'category_account_id' else 'counter_account_id' end;
  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'counter_account_id'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed');
    end if;
  elsif v_type is not null then
    if coalesce(jsonb_typeof(p_voucher -> v_cfield), 'null') = 'null' then
      if v_type = 'expense' or not v_has_party then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'required');
      end if;
    elsif v_has_party and v_type <> 'expense' then
      v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'conflict');
    else
      begin
        if jsonb_typeof(p_voucher -> v_cfield) <> 'string' then raise exception 'x'; end if;
        v_counter := (p_voucher ->> v_cfield)::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'invalid');
      end;
      if v_counter is not null then
        select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_counter;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_found');
          v_soft := v_soft + 1;   -- T002D
          v_counter := null;
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'group');
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        elsif v_type = 'expense' and v_acc.type <> 'expense' then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_expense');
        elsif v_type = 'expense' and v_acc.system_key is not null then
          -- final review S2: never an engine account (fx_loss 5511, cogs 5111, salaries 5211, ...)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        elsif v_type <> 'expense' and (v_acc.system_key is not null or v_acc.is_control   -- CA
              or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id)) then
          -- never a box / bank account (it would move another branch's cash) nor a system account (control accounts)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        end if;
      end if;
    end if;
  end if;

  -- allocations: only a customer receipt or a supplier payment settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_allowed');
    elsif jsonb_typeof(p_voucher -> 'allocations') <> 'array' then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      v_allocs := '[]'::jsonb;
      for v_a in select e from jsonb_array_elements(p_voucher -> 'allocations') e loop
        v_i := v_i + 1;
        begin
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'document_type') is distinct from 'string'
             or jsonb_typeof(v_a -> 'document_id') is distinct from 'string' or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
            raise exception 'x';
          end if;
          v_dtype := v_a ->> 'document_type';
          v_did := (v_a ->> 'document_id')::uuid;
          v_aamt := (v_a ->> 'amount')::numeric;
          if v_aamt <= 0 or v_aamt <> round(v_aamt, 4) or v_aamt >= 1000000000000
             or (v_dtype || ':' || v_did::text) = any (v_seen) then
            raise exception 'x';
          end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
          continue;
        end;
        v_seen := v_seen || (v_dtype || ':' || v_did::text);
        if not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
          continue;
        elsif not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype and s.party_type = v_ptype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
    end if;
  end if;

  -- T002D: payload-shape errors refuse at once; errors that only reflect today's state do not refuse a repeat of an
  -- earlier save of the same request (looked up first) and are raised only for a NEW voucher
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    -- T002A: a repeat of an earlier save of the same request
    if v_req is not null then
      select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
      v_replay := found;
    end if;
    if not v_replay and jsonb_array_length(v_errors) > 0 then   -- T002D
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, to_cash_account_id,
                                     counter_account_id, party_type, party_id, currency, exchange_rate, amount, reference, notes,
                                     attachment_path, draft_allocations, created_by, client_request_id)
        values (v_id, p_company_id, v_cash.branch_id, v_type, 'draft', v_date, v_cash.id, v_to_id, v_counter, v_ptype, v_pid,
                v_cash.currency, case when v_cash.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att, v_allocs, auth.uid(), v_req);
      exception when unique_violation then
        -- T002A: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'vouchers_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002A: the caller must cover the stored voucher's branches, as for an existing draft
      perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
      if v_cur.to_cash_account_id is not null then
        select c.branch_id into v_cur_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
        perform private.authorize(p_company_id, 'cash.vouchers.post', v_cur_to);
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_cur.status = 'cancelled'   -- T002D: a cancelled voucher is not "the same request": the form takes a new key
         or v_cur.type is distinct from v_type or v_cur.amount is distinct from v_amount
         or v_cur.cash_account_id is distinct from v_cash.id or v_cur.to_cash_account_id is distinct from v_to_id
         or v_cur.counter_account_id is distinct from v_counter
         or v_cur.party_type is distinct from v_ptype or v_cur.party_id is distinct from v_pid
         or (v_date_given and v_cur.voucher_date is distinct from v_date) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.vouchers v
       set branch_id = v_cash.branch_id, voucher_date = v_date, cash_account_id = v_cash.id, to_cash_account_id = v_to_id,
           counter_account_id = v_counter, party_type = v_ptype, party_id = v_pid, currency = v_cash.currency,
           exchange_rate = case when v_cash.currency = 'SDG' then 1 end, amount = v_amount, reference = v_ref, notes = v_notes,
           attachment_path = v_att, draft_allocations = v_allocs, updated_at = now(), updated_by = auth.uid()
     where v.company_id = p_company_id and v.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

-- ================================================================ voucher_post
create or replace function public.voucher_post(p_company_id uuid, p_voucher_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_to_branch uuid;
  v_at timestamptz;
  v_rate numeric;
  v_base numeric;
  v_d numeric := 0;
  v_cat_type text;
  v_acc public.accounts%rowtype;
  v_key text;
  v_all jsonb;
  v_final jsonb;
  v_party jsonb;
  v_plines jsonb;
  v_pside text;
  v_susd numeric := 0;
  v_rpay numeric;
  v_usd_base numeric;
  v_cashline jsonb;
  v_desc text;
  v_entry uuid;
  v_number text;
  v_warnings jsonb := '[]'::jsonb;
  v_age int;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;
  -- T002A: a retry of a post that succeeded (lost response): the same result, nothing written
  if v.status = 'posted' and v.client_request_id is not null and v.posted_by is not distinct from auth.uid() then
    return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'posted', 'journal_entry_id', v.journal_entry_id,
                              'warnings', '[]'::jsonb, 'replayed', true);
  end if;
  if v.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;

  -- state may have changed since the draft was saved
  select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v.cash_account_id;
  if not v_cash.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account_id', 'code', 'inactive')))::text;
  end if;
  if v.to_cash_account_id is not null then
    select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    if not v_to.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive')))::text;
    end if;
  end if;
  if v.counter_account_id is not null and v.type <> 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    if not found or v_acc.is_group or not v_acc.is_active or v_acc.system_key is not null or v_acc.is_control   -- CA
       or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;
  if v.type = 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    v_cat_type := v_acc.type;
    if v_cat_type is distinct from 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_expense')))::text;
    end if;
    if v_acc.system_key is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;

  -- one instant, one rate
  v_at := clock_timestamp();
  v_rate := private.current_rate(p_company_id, v.currency, v_at);
  v_base := private.round_money(v.amount * v_rate);
  update public.vouchers x set exchange_rate = v_rate, amount_base = v_base, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  if v.draft_allocations is not null and jsonb_array_length(v.draft_allocations) > 0 then
    v_d := private.allocate_settlement(p_company_id, v.id, v.draft_allocations, v_at);
    select coalesce(sum(al.amount) filter (where al.currency = 'USD'), 0), max(al.rate_pay) filter (where al.currency = 'USD')
      into v_susd, v_rpay
      from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id;
  end if;

  -- Lines in construction order; debits are then listed first, each side in construction order.
  -- The box line is in the box currency. A party line carries the party; with USD documents it is in USD at the voucher's
  -- USD rate (so the party account's amount_currency clears), an SDG adjustment line on the SAME party account brings its
  -- base to the documents' value (D = the sum of the differences: opposite side of the party line when D > 0, the same
  -- side when D < 0) and D goes to fx_gain / fx_loss (a receipt gains when D > 0, a payment loses).
  v_cashline := jsonb_build_object('account_id', v_cash.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                                   'branch_id', v.branch_id, case when v.type = 'receipt' then 'debit' else 'credit' end, v.amount);
  if v.type = 'transfer' then
    v_all := jsonb_build_array(
      jsonb_build_object('account_id', v_to.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                         'branch_id', v_to.branch_id, 'debit', v.amount),
      v_cashline);
  else
    v_pside := case when v.type = 'receipt' then 'credit' else 'debit' end;
    if v.party_id is not null then
      v_key := case v.party_type when 'customer' then 'ar' when 'supplier' then 'ap' else 'employee_advances' end;
      v_party := jsonb_build_object('account_key', v_key, 'branch_id', v.branch_id,
                                    'party_type', v.party_type, 'party_id', v.party_id);
      if v.currency = 'USD' then
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount));
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount - v_usd_base > 0 then
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount));
      end if;
    else
      v_plines := jsonb_build_array(jsonb_build_object('account_id', v.counter_account_id, 'currency', v.currency,
                                    'exchange_rate', v_rate, 'branch_id', v.branch_id, v_pside, v.amount));
    end if;
    if v.type = 'receipt' then
      v_all := jsonb_build_array(v_cashline) || v_plines;
    else
      v_all := v_plines || jsonb_build_array(v_cashline);
    end if;
    if v_d <> 0 then
      v_all := v_all || jsonb_build_array(
        v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                      case when v_d > 0 then (case when v_pside = 'credit' then 'debit' else 'credit' end) else v_pside end,
                                      abs(v_d)),
        jsonb_build_object('account_key', case when (v.type = 'receipt') = (v_d > 0) then 'fx_gain' else 'fx_loss' end,
                           'branch_id', v.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                           case when (v.type = 'receipt') = (v_d > 0) then 'credit' else 'debit' end, abs(v_d)));
    end if;
  end if;
  select coalesce(jsonb_agg(e order by n) filter (where e ? 'debit'), '[]'::jsonb)
         || coalesce(jsonb_agg(e order by n) filter (where e ? 'credit'), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_all) with ordinality as t(e, n);

  v_desc := left(case v.type when 'receipt' then 'سند قبض' when 'payment' then 'سند صرف'
                              when 'expense' then 'مصروف' else 'تحويل بين الصناديق' end
                 || coalesce(' - ' || v.notes, ''), 500);
  v_entry := private.post_journal(p_company_id, v.branch_id, v.voucher_date, 'voucher', v.id, v_desc, v_final);

  v_number := private.next_number(p_company_id, v.branch_id, v.type);
  update public.vouchers x
     set status = 'posted', number = v_number, journal_entry_id = v_entry, draft_allocations = null,
         posted_at = v_at, posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'post', 'vouchers', v.id, v_number,
    jsonb_build_object('type', v.type, 'amount', v.amount, 'currency', v.currency, 'exchange_rate', v_rate,
                       'entry_id', v_entry, 'fx_diff_base', v_d));

  if v.currency <> 'SDG' then
    v_age := private.rate_age_minutes(p_company_id, v.currency, v_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v.currency, 'age_minutes', v_age));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'number', v_number, 'status', 'posted', 'journal_entry_id', v_entry, 'warnings', v_warnings);
end $$;

-- ================================================================ private.opening_rows
create or replace function private.opening_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_signed jsonb := '[]'::jsonb;   -- [{b: branch, s: signed base amount (debit +, credit -)}]
  v_rates jsonb := '{}'::jsonb;
  v_branches uuid[] := '{}';
  v_main uuid;
  v_open uuid;
  v_row jsonb;
  v_i int := 0;
  v_n0 int;
  v_acc public.accounts%rowtype;
  v_found boolean;
  v_ref text;
  v_branch uuid;
  v_boxb uuid;
  v_bactive boolean;
  v_btxt text;
  v_pick text;
  v_side text;
  v_amt numeric;
  v_val numeric;
  v_cur text;
  v_rate numeric;
  v_base numeric;
  v_ptype text;
  v_pid uuid;
  v_memo text;
  v_numbad boolean;
  v_net numeric := 0;
  v_b record;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(p_rows) > 1000 then
    -- the engine takes 1000 lines per entry: refused before any row is looked at (upper bound; the exact maximum
    -- also depends on how many 3214 lines the payload needs, see below)
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_lines', 'max', 1000)))::text;
  end if;

  select b.id into v_main from public.branches b
   where b.company_id = p_company order by (b.code <> 'MAIN'), b.created_at, b.id limit 1;
  select a.id into v_open from public.accounts a where a.company_id = p_company and a.system_key = 'opening_balance';
  if v_main is null or v_open is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'chart', 'code', 'missing_account')))::text;
  end if;

  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_found := false; v_branch := null; v_amt := null; v_pick := null; v_cur := null; v_rate := null;
    v_base := null; v_ptype := null; v_pid := null; v_memo := null; v_numbad := false;

    if jsonb_typeof(v_row) <> 'object' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid');
      continue;
    end if;

    -- ---------------------------------------------------------------- account
    if coalesce(jsonb_typeof(v_row -> 'account_code'), 'null') in ('string', 'number') then
      v_ref := btrim(v_row ->> 'account_code');
      select * into v_acc from public.accounts a where a.company_id = p_company and a.code = v_ref;
      v_found := found;
      if not v_found then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_found');
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'account_code'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'invalid');
    elsif coalesce(jsonb_typeof(v_row -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_row -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company and a.id = (v_row ->> 'account_id')::uuid;
        v_found := found;
      exception when others then
        v_found := null;   -- malformed id
      end;
      if v_found is null then
        v_found := false;
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'invalid');
      elsif not v_found then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_found');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'required');
    end if;
    if v_found then
      if v_acc.is_group then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'group');
      elsif not v_acc.is_active then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'inactive');
      elsif v_acc.is_control then
        -- CA: control accounts (1141 / 1131 / 2111 / 1133) are fed by documents and the customer / supplier / stock screens
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'control_account');
      elsif v_acc.system_key in ('current_year_earnings', 'opening_balance', 'interbranch') then
        -- 3213 belongs to the year close; 3214 receives the difference, it is never entered; 1155 (interbranch, Task 7b)
        -- only takes the engine's balancing lines
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_allowed');
      end if;
    end if;

    -- ---------------------------------------------------------------- branch (code or id; default = main)
    -- a cash box / bank account row defaults to the box's own branch and may not name another (final review I4)
    v_boxb := null;
    if v_found then
      select c.branch_id into v_boxb from public.cash_accounts c where c.company_id = p_company and c.account_id = v_acc.id;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'branch'), 'null') = 'null' then
      v_branch := coalesce(v_boxb, v_main);
    elsif jsonb_typeof(v_row -> 'branch') = 'string' then
      v_btxt := btrim(v_row ->> 'branch');
      if v_btxt ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        select b.id, b.is_active into v_branch, v_bactive from public.branches b
         where b.company_id = p_company and b.id = v_btxt::uuid;
      else
        select b.id, b.is_active into v_branch, v_bactive from public.branches b
         where b.company_id = p_company and b.code = v_btxt;
      end if;
      if not found then
        v_branch := null;
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'not_found');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'invalid');
    end if;
    if v_branch is not null then
      if coalesce(jsonb_typeof(v_row -> 'branch'), 'null') = 'null' then
        select b.is_active into v_bactive from public.branches b where b.company_id = p_company and b.id = v_branch;
      end if;
      if not v_bactive then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'inactive');
      elsif v_boxb is not null and v_boxb <> v_branch then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'cash_box_branch');
      end if;
      if not v_branch = any (v_branches) then
        v_branches := v_branches || v_branch;
      end if;
    end if;

    -- ---------------------------------------------------------------- amount: exactly one side, a JSON number > 0
    foreach v_side in array array['debit', 'credit'] loop
      if coalesce(jsonb_typeof(v_row -> v_side), 'null') = 'null' then
        continue;
      end if;
      if jsonb_typeof(v_row -> v_side) <> 'number' or (v_row ->> v_side)::numeric < 0 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', v_side, 'code', 'invalid');
        v_numbad := true;
        exit;
      end if;
      v_val := (v_row ->> v_side)::numeric;
      if v_val > 0 then
        if v_amt is not null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'both_sides');
          v_numbad := true;
          exit;
        end if;
        v_amt := v_val;
        v_pick := v_side;
      end if;
    end loop;
    if not v_numbad and v_amt is null then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'required');
      v_numbad := true;
    end if;

    -- ---------------------------------------------------------------- currency, precision, rate
    if not v_numbad then
      if coalesce(jsonb_typeof(v_row -> 'currency'), 'null') = 'null' then
        v_cur := case when v_found then v_acc.currency else 'SDG' end;
      elsif jsonb_typeof(v_row -> 'currency') = 'string' and (v_row ->> 'currency') in ('SDG', 'USD') then
        v_cur := v_row ->> 'currency';
      else
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'invalid');
        v_numbad := true;
      end if;
    end if;
    if not v_numbad and v_found and v_acc.currency = 'USD' and v_cur <> 'USD' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'account_currency');
      v_numbad := true;
    end if;
    if not v_numbad and (v_amt <> round(v_amt, case when v_cur = 'SDG' then 2 else 4 end) or v_amt >= 1000000000000) then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'invalid');
      v_numbad := true;
    end if;
    if not v_numbad then
      if coalesce(jsonb_typeof(v_row -> 'exchange_rate'), 'null') <> 'null' then
        if jsonb_typeof(v_row -> 'exchange_rate') = 'number' then
          v_rate := (v_row ->> 'exchange_rate')::numeric;
        end if;
        if v_rate is null or v_rate <= 0 or v_rate >= 1000000000000 or v_rate <> round(v_rate, 8)
           or (v_cur = 'SDG' and v_rate <> 1) then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'invalid');
          v_numbad := true;
        end if;
      elsif v_cur = 'USD' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'required');
        v_numbad := true;
      else
        v_rate := 1;
      end if;
    end if;
    if not v_numbad and v_cur = 'USD' then
      if not (v_rates ? 'USD') then
        v_rates := v_rates || jsonb_build_object('USD', v_rate);
      elsif (v_rates ->> 'USD')::numeric <> v_rate then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'conflict');
        v_numbad := true;
      end if;
    end if;
    if not v_numbad then
      v_base := private.round_money(v_amt * v_rate);
      if v_base <= 0 or v_base >= 1000000000000000 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'out_of_range');
        v_numbad := true;
      end if;
    end if;

    -- ---------------------------------------------------------------- party (both or neither) and memo
    if coalesce(jsonb_typeof(v_row -> 'party_type'), 'null') <> 'null'
       or coalesce(jsonb_typeof(v_row -> 'party_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_row -> 'party_type') is distinct from 'string'
           or (v_row ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(v_row -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := v_row ->> 'party_type';
        v_pid := (v_row ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'party', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'memo'), 'null') <> 'null' then
      if jsonb_typeof(v_row -> 'memo') <> 'string' or char_length(v_row ->> 'memo') > 500 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'memo', 'code', 'invalid');
      else
        v_memo := nullif(btrim(v_row ->> 'memo'), '');
      end if;
    end if;

    if jsonb_array_length(v_errors) = v_n0 then
      v_lines := v_lines || jsonb_build_object(
        'account_id', v_acc.id, 'branch_id', v_branch, v_pick, v_amt, 'currency', v_cur, 'exchange_rate', v_rate,
        'party_type', v_ptype, 'party_id', v_pid, 'memo', v_memo);
      v_signed := v_signed || jsonb_build_object('b', v_branch, 's', case when v_pick = 'debit' then v_base else -v_base end);
    end if;
  end loop;

  -- ---------------------------------------------------------------- the difference goes to 3214, per branch (C)
  if jsonb_array_length(v_errors) = 0 then
    select coalesce(sum((x ->> 's')::numeric), 0) into v_net from jsonb_array_elements(v_signed) x;
    for v_b in
      select (x ->> 'b')::uuid as branch_id, sum((x ->> 's')::numeric) as diff
        from jsonb_array_elements(v_signed) x
       group by 1 having sum((x ->> 's')::numeric) <> 0
       order by 1
    loop
      v_lines := v_lines || jsonb_build_object(
        'account_id', v_open, 'branch_id', v_b.branch_id, 'currency', 'SDG',
        case when v_b.diff > 0 then 'credit' else 'debit' end, abs(v_b.diff),
        'memo', 'فرق الأرصدة الافتتاحية');
    end loop;
    if jsonb_array_length(v_lines) > 1000 then
      v_errors := v_errors || jsonb_build_object('field', 'rows', 'code', 'too_many_lines',
        'max', 1000 - (jsonb_array_length(v_lines) - v_i));   -- rows allowed for this payload = 1000 - its 3214 lines
    end if;
  end if;

  return jsonb_build_object('errors', v_errors, 'lines', v_lines, 'branches', to_jsonb(v_branches), 'net', v_net,
                            'rows', v_i, 'opening_account_id', v_open);
end $$;
revoke execute on function private.opening_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ onboarding_create_company (same signature)
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key, c.is_control,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  -- ---------------------------------------------------------------- T002 Task 5: main cash box and USD rate
  -- The main branch's SDG box is account 1111 (cash key); a usd_rate in the payload becomes the first exchange rate.
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
  select v_company, v_branch, a.id, 'cash', a.name_ar, 'SDG', v_uid
    from public.accounts a where a.company_id = v_company and a.system_key = 'cash';
  if v_usd is not null then
    insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
    values (v_company, 'USD', v_usd, clock_timestamp(), v_uid);
  end if;
  -- ---------------------------------------------------------------- end T002 Task 5

  -- ---------------------------------------------------------------- T003 Task 1: price lists and units
  -- «قطاعي» (the default list) and «جملة»; the units a Sudanese shop starts with.
  insert into public.price_lists (company_id, name_ar, name_en, is_default, created_by)
  values (v_company, 'قطاعي', 'Retail', true, v_uid),
         (v_company, 'جملة', 'Wholesale', false, v_uid);
  insert into public.units (company_id, name_ar, name_en, created_by)
  values (v_company, 'حبة', 'Piece', v_uid),
         (v_company, 'كرتونة', 'Carton', v_uid),
         (v_company, 'كيلو', 'Kilogram', v_uid),
         (v_company, 'جرام', 'Gram', v_uid),
         (v_company, 'لتر', 'Liter', v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.account_upsert(uuid, jsonb), public.account_deactivate(uuid, uuid),
  public.account_mapping_set(uuid, text, uuid, uuid), public.tax_upsert(uuid, jsonb),
  public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid), public.voucher_save_draft(uuid, jsonb),
  public.voucher_post(uuid, uuid), public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.account_upsert(uuid, jsonb), public.account_deactivate(uuid, uuid),
  public.account_mapping_set(uuid, text, uuid, uuid), public.tax_upsert(uuid, jsonb),
  public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid), public.voucher_save_draft(uuid, jsonb),
  public.voucher_post(uuid, uuid), public.onboarding_create_company(jsonb) to authenticated;
