-- Database invariants (TRD 06 §2 / TRD 07). Definitions only; runtests() executes them.
-- Each check reports offending object names (empty string = pass).
-- 3-7 inspect only schemas public and private and pass vacuously when nothing exists.

-- 1: RLS enabled and forced on every public table
create or replace function tests.test_invariants_01_rls_forced()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and not (c.relrowsecurity and c.relforcerowsecurity)),
    '', 'RLS enabled+forced on every public table');
end $$;

-- 2: no policy for public/anon in public
create or replace function tests.test_invariants_02_no_anon_policies()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(tablename || '.' || policyname, ', '), '')
       from pg_policies
      where schemaname = 'public' and roles && array['public', 'anon']::name[]),
    '', 'no policies for public/anon');
end $$;

-- 3: every foreign key has an index whose leading columns are the FK columns
create or replace function tests.test_invariants_03_fk_indexed()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.conrelid::regclass || '.' || c.conname, ', ' order by c.conname collate "C"), '')
       from pg_constraint c join pg_namespace n on n.oid = c.connamespace
      where c.contype = 'f' and n.nspname in ('public', 'private')
        and not exists (
          select 1 from pg_index i
           where i.indrelid = c.conrelid and i.indpred is null
             and (string_to_array(i.indkey::text, ' ')::int2[])[1:cardinality(c.conkey)] = c.conkey)),
    '', 'every foreign key is indexed');
end $$;

-- 4: every table with company_id has an index starting with company_id
create or replace function tests.test_invariants_04_company_id_indexed()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.oid::regclass::text, ', ' order by c.relname collate "C"), '')
       from pg_class c
       join pg_namespace n on n.oid = c.relnamespace
       join pg_attribute a on a.attrelid = c.oid and a.attname = 'company_id' and not a.attisdropped
      where n.nspname in ('public', 'private') and c.relkind in ('r', 'p')
        and not exists (
          select 1 from pg_index i
           where i.indrelid = c.oid and i.indpred is null
             and i.indkey[0] = a.attnum)),
    '', 'every company_id table has an index leading with company_id');
end $$;

-- 5: every security definer function pins search_path
create or replace function tests.test_invariants_05_definer_search_path()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(n.nspname || '.' || p.proname, ', ' order by p.proname collate "C"), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'private') and p.prosecdef
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and p.prorettype <> 'pg_catalog.event_trigger'::regtype  -- e.g. Supabase's rls_auto_enable
        and not ('search_path=""' = any (coalesce(p.proconfig, '{}'::text[])))),
    '', 'every security definer function has search_path = empty string');
end $$;

-- 6: every view is security_invoker (any boolean spelling); materialized views are not allowed at all
create or replace function tests.test_invariants_06_views_security_invoker()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname in ('public', 'private') and c.relkind = 'v'
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and not exists (select 1 from pg_options_to_table(c.reloptions) o
                         where o.option_name = 'security_invoker' and o.option_value::boolean)),
    '', 'every view has security_invoker');
  return next is(
    (select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname in ('public', 'private') and c.relkind = 'm'
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')),
    '', 'no materialized views in public/private');
end $$;

-- 7: every public security definer function calls private.authorize(, except the exemptions
create or replace function tests.test_invariants_07_definer_calls_authorize()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(p.proname, ', ' order by p.proname collate "C"), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.prosecdef
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and p.proname not in ('public_document_view', 'onboarding_create_company',
                              'member_accept_invite', 'member_set_pin',
                              'member_invite_preview',   -- T010: the holder of an invitation's link, signed in or not; the token decides
                              'my_invitations', 'member_accept_invitation')   -- T010: the caller's own confirmed e-mail decides, as in member_accept_invite
        and p.proname not like 'admin\_%'
        and p.prorettype <> 'pg_catalog.event_trigger'::regtype  -- e.g. Supabase's rls_auto_enable
        and position('private.authorize(' in p.prosrc) = 0),
    '', 'public security definer functions call private.authorize(');
end $$;

