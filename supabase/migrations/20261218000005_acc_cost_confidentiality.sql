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
--    policy cannot read the table it guards (recursion), and it is one of the five RLS helpers API roles may execute (invariant 08). It
--    answers only for members of the company (no oracle for a foreign company).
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
--  * Fix round 1 (rulings R21 to R24, review of 6f5e4a8):
--    R21 opening balances: no opening row on goods_in_transit for anyone (system_account); a caller without the permission enters no row
--    on a cost-sensitive account and, while the company's opening data holds a restricted entry (private.opening_cost_restricted),
--    gets cost_restricted from opening_balances_validate / apply / undo, sees no opening_import_batches row (policy) and no
--    opening_apply event or batch row in audit_log_list: the 3214 balance and the batch results are built from restricted amounts.
--    R22 drafts: journal_post and journal_save_draft refuse (cost_restricted) a restricted draft that somebody else created or last saved, before any
--    content-dependent answer; the creator keeps his own draft and may READ it while he saved it last (journal_entries_select: draft,
--    created_by = caller and coalesce(updated_by, created_by) = caller).
--    R23 mapping: a cost key is mapped only by a holder of the permission, to an account of the right type (cogs / loss / adjust:
--    expense; goods_in_transit: asset), never a cash box nor an account with another system key (cost_account_type); the guard below
--    aborts the migration on an existing mapping that breaks this.
--    R24 report_tax is refused, never silently incomplete; the reports now test restricted entries with an inline NOT EXISTS (the
--    per-row helper call cost 19x on 13k lines); the policies keep the helper.
--  * Fix round 3 (re-review 2): opening_balances_validate reads the 3214 balance into a variable BEFORE its final guard (it was read
--    inside the return, a later snapshot); account_mapping_set refuses a non-cost key on a cost-sensitive account and a cost key on a
--    tax account; tax_upsert refuses a cost-sensitive account.
-- Redefined: tax_upsert, account_mapping_set, onboarding_create_company, journal_reverse, journal_post, journal_save_draft, private.opening_rows,
-- opening_balances_validate / apply / undo, private.report_ledger, report_trial_balance, report_income_statement, report_balance_sheet,
-- report_general_ledger, report_cash_movement, report_tax, report_fx_differences, report_interbranch, audit_log_list. Not redefined
-- (decision): fiscal_year_close (answers ids only), voucher_* and private.post_journal (they return no line and no amount).
set local lock_timeout = '5s';

-- ================================================================ the flag
alter table public.accounts add column is_cost_sensitive boolean not null default false;
alter table private.coa_templates add column is_cost_sensitive boolean not null default false;

-- Generated from docs/accounting/chart-of-accounts.csv (column is_cost_sensitive); scripts/__tests__/coa-template-drift.test.mjs keeps
-- the two identical: the rows of the five keys (1141, 1142, 5111, 5113, 5114), in both charts.
update private.coa_templates set is_cost_sensitive = true
 where system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust');

-- ================================================================ guard: existing cost-key mappings (R23)
-- account_mapping_set now refuses to map cogs / inventory_loss / inventory_adjust to anything but an expense account and
-- goods_in_transit to anything but an asset account, and none of them to a cash box; the backfill below would flag whatever those
-- keys point at, so a conflicting existing mapping (a cash box flagged cost-sensitive would hide every cash entry from restricted
-- callers) aborts the migration and names every company, account and key; nothing is applied. The conditions are the RPC's: type, cash
-- box, another system key, another key's mapping at any level, a tax input / output account. (inventory is covered by the Task CA guard.) Clean data changes nothing and writes nothing. Relies on the file running as ONE transaction, like the Task CA guard.
-- ==== BEGIN GUARD T003-CC ====
do $$
declare
  v_msg text;
begin
  select string_agg(format('company %s, account %s, %s on %s', a.company_id, a.code, m.key,
                           case when exists (select 1 from public.cash_accounts c where c.company_id = a.company_id and c.account_id = a.id)
                                then 'a cash box'
                                when a.type <> case when m.key = 'goods_in_transit' then 'asset' else 'expense' end
                                then 'an account of type ' || a.type
                                else 'an account that serves another role' end), '; ' order by a.company_id, a.code, m.key)
    into v_msg
    from public.account_mappings m
    join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
   where m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
     and (a.type <> case when m.key = 'goods_in_transit' then 'asset' else 'expense' end
          or exists (select 1 from public.cash_accounts c where c.company_id = a.company_id and c.account_id = a.id)
          or (a.system_key is not null and a.system_key <> m.key)
          or exists (select 1 from public.account_mappings m2
                      where m2.company_id = m.company_id and m2.account_id = m.account_id and m2.key <> m.key)
          or exists (select 1 from public.taxes t
                      where t.company_id = m.company_id and m.account_id in (t.account_in, t.account_out)));
  if v_msg is not null then
    raise exception 'cost account conflict: %', v_msg;
  end if;
