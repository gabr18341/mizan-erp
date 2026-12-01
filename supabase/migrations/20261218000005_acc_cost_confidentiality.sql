-- T003 Task CC (owner decision O5, controller ruling R20): cost confidentiality in the accounting read paths. A member without
-- inventory.cost.view must not learn stock cost through the books: journal entries and lines (API tables), the general ledger, the
-- statements, the other reports, journal_reverse and the audit log. Task 3 already hides cost in the stock tables.
-- Design (R20):
--  * accounts.is_cost_sensitive: the accounts of the keys inventory, cogs, goods_in_transit, inventory_loss, inventory_adjust. Set by
--    the chart template (copied by onboarding), by the BACKFILL below for existing companies (template rows and every current
--    company- or branch-level mapping target of those keys) and by account_mapping_set when a cost key is mapped (audit event
--    cost_flag_set). Sticky: nothing clears it, and account_upsert never reads it.
--  * A journal entry is RESTRICTED when at least one of its lines is on a cost-sensitive account (any status). A draft keeps its lines
--    as JSON, so the same test runs over the draft lines (account_key first, else account_id, compared as hyphen-less lower-case
--    text, as T003 Task CA does). private.entry_cost_restricted is the one definition; the two select policies, journal_reverse,
--    private.report_ledger, the general ledger, interbranch and the audit list use it. It is a SECURITY DEFINER function because a
--    policy cannot read the table it guards (recursion), and it is the second RLS helper API roles may execute (invariant 08).
--  * journal_entries / journal_lines select policies: every existing condition AND (inventory.cost.view OR not restricted). All
--    lines of a restricted entry are hidden together. Write paths and private.post_journal are untouched.
--  * Reports: statements are refused (INSUFFICIENT_PERMISSION, detail {"code":"cost_restricted"}) when the scan they would run holds a
--    line of a restricted entry; the ledger of a cost-sensitive account is refused; every other scan leaves the lines of restricted
--    entries out and the result says so (restricted_lines_omitted: true, present only then). private.report_scope_restricted answers
--    "is the caller without the permission AND does this scan hold such a line" with one probe from the cost-sensitive lines (index
--    journal_lines_account_date_idx) to their sibling lines (unique index company_id, entry_id, line_no), so a company without cost lines
--    pays nothing. A scan that holds a sibling line of a restricted entry counts even when the cost line itself lies in another branch:
--    the inter-branch line (1155) of a stock transfer carries its cost.
--  * Audit: audit_log_list leaves out the rows that carry a line of a restricted entry (see the function).
-- Every redefined function below is the latest earlier body (source file named at each) plus the additions marked "CC"; signatures,
-- security definer, search_path, statement_timeout, grants, authorization order, locks and audit calls are unchanged.
-- Redefined: account_mapping_set, onboarding_create_company, journal_reverse, private.report_ledger, report_trial_balance,
-- report_income_statement, report_balance_sheet, report_general_ledger, report_cash_movement, report_tax, report_fx_differences,
-- report_interbranch, audit_log_list. Not redefined (decision): journal_save_draft / journal_post (rule 7: saving and posting a manual
-- draft stays allowed by the existing accounting permissions; they return no line and no amount), fiscal_year_close, opening_balances_*,
-- voucher_* (see the task report: none returns or exposes the lines of an entry).
set local lock_timeout = '5s';

-- ================================================================ the flag
alter table public.accounts add column is_cost_sensitive boolean not null default false;
alter table private.coa_templates add column is_cost_sensitive boolean not null default false;

-- Generated from docs/accounting/chart-of-accounts.csv (column is_cost_sensitive); scripts/__tests__/coa-template-drift.test.mjs keeps
-- the two identical: the rows of the five keys (1141, 1142, 5111, 5113, 5114), in both charts.
update private.coa_templates set is_cost_sensitive = true
 where system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust');

