-- The marketing site's schema (20270201000001): the writer adds course registrations and can do nothing else, anywhere.
create or replace function tests.mkt_insert(p_request uuid, p_phone text default '249912345678', p_email text default 'a@example.com', p_extra text default '')
returns text language sql as $$
  select format($i$insert into marketing.course_registrations (request_id, lang, full_name, whatsapp, email, city, status, topics, certificate, consent, consent_text)
    values (%L, 'ar', 'أحمد محمد', %L, %L, 'الخرطوم', 'student', '{journal,reports}', 'yes', true, 'أوافق على التواصل معي')$i$, p_request, p_phone, p_email) || p_extra
$$;

create or replace function tests.test_marketing_01_writer_only_adds()
returns setof text language plpgsql as $$
declare
  v_id uuid := gen_random_uuid(); v_sql text; v_state text; v_msg text;
  -- built before the role changes: the writer may not call the test helpers either
  v_first text := tests.mkt_insert(v_id);
  v_again text := tests.mkt_insert(v_id, p_extra => ' on conflict do nothing');
  v_returning text := tests.mkt_insert(gen_random_uuid(), p_extra => ' returning id');
begin
  if not pg_has_role(current_user, 'marketing_writer', 'set') then execute 'grant marketing_writer to ' || quote_ident(current_user) || ' with set true'; end if;
  set local role marketing_writer;
  execute v_first;
  execute v_again;   -- the same form again
  -- no reading, changing, emptying, or choosing the database's own columns
  foreach v_sql in array array[
    'select count(*) from marketing.course_registrations', 'select 1 from marketing.course_people',
    v_returning,
    'update marketing.course_registrations set city = ''x''', 'delete from marketing.course_registrations', 'truncate marketing.course_registrations',
    'insert into marketing.course_registrations (created_at) values (now())', 'create table marketing.x (a int)', 'create table public.mkt_x (a int)',
    'select 1 from public.companies', 'select 1 from public.customers', 'select 1 from auth.users'] loop
    v_state := null;
    begin execute v_sql; exception when others then v_state := sqlstate; end;
    if v_state is distinct from '42501' then v_msg := concat_ws('; ', v_msg, v_sql || ' -> ' || coalesce(v_state, 'ALLOWED')); end if;
  end loop;
  reset role;
  return next is(v_msg, null, 'reading, changing, deleting, and the ERP''s tables are all refused');
  return next is((select count(*)::int from marketing.course_registrations where request_id = v_id), 1, 'the row is stored, once');
  return next is((select "يريد التدرب على" from marketing.course_people), 'القيود اليومية والدورة المحاسبية، التقارير المالية', 'the owner''s view reads in Arabic');
end $$;

create or replace function tests.test_marketing_02_writer_reaches_nothing_else()
returns setof text language plpgsql as $$
begin
  return next is((select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by 1), '')
    from pg_class c join pg_namespace n on n.oid = c.relnamespace,
      lateral (select string_agg(p, '') as any from unnest(array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger']) p where has_table_privilege('marketing_writer', c.oid, p)) x
    where c.relkind in ('r', 'p', 'v', 'm', 'f') and n.nspname !~ '^pg_' and n.nspname not in ('information_schema', 'tests')
      and has_schema_privilege('marketing_writer', n.oid, 'usage') and x.any is not null
      and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')), '', 'no whole-table right on any table or view of the database');
  return next is((select coalesce(string_agg(distinct c.oid::regclass::text, ', '), '')
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r', 'p', 'v', 'm', 'f') and n.nspname !~ '^pg_' and n.nspname not in ('information_schema', 'tests')
      and has_schema_privilege('marketing_writer', n.oid, 'usage') and has_any_column_privilege('marketing_writer', c.oid, 'select, insert, update, references')
      and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')), 'marketing.course_registrations', 'one table only, by its columns');
  return next is((select coalesce(string_agg(p.oid::regprocedure::text, ', '), '')
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname !~ '^pg_' and n.nspname not in ('information_schema', 'tests') and p.prorettype <> 'pg_catalog.event_trigger'::regtype
      and has_schema_privilege('marketing_writer', n.oid, 'usage') and has_function_privilege('marketing_writer', p.oid, 'execute')
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')), 'marketing.course_mail_allowed()', 'no function of the system can be called: only its own yes or no about the e-mail');
  return next is((select count(*)::int from pg_auth_members m where m.member = 'marketing_writer'::regrole), 0, 'a member of no role');
  return next ok((select not rolcanlogin and not rolsuper and not rolbypassrls and not rolcreaterole and not rolcreatedb and not rolinherit from pg_roles where rolname = 'marketing_writer'),
    'no login until the owner sets a password, and no power');
end $$;

create or replace function tests.test_marketing_03_closed_to_the_api()
returns setof text language plpgsql as $$
begin
  return next is((select coalesce(string_agg(r, ', '), '') from unnest(array['anon', 'authenticated', 'service_role']) r
    where has_schema_privilege(r, 'marketing', 'usage') or has_table_privilege(r, 'marketing.course_registrations', 'select, insert, update, delete')
       or has_table_privilege(r, 'marketing.course_people', 'select') or has_function_privilege(r, 'marketing.course_registrations_limit()', 'execute')),
    '', 'the API''s roles have no right on the schema');
  return next ok((select relrowsecurity and relforcerowsecurity from pg_class where oid = 'marketing.course_registrations'::regclass), 'RLS on and forced');
end $$;

create or replace function tests.test_marketing_04_limits_and_checks()
returns setof text language plpgsql as $$
begin
  return next ok(marketing.course_mail_allowed(), 'the first sign-ups of the day get their e-mail');
  execute tests.mkt_insert(gen_random_uuid(), '249911111111', 'x1@example.com');
  execute tests.mkt_insert(gen_random_uuid(), '249911111111', 'x2@example.com');
  execute tests.mkt_insert(gen_random_uuid(), '249911111111', 'x3@example.com');
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '249911111111', 'x4@example.com'), 'P0001', 'RATE_LIMITED', 'a fourth sending of one number in a day is refused');
  return next lives_ok(tests.mkt_insert(gen_random_uuid(), '249922222222', 'x4@example.com'), 'another person is not affected');
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '0912345678', 'x5@example.com'), '23514', null, 'a number without its country code is refused');
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '249933333333', 'not-an-email'), '23514', null, 'a bad e-mail is refused');
  return next throws_ok(replace(tests.mkt_insert(gen_random_uuid(), '249933333333', 'x6@example.com'), 'true, ', 'false, '), '23514', null, 'no consent, no row');
  return next throws_ok(replace(tests.mkt_insert(gen_random_uuid(), '249933333333', 'x6@example.com'), '{journal,reports}', '{journal,hack}'), '23514', null, 'an answer outside the list is refused');
  for i in 1..61 loop execute tests.mkt_insert(gen_random_uuid(), (249920000000 + i)::text, 'm' || i || '@example.com'); end loop;
  return next ok(not marketing.course_mail_allowed(), 'past the day''s share no more e-mails, so the ERP''s sign-in codes still leave');
end $$;