end $$;
-- ==== END GUARD T003-CC ====

-- ================================================================ backfill of existing companies
-- The accounts of the five system keys (unique per company, so the key identifies the template row) and whatever account is TODAY
-- the target of a mapping of one of the five keys, company or branch level (a company that re-mapped a key before this migration
-- keeps the history of the role). Idempotent: only rows still false are updated, so a second run changes nothing (CI job db-upgrade
-- runs exactly this statement again between the BEGIN / END markers and requires UPDATE 0). The audit trigger of accounts is
-- switched off around the statement only: this is a one-off classification of existing rows, not a user's edit, and it must not write
-- one audit row per flagged account with no user. updated_at is left as it was. The trigger disable relies on this file running as ONE
-- transaction (psql -1, supabase db push): the disabled state is transactional, invisible to other sessions and rolled back with an
-- abort. No session setting that audit_trigger honours exists in this codebase (it reads only the mizan.* context ids), so none is used.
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
  -- only a member of the company gets an answer: the function is executable by API roles (the policies run as the caller) and must be
  -- no oracle for another company's entries or accounts
  -- (the membership test comes last: it is evaluated only for an entry that is restricted, so the plain rows pay nothing for it)
  select (exists (select 1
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
            else false end)
         and private.is_member(p_company);
$$;

-- ================================================================ private.opening_cost_restricted
-- True when the caller lacks inventory.cost.view AND the company's opening data holds a restricted entry: an opening entry (source
-- 'opening', any status, so an undone import counts) or any entry with a line on the opening balance account (3214, the account every
-- opening figure is built from) that is restricted (private.entry_cost_restricted, live: a later re-map restricts earlier entries).
-- Used by the opening_import_batches select policy (which cannot read the journal tables as the caller), the three opening RPCs and
-- audit_log_list; executable by authenticated like the other policy helpers; answers only for members.
create or replace function private.opening_cost_restricted(p_company uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  -- driven from the opening balance account's lines (index journal_lines_account_date_idx: company_id, account_id) and from the
  -- opening entries (unique index journal_entries_source_uq: company_id, source_type, ...), not from every entry of the company
  select private.is_member(p_company)
         and not private.has_permission(p_company, 'inventory.cost.view')
         and (exists (select 1
                        from public.journal_lines o
                       where o.company_id = p_company
                         and o.account_id = (select a.id from public.accounts a where a.company_id = p_company and a.system_key = 'opening_balance')
                         and private.entry_cost_restricted(o.company_id, o.entry_id, null))
              or exists (select 1
                           from public.journal_entries e
                          where e.company_id = p_company and e.source_type = 'opening'
                            and private.entry_cost_restricted(e.company_id, e.id, null)));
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

revoke execute on function private.entry_cost_restricted(uuid, uuid, jsonb), private.opening_cost_restricted(uuid),
  private.report_scope_restricted(uuid, uuid[], date, date, uuid[], text[], boolean) from public, anon, authenticated;
grant execute on function private.entry_cost_restricted(uuid, uuid, jsonb), private.opening_cost_restricted(uuid) to authenticated;

-- ================================================================ the two select policies
-- Every existing condition stays; the cost rule is added. The caller's permission is read ONCE per statement: the company ids where he
-- holds inventory.cost.view are an uncorrelated array sub-select (an InitPlan), so a permitted caller pays no per-row sub-query for it;
-- the restricted test is evaluated only for the other rows (OR short-circuits), per row.
-- journal_entries: a restricted DRAFT is also readable by its creator (R22: he keeps full use of it; once posted, the rule applies).
-- journal_lines needs no such branch: a draft has no journal_lines (its lines are the JSON column).
alter policy journal_entries_select on public.journal_entries using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and (company_id = any (array(select m.company_id from public.company_members m
                                    where m.user_id = (select auth.uid()) and m.status = 'active'
                                      and private.has_permission(m.company_id, 'inventory.cost.view')))
       -- the creator reads a restricted draft only while he saved it last (updated_by is null until somebody edits it)
       or (status = 'draft' and created_by = (select auth.uid()) and coalesce(updated_by, created_by) = (select auth.uid()))
       or not private.entry_cost_restricted(company_id, id, draft_lines)));
