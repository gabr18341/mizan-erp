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
    'select count(*) from marketing.course_registrations', 'select 1 from marketing.course_people', 'select 1 from marketing.course_visitors', 'select 1 from marketing.course_mails', 'select marketing.course_inbox(''a@example.com'')', 'insert into marketing.course_visitors (hour, visitor) values (now(), repeat(''a'', 64))',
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
  return next is((select coalesce(string_agg(p.oid::regprocedure::text, ', ' order by p.proname collate "C"), '')
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname !~ '^pg_' and n.nspname not in ('information_schema', 'tests') and p.prorettype <> 'pg_catalog.event_trigger'::regtype
      and has_schema_privilege('marketing_writer', n.oid, 'usage') and has_function_privilege('marketing_writer', p.oid, 'execute')
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')), 'marketing.course_mail_allowed(uuid,text), marketing.course_visitor_allowed(text,text)', 'no function of the system can be called: only its own two questions');
  return next is((select coalesce(string_agg(c.oid::regclass::text, ', '), '') from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname !~ '^pg_' and has_schema_privilege('marketing_writer', n.oid, 'usage')
      and case when c.relkind = 'S' then has_sequence_privilege('marketing_writer', c.oid, 'usage, select, update') else false end
      and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')), '', 'no sequence');
  return next is((select coalesce(string_agg(n.nspname, ', '), '') from pg_namespace n where n.nspname in ('net', 'http', 'cron', 'vault', 'auth', 'storage', 'private', 'audit', 'graphql', 'realtime', 'supabase_migrations')
    and has_schema_privilege('marketing_writer', n.oid, 'usage')), '', 'none of the schemas that send requests, keep secrets or hold the ERP''s own');
  return next is((select coalesce(string_agg(n.nspname, ', '), '') from pg_namespace n where n.nspname !~ '^pg_' and has_schema_privilege('marketing_writer', n.oid, 'create')), '', 'can create nothing in any schema');
  return next is((select rolconnlimit from pg_roles where rolname = 'marketing_writer'), 10, 'ten connections at most');
  return next ok((select 'statement_timeout=5s' = any (s.setconfig) from pg_db_role_setting s where s.setrole = 'marketing_writer'::regrole and s.setdatabase = 0), 'a statement of five seconds at most');
  return next is((select count(*)::int from pg_auth_members m where m.member = 'marketing_writer'::regrole), 0, 'a member of no role');
  return next ok((select not rolcanlogin and not rolsuper and not rolbypassrls and not rolcreaterole and not rolcreatedb and not rolinherit from pg_roles where rolname = 'marketing_writer'),
    'no login until the owner sets a password, and no power');
end $$;

create or replace function tests.test_marketing_03_closed_to_the_api()
returns setof text language plpgsql as $$
begin
  return next is((select coalesce(string_agg(r, ', '), '') from unnest(array['anon', 'authenticated', 'service_role']) r where has_schema_privilege(r, 'marketing', 'usage, create')), '', 'the API''s roles may not enter the schema');
  return next is((select coalesce(string_agg(r || ' ' || c.relname, ', '), '') from unnest(array['anon', 'authenticated', 'service_role']) r, pg_class c
    where c.relnamespace = 'marketing'::regnamespace and c.relkind in ('r', 'v')
      and (has_any_column_privilege(r, c.oid, 'select, insert, update, references') or has_table_privilege(r, c.oid, 'delete, truncate, trigger'))), '', 'nor touch a table, a view or one column of them');
  return next is((select coalesce(string_agg(r || ' ' || p.proname, ', '), '') from unnest(array['anon', 'authenticated', 'service_role']) r, pg_proc p
    where p.pronamespace = 'marketing'::regnamespace and has_function_privilege(r, p.oid, 'execute')), '', 'nor call a function');
  return next ok((select bool_and(relrowsecurity and relforcerowsecurity) from pg_class where relnamespace = 'marketing'::regnamespace and relkind = 'r'), 'RLS on and forced');
end $$;

create or replace function tests.test_marketing_04_limits_and_checks()
returns setof text language plpgsql as $$
declare v_mail text;
begin
  for i in 1..3 loop execute tests.mkt_insert(gen_random_uuid(), '249911111111', 'x1@example.com'); end loop;
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '249911111111', 'x1@example.com'), 'P0001', 'RATE_LIMITED', 'a fourth sending of one person in a day is refused');
  return next lives_ok(tests.mkt_insert(gen_random_uuid(), '249911111111', 'owner@example.com'), 'who used up a number with another address did not shut its owner out');
  return next lives_ok(tests.mkt_insert(gen_random_uuid(), '249922222222', 'x1@example.com'), 'nor the owner of the address');
  return next is((select count(*)::int from marketing.course_people where "واتساب" = '249911111111'), 2, 'and the owner of the course sees both');
  return next is((select max("مرات إرسال هذا الرقم")::int from marketing.course_people where "واتساب" = '249911111111'), 4, 'with how often the number was sent');
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '0912345678', 'x5@example.com'), '23514', null, 'a number without its country code is refused');
  foreach v_mail in array array['not-an-email', 'win<victim@example.com>', 'a,b@example.com', 'a b@example.com', 'a@x..com', '.a@example.com', 'a..b@example.com', 'a.@example.com', 'a@[1.2.3.4]', 'A@example.com', 'а@example.com', 'a@b@example.com', 'a@example.com,b@example.com', 'a@example'] loop
    return next throws_ok(tests.mkt_insert(gen_random_uuid(), '249933333333', v_mail), '23514', null, 'refused as an e-mail: ' || v_mail);
  end loop;
  return next throws_ok(replace(tests.mkt_insert(gen_random_uuid(), '249933333333', 'x6@example.com'), 'true, ', 'false, '), '23514', null, 'no consent, no row');
  return next throws_ok(replace(tests.mkt_insert(gen_random_uuid(), '249933333333', 'x6@example.com'), '{journal,reports}', '{journal,hack}'), '23514', null, 'an answer outside the list is refused');
  execute replace(tests.mkt_insert(gen_random_uuid(), '249955555555', 'x7@example.com'), 'أحمد محمد', '＝1+1;=HYPERLINK(1)');
  return next is((select "الاسم" from marketing.course_people where "واتساب" = '249955555555'), '''＝1+1؛=HYPERLINK(1)', 'a formula reaches the spreadsheet as text');
end $$;

-- Sends a form and asks for its e-mail, as the site does.
create or replace function tests.mkt_mail(p_phone text, p_email text, p_visitor text) returns text language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  execute tests.mkt_insert(v_id, p_phone, p_email);
  return marketing.course_mail_allowed(v_id, repeat(p_visitor, 64));
end $$;

create or replace function tests.test_marketing_05_the_e_mails()
returns setof text language plpgsql as $$
declare v_id uuid := gen_random_uuid(); v_send int := 0; v text;
begin
  execute tests.mkt_insert(v_id, '249911111111', 'me@example.com');
  return next is(marketing.course_mail_allowed(v_id, repeat('a', 64)), 'send', 'a sign-up gets its e-mail');
  return next is(marketing.course_mail_allowed(v_id, repeat('a', 64)), 'sent', 'once');
  return next is(marketing.course_mail_allowed(gen_random_uuid(), repeat('a', 64)), 'no', 'no e-mail without a sign-up');
  update marketing.course_registrations set created_at = now() - interval '2 days' where request_id = v_id;
  delete from marketing.course_mails;
  return next is(marketing.course_mail_allowed(v_id, repeat('a', 64)), 'no', 'nor for an old one');
  -- «t.e» is too short to be anybody's Gmail address, and it is built apart: a fixture carries no address on a real domain (test-email-domains.test.mjs)
  return next is(tests.mkt_mail('249911111112', 't.e@' || 'gmail.com', 'b'), 'send', 'one inbox: the first');
  return next is(tests.mkt_mail('249911111113', 'te+1@' || 'gmail.com', 'c'), 'send', 'the second');
  return next is(tests.mkt_mail('249911111114', 't.e+2@' || 'googlemail.com', 'd'), 'sent', 'and no third, however it is spelled');
  return next is(marketing.course_inbox('a.b+x@example.com'), 'a.b@example.com', 'elsewhere dots matter and «+» does not');
  for i in 1..15 loop if tests.mkt_mail((249920000000 + i)::text, 'h' || i || '@example.com', 'e') = 'send' then v_send := v_send + 1; end if; end loop;
  return next is(v_send, 10, 'one visitor causes ten an hour');
  update marketing.course_mails set created_at = now() - interval '90 minutes' where visitor = repeat('e', 64);
  for i in 21..35 loop if tests.mkt_mail((249920000000 + i)::text, 'h' || i || '@example.com', 'e') = 'send' then v_send := v_send + 1; end if; end loop;
  return next is(v_send, 20, 'and twenty a day');
  delete from marketing.course_mails; v_send := 0;
  for i in 1..61 loop
    v := tests.mkt_mail((249930000000 + i)::text, 'd' || i || '@example.com', substr('0123456789f', 1 + i % 11, 1));
    if v = 'send' then v_send := v_send + 1; end if;
  end loop;
  return next is(v_send, 60, 'sixty a day for the site, so the ERP''s sign-in codes still leave');
  update marketing.course_mails set created_at = now() - interval '25 hours';
  v := tests.mkt_mail('249911111119', 'later@example.com', 'a');
  return next is((select count(*)::int from marketing.course_mails where visitor is not null), 1, 'a visitor''s hash older than a day is wiped');
  delete from marketing.course_registrations where email in ('d1@example.com', 'later@example.com');
  return next is((select count(*)::int from marketing.course_mails), 59, 'deleting a person takes the note of his e-mail with him');
end $$;

create or replace function tests.test_marketing_06_the_hour()
returns setof text language plpgsql as $$
declare v_yes int := 0;
begin
  for i in 1..300 loop execute tests.mkt_insert(gen_random_uuid(), (249920000000 + i)::text, 'm' || i || '@example.com'); end loop;
  return next throws_ok(tests.mkt_insert(gen_random_uuid(), '249920000301', 'm301@example.com'), 'P0001', 'SITE_BUSY', 'the 301st in an hour is refused');
  insert into marketing.course_visitors (hour, visitor) values (now() - interval '30 hours', repeat('c', 64)), (now() - interval '2 hours', repeat('a', 64));
  for i in 1..70 loop if marketing.course_visitor_allowed(repeat('a', 64), repeat('a', 64)) then v_yes := v_yes + 1; end if; end loop;
  return next is(v_yes, 60, 'sixty sendings an hour from one address, however many are tried');
  return next ok(marketing.course_visitor_allowed(repeat('b', 64), repeat('b', 64)), 'another address is not affected');
  return next is((select count(*)::int from marketing.course_visitors where visitor = repeat('c', 64)), 0, 'what is older than a day is gone');
  v_yes := 0;
  for i in 1..150 loop if marketing.course_visitor_allowed(lpad(to_hex(i), 64, '0'), repeat('d', 64)) then v_yes := v_yes + 1; end if; end loop;
  return next is(v_yes, 120, 'a hundred and twenty from one large network, however many addresses it has');
  return next throws_ok('select marketing.course_visitor_allowed(''197.251.0.1'', ''197.251.0.1'')', '23514', null, 'an address itself cannot be stored');
end $$;
