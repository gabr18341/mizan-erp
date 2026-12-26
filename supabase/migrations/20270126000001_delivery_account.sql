-- T012 file 1 of 7: the system account 1143 «بضاعة مباعة لم تُسلَّم» (key inventory_undelivered), contra to inventory.
-- What a later-delivery invoice sold and still holds in the warehouse, at the invoices' own cost: credit nature under 114, so the balance sheet shows it
-- negative and 1141 - 1143 is the value of the goods available. Control account (no manual line, no opening row) and cost-sensitive, like 1141.
-- Decisions:
--  A. The key is pinned to its own account (account_mapping_set refuses both directions: system_only), as interbranch is.
--  B. The account is found by its KEY, never by its number: a company may have an account of its own under the code 1143; it is never touched, and ours
--     takes the first free code of 1144 .. 1149. With none free the file stops and names the company.
--  C. BACKFILL T12-1143 only inserts what is absent, so it may run again; the last file of the release runs it once more (a company created meanwhile).
-- Nothing posts to the account yet: this file is safe alone.
set local lock_timeout = '5s';

-- ================================================================ the key
alter table public.accounts drop constraint accounts_system_key_check;
alter table public.accounts add constraint accounts_system_key_check check (system_key in (
    'cash', 'bank_default', 'ar', 'ap', 'inventory', 'cogs', 'sales', 'sales_returns', 'sales_discount',
    'tax_output', 'tax_input', 'fx_gain', 'fx_loss', 'rounding', 'cash_over_short', 'inventory_loss',
    'inventory_adjust', 'goods_in_transit', 'salaries_expense', 'salaries_payable', 'employee_advances',
    'opening_balance', 'retained_earnings', 'current_year_earnings', 'interbranch', 'inventory_undelivered'));

-- ================================================================ the chart template (docs/accounting/chart-of-accounts.csv; a node test keeps the two identical)
insert into private.coa_templates (activity_type, code, parent_code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive) values
  ('supermarket', '1143', '114', 'بضاعة مباعة لم تُسلَّم', 'Goods Sold - Not Yet Delivered', 'asset', false, 'credit', 'inventory_undelivered', true, true),
  ('wholesale', '1143', '114', 'بضاعة مباعة لم تُسلَّم', 'Goods Sold - Not Yet Delivered', 'asset', false, 'credit', 'inventory_undelivered', true, true);

-- ================================================================ existing companies
-- ==== BEGIN BACKFILL T12-1143 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'inventory_undelivered'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'inventory_undelivered' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1143', '1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T12: company % has no free code from 1143 to 1149 for the goods sold and not delivered', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'inventory_undelivered'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'inventory_undelivered', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T12-1143 ====

-- ================================================================ public.account_mapping_set (latest earlier body: 20261218000005_acc_cost_confidentiality.sql)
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

  -- CC (R23): mapping a cost key needs inventory.cost.view too: the mapping decides which accounts are cost-sensitive
  if p_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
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

/*T12>*/  -- the goods sold and not delivered are the engine's own account too: the key stays on it and it serves no other key
  if (p_key = 'inventory_undelivered') <> (v_acc.system_key is not distinct from 'inventory_undelivered') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'system_only')))::text;
  end if;/*<T12*/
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
  if not v_party and v_acc.is_control/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*/ then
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

  -- CC (R23): a cost key's target must fit the role. The flag is sticky, so a slip (the cash box as the loss account) would hide every
  -- cash entry from restricted callers for good. inventory keeps the rules above (type, side, control, no cash box, no other system
  -- key); the other four go to an expense account (goods_in_transit: an asset account), never to a cash box, to an account that
  -- carries another system key or to one that another key is mapped to (company or branch level).
  if p_key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
     and (v_acc.type is distinct from (case when p_key = 'goods_in_transit' then 'asset' else 'expense' end)
          or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = p_account_id)
          or (v_acc.system_key is not null and v_acc.system_key <> p_key)
          or exists (select 1 from public.account_mappings m
                      where m.company_id = p_company_id and m.account_id = p_account_id and m.key <> p_key)
          or exists (select 1 from public.taxes t   -- fix round 3: a tax input / output account is no cost account
                      where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out))) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (fix round 3): the inventory key never goes to a tax account either (the four keys above are covered in their condition)
  if p_key = 'inventory'
     and exists (select 1 from public.taxes t where t.company_id = p_company_id and p_account_id in (t.account_in, t.account_out)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (fix round 3, the other direction): no other key goes to a cost-sensitive account. A salary or FX-loss mapping onto 5113 would
  -- hide every such entry from restricted callers and post it into the stock-loss account. The five cost keys have their own rules above.
  if p_key not in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and v_acc.is_cost_sensitive/*T12>*/ and p_key <> 'inventory_undelivered'/*<T12*/ then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))::text;
  end if;
  -- CC (owner decision O5, ruling R20): the account a cost key points at is cost-sensitive from now on. The flag is sticky (the
  -- previous target keeps it) and is set only here, by the template and by the backfill: account_upsert never reads it. The row
  -- is already locked above (for update).
  if p_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and not v_acc.is_cost_sensitive then
    update public.accounts a set is_cost_sensitive = true, updated_at = now(), updated_by = auth.uid()
     where a.id = p_account_id and a.company_id = p_company_id;
    perform private.audit_event(p_company_id, 'cost_flag_set', 'accounts', p_account_id, v_acc.code,
      jsonb_build_object('key', p_key, 'account_id', p_account_id, 'branch_id', p_branch_id));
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
