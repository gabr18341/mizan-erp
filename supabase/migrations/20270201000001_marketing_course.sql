-- The marketing site's own corner of the database: schema `marketing`, one table (sign-ups for the ERP course, mizan-erp-sd.com/course) and one
-- database role that can only add rows to it. Nothing of the ERP is read, changed or referenced here, and nothing here refers to the ERP.
-- Decisions (owner, 31 Dec 2026):
--  A. A schema of its own in this database instead of a third Supabase project. It is NOT in the API's exposed schemas and must never be added to them;
--     anon, authenticated and service_role have no right on it either.
--  B. The site's server connects as `marketing_writer`: INSERT on the columns of the form, and nothing else anywhere. No SELECT (not even on its own rows), no service_role key.
--     It is created without LOGIN; the owner gives it a password by hand (docs/ops/marketing-course.md), so no secret is in the repository.
--  C. What the site sends is checked here again (lengths, formats, the lists of answers), so a bug cannot store anything else in the table.
--     What a leaked password could still do is what Postgres gives every login: no data of the ERP is within its reach, but it could lift its own timeout, fill the lock table or
--     hold a lock, and so stall the whole database. Only a database of its own takes that away; the owner chose the schema. How to throw such a login out: marketing-course.md §8.
--  D. The same number with the same e-mail may send three times a day (to correct himself), the whole site 300 times an hour. Not a number or an address alone: anyone could then
--     use up a stranger's three and shut him out. Every sending is kept; the view shows the latest of each number and address.
--  E. A sign-up gets a confirmation e-mail, 60 a day for the site. The Resend plan sends 100 a day for everything, the ERP's own sign-in codes included, so the course may never
--     use them up. One visitor causes at most 10 an hour and 20 a day, one inbox gets two a day (a+1@ and a@ are one inbox). course_mail_allowed() decides and writes it down.
--  F. One visitor (one network address) may send 60 forms an hour and one large network 120, so that nobody uses up the site's 300 alone. The limits are wide because many phones in
--     Sudan leave through one address of their operator. The address itself never comes here: the site sends a keyed hash that changes every day, and hashes older than a day go
--     with the next sending.
set local lock_timeout = '5s';

create schema marketing;
revoke all on schema marketing from public;
comment on schema marketing is 'The marketing site (mizan-erp-sd.com). Never expose it in the API settings.';

create role marketing_writer nologin noinherit nosuperuser nocreatedb nocreaterole noreplication connection limit 10;
alter role marketing_writer set statement_timeout = '5s';
alter role marketing_writer set idle_in_transaction_session_timeout = '5s';
comment on role marketing_writer is 'The marketing site''s server: may only insert course registrations';

create table marketing.course_registrations (
  id             bigint generated always as identity primary key,
  request_id     uuid not null unique,            -- one per filled form: a second press or a retry on a bad line is not a second sign-up
  created_at     timestamptz not null default now(),
  course         text not null default 'erp-2027' check (course ~ '^[a-z0-9-]{1,40}$'),
  lang           text not null check (lang in ('ar', 'en')),
  full_name      text not null check (char_length(full_name) between 3 and 120),
  whatsapp       text not null check (whatsapp ~ '^[1-9][0-9]{7,14}$'),      -- international form, digits only
  email          text not null check (char_length(email) between 6 and 254 and email ~ '^[a-z0-9_%+-]+(\.[a-z0-9_%+-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$'),
  city           text not null check (char_length(city) between 2 and 80),
  status         text not null check (status in ('student', 'graduate', 'working', 'other')),
  status_other   text check (char_length(status_other) between 1 and 120),
  university     text check (char_length(university) between 1 and 160),
  study_year     text check (char_length(study_year) between 1 and 40),
  major          text check (major in ('accounting', 'business', 'economics', 'mis', 'other')),
  major_other    text check (char_length(major_other) between 1 and 120),
  software       text[] not null default '{}' check (software <@ array['none', 'excel', 'daftra', 'odoo', 'quickbooks', 'other'] and cardinality(software) <= 6
                                                     and (not 'none' = any (software) or cardinality(software) = 1)),
  software_other text check (char_length(software_other) between 1 and 120),
  level          smallint check (level between 1 and 5),
  topics         text[] not null check (topics <@ array['journal', 'sales', 'stock', 'reports', 'currency', 'pos', 'closing'] and cardinality(topics) between 1 and 7),
  certificate    text not null check (certificate in ('yes', 'no', 'undecided')),
  source         text check (source in ('facebook', 'instagram', 'linkedin', 'whatsapp', 'friend', 'university', 'other')),
  source_other   text check (char_length(source_other) between 1 and 120),
  notes          text check (char_length(notes) between 1 and 1000),
  consent        boolean not null check (consent),
  consent_text   text not null check (char_length(consent_text) between 10 and 400)   -- the sentence he agreed to, as shown
);
create index course_registrations_created_idx on marketing.course_registrations (created_at desc);
create index course_registrations_person_idx on marketing.course_registrations (whatsapp, created_at desc);
create index course_registrations_email_idx on marketing.course_registrations (email, created_at desc);