-- ================================================================ backfill of existing companies
-- The accounts of the five system keys (unique per company, so the key identifies the template row) and whatever account is TODAY
-- the target of a mapping of one of the five keys, company or branch level (a company that re-mapped a key before this migration
-- keeps the history of the role). Idempotent: only rows still false are updated, so a second run changes nothing (CI job db-upgrade
-- runs exactly this statement again between the BEGIN / END markers and requires UPDATE 0). The audit trigger of accounts is
-- switched off around the statement only: this is a one-off classification of existing rows, not a user's edit, and it must not write
-- one audit row per flagged account with no user. updated_at is left as it was.
alter table public.accounts disable trigger audit_accounts;
-- ==== BEGIN BACKFILL T003-CC ====
update public.accounts a
   set is_cost_sensitive = true
 where not a.is_cost_sensitive
   and (a.system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')
        or exists (select 1 from public.account_mappings m
                    where m.company_id = a.company_id and m.account_id = a.id
                      and m.key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')));
-- ==== END BACKFILL T003-CC ====
alter table public.accounts enable trigger audit_accounts;

-- ================================================================ private.entry_cost_restricted
-- True when the entry has a line on a cost-sensitive account (posted lines), or, for a draft, when its JSON lines name one. p_draft is
-- the draft's draft_lines (null for a posted entry, and when only the posted lines matter). A line of a draft is read as the engine
-- reads it: account_key first (a cost key, or a key whose mapping, at any level, points at a cost-sensitive account), else account_id
-- (compared hyphen-less, lower-case, brace-less, so every uuid text form matches). A value that is not an array of objects is ignored.
-- Used by the two journal select policies (hence executable by authenticated, like the other RLS helpers) and by the functions below.
create or replace function private.entry_cost_restricted(p_company uuid, p_entry uuid, p_draft jsonb)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1
                   from public.journal_lines l
                   join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                  where l.company_id = p_company and l.entry_id = p_entry and a.is_cost_sensitive)
         or case when jsonb_typeof(p_draft) = 'array' then exists (
              select 1
                from jsonb_array_elements(p_draft) x(l)
               where jsonb_typeof(x.l) = 'object'
                 and case
                       when jsonb_typeof(x.l -> 'account_key') = 'string' then
                         (x.l ->> 'account_key') in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')
                         or exists (select 1
                                      from public.account_mappings m
                                      join public.accounts ca on ca.company_id = m.company_id and ca.id = m.account_id
                                     where m.company_id = p_company and m.key = x.l ->> 'account_key' and ca.is_cost_sensitive)
                       when jsonb_typeof(x.l -> 'account_id') = 'string' then exists (
                              select 1 from public.accounts ca
                               where ca.company_id = p_company and ca.is_cost_sensitive
                                 and replace(ca.id::text, '-', '')
                                     = replace(replace(replace(lower(x.l ->> 'account_id'), '-', ''), '{', ''), '}', ''))
                       else false end)
            else false end;
$$;

-- ================================================================ private.report_scope_restricted
-- True when the caller lacks inventory.cost.view AND the scan holds a line of a restricted entry. The scan is the one the report runs
-- (private.report_ledger's arguments): lines of the given branches with entry_date <= p_to (and >= p_from when given), optionally of
-- the given accounts / account types, optionally without year_close entries. Driven from the cost-sensitive lines (few) to their
-- sibling lines; p_from / p_to bound the cost line too (every line of an entry carries the entry's date). Stable: a report reads, and
-- the callers are volatile RPCs (rate-limited), so nothing here changes that.
create or replace function private.report_scope_restricted(
  p_company uuid, p_branches uuid[], p_from date, p_to date, p_accounts uuid[], p_types text[], p_ex_close boolean)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select not private.has_permission(p_company, 'inventory.cost.view')
         and exists (select 1
                       from public.accounts ca
                       join public.journal_lines c on c.company_id = ca.company_id and c.account_id = ca.id
                       join public.journal_lines l on l.company_id = c.company_id and l.entry_id = c.entry_id
                       join public.accounts la on la.company_id = l.company_id and la.id = l.account_id
                      where ca.company_id = p_company and ca.is_cost_sensitive
                        and c.entry_date <= p_to and (p_from is null or c.entry_date >= p_from)
                        and l.branch_id = any (p_branches)
                        and (p_accounts is null or l.account_id = any (p_accounts))
                        and (p_types is null or la.type = any (p_types))
                        and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                                            where e.company_id = l.company_id and e.id = l.entry_id
                                                              and e.source_type = 'year_close')));
$$;

revoke execute on function private.entry_cost_restricted(uuid, uuid, jsonb),
  private.report_scope_restricted(uuid, uuid[], date, date, uuid[], text[], boolean) from public, anon, authenticated;
grant execute on function private.entry_cost_restricted(uuid, uuid, jsonb) to authenticated;

-- ================================================================ the two select policies
-- Every existing condition stays; the cost rule is added. The permission checks are wrapped in (select ...) as in the other
-- policies; the restricted test is evaluated only for a caller without the permission (OR short-circuits), per row.
alter policy journal_entries_select on public.journal_entries using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and ((select private.has_permission(company_id, 'inventory.cost.view'))
       or not private.entry_cost_restricted(company_id, id, draft_lines)));
