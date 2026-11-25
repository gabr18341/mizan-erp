-- Database invariants (TRD 06 §2 / TRD 07). Definitions only; runtests() executes them.
-- Each check reports offending object names (empty string = pass).
-- 3-7 inspect only schemas public and private and pass vacuously when nothing exists.
-- Invariant 1 is EXPECTED to fail until Task 4 enables RLS.

-- 1: RLS enabled and forced on every public table
create or replace function tests.test_invariants_01_rls_forced()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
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
    (select coalesce(string_agg(c.conrelid::regclass || '.' || c.conname, ', ' order by c.conname), '')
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
    (select coalesce(string_agg(c.oid::regclass::text, ', ' order by c.relname), '')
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
    (select coalesce(string_agg(n.nspname || '.' || p.proname, ', ' order by p.proname), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'private') and p.prosecdef
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and not exists (select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) cfg
                         where cfg like 'search_path=%')),
    '', 'every security definer function sets search_path');
end $$;

-- 6: every view is security_invoker
create or replace function tests.test_invariants_06_views_security_invoker()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by c.relname), '')
       from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname in ('public', 'private') and c.relkind in ('v', 'm')
        and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
        and not exists (select 1 from unnest(coalesce(c.reloptions, '{}'::text[])) o
                         where o in ('security_invoker=true', 'security_invoker=on', 'security_invoker=1'))),
    '', 'every view has security_invoker');
end $$;

-- 7: every public security definer function calls private.authorize(, except the exemptions
create or replace function tests.test_invariants_07_definer_calls_authorize()
returns setof text language plpgsql as $$
begin
  return next is(
    (select coalesce(string_agg(p.proname, ', ' order by p.proname), '')
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.prosecdef
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
        and p.proname not in ('public_document_view', 'onboarding_create_company',
                              'member_accept_invite', 'member_set_pin')
        and p.proname not like 'admin\_%'
        and p.prorettype <> 'pg_catalog.event_trigger'::regtype  -- e.g. Supabase's rls_auto_enable
        and position('private.authorize(' in p.prosrc) = 0),
    '', 'public security definer functions call private.authorize(');
end $$;