alter policy journal_lines_select on public.journal_lines using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and (company_id = any (array(select m.company_id from public.company_members m
                                    where m.user_id = (select auth.uid()) and m.status = 'active'
                                      and private.has_permission(m.company_id, 'inventory.cost.view')))
       or not private.entry_cost_restricted(company_id, entry_id, null)));

-- opening_import_batches: while the company's opening data holds a restricted entry, a caller without the permission reads no batch (the
-- result of every batch carries the company's 3214 balance, restricted amounts included). Every other condition is kept as it was.
alter policy opening_import_batches_select on public.opening_import_batches using (
  (select private.has_permission(company_id, 'accounting.opening'))
  and exists (select 1 from public.company_members m
               where m.company_id = opening_import_batches.company_id and m.user_id = (select auth.uid())
                 and m.status = 'active' and (m.all_branches or m.role = 'owner'))
  and not (select private.opening_cost_restricted(company_id)));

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
  if p_key not in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') and v_acc.is_cost_sensitive then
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
          or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive))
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
          or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive));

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
            or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive))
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
  -- CC (R20 rule 5, ruling R24): the tax of a stock purchase is a fixed share of its cost, and a filing from a silently incomplete
  -- tax report is worse than none: when private.report_ledger would leave out a line of a restricted entry (the rows' accounts are
  -- the accounts it scans), the report is refused for a caller without inventory.cost.view.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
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
  -- CC (R20 rule 5): private.report_ledger left out the lines of restricted entries (an fx line may sit in an entry that also holds a
  -- cost line); the result says so. The accounts scanned are the rows' accounts.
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
            or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive))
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
             -- CC (R21): while the company's opening data holds a restricted entry, the opening import batches (their result carries the
             -- 3214 balance) and the opening_apply events (opening_balance, difference) are not listed to a caller without the permission
             -- (the opening test is evaluated inside this statement, in its snapshot, once: an uncorrelated sub-select)
             and ((select not private.opening_cost_restricted(p_company_id))
                  or (l.table_name <> 'opening_import_batches' and l.action <> 'opening_apply'))
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;

-- ---------------------------------------------------------------- public.tax_upsert(uuid, jsonb) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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
          or v_acc.is_cost_sensitive   -- CC (fix round 3): no cost account (the role would hide every document that carries the tax)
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

-- ---------------------------------------------------------------- public.journal_post(uuid, uuid) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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

  -- CC (R22): a restricted draft that somebody else created or last saved is not for a caller without inventory.cost.view: no posting, and no
  -- content-dependent answer either (UNBALANCED_ENTRY would carry the totals). The creator keeps full use of his own draft.
  if (v_e.created_by is distinct from auth.uid() or coalesce(v_e.updated_by, v_e.created_by) is distinct from auth.uid())
     and not private.has_permission(p_company_id, 'inventory.cost.view')
     and private.entry_cost_restricted(p_company_id, v_e.id, v_e.draft_lines) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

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

-- ---------------------------------------------------------------- public.journal_save_draft(uuid, jsonb) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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

  -- CC (R22): an existing restricted draft of somebody else is not overwritten by a caller without inventory.cost.view (and answers
  -- nothing about its content); the creator keeps full use of his own draft
  if v_id is not null
     and (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
     and not private.has_permission(p_company_id, 'inventory.cost.view')
     and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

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
      -- CC (R22): a replay never says anything about a restricted entry that somebody else created
      if (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
         and not private.has_permission(p_company_id, 'inventory.cost.view')
         and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
      end if;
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

-- ---------------------------------------------------------------- private.opening_rows(uuid, jsonb) (latest earlier body: 20261218000002 (T003 CA), plus the marked CC additions)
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
      -- CC (R21 b): a caller without inventory.cost.view enters no row on a cost-sensitive account (nothing is written)
      if v_acc.is_cost_sensitive and not private.has_permission(p_company, 'inventory.cost.view') then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
      end if;
      if v_acc.is_group then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'group');
      elsif not v_acc.is_active then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'inactive');
      elsif v_acc.is_control then
        -- CA: control accounts (1141 / 1131 / 2111 / 1133) are fed by documents and the customer / supplier / stock screens
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'control_account');
      elsif v_acc.system_key = 'goods_in_transit'
            or exists (select 1 from public.account_mappings m
                        where m.company_id = p_company and m.key = 'goods_in_transit' and m.account_id = v_acc.id) then
        -- CC (R21 a): goods in transit (the key's account and every account it is mapped to) is fed by the stock transfers only
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'system_account');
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