alter policy journal_lines_select on public.journal_lines using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and ((select private.has_permission(company_id, 'inventory.cost.view'))
       or not private.entry_cost_restricted(company_id, entry_id, null)));


-- ---------------------------------------------------------------- public.account_mapping_set(uuid, text, uuid, uuid) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage', p_branch_id);

  -- the valid keys are the system keys, which every company has
  if p_key is null
     or not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.system_key = p_key) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'key', 'code', 'invalid')))::text;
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

-- ---------------------------------------------------------------- public.onboarding_create_company(jsonb) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key, c.is_control, c.is_cost_sensitive,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive, v_uid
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

-- ---------------------------------------------------------------- public.journal_reverse(uuid, uuid, text) (latest earlier body: 20261215000004, plus the marked CC additions)
create or replace function public.journal_reverse(p_company_id uuid, p_entry_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_e public.journal_entries%rowtype;
  v_b uuid;
  v_today date;
  v_new uuid;
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  for v_b in
    select v_e.branch_id
    union
    select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = p_entry_id
  loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;
  -- CC (R20 rule 5): the lines of a restricted entry are not for a caller without inventory.cost.view, and a reversal would copy
  -- them into an entry he cannot read; the entry's content is never returned, so the refusal is all there is to add
  if not private.has_permission(p_company_id, 'inventory.cost.view')
     and private.entry_cost_restricted(p_company_id, v_e.id, v_e.draft_lines) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  if v_e.source_type <> 'manual' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'source_type', 'code', 'not_reversible')))::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_new := private.reverse_journal(p_company_id, p_entry_id, v_today, p_reason);

  return (select jsonb_build_object('id', e.id, 'number', e.number, 'status', e.status, 'reversal_of', e.reversal_of)
            from public.journal_entries e where e.company_id = p_company_id and e.id = v_new);
end $$;

-- ---------------------------------------------------------------- private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function private.report_ledger(
  p_company uuid, p_branches uuid[], p_from date, p_to date, p_by_branch boolean,
  p_accounts uuid[], p_types text[], p_with_open boolean, p_ex_close boolean)
returns table (a_id uuid, br_id uuid, open_dr numeric, open_cr numeric, mov_dr numeric, mov_cr numeric,
               cur_open numeric, cur_in numeric, cur_out numeric)