-- 8: functions in private/audit are not executable by anon/authenticated (TRD 01 §2).
-- Exemptions: private.check_request (Task 6 grants it deliberately) and, for authenticated only,
-- the RLS helpers the policies call (Task 4; T003 Task CC adds entry_cost_restricted (journal policies) and opening_cost_restricted (opening_import_batches policy);
-- T005 Task 8b adds hr_cash_hidden_ids (vouchers and journal policies); T005 Task 10b adds is_platform_admin (subscription-receipts storage policy);
-- 20270121000008 adds mfa_satisfied (the restrictive mfa_aal2 policies); 20270124000008 adds session_live (the restrictive policy live_session of storage.objects)).
-- anon must have no execute on anything.
create or replace function tests.test_invariants_08_private_no_execute()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(n.nspname || '.' || p.proname, ', ' order by p.proname collate "C"), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('private', 'audit')
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and not (n.nspname = 'private' and p.proname = 'check_request')
        and (has_function_privilege('anon', p.oid, 'execute')
             or (has_function_privilege('authenticated', p.oid, 'execute')
                 and not (n.nspname = 'private'
                          and p.proname in ('is_member', 'can_access_branch', 'has_permission', 'entry_cost_restricted', 'opening_cost_restricted',
                                         'hr_cash_hidden_ids', 'is_platform_admin', 'mfa_satisfied', 'session_live'))))),
    '', 'private/audit functions are not executable by anon/authenticated');
  -- the RLS helpers must stay executable by authenticated (a blanket revoke would break every policy)
  return next is(
    (select coalesce(string_agg(p.proname, ',' order by p.proname collate "C"), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'private' and p.proname <> 'check_request'
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and has_function_privilege('authenticated', p.oid, 'execute')),
    'can_access_branch,entry_cost_restricted,has_permission,hr_cash_hidden_ids,is_member,is_platform_admin,mfa_satisfied,opening_cost_restricted,session_live',
    'authenticated can execute exactly the nine RLS helpers in private');
end $$;

-- 9: every policy on a public table is select-only and to authenticated
create or replace function tests.test_invariants_09_policies_select_authenticated_only()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(tablename || '.' || policyname, ', ' order by tablename collate "C", policyname collate "C"), '')
       from pg_policies
      where schemaname = 'public' and (cmd <> 'SELECT' or roles <> array['authenticated']::name[])),
    '', 'every public policy is select-only and to authenticated');
end $$;

-- 10: every public table (except the allowlist) has a select policy and a select grant for authenticated
create or replace function tests.test_invariants_10_tables_have_select_policy_and_grant()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and c.relname <> all (array['platform_admins']::name[])  -- deliberately invisible to API roles
        and (not exists (select 1 from pg_policies p
                          where p.schemaname = 'public' and p.tablename = c.relname and p.cmd = 'SELECT')
             or not has_any_column_privilege('authenticated', c.oid, 'select'))),
    '', 'every public table (except platform_admins) has a select policy and a select grant for authenticated');
end $$;

-- 11: no direct write grants on public tables for anon/authenticated
create or replace function tests.test_invariants_11_no_write_grants()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(r.rolname || ':' || c.relname, ', ' order by c.relname collate "C", r.rolname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
       cross join (values ('anon'), ('authenticated')) r(rolname)
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and (has_table_privilege(r.rolname, c.oid, 'INSERT')
             or has_table_privilege(r.rolname, c.oid, 'UPDATE')
             or has_table_privilege(r.rolname, c.oid, 'DELETE')
             or has_table_privilege(r.rolname, c.oid, 'TRUNCATE')
             or has_any_column_privilege(r.rolname, c.oid, 'INSERT')
             or has_any_column_privilege(r.rolname, c.oid, 'UPDATE'))),
    '', 'no write grants on public tables for anon/authenticated');
end $$;