alter table marketing.course_registrations enable row level security;
alter table marketing.course_registrations force row level security;
create policy course_registrations_add on marketing.course_registrations for insert to marketing_writer with check (true);

revoke all on marketing.course_registrations from public, anon, authenticated, service_role;
grant usage on schema marketing to marketing_writer;
-- id and created_at are the database's own: the site cannot write them
grant insert (request_id, course, lang, full_name, whatsapp, email, city, status, status_other, university, study_year, major, major_other, software, software_other,
              level, topics, certificate, source, source_other, notes, consent, consent_text) on marketing.course_registrations to marketing_writer;

-- Decision D. Security definer because the writer may not read the table it counts in.
create function marketing.course_registrations_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- One sign-up at a time, site-wide: counted without a lock, ten sessions at once each see room for one more. It lasts one short statement and ends with it, so it is
  -- safe behind the transaction pooler; one lock for all cannot deadlock.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('marketing.course_registrations', 0));
  -- the same form again: let the unique key answer (the site says «on conflict do nothing»), not the limit
  if exists (select 1 from marketing.course_registrations r where r.request_id = new.request_id) then return new; end if;
  if (select count(*) from marketing.course_registrations r where r.whatsapp = new.whatsapp and r.email = new.email and r.created_at > now() - interval '1 day') >= 3 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  if (select count(*) from marketing.course_registrations r where r.created_at > now() - interval '1 hour') >= 300 then
    raise exception 'SITE_BUSY' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function marketing.course_registrations_limit() from public, anon, authenticated, service_role;
create trigger course_registrations_limit before insert on marketing.course_registrations
  for each row execute function marketing.course_registrations_limit();

-- Decision F. Counts one sending and says whether it is within the hour's share; asked after the bot check and before the insert.
create table marketing.course_visitors (
  hour    timestamptz not null,
  visitor text not null check (visitor ~ '^[0-9a-f]{64}$'),
  sent    integer not null default 1,
  primary key (hour, visitor)
);
alter table marketing.course_visitors enable row level security;
alter table marketing.course_visitors force row level security;
revoke all on marketing.course_visitors from public, anon, authenticated, service_role, marketing_writer;

create function marketing.course_visitor_allowed(p_visitor text, p_network text) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
declare v_sent integer; v_yes boolean;
begin
  -- the cleaning needs no scheduler: each call takes away some of what is older than a day
  delete from marketing.course_visitors v where (v.hour, v.visitor) in (
    select o.hour, o.visitor from marketing.course_visitors o where o.hour < now() - interval '1 day' order by o.hour limit 200 for update skip locked);
  insert into marketing.course_visitors as v (hour, visitor) values (date_trunc('hour', now(), 'UTC'), p_visitor)
    on conflict (hour, visitor) do update set sent = v.sent + 1 where v.sent <= 60
    returning v.sent into v_sent;
  v_yes := coalesce(v_sent, 61) <= 60;   -- no row back: already past the limit, and the number stops growing
  -- the network counts only what its visitors were allowed, so one refused visitor does not use up his neighbours' share
  if v_yes and p_network <> p_visitor then
    v_sent := null;
    insert into marketing.course_visitors as v (hour, visitor) values (date_trunc('hour', now(), 'UTC'), p_network)
      on conflict (hour, visitor) do update set sent = v.sent + 1 where v.sent <= 120
      returning v.sent into v_sent;
    v_yes := coalesce(v_sent, 121) <= 120;
  end if;
  return coalesce(v_yes, false);