language plpgsql security definer set search_path = ''
as $$
begin
  return query
  select l.account_id,
         case when p_by_branch then l.branch_id end,
         coalesce(sum(l.debit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= p_from), 0),
         -- the same in the line currency (amount_currency is positive; the side says the sign): only meaningful for a
         -- non-SDG account, where every line is in that currency
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.debit > 0 and l.entry_date >= p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.credit > 0 and l.entry_date >= p_from), 0)
    from public.journal_lines l
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company
     and l.branch_id = any (p_branches)
     and l.entry_date <= p_to
     and (p_with_open or l.entry_date >= p_from)
     and (p_accounts is null or l.account_id = any (p_accounts))
     and (p_types is null or a.type = any (p_types))
     -- CC: lines of restricted entries are left out for a caller without inventory.cost.view. The probe is an uncorrelated (select ...)
     -- so it runs once per execution, inside this statement's snapshot (a restricted entry committed meanwhile cannot slip in)
     and (not (select private.report_scope_restricted(p_company, p_branches, case when p_with_open then null else p_from end, p_to,
                                                      p_accounts, p_types, p_ex_close))
          or not private.entry_cost_restricted(l.company_id, l.entry_id, null))
     and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                         where e.company_id = l.company_id and e.id = l.entry_id
                                           and e.source_type = 'year_close'))
   group by l.account_id, 2;
end $$;