-- 12: every public table (except the exempt ones) has the audit trigger, and the trigger has the right
-- SHAPE: row-level, AFTER, on INSERT+UPDATE+DELETE (tgtype bits: ROW=1 BEFORE=2 INSERT=4 DELETE=8
-- UPDATE=16 INSTEAD=64). Exempt: static reference tables roles, role_permissions, plans, and the
-- document_sequences counter (changes on every document).
create or replace function tests.test_invariants_12_audit_triggers()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and c.relname <> all (array['roles', 'role_permissions', 'plans', 'document_sequences']::name[])
        and not exists (select 1 from pg_trigger t
                         where t.tgrelid = c.oid and not t.tgisinternal
                           and t.tgfoid = 'private.audit_trigger'::regproc
                           and (t.tgtype & 1) = 1 and (t.tgtype & 2) = 0 and (t.tgtype & 64) = 0
                           and (t.tgtype & 4) = 4 and (t.tgtype & 8) = 8 and (t.tgtype & 16) = 16
                           and t.tgenabled <> 'D' and t.tgqual is null and t.tgattr = ''::int2vector)),
    '', 'every public table (except exempt ones) has a row-level AFTER insert/update/delete audit trigger');
end $$;

-- 13: RPCs that have a user-keyed rate-limit rule must be VOLATILE. PostgREST runs POST /rpc to
-- STABLE/IMMUTABLE functions in a READ ONLY transaction, where the rate limit hook cannot write
-- (it skips counting), so such an RPC would silently escape its limit. Scope 'rpc:<pattern>', * = wildcard.
create or replace function tests.test_invariants_13_rate_limited_rpcs_volatile()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(distinct p.proname || ' (' || r.scope || ')', ', '), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       join private.rate_limit_rules r
         on r.key_type = 'user' and r.scope <> 'rpc:*'
        and ('rpc:' || p.proname) like replace(replace(replace(r.scope, '\', '\\'), '_', '\_'), '*', '%')
      where n.nspname = 'public'
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and p.provolatile <> 'v'),
    '', 'rate-limited public RPCs are volatile');
end $$;

-- 14: API-role table privileges are exactly what the RLS migration intends, regardless of the
-- environment's default privileges. authenticated: table-level SELECT on the intended list only
-- (company_members and, since M5 (20270121000005), customers are column-level, platform_admins none); anon: nothing. Checked both through
-- has_table_privilege (includes role membership and PUBLIC) and the direct ACL entries.
create or replace function tests.test_invariants_14_api_table_privileges()
returns setof text language plpgsql as $$
declare
  v_intended constant text[] := array[
    'plans', 'companies', 'branches', 'warehouses', 'roles', 'role_permissions',
    'member_branches', 'company_role_overrides', 'pos_terminals', 'profiles',
    'subscription_events', 'document_sequences', 'accounts', 'account_mappings',
    'fiscal_years', 'fiscal_periods', 'exchange_rates', 'journal_entries', 'journal_lines',
    'cash_accounts', 'vouchers', 'voucher_allocations', 'taxes', 'opening_import_batches',
    'stock_transfers', 'stock_transfer_lines', 'stock_transfer_line_costs', 'stock_counts', 'stock_count_lines', 'stock_count_record_requests', 'stock_count_open_items', 'stock_adjustments', 'stock_adjustment_lines', 'stock_adjustment_line_costs', 'stock_voucher_reasons', 'stock_vouchers', 'stock_voucher_lines', 'stock_voucher_line_costs', 'item_categories', 'units', 'price_lists', 'items', 'item_units', 'item_barcodes', 'item_prices', 'branch_item_prices',
    'stock_reserved', 'sales_line_reservations', 'sales_line_reservation_costs', 'stock_reservation_moves', 'stock_reservation_move_costs',   -- T012
    'delivery_notes', 'delivery_note_lines', 'sales_invoice_deliveries',
    'batches', 'item_costs', 'item_warehouse_settings', 'stock_balances', 'stock_moves', 'stock_move_costs', 'stock_openings', 'import_jobs',
    'customer_branches', 'customer_openings', 'customer_opening_lines',   -- customers: column-level since M5 (20270121000005), below
    'suppliers', 'supplier_openings', 'supplier_opening_lines', 'purchase_orders', 'purchase_order_lines',
    'purchase_invoices', 'purchase_invoice_lines', 'purchase_invoice_extra_costs',
    'purchase_returns', 'purchase_return_lines', 'receipt_notes', 'receipt_note_lines', 'receipt_note_line_costs', 'purchase_line_receipts', 'purchase_line_costs', 'purchase_invoice_receipts',   -- T013
    'purchase_cost_spreads', 'item_value_shifts', 'purchase_claims', 'purchase_claim_lines', 'purchase_claim_settlements', 'purchase_expenses',
    'sales_quotes', 'sales_quote_lines', 'sales_invoices', 'sales_invoice_lines', 'sales_invoice_line_batches', 'document_payments',
    'sales_returns', 'sales_return_lines',
    'pos_shifts', 'pos_cash_movements', 'pos_shift_refund_claims', 'pos_quick_buttons', 'sync_batches', 'sync_issues',
    'departments', 'employees', 'employee_salary', 'pay_components', 'employee_components', 'hr_settings',
    'leave_types', 'leave_balances', 'attendance_days', 'employee_advances', 'advance_installments',
    'payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines',
    'subscription_requests', 'company_credit_movements',
    'employee_identity',   -- M4 (20270121000004)
    'party_categories', 'employee_contact',   -- T009 (20270123000001, 20270123000004)
    'document_attachments',   -- T009 (20270123000023)
    'supplier_bank'];      -- M6 (20270121000006)
  v_privs text[] := array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'];
begin
  if current_setting('server_version_num')::int >= 170000 then
    v_privs := v_privs || array['MAINTAIN'];
  end if;

  -- effective table-level privileges (has_table_privilege), as role:table:priv offenders
  return next is(
    (select coalesce(string_agg(r.rolname || ':' || c.relname || ':' || p, ', ' order by r.rolname collate "C", c.relname collate "C", p collate "C"), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
       cross join (values ('anon'), ('authenticated')) r(rolname)
       cross join unnest(v_privs) p
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and has_table_privilege(r.rolname, c.oid, p)
            is distinct from (r.rolname = 'authenticated' and p = 'SELECT' and c.relname = any (v_intended))),
    '', 'authenticated has table-level SELECT on exactly the intended tables and nothing else; anon has none');

  -- direct ACL entries for anon, authenticated and PUBLIC (grantee 0) on public tables
  return next is(
    (select coalesce(string_agg(coalesce(g.rolname, 'PUBLIC') || ':' || c.relname || ':' || a.privilege_type,
                                ', ' order by c.relname collate "C", g.rolname collate "C", a.privilege_type), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
       cross join lateral aclexplode(c.relacl) a
       left join pg_roles g on g.oid = a.grantee
      where n.nspname = 'public' and c.relkind in ('r', 'p')
        and (a.grantee = 0 or g.rolname in ('anon', 'authenticated'))
        and not (g.rolname = 'authenticated' and a.privilege_type = 'SELECT' and c.relname = any (v_intended))),
    '', 'no direct table-level grants to anon, authenticated or PUBLIC beyond the intended SELECT list');

  return next ok(not has_table_privilege('authenticated', 'public.company_members', 'SELECT'),
    'authenticated has no table-level SELECT on company_members');
  -- M5 (20270121000005, decision H): customers is read column by column, every column but national_id (read through customer_national_id)
  return next ok(not has_table_privilege('authenticated', 'public.customers', 'SELECT')
                 and not has_column_privilege('authenticated', 'public.customers', 'national_id', 'SELECT')
                 and not has_column_privilege('authenticated', 'public.customers', 'passport_no', 'SELECT')   -- T009
                 and has_column_privilege('authenticated', 'public.customers', 'name', 'SELECT'),
    'authenticated has column-level SELECT on customers, without national_id and passport_no');
  return next ok(not has_table_privilege('authenticated', 'public.platform_admins', 'SELECT')
                 and not has_any_column_privilege('authenticated', 'public.platform_admins', 'SELECT'),
    'authenticated has no SELECT (table or column level) on platform_admins');
end $$;