end $$;
revoke all on function marketing.course_visitor_allowed(text, text) from public, anon, authenticated, service_role;
grant execute on function marketing.course_visitor_allowed(text, text) to marketing_writer;

-- Decision E.
create table marketing.course_mails (
  request_id uuid primary key references marketing.course_registrations (request_id) on delete cascade,
  visitor    text check (visitor ~ '^[0-9a-f]{64}$'),   -- wiped after a day: the row points at a person
  created_at timestamptz not null default now()
);
create index course_mails_created_idx on marketing.course_mails (created_at);
alter table marketing.course_mails enable row level security;
alter table marketing.course_mails force row level security;
revoke all on marketing.course_mails from public, anon, authenticated, service_role, marketing_writer;

-- The inbox behind an address: «+anything» is the same inbox, and Gmail does not see dots.
create function marketing.course_inbox(p_email text) returns text
language sql immutable set search_path = '' as $$
  select case when x.host in ('gmail.com', 'googlemail.com') then replace(x.name, '.', '') || '@gmail.com' else x.name || '@' || x.host end
  from (select split_part(split_part(p_email, '@', 1), '+', 1) as name, split_part(p_email, '@', 2) as host) x
$$;
revoke all on function marketing.course_inbox(text) from public, anon, authenticated, service_role;

-- «send»: written down, send it. «sent»: this inbox already has its confirmation today, send nothing. «no»: no share left, send nothing.
create function marketing.course_mail_allowed(p_request uuid, p_visitor text) returns text
language plpgsql volatile security definer set search_path = '' as $$
declare v_email text;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('marketing.course_registrations', 0));
  update marketing.course_mails m set visitor = null where m.visitor is not null and m.created_at < now() - interval '1 day';
  select r.email into v_email from marketing.course_registrations r where r.request_id = p_request and r.created_at > now() - interval '10 minutes';
  if v_email is null then return 'no'; end if;
  if exists (select 1 from marketing.course_mails m where m.request_id = p_request)
     or (select count(*) from marketing.course_mails m join marketing.course_registrations r on r.request_id = m.request_id
          where m.created_at > now() - interval '1 day' and marketing.course_inbox(r.email) = marketing.course_inbox(v_email)) >= 2 then return 'sent'; end if;
  -- days are UTC, as Resend counts them; a visitor's hash lives for one UTC day, so all its rows are today's
  if (select count(*) from marketing.course_mails m where m.created_at >= date_trunc('day', now(), 'UTC')) >= 60
     or (select count(*) from marketing.course_mails m where m.visitor = p_visitor and m.created_at > now() - interval '1 day') >= 20
     or (select count(*) from marketing.course_mails m where m.visitor = p_visitor and m.created_at > now() - interval '1 hour') >= 10 then return 'no'; end if;
  insert into marketing.course_mails (request_id, visitor) values (p_request, p_visitor);
  return 'send';
end $$;
revoke all on function marketing.course_mail_allowed(uuid, text) from public, anon, authenticated, service_role;
grant execute on function marketing.course_mail_allowed(uuid, text) to marketing_writer;