-- ---------------------------------------------------------------- public.report_trial_balance(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_trial_balance(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tb');
  -- CC (R20 rule 5): totals embed cost by subtraction, so the statement is refused for a caller without inventory.cost.view
  -- whenever the scan it would run (branches, dates, brought-forward amounts) holds a line of a restricted entry
  if private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, null, null, false) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  return private.report_statement(p_company_id, 'tb', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ---------------------------------------------------------------- public.report_income_statement(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_income_statement(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'is');
  -- CC (R20 rule 5): totals embed cost by subtraction, so the statement is refused for a caller without inventory.cost.view
  -- whenever the scan it would run (branches, dates, brought-forward amounts) holds a line of a restricted entry
  if private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, null, array['revenue', 'expense'], true) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  return private.report_statement(p_company_id, 'is', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ---------------------------------------------------------------- public.report_balance_sheet(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_balance_sheet(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'bs');
  -- CC (R20 rule 5): totals embed cost by subtraction, so the statement is refused for a caller without inventory.cost.view
  -- whenever the scan it would run (branches, dates, brought-forward amounts) holds a line of a restricted entry
  if private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, null, null, false) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  return private.report_statement(p_company_id, 'bs', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ---------------------------------------------------------------- public.report_general_ledger(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_general_ledger(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_acc public.accounts%rowtype;
  v_ids uuid[];
  v_sg int;
  v_cur boolean;
  v_pre numeric;
  v_dr numeric;
  v_cr numeric;
  v_cursor numeric;
  v_cpre numeric;
  v_crng numeric;
  v_ccur numeric;
  v_open numeric;
  v_copen numeric;
  v_rows jsonb;
  v_pnet numeric;
  v_pcs numeric;
  v_next jsonb;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'gl');
  if v_a.o_account is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'required')))::text;
  end if;
  select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_a.o_account;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- CC (R20 rule 5): the ledger of a cost-sensitive account is refused for a caller without inventory.cost.view
  if v_acc.is_cost_sensitive and not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  v_sg := case when v_acc.type in ('asset', 'expense') then 1 else -1 end;
  v_cur := v_acc.currency <> 'SDG';
  v_ids := array(select a.id from public.accounts a
                  where a.company_id = p_company_id and starts_with(a.code, v_acc.code));
  -- CC: lines of restricted entries are left out of both queries below (opening balance, totals, page, running balance); v_omit
  -- says whether any such line exists in the scan (the same account / branch / date scan as query 1): the flag of the result
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false);

  -- query 1: opening before `from`, the whole range, and everything up to the cursor
  select coalesce(sum(l.debit - l.credit) filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.entry_date >= v_a.o_from
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0)
    into v_pre, v_dr, v_cr, v_cursor, v_cpre, v_crng, v_ccur
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
   where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
     and l.entry_date <= v_a.o_to
     and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
          or not private.entry_cost_restricted(l.company_id, l.entry_id, null));

  v_open := v_pre + v_cursor;
  v_copen := v_cpre + v_ccur;

  -- query 2: the page (one probe row more than the limit tells whether there is a next page)
  with p as (
    select l.entry_id, e.number, l.entry_date, l.line_no, l.account_id, a.code, l.branch_id, e.source_type,
           e.description, l.memo, l.party_type, l.party_id, l.currency, l.amount_currency, l.debit, l.credit,
           l.counterparty_branch_id,
           case when l.debit > 0 then l.amount_currency else - l.amount_currency end as cs
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
      join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
     where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
       and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
       and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
            or not private.entry_cost_restricted(l.company_id, l.entry_id, null))
       and (v_a.o_after_date is null
            or (l.entry_date, e.number, l.line_no) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line))
     order by l.entry_date, e.number, l.line_no
     limit v_a.o_limit + 1),
  w as (
    select p.*, row_number() over (order by p.entry_date, p.number, p.line_no) as rn,
           sum(p.debit - p.credit) over (order by p.entry_date, p.number, p.line_no) as run,
           sum(p.cs) over (order by p.entry_date, p.number, p.line_no) as crun
      from p)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', t.entry_id, 'number', t.number, 'entry_date', t.entry_date, 'line_no', t.line_no,
           'account_id', t.account_id, 'account_code', t.code, 'branch_id', t.branch_id,
           'source_type', t.source_type, 'description', t.description, 'memo', t.memo,
           'party_type', t.party_type, 'party_id', t.party_id, 'currency', t.currency,
           'amount_currency', t.amount_currency, 'debit', t.debit, 'credit', t.credit,
           'balance', v_sg * (v_open + t.run), 'counterparty_branch_id', t.counterparty_branch_id)
           || case when v_cur then jsonb_build_object('balance_currency', v_sg * (v_copen + t.crun)) else '{}'::jsonb end
           order by t.rn) filter (where t.rn <= v_a.o_limit), '[]'::jsonb),
         coalesce(sum(t.debit - t.credit) filter (where t.rn <= v_a.o_limit), 0),
         coalesce(sum(t.cs) filter (where t.rn <= v_a.o_limit), 0),
         case when count(*) > v_a.o_limit
              then (select jsonb_build_object('entry_date', x.entry_date, 'number', x.number, 'line_no', x.line_no)
                      from w x where x.rn = v_a.o_limit) end
    into v_rows, v_pnet, v_pcs, v_next
    from w t;

  v_res := jsonb_build_object(
    'from', v_a.o_from, 'to', v_a.o_to, 'limit', v_a.o_limit,
    'account', jsonb_build_object('id', v_acc.id, 'code', v_acc.code, 'name_ar', v_acc.name_ar, 'name_en', v_acc.name_en,
                                  'type', v_acc.type, 'is_group', v_acc.is_group),
    'opening_balance', v_sg * v_open,
    'closing_balance', v_sg * (v_open + v_pnet),
    'rows', v_rows,
    'next', v_next,
    'totals', jsonb_build_object('opening', v_sg * v_pre, 'debit', v_dr, 'credit', v_cr, 'closing', v_sg * (v_pre + v_dr - v_cr)));
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  if v_cur then
    v_res := v_res || jsonb_build_object('currency', v_acc.currency,
                                         'opening_balance_currency', v_sg * v_copen,
                                         'closing_balance_currency', v_sg * (v_copen + v_pcs))
                   || jsonb_build_object('totals', v_res -> 'totals' || jsonb_build_object(
                        'opening_currency', v_sg * v_cpre, 'closing_currency', v_sg * (v_cpre + v_crng)));
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- public.report_cash_movement(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_cash_movement(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'cash');

  with boxes as (
    select ca.id, ca.account_id, ca.kind, ca.name, ca.currency, ca.branch_id, ca.is_active, a.code, b.name_ar as branch_name
      from public.cash_accounts ca
      join public.accounts a on a.company_id = ca.company_id and a.id = ca.account_id
      join public.branches b on b.company_id = ca.company_id and b.id = ca.branch_id
     where ca.company_id = p_company_id and ca.branch_id = any (v_a.o_branches)),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from boxes x), null, true, false)),
  r as (
    select x.*, coalesce(l.open_dr - l.open_cr, 0) as opening, coalesce(l.mov_dr, 0) as mdr, coalesce(l.mov_cr, 0) as mcr,
           coalesce(l.cur_open, 0) as c_open, coalesce(l.cur_in, 0) as c_in, coalesce(l.cur_out, 0) as c_out
      from boxes x left join led l on l.a_id = x.account_id
     where x.is_active or l.a_id is not null)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'cash_account_id', r.id, 'account_id', r.account_id, 'code', r.code, 'name', r.name, 'kind', r.kind,
               'currency', r.currency, 'branch_id', r.branch_id, 'branch_name', r.branch_name,
               'base_currency', 'SDG', 'opening', r.opening, 'in', r.mdr, 'out', r.mcr, 'closing', r.opening + r.mdr - r.mcr)
               || case when r.currency <> 'SDG'
                       then jsonb_build_object('currency_amounts', jsonb_build_object('currency', r.currency,
                              'opening', r.c_open, 'in', r.c_in, 'out', r.c_out, 'closing', r.c_open + r.c_in - r.c_out))
                       else '{}'::jsonb end
               order by r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'opening', coalesce(sum(r.opening), 0), 'in', coalesce(sum(r.mdr), 0), 'out', coalesce(sum(r.mcr), 0),
               'closing', coalesce(sum(r.opening + r.mdr - r.mcr), 0)))
    into v_res from r;
  -- CC (R20 rule 5): private.report_ledger left out the lines of restricted entries (a cash line of a stock purchase paid in cash
  -- is the cost of that stock); the result says so
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to,
              array(select ca.account_id from public.cash_accounts ca where ca.company_id = p_company_id and ca.branch_id = any (v_a.o_branches)),
              null, false);
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- public.report_tax(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_tax(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tax');

  with tx as (
    select a.id as account_id, 'output'::text as kind from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_output'
    union
    select m.account_id, 'output' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_output'
    union
    select t.account_out, 'output' from public.taxes t
     where t.company_id = p_company_id and t.account_out is not null
    union
    select a.id, 'input' from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_input'
    union
    select m.account_id, 'input' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_input'
    union
    select t.account_in, 'input' from public.taxes t
     where t.company_id = p_company_id and t.account_in is not null),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from tx x), null, false, false)),
  r as (
    select x.kind, a.id, a.code, a.name_ar, a.name_en, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.kind = 'output' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as net
      from tx x
      join public.accounts a on a.company_id = p_company_id and a.id = x.account_id
      left join led l on l.a_id = x.account_id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en, 'kind', r.kind,
               'debit', r.dr, 'credit', r.cr, 'net', r.net) order by (r.kind = 'input'), r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'output', coalesce(sum(r.net) filter (where r.kind = 'output'), 0),
               'input', coalesce(sum(r.net) filter (where r.kind = 'input'), 0),
               'net_payable', coalesce(sum(r.net) filter (where r.kind = 'output'), 0)
                              - coalesce(sum(r.net) filter (where r.kind = 'input'), 0)))
    into v_res from r;
  -- CC (R20 rule 5): private.report_ledger left out the lines of restricted entries (the tax of a stock purchase is a fixed share of
  -- its cost; an fx line may sit in an entry with a cost line); the result says so. The accounts scanned are the rows' accounts.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- public.report_fx_differences(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_fx_differences(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'fx');

  with acc as (
    select a.id, a.system_key, a.code, a.name_ar, a.name_en from public.accounts a
     where a.company_id = p_company_id and a.system_key in ('fx_gain', 'fx_loss')),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.id from acc x), null, false, false)),
  r as (
    select x.*, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.system_key = 'fx_gain' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as amount
      from acc x left join led l on l.a_id = x.id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'key', r.system_key, 'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en,
               'debit', r.dr, 'credit', r.cr, 'amount', r.amount) order by (r.system_key = 'fx_loss')), '[]'::jsonb),
           'totals', jsonb_build_object(
               'fx_gain', coalesce(sum(r.amount) filter (where r.system_key = 'fx_gain'), 0),
               'fx_loss', coalesce(sum(r.amount) filter (where r.system_key = 'fx_loss'), 0),
               'net', coalesce(sum(r.amount) filter (where r.system_key = 'fx_gain'), 0)
                      - coalesce(sum(r.amount) filter (where r.system_key = 'fx_loss'), 0)))
    into v_res from r;
  -- CC (R20 rule 5): private.report_ledger left out the lines of restricted entries (an fx line may sit in an entry that also holds a cost
  -- line); the result says so. The accounts scanned are the rows' accounts.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- public.report_interbranch(uuid, jsonb) (latest earlier body: 20261215000007, plus the marked CC additions)