-- ---------------------------------------------------------------- public.opening_balances_validate(uuid, jsonb) (latest earlier body: 20261216000003 (T002C), plus the marked CC additions)
create or replace function public.opening_balances_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_res jsonb;
  v_errors jsonb;
  v_bid uuid;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_end date;
  v_today date;
  v_pending boolean := false;
  v_net numeric;
  v_bal numeric;
  v_ob numeric;   -- CC (fix round 3): the 3214 balance of the batch form, read before the final guard
  v_warn jsonb := '[]'::jsonb;
  -- T002B
  v_batch boolean := jsonb_typeof(p_rows) = 'object'
                     and (p_rows ? 'import_id' or p_rows ? 'batch_no' or p_rows ? 'batch_count' or p_rows ? 'rows');
  v_shape jsonb := '[]'::jsonb;
  v_rows jsonb := p_rows;
  v_import uuid;
  v_no int;
  v_count int;
  v_prev public.opening_import_batches%rowtype;
  v_first public.opening_import_batches%rowtype;
  v_applied int := 0;
  v_state text;
  v_mine uuid[] := '{}';
  v_conflict jsonb := '[]'::jsonb;
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
begin
  perform private.authorize(p_company_id, 'accounting.opening', null, false);

  -- T002B: the batch form's shape
  if v_batch then
    begin
      if jsonb_typeof(p_rows -> 'import_id') is distinct from 'string' then raise exception 'x'; end if;
      v_import := (p_rows ->> 'import_id')::uuid;
    exception when others then
      v_shape := v_shape || jsonb_build_object('field', 'import_id', 'code', 'invalid');
    end;
    if jsonb_typeof(p_rows -> 'batch_count') is not distinct from 'number'
       and (p_rows ->> 'batch_count')::numeric between 1 and 50
       and (p_rows ->> 'batch_count')::numeric = trunc((p_rows ->> 'batch_count')::numeric) then
      v_count := (p_rows ->> 'batch_count')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_count', 'code', 'invalid');
    end if;
    if jsonb_typeof(p_rows -> 'batch_no') is not distinct from 'number'
       and (p_rows ->> 'batch_no')::numeric between 1 and coalesce(v_count, 50)
       and (p_rows ->> 'batch_no')::numeric = trunc((p_rows ->> 'batch_no')::numeric) then
      v_no := (p_rows ->> 'batch_no')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_no', 'code', 'invalid');
    end if;
    v_rows := p_rows -> 'rows';
    if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
      v_shape := v_shape || jsonb_build_object('field', 'rows', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_shape) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_shape)::text;
    end if;
  end if;

  -- CC (R21 b): the opening data of the company holds a restricted entry (an entry on a cost-sensitive account that is an opening
  -- entry or touches the opening balance): every figure these functions answer (opening_balance, difference, the OPENING_NOT_ZERO
  -- balance, a stored batch result) is built from the 3214 balance, so a caller without inventory.cost.view gets none of them
  if private.opening_cost_restricted(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  v_res := private.opening_rows(p_company_id, v_rows);
  for v_bid in select (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'accounting.opening', v_bid, false);
  end loop;
  v_errors := v_res -> 'errors';

  -- the fiscal year is only looked up, never created here. When there is none yet and today falls in the calendar year
  -- right after the latest one, apply will create it (ensure_fiscal_year): the result says so with fiscal_year_pending.
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;
  select f.id, f.start_date, f.end_date into v_fy, v_date, v_end from public.fiscal_years f
   where f.company_id = p_company_id and f.start_date <= v_today and f.end_date >= v_today;
  if v_fy is null then
    if exists (select 1 from public.fiscal_years f where f.company_id = p_company_id
               having max(f.end_date) = make_date(extract(year from v_today)::int - 1, 12, 31)) then
      v_pending := true;
      v_date := make_date(extract(year from v_today)::int, 1, 1);
    else
      v_errors := v_errors || jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period');
    end if;
  end if;

  -- T002C: an import of an earlier fiscal year that stopped before its last batch
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < v_today
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;

  -- T002B: the state of the import (read only)
  if v_batch then
    select * into v_first from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import order by b.batch_no limit 1;
    if found then
      if v_first.undone_at is not null or v_first.created_by is distinct from auth.uid()
         or (v_first.fiscal_year_id is distinct from v_fy
             and v_import is distinct from v_inc_import) then   -- T002C: that import is reported below
        v_conflict := v_conflict || jsonb_build_object('field', 'import_id', 'code', 'conflict');
      elsif v_first.batch_count <> v_count then
        v_conflict := v_conflict || jsonb_build_object('field', 'batch_count', 'code', 'conflict');
      end if;
      select count(*)::int, coalesce(array_agg(b.entry_id), '{}') into v_applied, v_mine
        from public.opening_import_batches b
       where b.company_id = p_company_id and b.import_id = v_import and b.undone_at is null;
    end if;
    select * into v_prev from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import and b.batch_no = v_no;
    if found and jsonb_array_length(v_conflict) = 0 then
      if v_prev.row_count <> jsonb_array_length(v_rows) or v_prev.rows_md5 <> md5(v_rows::text) then
        v_conflict := v_conflict || jsonb_build_object('field', 'import_id', 'code', 'conflict');
      end if;
      v_state := 'replay';
    elsif v_no = v_applied + 1 then
      v_state := 'next';
    else
      v_state := 'out_of_order';
    end if;
    v_errors := v_errors || v_conflict;
  end if;

  -- T002C: refused while an earlier year's import is incomplete, except a replay of one of its applied batches
  if v_inc_import is not null and not (v_batch and v_import = v_inc_import and v_state = 'replay') then
    v_errors := v_errors || jsonb_build_object('field', 'opening', 'code', 'incomplete_previous_year', 'fiscal_year', v_inc_start,
                             'applied', v_inc_applied, 'batch_count', v_inc_count);
  end if;

  v_net := (v_res ->> 'net')::numeric;
  if jsonb_array_length(v_errors) = 0 and (not v_batch or (v_state = 'next' and v_no = v_count)) then
    select coalesce(sum(l.debit - l.credit), 0) - v_net into v_bal
      from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
    if v_bal <> 0 then
      v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', v_bal,
                                                     'side', case when v_bal > 0 then 'debit' else 'credit' end));
    end if;
  end if;

  -- CC (fix round 3, I-N1b): the batch form's company-wide 3214 balance, read here (it was a sub-select inside the return)
  if v_batch then
    select coalesce(sum(l.debit - l.credit), 0) into v_ob from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
  end if;

  -- CC (R21 b, re-review I-N1 / I-N1b): the same guard again, AFTER the last read of an amount. The first check and the reads are
  -- separate statements, each with its own snapshot (READ COMMITTED), so a restricted entry committed in between would otherwise
  -- reach the 3214 figures. A restriction never goes away (flags are sticky, lines immutable), so a check that runs after the last
  -- read is sound: what was read before it was read in a snapshot no later than the guard's, and if the guard passes the entry
  -- was not committed in a snapshot that precedes it. Hence NO amount-bearing statement may follow this guard: the return below
  -- uses variables only (a read inside the return would be a later snapshot). The refusal aborts the call: nothing stored (apply:
  -- the entry, the batch result and the audit event roll back).
  if private.opening_cost_restricted(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  return jsonb_build_object(
    'valid', jsonb_array_length(v_errors) = 0,
    'errors', v_errors,
    'entry_date', v_date,
    'fiscal_year_pending', v_pending,
    'rows', (v_res ->> 'rows')::int,
    'difference', case when jsonb_array_length(v_errors) = 0 then v_net end,
    -- T002B: every posted opening entry of the year counts, except the entries of this import
    'already_applied', v_fy is not null and exists (
      select 1 from public.journal_entries e
       where e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
         and e.entry_date between v_date and v_end and not (e.id = any (v_mine))),
    'warnings', v_warn)
    || case when v_batch then jsonb_build_object('import', jsonb_build_object(
         'import_id', v_import, 'batch_no', v_no, 'batch_count', v_count, 'applied', v_applied,
         'expected', v_applied + 1, 'state', v_state,
         -- the company's balance of 3214 now: the app adds up every batch's difference and shows the would-be
         -- OPENING_NOT_ZERO before applying, as the single-entry check did. Returned in the batch form only (the
         -- array result is unchanged) and also when the rows have errors or the import conflicts: it is the same
         -- company-wide figure the OPENING_NOT_ZERO warning (balance - difference) already gives any caller who
         -- passed authorize(accounting.opening) above, so nothing new is revealed.
         'opening_balance', v_ob))
       else '{}'::jsonb end;
end $$;

-- ---------------------------------------------------------------- public.opening_balances_apply(uuid, jsonb) (latest earlier body: 20261216000003 (T002C), plus the marked CC additions)
create or replace function public.opening_balances_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_res jsonb;
  v_bid uuid;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_end date;
  v_net numeric;
  v_bal numeric;
  v_entry uuid;
  v_number text;
  v_warn jsonb := '[]'::jsonb;
  -- T002B
  v_batch boolean := jsonb_typeof(p_rows) = 'object'
                     and (p_rows ? 'import_id' or p_rows ? 'batch_no' or p_rows ? 'batch_count' or p_rows ? 'rows');
  v_shape jsonb := '[]'::jsonb;
  v_rows jsonb := p_rows;
  v_import uuid;
  v_no int;
  v_count int;
  v_md5 text;
  v_prev public.opening_import_batches%rowtype;
  v_first public.opening_import_batches%rowtype;
  v_applied int := 0;
  v_result jsonb;
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
begin
  perform private.authorize(p_company_id, 'accounting.opening');

  if not v_batch then
    perform private.hit('c:' || p_company_id::text || ':opening_balances_apply', 10, 3600);
  else
    -- T002B: the batch form's shape (same rules as opening_balances_validate)
    begin
      if jsonb_typeof(p_rows -> 'import_id') is distinct from 'string' then raise exception 'x'; end if;
      v_import := (p_rows ->> 'import_id')::uuid;
    exception when others then
      v_shape := v_shape || jsonb_build_object('field', 'import_id', 'code', 'invalid');
    end;
    if jsonb_typeof(p_rows -> 'batch_count') is not distinct from 'number'
       and (p_rows ->> 'batch_count')::numeric between 1 and 50
       and (p_rows ->> 'batch_count')::numeric = trunc((p_rows ->> 'batch_count')::numeric) then
      v_count := (p_rows ->> 'batch_count')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_count', 'code', 'invalid');
    end if;
    if jsonb_typeof(p_rows -> 'batch_no') is not distinct from 'number'
       and (p_rows ->> 'batch_no')::numeric between 1 and coalesce(v_count, 50)
       and (p_rows ->> 'batch_no')::numeric = trunc((p_rows ->> 'batch_no')::numeric) then
      v_no := (p_rows ->> 'batch_no')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_no', 'code', 'invalid');
    end if;
    v_rows := p_rows -> 'rows';
    if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
      v_shape := v_shape || jsonb_build_object('field', 'rows', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_shape) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_shape)::text;
    end if;
    v_md5 := md5(v_rows::text);   -- jsonb text is canonical (key order, spacing)
  end if;

  -- T002B: one opening import at a time per company (apply and undo)
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  -- CC (R21 b): the opening data of the company holds a restricted entry (an entry on a cost-sensitive account that is an opening
  -- entry or touches the opening balance): every figure these functions answer (opening_balance, difference, the OPENING_NOT_ZERO
  -- balance, a stored batch result) is built from the 3214 balance, so a caller without inventory.cost.view gets none of them
  if private.opening_cost_restricted(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  if v_batch then
    -- T002B: the import so far (any batch, undone or not)
    select * into v_first from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import order by b.batch_no limit 1;
    if found then
      if v_first.undone_at is not null or v_first.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
      elsif v_first.batch_count <> v_count then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'batch_count', 'code', 'conflict')))::text;
      end if;
    end if;

    -- T002B: replay of an applied batch
    select * into v_prev from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import and b.batch_no = v_no;
    if found then
      if v_prev.row_count <> jsonb_array_length(v_rows) or v_prev.rows_md5 <> v_md5 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
      end if;
      -- the caller's scope over the stored entry's branches, as the first apply required
      for v_bid in select distinct l.branch_id from public.journal_lines l
                    where l.company_id = p_company_id and l.entry_id = v_prev.entry_id loop
        perform private.authorize(p_company_id, 'accounting.opening', v_bid);
      end loop;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;

    select count(*)::int into v_applied from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import;
    if v_no <> v_applied + 1 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'batch_no', 'code', 'out_of_order', 'expected', v_applied + 1)))::text;
    end if;
    if v_no = 1 then
      perform private.hit('c:' || p_company_id::text || ':opening_balances_apply', 10, 3600);
    end if;
  end if;

  -- T002C: no new opening (array or batch, and no later batch of the old import) while an import of an earlier fiscal
  -- year is incomplete. Placed AFTER the replay return: a lost-answer resend of an already committed batch of that old
  -- import still gets its stored result; only new postings are refused.
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < (select (now() at time zone c.timezone)::date from public.companies c where c.id = p_company_id)
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;
  if v_inc_import is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening', 'code', 'incomplete_previous_year', 'fiscal_year', v_inc_start,
                             'applied', v_inc_applied, 'batch_count', v_inc_count)))::text;
  end if;

  v_res := private.opening_rows(p_company_id, v_rows);
  for v_bid in select (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'accounting.opening', v_bid);
  end loop;
  if jsonb_array_length(v_res -> 'errors') > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_res -> 'errors')::text;
  end if;

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_fy := private.ensure_fiscal_year(p_company_id, (now() at time zone v_tz)::date);
  if v_fy is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period')))::text;
  end if;
  select f.start_date, f.end_date into v_date, v_end from public.fiscal_years f where f.company_id = p_company_id and f.id = v_fy;

  -- T002B: one opening per year: posted opening entries of the year other than this import's => the engine's DUPLICATE
  if v_batch and v_first.fiscal_year_id is not null and v_first.fiscal_year_id <> v_fy then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
  end if;
  if exists (select 1 from public.journal_entries e
              where e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
                and e.entry_date between v_date and v_end
                and not (v_batch and exists (select 1 from public.opening_import_batches b
                                              where b.company_id = p_company_id and b.import_id = v_import
                                                and b.entry_id = e.id and b.undone_at is null))) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'source_id')::text;
  end if;

  v_entry := private.post_journal(p_company_id, (v_res -> 'lines' -> 0 ->> 'branch_id')::uuid, v_date, 'opening',
                                  case when v_batch then md5(v_import::text || ':' || v_no)::uuid else v_fy end,   -- T002B
                                  case when v_batch and v_count > 1
                                       then 'الأرصدة الافتتاحية — الدفعة ' || v_no || ' من ' || v_count
                                       else 'الأرصدة الافتتاحية' end,
                                  v_res -> 'lines');
  select e.number into v_number from public.journal_entries e where e.company_id = p_company_id and e.id = v_entry;

  v_net := (v_res ->> 'net')::numeric;
  select coalesce(sum(l.debit - l.credit), 0) into v_bal
    from public.journal_lines l
   where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
  if v_batch and v_no < v_count then
    -- T002B: the import is not complete; the 3214 warning waits for the last batch
    v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_INCOMPLETE', 'applied', v_no, 'batch_count', v_count));
  elsif v_bal <> 0 then
    v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', v_bal,
                                                   'side', case when v_bal > 0 then 'debit' else 'credit' end));
  end if;

  perform private.audit_event(p_company_id, 'opening_apply', 'journal_entries', v_entry, v_number,
    jsonb_build_object('fiscal_year_id', v_fy, 'entry_date', v_date, 'rows', (v_res ->> 'rows')::int,
                       'difference', v_net, 'opening_balance', v_bal)
    || case when v_batch then jsonb_build_object('import_id', v_import, 'batch_no', v_no, 'batch_count', v_count)
            else '{}'::jsonb end);

  v_result := jsonb_build_object('entry_id', v_entry, 'entry_date', v_date, 'number', v_number,
                                 'lines', jsonb_array_length(v_res -> 'lines'), 'difference', v_net, 'warnings', v_warn);
  if v_batch then
    v_result := v_result || jsonb_build_object('import', jsonb_build_object(
      'import_id', v_import, 'batch_no', v_no, 'batch_count', v_count, 'complete', v_no = v_count));
    insert into public.opening_import_batches (company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count,
                                               rows_md5, entry_id, result, created_by)
    values (p_company_id, v_fy, v_import, v_no, v_count, jsonb_array_length(v_rows), v_md5, v_entry, v_result, auth.uid());
  end if;
  -- CC (R21 b, re-review I-N1 / I-N1b): the same guard again, AFTER the last read of an amount. The first check and the reads are
  -- separate statements, each with its own snapshot (READ COMMITTED), so a restricted entry committed in between would otherwise
  -- reach the 3214 figures. A restriction never goes away (flags are sticky, lines immutable), so a check that runs after the last
  -- read is sound: what was read before it was read in a snapshot no later than the guard's, and if the guard passes the entry
  -- was not committed in a snapshot that precedes it. Hence NO amount-bearing statement may follow this guard: the return below
  -- uses variables only (a read inside the return would be a later snapshot). The refusal aborts the call: nothing stored (apply:
  -- the entry, the batch result and the audit event roll back).
  if private.opening_cost_restricted(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  return v_result;
end $$;

-- ---------------------------------------------------------------- public.opening_balances_undo(uuid, text) (latest earlier body: 20261216000003 (T002C), plus the marked CC additions)
create or replace function public.opening_balances_undo(p_company_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_tz text;
  v_fy uuid;
  v_start date;
  v_end date;
  v_e record;
  v_bid uuid;
  v_ids uuid[] := '{}';
  v_rev uuid[] := '{}';
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
begin
  -- the owner, as fiscal_period_reopen requires it
  v_member := private.authorize(p_company_id, 'accounting.opening');
  if not exists (select 1 from public.company_members m
                  where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  -- CC (R21 b): the opening data of the company holds a restricted entry (an entry on a cost-sensitive account that is an opening
  -- entry or touches the opening balance): every figure these functions answer (opening_balance, difference, the OPENING_NOT_ZERO
  -- balance, a stored batch result) is built from the 3214 balance, so a caller without inventory.cost.view gets none of them
  if private.opening_cost_restricted(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  perform private.hit('c:' || p_company_id::text || ':opening_balances_undo', 10, 3600);
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  -- T002C: an incomplete import of an earlier fiscal year comes first
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < (now() at time zone v_tz)::date
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;
  if v_inc_import is not null then
    if v_inc_status = 'closed' then
      -- a closed year is final: nothing is reopened (the engine would refuse the reversal date the same way)
      raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
        detail = jsonb_build_object('date', v_inc_start, 'reason', 'year_closed')::text;
    end if;
    v_fy := v_inc_fy;
    v_start := v_inc_start;
    v_end := v_inc_end;
  else
    select f.id, f.start_date, f.end_date into v_fy, v_start, v_end from public.fiscal_years f
     where f.company_id = p_company_id and f.start_date <= (now() at time zone v_tz)::date
       and f.end_date >= (now() at time zone v_tz)::date;
  end if;

  for v_e in
    select e.id, e.branch_id, e.entry_date from public.journal_entries e
     where v_fy is not null and e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
       and e.entry_date between v_start and v_end
       -- T002C: for the earlier year, only that import's entries (a complete import of that year is never touched)
       and (v_inc_import is null or e.id in (select b.entry_id from public.opening_import_batches b
                                              where b.company_id = p_company_id and b.import_id = v_inc_import
                                                and b.undone_at is null))
     order by e.posted_at, e.number
  loop
    for v_bid in
      select v_e.branch_id
      union
      select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_e.id
    loop
      perform private.authorize(p_company_id, 'accounting.opening', v_bid);
    end loop;
    v_ids := v_ids || v_e.id;
    -- the engine allows the opening reversal only through this flag; its reason is capped at 400 characters
    v_rev := v_rev || private.reverse_journal(p_company_id, v_e.id, v_e.entry_date, left(v_reason, 400), true);
  end loop;

  if cardinality(v_ids) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening', 'code', 'nothing_to_undo')))::text;
  end if;

  update public.opening_import_batches b
     set undone_at = now(), undone_by = auth.uid()
   where b.company_id = p_company_id and b.undone_at is null
     and (case when v_inc_import is not null then b.import_id = v_inc_import else b.fiscal_year_id = v_fy end);   -- T002C

  perform private.audit_event(p_company_id, 'opening_undo', 'fiscal_years', v_fy, null,
    jsonb_build_object('reason', v_reason, 'entry_ids', to_jsonb(v_ids), 'reversal_ids', to_jsonb(v_rev),
                       'fiscal_year', v_start, 'previous_year_import', v_inc_import));   -- T002C

  return jsonb_build_object('reversed', cardinality(v_ids), 'entry_ids', to_jsonb(v_ids), 'fiscal_year', v_start);   -- T002C
end $$;

revoke execute on function public.tax_upsert(uuid, jsonb), public.account_mapping_set(uuid, text, uuid, uuid), public.onboarding_create_company(jsonb),
  public.journal_reverse(uuid, uuid, text), public.journal_post(uuid, uuid), public.journal_save_draft(uuid, jsonb),
  public.opening_balances_validate(uuid, jsonb), public.opening_balances_apply(uuid, jsonb), public.opening_balances_undo(uuid, text),
  public.report_trial_balance(uuid, jsonb), public.report_income_statement(uuid, jsonb),
  public.report_balance_sheet(uuid, jsonb), public.report_general_ledger(uuid, jsonb), public.report_cash_movement(uuid, jsonb),
  public.report_tax(uuid, jsonb), public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb),
  public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.tax_upsert(uuid, jsonb), public.account_mapping_set(uuid, text, uuid, uuid), public.onboarding_create_company(jsonb),
  public.journal_reverse(uuid, uuid, text), public.journal_post(uuid, uuid), public.journal_save_draft(uuid, jsonb),
  public.opening_balances_validate(uuid, jsonb), public.opening_balances_apply(uuid, jsonb), public.opening_balances_undo(uuid, text),
  public.report_trial_balance(uuid, jsonb), public.report_income_statement(uuid, jsonb),
  public.report_balance_sheet(uuid, jsonb), public.report_general_ledger(uuid, jsonb), public.report_cash_movement(uuid, jsonb),
  public.report_tax(uuid, jsonb), public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb),
  public.audit_log_list(uuid, jsonb) to authenticated;
revoke execute on function private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean),
  private.opening_rows(uuid, jsonb) from public, anon, authenticated;