-- What people type, made safe to open in a spreadsheet: nothing that starts a formula, in any of its spellings, and no «;» that would start a new cell.
create function marketing.course_cell(p_text text) returns text
language sql immutable set search_path = '' as $$
  select case when t ~ '^[[:space:]]*[=+@＝＋－＠-]' then '''' || t else t end from (select replace(p_text, ';', '؛') as t) x
$$;
revoke all on function marketing.course_cell(text) from public, anon, authenticated, service_role;

-- For the owner's eyes in the dashboard and for the CSV: the latest sign-up of each number and address, in Arabic.
create view marketing.course_people with (security_invoker = true) as
with label (list, code, ar, ord) as (values
  ('status', 'student', 'طالب محاسبة', 1), ('status', 'graduate', 'حديث تخرج (أقل من سنتين)', 2), ('status', 'working', 'يعمل في مجال المحاسبة', 3), ('status', 'other', 'أخرى', 4),
  ('major', 'accounting', 'محاسبة', 5), ('major', 'business', 'إدارة أعمال', 6), ('major', 'economics', 'اقتصاد', 7), ('major', 'mis', 'نظم معلومات', 8), ('major', 'other', 'أخرى', 9),
  ('software', 'none', 'لم يستخدم', 10), ('software', 'excel', 'إكسل', 11), ('software', 'daftra', 'دفترة', 12), ('software', 'odoo', 'Odoo', 13), ('software', 'quickbooks', 'QuickBooks', 14), ('software', 'other', 'أخرى', 15),
  ('topics', 'journal', 'القيود اليومية والدورة المحاسبية', 16), ('topics', 'sales', 'المبيعات والمشتريات والفواتير', 17), ('topics', 'stock', 'إدارة المخزون والجرد', 18),
  ('topics', 'reports', 'التقارير المالية', 19), ('topics', 'currency', 'التعامل بأكثر من عملة', 20), ('topics', 'pos', 'نقاط البيع', 21), ('topics', 'closing', 'إقفال السنة المالية', 22),
  ('certificate', 'yes', 'نعم', 23), ('certificate', 'no', 'لا', 24), ('certificate', 'undecided', 'لم يقرر بعد', 25),
  ('source', 'facebook', 'فيسبوك', 26), ('source', 'instagram', 'إنستغرام', 27), ('source', 'linkedin', 'لينكدإن', 28), ('source', 'whatsapp', 'واتساب', 29), ('source', 'friend', 'صديق أو زميل', 30),
  ('source', 'university', 'الجامعة', 31), ('source', 'other', 'أخرى', 32)),
latest as (select distinct on (r.course, r.whatsapp, r.email) r.*, count(*) over (partition by r.course, r.whatsapp) as sendings from marketing.course_registrations r order by r.course, r.whatsapp, r.email, r.id desc)
select r.id as "الرقم", r.created_at as "وقت التسجيل", marketing.course_cell(r.full_name) as "الاسم", r.whatsapp as "واتساب", marketing.course_cell(r.email) as "البريد", marketing.course_cell(r.city) as "المدينة",
  concat_ws(': ', (select l.ar from label l where l.list = 'status' and l.code = r.status), marketing.course_cell(r.status_other)) as "الوضع الحالي",
  marketing.course_cell(r.university) as "الجامعة", marketing.course_cell(r.study_year) as "سنة الدراسة أو التخرج",
  nullif(concat_ws(': ', (select l.ar from label l where l.list = 'major' and l.code = r.major), marketing.course_cell(r.major_other)), '') as "التخصص",
  nullif(concat_ws(': ', (select string_agg(l.ar, '، ' order by l.ord) from label l where l.list = 'software' and l.code = any (r.software)), marketing.course_cell(r.software_other)), '') as "البرامج المستخدمة",
  r.level as "المستوى من 5",
  (select string_agg(l.ar, '، ' order by l.ord) from label l where l.list = 'topics' and l.code = any (r.topics)) as "يريد التدرب على",
  (select l.ar from label l where l.list = 'certificate' and l.code = r.certificate) as "يحتاج الشهادة",
  nullif(concat_ws(': ', (select l.ar from label l where l.list = 'source' and l.code = r.source), marketing.course_cell(r.source_other)), '') as "عرف عن الدورة من",
  marketing.course_cell(r.notes) as "ملاحظات", r.lang as "لغة النموذج", r.course as "الدورة",
  r.sendings as "مرات إرسال هذا الرقم"   -- more than one: he corrected himself, or somebody typed his number; the table keeps them all
from latest r;
revoke all on marketing.course_people from public, anon, authenticated, service_role, marketing_writer;