create or replace function public.report_interbranch(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_ib uuid;
  v_all boolean;
  v_res jsonb;
  v_omit boolean;   -- CC
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'bs');
  select a.id into v_ib from public.accounts a where a.company_id = p_company_id and a.system_key = 'interbranch';
  select count(*) = cardinality(v_a.o_branches) into v_all from public.branches b where b.company_id = p_company_id;
  -- CC (R20 rule 5): the 1155 lines of a stock transfer carry its cost; lines of restricted entries are left out below
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, array[v_ib], null, false);

  with bal as (
    select l.branch_id as br, l.counterparty_branch_id as cp, sum(l.debit) - sum(l.credit) as b
      from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = v_ib
       and l.branch_id = any (v_a.o_branches) and l.entry_date <= v_a.o_to
       and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, array[v_ib], null, false))
            or not private.entry_cost_restricted(l.company_id, l.entry_id, null))
     group by l.branch_id, l.counterparty_branch_id
    having sum(l.debit) - sum(l.credit) <> 0),
  rws as (
    select x.br, x.cp, x.b, b1.name_ar as bn, b1.code as bc, b2.name_ar as cn, b2.code as cc
      from bal x
      join public.branches b1 on b1.company_id = p_company_id and b1.id = x.br
      join public.branches b2 on b2.company_id = p_company_id and b2.id = x.cp),
  -- unordered pairs of in-scope branches with a balance in either direction, branch_a = the lower code
  pk as (
    select distinct case when x.bc < x.cc then x.br else x.cp end as pa, case when x.bc < x.cc then x.cp else x.br end as pb,
           least(x.bc, x.cc) as pc, greatest(x.bc, x.cc) as qc
      from rws x
     where x.cp = any (v_a.o_branches)),
  prs as (
    select k.pa, k.pb, k.pc, k.qc,
           coalesce((select y.b from bal y where y.br = k.pa and y.cp = k.pb), 0) as ab,
           coalesce((select y.b from bal y where y.br = k.pb and y.cp = k.pa), 0) as ba
      from pk k)
  select jsonb_build_object(
           'as_of', v_a.o_to,
           'rows', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_id', r.br, 'branch_name', r.bn, 'counterparty_branch_id', r.cp, 'counterparty_name', r.cn,
                       'balance', r.b, 'side', case when r.b > 0 then 'debit' else 'credit' end)
                       order by r.bc collate "C", r.cc collate "C") from rws r), '[]'::jsonb),
           'pairs', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_a', p.pa, 'branch_b', p.pb, 'a_toward_b', p.ab, 'b_toward_a', p.ba, 'matched', p.ab + p.ba = 0)
                       order by p.pc collate "C", p.qc collate "C") from prs p), '[]'::jsonb),
           'totals', jsonb_build_object('company_balance', t.tb),
           'warnings', case when v_all and t.tb <> 0
                            then jsonb_build_array(jsonb_build_object('code', 'INTERBRANCH_NOT_ZERO', 'balance', t.tb,
                                   'side', case when t.tb > 0 then 'debit' else 'credit' end))
                            else '[]'::jsonb end)
    into v_res
    from (select coalesce(sum(z.b), 0) as tb from bal z) t;
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- public.audit_log_list(uuid, jsonb) (latest earlier body: 20261126045512, plus the marked CC additions)
create or replace function public.audit_log_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_limit int := 50;
  v_table text; v_action text;
  v_record uuid; v_user uuid;
  v_from timestamptz; v_to timestamptz;
  v_cur_at timestamptz; v_cur_id bigint;
  v_field text := 'filters';
  v_rows jsonb; v_count int; v_next jsonb;
  v_cost boolean;   -- CC
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');

  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    v_field := 'limit';
    if v_f ? 'limit' then
      if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
         or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 200 then
        raise exception 'x';
      end if;
      v_limit := (v_f ->> 'limit')::int;
    end if;
    v_field := 'table_name';  v_table  := nullif(v_f ->> 'table_name', '');
    v_field := 'action';      v_action := nullif(v_f ->> 'action', '');
    v_field := 'record_id';   v_record := nullif(v_f ->> 'record_id', '')::uuid;
    v_field := 'user_id';     v_user   := nullif(v_f ->> 'user_id', '')::uuid;
    v_field := 'from';        v_from   := nullif(v_f ->> 'from', '')::timestamptz;
    v_field := 'to';          v_to     := nullif(v_f ->> 'to', '')::timestamptz;
    v_field := 'cursor';
    if v_f ? 'cursor' and jsonb_typeof(v_f -> 'cursor') <> 'null' then
      v_cur_at := (v_f -> 'cursor' ->> 'occurred_at')::timestamptz;
      v_cur_id := (v_f -> 'cursor' ->> 'id')::bigint;
      if v_cur_at is null or v_cur_id is null then raise exception 'x'; end if;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', v_field, 'code', 'invalid')))::text;
  end;

  select coalesce(jsonb_agg(to_jsonb(t) order by t.occurred_at desc, t.id desc), '[]'::jsonb), count(*)
    into v_rows, v_count
    from (select l.* from audit.log l
           where l.company_id = p_company_id
             and (v_table is null or l.table_name = v_table)
             and (v_record is null or l.record_id = v_record)
             and (v_user is null or l.user_id = v_user)
             and (v_action is null or l.action = v_action)
             and (v_from is null or l.occurred_at >= v_from)
             and (v_to is null or l.occurred_at <= v_to)
             and (v_cur_at is null or (l.occurred_at, l.id) < (v_cur_at, v_cur_id))
             -- CC (R20 rule 6): a caller without inventory.cost.view gets no row that carries a line of a restricted entry: the rows
             -- of journal_lines (debit / credit) of a restricted entry, and the rows of journal_entries of a restricted entry
             -- (its post event carries the total) or whose old / new draft lines name a cost-sensitive account (a draft edited
             -- later keeps its earlier images hidden). Rows of every other table, and of unrestricted entries, are listed.
             and (v_cost
                  or l.table_name not in ('journal_entries', 'journal_lines')
                  or not (case when l.table_name = 'journal_lines'
                               then private.entry_cost_restricted(l.company_id, (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid, null)
                               else private.entry_cost_restricted(l.company_id, l.record_id, l.new_data -> 'draft_lines')
                                    or private.entry_cost_restricted(l.company_id, null, l.old_data -> 'draft_lines') end))
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;

revoke execute on function public.account_mapping_set(uuid, text, uuid, uuid), public.onboarding_create_company(jsonb),
  public.journal_reverse(uuid, uuid, text), public.report_trial_balance(uuid, jsonb), public.report_income_statement(uuid, jsonb),
  public.report_balance_sheet(uuid, jsonb), public.report_general_ledger(uuid, jsonb), public.report_cash_movement(uuid, jsonb),
  public.report_tax(uuid, jsonb), public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb),
  public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.account_mapping_set(uuid, text, uuid, uuid), public.onboarding_create_company(jsonb),
  public.journal_reverse(uuid, uuid, text), public.report_trial_balance(uuid, jsonb), public.report_income_statement(uuid, jsonb),
  public.report_balance_sheet(uuid, jsonb), public.report_general_ledger(uuid, jsonb), public.report_cash_movement(uuid, jsonb),
  public.report_tax(uuid, jsonb), public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb),
  public.audit_log_list(uuid, jsonb) to authenticated;
revoke execute on function private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean)
  from public, anon, authenticated;
