-- Mizan missing-fields plan, task M4: an employee's identity (هوية الموظف) - national ID / passport / residence permit, its expiry,
-- nationality, date of birth, gender and social insurance number (PRD 06 §2 lists none of them; a payroll for the social insurance fund
-- and any labour-office paper needs them).
-- New table: employee_identity. New RPC (added to scripts/rpc-signatures.json): employee_identity_set(p_company_id uuid, p_identity jsonb).
-- New private helpers (pure, executable by nobody but the definer functions): private.identity_code(text), private.identity_import_day(text),
--   private.employee_identity_errors(date, date, text, text, date, text, date, text, text), private.identity_doc_key(text, text, text),
--   private.employee_identity_dup(uuid, uuid, text, text, text, text).
-- Redefined (same signatures, volatility, security definer, search_path, settings and grants; changes marked "M4" in the bodies):
--   public.audit_log_list(uuid, jsonb)             latest earlier body: 20270120000010_hr_cash_privacy.sql (E)
--   public.import_employees_validate(uuid, jsonb)  latest earlier body: 20270120000007_hr_core.sql (F)
--   public.import_employees_apply(uuid, jsonb)     latest earlier body: 20270120000007_hr_core.sql (F)
--   public.report_payroll_summary(uuid, jsonb)     latest earlier body: 20270120000009_hr_reports_payslip.sql (G)
-- No new top-level error code (VALIDATION_FAILED {field, code}, DUPLICATE {field}, NOT_FOUND, BRANCH_OUT_OF_SCOPE, INSUFFICIENT_PERMISSION,
-- SUBSCRIPTION_READ_ONLY, RATE_LIMITED), no new permission, no backfill (the table starts empty; nothing existing changes).
-- Decisions:
--  A. A table of its own, NOT columns of public.employees: employees_select lets hr.view, hr.employees.manage, hr.attendance.manage,
--     hr.advances.manage and the three payroll rights read every column of an employee of their branches (the branch manager reads the
--     employees whose attendance that manager records). employee_identity follows employee_salary's pattern (its own table, its own
--     narrower policy, forced RLS, select-only grant, the audit trigger, no write grant; writes through one RPC). One row per employee (unique (company_id,
--     employee_id), composite FK to employees on delete restrict). Every identity column is nullable; checks: id_type 'national_id' |
--     'passport' | 'residence'; id_number 3..40 of A-Z 0-9 '/' '-' ' ' (stored upper case, Arabic digits made ASCII, blanks single, both ends a
--     letter or digit); id_expiry and date_of_birth from 1900-01-01 (expiry to 2199-12-31); nationality trimmed, 1..60, no control character
--     (free text: no country list is kept in Mizan); gender 'male' | 'female'; social_insurance_no 1..30 of the same alphabet; a number has
--     its type and a type its number; an expiry needs a number; id_expiry > date_of_birth; date_of_birth not after the write's (UTC) day.
--     One person per document: unique (company_id, private.identity_doc_key = the type and the number's letters and digits; for a passport
--     also the nationality, lower case, blanks made one - a passport number is unique only per issuing country, and a passport without a
--     nationality is never compared) and unique (company_id, the insurance number's letters and digits) - a second employee with the same
--     document is DUPLICATE {field: id_number | social_insurance_no} (a returning employee is re-activated: employee_upsert clears ended_on).
--     The uniqueness is company-wide while the read is per branch (B), so an answer about a collision tells a member something about the
--     identities of branches they cannot read: (H) says how that answer is limited, and what remains of it (an accepted residual risk).
--  B. Who reads it: hr.employees.manage AND the employee's current branch (private.can_access_branch on employees.branch_id, written in the
--     policy, not left to the employees policy the sub-select also runs under). Not hr.attendance.manage, not hr.advances.manage, not the
--     payroll rights. Not hr.view either: by default only the owner and the hr role hold hr.view and both hold hr.employees.manage, so the
--     default roles lose nothing; hr.view is the "read HR" right a company may give by override to a role that needs no document number
--     (an auditor, an assistant), and an identity number is the narrowest data of HR (shared rule 9: the narrowest existing permission that
--     needs it - the one that keeps the employee's record). Who writes: the same right at the same branch (employee_identity_set), so a
--     writer always reads what was written.
--  C. Helpers: private.identity_code (the stored form of a document / insurance number), private.identity_import_day (a sheet's day:
--     YYYY-MM-DD or DD/MM/YYYY, as import_employees_validate reads hired_on) and private.employee_identity_errors (ONE place for the rules,
--     read by the RPC and the import): id_type/invalid | required, id_number/invalid | required, id_expiry/invalid | before_birth
--     {date_of_birth}, nationality/invalid, date_of_birth/invalid (before 1900) | future (today or later, the company's day) | after_hire
--     (on or after the hire date) {hired_on}, gender/invalid, social_insurance_no/invalid.
--  D. employee_identity_set(p_company_id, p_identity {employee_id, id_type?, id_number?, id_expiry?, nationality?, date_of_birth?, gender?,
--     social_insurance_no?}) - hr.employees.manage (a write: SUBSCRIPTION_READ_ONLY when the company may not write), then the employee
--     (NOT_FOUND), locked FOR NO KEY UPDATE (two sets of one identity are serialized: each reads what the other wrote), then the right at
--     the employee's branch (BRANCH_OUT_OF_SCOPE). Only the keys present change; a json null or a blank string clears one; an unknown key =
--     {field, code:'unknown'}; a value that is not a string = {field, code:'invalid'}; the rules (C) run on the identity as it would be
--     stored, so clearing the type of a stored number is id_type/required. Dates are YYYY-MM-DD. Nothing changed = nothing written (no audit
--     row). Result {employee_id, the seven values, created, changed, warnings} - warnings [{code:'ID_EXPIRED', id_expiry}] when the
--     document has expired (stored all the same: an expired residence permit is a fact HR has to see; the code is UPPER_SNAKE like every
--     warning code of the repo - RATE_STALE, NEGATIVE_STOCK - final fix round). An ended employee's identity may
--     still be corrected (employee_upsert edits an ended employee too). A collision is answered as (H) says
--     (raised DUPLICATE {field}, or for a member who does not cover every branch the unraised {ok:false, code:'DUPLICATE', field,
--     employee_id} - nothing written - and RATE_LIMITED once they have had too many).
--     The read is the table under RLS (the HR screens read employee_salary the same way): no read RPC.
--  E. audit_log_list: the rows of employee_identity (their images carry the numbers) only with hr.employees.manage and only for an employee
--     of the caller's branches - stricter than employee_salary's rows (permission only), as the table's policy is.
--  F. The employees import carries the identity: id_type (also رقم وطني / بطاقة قومية / جواز سفر / إقامة...), id_number, id_expiry,
--     nationality, date_of_birth, gender (also ذكر / أنثى), social_insurance_no. The import already needs hr.employees.manage (validate as a
--     read, apply as a write) and a row's branch must be one of the caller's, so the identity is applied only by a member who may read it
--     back. validate: the same rules (C) on the row's hire date, plus id_number / social_insurance_no duplicate_row (with the first row) |
--     duplicate (already held in the company) - for a caller who covers every branch; for anyone else a row with a value in either column
--     is refused {row, field, code:'out_of_scope'} whatever the value (H); the preview carries the identity; 'identities' counts the rows with one; 'warnings' (empty
--     until M4) carries {code:'ID_EXPIRED', row, id_expiry} for each passing row whose document has expired (imported all the same, as
--     employee_identity_set stores it with its warning); apply returns the same warnings in its live answer only: the job's stored
--     result (import_jobs, read with hr.employees.manage of any branch, and its audit row, read with audit.view) keeps 'warnings' [] as
--     before M4, so no identity value is stored outside employee_identity, and a replay answers 'warnings' []. apply: after
--     employee_upsert (and the salary) a row with an identity calls employee_identity_set (its refusal carries the row; the import rolls
--     back); the result and the audit event carry 'identities'. A file without the columns imports exactly as before.
--  G. report_payroll_summary (hr.payroll.view, unchanged): grouped by employee, a row also carries social_insurance_no (null when not
--     recorded) when the caller holds hr.employees.manage and covers the employee's current branch - the insurance fund's return is made
--     from this report; the key is absent for everybody else (the accountant reads the pay, not the identity). The grouping by branch or by
--     month is unchanged. No other report (no new report).
--  H. Collisions and the branches the caller cannot read (review 3). "Covers every branch" = private.can_access_branch on every branch of
--     the company, inactive ones included (all_branches, or every branch listed in member_branches; a company of one branch: everyone).
--     Such a caller reads every identity, so a collision is no news to them: DUPLICATE (raised) and duplicate / duplicate_row (import), as
--     before. For anyone else no answer may depend on what other branches hold:
--     - the import (bulk: 1000 numbers per call): the id_number and social_insurance_no columns are refused per row, {row, field,
--       code:'out_of_scope'}, whenever the row carries a value in them, held or not; nothing they send is compared (no duplicate, no
--       duplicate_row); the other identity columns import as before. A rate limit would not do here: apply rolls back its own private.hit
--       row when it refuses the file. The numbers are entered on the card (below), or imported by a member who covers every branch.
--     - employee_identity_set (one number per call): a collision (with any other employee, their own branches' included, so the answer
--       never says where the holder is) is answered without raising, {ok:false, code:'DUPLICATE', field, employee_id}, nothing written, and
--       counted with private.hit under 'm:<member>:employee_identity_dup' (the count commits because nothing is raised: the pattern of
--       approval_request and pos_pin_set, 20261126051042's "non-raising designs"); with 10 counted in the last hour, any call of that member
--       that sets a new document key (type, number, a passport's nationality) or insurance number is refused with RATE_LIMITED {retry_after,
--       reason:'identity_duplicates'} before anything is compared, colliding or not. A call that sets neither (gender, a date, a passport's
--       expiry, clearing a number...) can collide with nothing and is never limited. The
--       raw unique_violation of a concurrent write is answered the same way. Callers who cover every branch are not counted or limited.
--     Accepted residual risk (company-wide uniqueness, decided in A): a member who does not cover every branch still learns, one number per
--     call, whether a number is held - at most 10 "held" answers an hour, while a "not held" answer is a real write of that number to an
--     employee of their own branch (audited in employee_identity's audit rows, which the holders of hr.employees.manage of that branch read)
--     and is limited only by the request hook's per-user limit. Nothing says which employee or branch holds a number. The alternative
--     (uniqueness per branch) would let one document be recorded for two people of the company.
set local lock_timeout = '5s';

-- ================================================================ employee_identity (A)
create table public.employee_identity (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete restrict,
  employee_id         uuid not null,
  id_type             text check (id_type is null or id_type in ('national_id', 'passport', 'residence')),
  id_number           text check (id_number is null or (char_length(id_number) between 3 and 40 and id_number ~ '^[0-9A-Z]([0-9A-Z/ -]*[0-9A-Z])?$'
                                                        and id_number !~ '  ')),
  id_expiry           date check (id_expiry is null or id_expiry between date '1900-01-01' and date '2199-12-31'),
  nationality         text check (nationality is null or (nationality = btrim(nationality) and nationality <> '' and char_length(nationality) <= 60
                                                            and nationality !~ '[\u0001-\u001f\u007f]')),
  date_of_birth       date check (date_of_birth is null or date_of_birth >= date '1900-01-01'),
  gender              text check (gender is null or gender in ('male', 'female')),
  social_insurance_no text check (social_insurance_no is null or (char_length(social_insurance_no) between 1 and 30
                                                                    and social_insurance_no ~ '^[0-9A-Z]([0-9A-Z/ -]*[0-9A-Z])?$'
                                                                    and social_insurance_no !~ '  ')),
  created_at          timestamptz not null default now(),
  created_by          uuid,
  updated_at          timestamptz not null default now(),
  updated_by          uuid,
  unique (company_id, id),
  unique (company_id, employee_id),   -- one row per employee
  check ((id_type is null) = (id_number is null)),                                   -- a number is of a kind, a kind has a number
  check (id_expiry is null or id_number is not null),                                -- an expiry belongs to a document
  check (id_expiry is null or date_of_birth is null or id_expiry > date_of_birth),
  -- born in the past: before the day of the write (UTC; the RPC holds the company's day, which is never later than this bound)
  check (date_of_birth is null or date_of_birth <= (updated_at at time zone 'UTC')::date),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict
);
-- The key of "one person per document" (A): the type and the number's letters and digits ("12-345 6" = "123456"); a passport number is
-- unique only per issuing country, so a passport's key also carries the nationality (lower case, inner blanks made one) and a passport
-- without a nationality has no key (nothing to compare it with: never refused as a duplicate). Null = no key. ONE place for the rule: the
-- unique index below, employee_identity_set's and import_employees_validate's pre-checks (DUPLICATE before the index fires) all read it.
create or replace function private.identity_doc_key(p_type text, p_number text, p_nationality text)
returns text
language sql immutable parallel safe set search_path = ''
as $$
  select case when p_type is null or p_number is null then null
              when p_type = 'passport' then
                case when nullif(btrim(p_nationality), '') is null then null
                     else 'passport|' || regexp_replace(p_number, '[^0-9A-Z]', '', 'g') || '|'
                          || lower(regexp_replace(btrim(p_nationality), '[[:space:]]+', ' ', 'g')) end
              else p_type || '|' || regexp_replace(p_number, '[^0-9A-Z]', '', 'g') end;
$$;
revoke execute on function private.identity_doc_key(text, text, text) from public, anon, authenticated;   -- definer functions and the index
-- the same document (or insurance number) is one person: compared on its letters and digits only ("12-345 6" = "123456")
create unique index employee_identity_id_number_uq
  on public.employee_identity (company_id, private.identity_doc_key(id_type, id_number, nationality))
  where private.identity_doc_key(id_type, id_number, nationality) is not null;
create unique index employee_identity_si_uq
  on public.employee_identity (company_id, regexp_replace(social_insurance_no, '[^0-9A-Z]', '', 'g')) where social_insurance_no is not null;

-- ================================================================ RLS, grants, audit (B)
alter table public.employee_identity enable row level security;
alter table public.employee_identity force row level security;
revoke all on public.employee_identity from public, anon, authenticated;
grant select on public.employee_identity to authenticated;
create trigger audit_employee_identity after insert or update or delete on public.employee_identity
  for each row execute function private.audit_trigger();
-- hr.employees.manage AND the employee's (current) branch; nobody else (not hr.view, not the attendance / advances / payroll rights)
create policy employee_identity_select on public.employee_identity for select to authenticated
  using ((select private.has_permission(company_id, 'hr.employees.manage'))
         and exists (select 1 from public.employees e
                      where e.company_id = employee_identity.company_id and e.id = employee_identity.employee_id
                        and private.can_access_branch(e.company_id, e.branch_id)));

-- ================================================================ private helpers (C)
-- A document or insurance number as stored: Arabic-Indic / Persian digits to ASCII, Latin letters upper case, the ends trimmed (every
-- Unicode blank, private.trim_ws) and inner runs of blanks made one space. Anything else stays as typed, so the check refuses it.
create or replace function private.identity_code(p_text text)
returns text
language sql immutable parallel safe set search_path = ''
as $$
  select nullif(regexp_replace(upper(translate(private.trim_ws(p_text), '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')), '[[:space:]]+', ' ', 'g'), '');
$$;
revoke execute on function private.identity_code(text) from public, anon, authenticated;

-- A day as an import cell gives it: YYYY-MM-DD or DD/MM/YYYY (one-digit parts accepted), the digits already ASCII; null when it is not
-- a real day (the hired_on rule of import_employees_validate, without its range: the identity rules judge the range).
create or replace function private.identity_import_day(p_text text)
returns date
language plpgsql stable parallel safe set search_path = ''
as $$
declare
  v date;
begin
  if p_text ~ '^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$' then
    v := to_date(p_text, 'YYYY-MM-DD');
    if to_char(v, 'YYYY-FMMM-FMDD') <> regexp_replace(p_text, '-0', '-', 'g') then return null; end if;
  elsif p_text ~ '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$' then
    v := to_date(p_text, 'DD/MM/YYYY');
    if to_char(v, 'FMDD/FMMM/YYYY') <> regexp_replace(regexp_replace(p_text, '^0', ''), '/0', '/', 'g') then return null; end if;
  else
    return null;
  end if;
  return v;
exception when others then
  return null;
end $$;
revoke execute on function private.identity_import_day(text) from public, anon, authenticated;

-- The rules of an identity, on values already read (D): the errors [{field, code, ...}] in field order, '[]' when none. ONE place for the
-- RPC and the import. p_hired = the employee's hire date (null in the import when the row's own hire date was refused), p_today = the
-- company's day.
create or replace function private.employee_identity_errors(
  p_hired date, p_today date, p_id_type text, p_id_number text, p_id_expiry date, p_nationality text, p_dob date, p_gender text, p_si text)
returns jsonb
language plpgsql immutable parallel safe set search_path = ''
as $$
declare
  e jsonb := '[]'::jsonb;
begin
  if p_id_type is not null and p_id_type not in ('national_id', 'passport', 'residence') then
    e := e || jsonb_build_object('field', 'id_type', 'code', 'invalid');
  elsif p_id_type is null and p_id_number is not null then
    e := e || jsonb_build_object('field', 'id_type', 'code', 'required');
  end if;
  if p_id_number is not null and not (char_length(p_id_number) between 3 and 40 and p_id_number ~ '^[0-9A-Z]([0-9A-Z/ -]*[0-9A-Z])?$') then
    e := e || jsonb_build_object('field', 'id_number', 'code', 'invalid');
  elsif p_id_number is null and (p_id_type is not null or p_id_expiry is not null) then
    e := e || jsonb_build_object('field', 'id_number', 'code', 'required');
  end if;
  if p_id_expiry is not null and (p_id_expiry < date '1900-01-01' or p_id_expiry > date '2199-12-31') then
    e := e || jsonb_build_object('field', 'id_expiry', 'code', 'invalid');
  elsif p_id_expiry is not null and p_dob is not null and p_id_expiry <= p_dob then
    e := e || jsonb_build_object('field', 'id_expiry', 'code', 'before_birth', 'date_of_birth', p_dob);
  end if;
  if p_nationality is not null and (p_nationality = '' or char_length(p_nationality) > 60 or p_nationality ~ '[\u0001-\u001f\u007f]') then
    e := e || jsonb_build_object('field', 'nationality', 'code', 'invalid');
  end if;
  if p_dob is not null then
    if p_dob < date '1900-01-01' then
      e := e || jsonb_build_object('field', 'date_of_birth', 'code', 'invalid');
    elsif p_dob >= p_today then
      e := e || jsonb_build_object('field', 'date_of_birth', 'code', 'future');
    elsif p_hired is not null and p_dob >= p_hired then
      e := e || jsonb_build_object('field', 'date_of_birth', 'code', 'after_hire', 'hired_on', p_hired);
    end if;
  end if;
  if p_gender is not null and p_gender not in ('male', 'female') then
    e := e || jsonb_build_object('field', 'gender', 'code', 'invalid');
  end if;
  if p_si is not null and not (char_length(p_si) between 1 and 30 and p_si ~ '^[0-9A-Z]([0-9A-Z/ -]*[0-9A-Z])?$') then
    e := e || jsonb_build_object('field', 'social_insurance_no', 'code', 'invalid');
  end if;
  return e;
end $$;
revoke execute on function private.employee_identity_errors(date, date, text, text, date, text, date, text, text) from public, anon, authenticated;

-- The first collision of an identity with another employee's in the company (H): 'id_number' (the document key, private.identity_doc_key),
-- 'social_insurance_no' (the insurance number's letters and digits), null when none. ONE place for employee_identity_set's comparison.
create or replace function private.employee_identity_dup(p_company uuid, p_employee uuid, p_type text, p_number text, p_nat text, p_si text)
returns text
language sql stable set search_path = ''
as $$
  select case
    when private.identity_doc_key(p_type, p_number, p_nat) is not null and exists (
           select 1 from public.employee_identity i
            where i.company_id = p_company and i.employee_id <> p_employee
              and private.identity_doc_key(i.id_type, i.id_number, i.nationality) = private.identity_doc_key(p_type, p_number, p_nat))
      then 'id_number'
    when p_si is not null and exists (
           select 1 from public.employee_identity i
            where i.company_id = p_company and i.employee_id <> p_employee and i.social_insurance_no is not null
              and regexp_replace(i.social_insurance_no, '[^0-9A-Z]', '', 'g') = regexp_replace(p_si, '[^0-9A-Z]', '', 'g'))
      then 'social_insurance_no'
  end;
$$;
revoke execute on function private.employee_identity_dup(uuid, uuid, text, text, text, text) from public, anon, authenticated;

-- ================================================================ employee_identity_set (D)
create or replace function public.employee_identity_set(p_company_id uuid, p_identity jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_bad text[] := '{}';          -- the fields refused for their shape (the rules then say nothing more of them)
  v_emp public.employees%rowtype;
  v_cur public.employee_identity%rowtype;
  v_have boolean;
  v_k text;
  v_today date;
  v_type text; v_number text; v_expiry date; v_nat text; v_dob date; v_gender text; v_si text;
  v_rules jsonb;
  v_changed boolean;
  v_created boolean := false;
  v_cname text;
  v_warn jsonb := '[]'::jsonb;
  c_dup_max constant int := 10;      -- (H) the collision answers a member who does not cover every branch gets per hour
  c_dup_window constant int := 3600;
  v_member uuid;
  v_cover boolean;                   -- (H) the caller covers every branch of the company (reads every identity)
  v_keys_changed boolean;            -- (H) a new document key or insurance number is set (one that may collide)
  v_rl_key text;
  v_rl_n int;
  v_rl_min timestamptz;
  v_dup text;                        -- the field of the collision (id_number | social_insurance_no), null when none
begin
  v_member := private.authorize(p_company_id, 'hr.employees.manage');
  if p_identity is null or jsonb_typeof(p_identity) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'identity', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_identity -> 'employee_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'employee_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_identity -> 'employee_id') <> 'string' or (p_identity ->> 'employee_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'employee_id', 'code', 'invalid')))::text;
  end if;
  -- the employee, locked: two sets of the same identity are serialized (each reads what the other wrote: a key not sent stays)
  select e.* into v_emp from public.employees e
   where e.company_id = p_company_id and e.id = (p_identity ->> 'employee_id')::uuid for no key update of e;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.employees.manage', v_emp.branch_id);

  select i.* into v_cur from public.employee_identity i where i.company_id = p_company_id and i.employee_id = v_emp.id;
  v_have := found;
  v_type := v_cur.id_type; v_number := v_cur.id_number; v_expiry := v_cur.id_expiry; v_nat := v_cur.nationality; v_dob := v_cur.date_of_birth;
  v_gender := v_cur.gender; v_si := v_cur.social_insurance_no;

  -- ---------------------------------------------------------------- fields (only the keys present change; a json null clears one)
  for v_k in select k from jsonb_object_keys(p_identity) k order by k loop
    if v_k not in ('employee_id', 'id_type', 'id_number', 'id_expiry', 'nationality', 'date_of_birth', 'gender', 'social_insurance_no') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif v_k <> 'employee_id' and jsonb_typeof(p_identity -> v_k) not in ('string', 'null') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      v_bad := v_bad || v_k;
    end if;
  end loop;
  if p_identity ? 'id_type' and not 'id_type' = any (v_bad) then
    v_type := nullif(private.trim_ws(p_identity ->> 'id_type'), '');
  end if;
  if p_identity ? 'id_number' and not 'id_number' = any (v_bad) then
    v_number := private.identity_code(p_identity ->> 'id_number');
  end if;
  if p_identity ? 'nationality' and not 'nationality' = any (v_bad) then
    v_nat := nullif(private.trim_ws(p_identity ->> 'nationality'), '');
  end if;
  if p_identity ? 'gender' and not 'gender' = any (v_bad) then
    v_gender := nullif(private.trim_ws(p_identity ->> 'gender'), '');
  end if;
  if p_identity ? 'social_insurance_no' and not 'social_insurance_no' = any (v_bad) then
    v_si := private.identity_code(p_identity ->> 'social_insurance_no');
  end if;
  if p_identity ? 'id_expiry' and not 'id_expiry' = any (v_bad) then
    v_expiry := null;
    if jsonb_typeof(p_identity -> 'id_expiry') = 'string' and private.trim_ws(p_identity ->> 'id_expiry') <> '' then
      begin
        if (p_identity ->> 'id_expiry') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_expiry := (p_identity ->> 'id_expiry')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'id_expiry', 'code', 'invalid');
        v_bad := v_bad || 'id_expiry'::text;
      end;
    end if;
  end if;
  if p_identity ? 'date_of_birth' and not 'date_of_birth' = any (v_bad) then
    v_dob := null;
    if jsonb_typeof(p_identity -> 'date_of_birth') = 'string' and private.trim_ws(p_identity ->> 'date_of_birth') <> '' then
      begin
        if (p_identity ->> 'date_of_birth') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_dob := (p_identity ->> 'date_of_birth')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'date_of_birth', 'code', 'invalid');
        v_bad := v_bad || 'date_of_birth'::text;
      end;
    end if;
  end if;

  -- ---------------------------------------------------------------- the rules, on the identity as it would be stored
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_rules := private.employee_identity_errors(v_emp.hired_on, v_today, v_type, v_number, v_expiry, v_nat, v_dob, v_gender, v_si);
  select v_errors || coalesce(jsonb_agg(x.e order by x.n), '[]'::jsonb) into v_errors
    from jsonb_array_elements(v_rules) with ordinality x(e, n) where not (x.e ->> 'field') = any (v_bad);
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- one person per document and per insurance number in the company (letters and digits compared; a passport per nationality: the
  -- index's key, private.identity_doc_key). (H) A caller who covers every branch reads every identity: the collision is raised as
  -- DUPLICATE. A caller who does not would learn from it a number held at a branch they cannot read, so for them every collision (their
  -- own branches' included: the answer never says where the holder is) is answered WITHOUT raising, {ok:false, code:'DUPLICATE', field},
  -- and counted (private.hit, key 'm:<member>:employee_identity_dup'; the count commits because nothing is raised); once the member has
  -- c_dup_max collisions in the last hour, every new document key or insurance number set by that member is refused with RATE_LIMITED
  -- {retry_after, reason:'identity_duplicates'} BEFORE the comparison, colliding or not, so the refusal says nothing of what is held.
  -- Serialized per member (an advisory lock), so the count is exact.
  v_cover := not exists (select 1 from public.branches b where b.company_id = p_company_id and not private.can_access_branch(p_company_id, b.id));
  v_keys_changed := (private.identity_doc_key(v_type, v_number, v_nat) is not null
                     and private.identity_doc_key(v_type, v_number, v_nat)
                           is distinct from private.identity_doc_key(v_cur.id_type, v_cur.id_number, v_cur.nationality))
                    or (v_si is not null
                        and regexp_replace(v_si, '[^0-9A-Z]', '', 'g') is distinct from regexp_replace(v_cur.social_insurance_no, '[^0-9A-Z]', '', 'g'));
  v_rl_key := 'm:' || v_member::text || ':employee_identity_dup';
  if not v_cover and v_keys_changed then
    perform pg_advisory_xact_lock(hashtextextended(v_rl_key, 0));
    select count(*)::int, min(h.hit_at) into v_rl_n, v_rl_min
      from private.rate_hits h where h.key = v_rl_key and h.hit_at > now() - c_dup_window * interval '1 second';
    if v_rl_n >= c_dup_max then
      raise exception using errcode = 'PT429', message = 'RATE_LIMITED',
        detail = jsonb_build_object('retry_after', greatest(1, least(c_dup_window, ceil(c_dup_window - extract(epoch from (now() - v_rl_min)))::int)),
                                    'reason', 'identity_duplicates')::text;
    end if;
  end if;
  v_dup := private.employee_identity_dup(p_company_id, v_emp.id, v_type, v_number, v_nat, v_si);
  if v_dup is not null then
    if v_cover then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', v_dup)::text;
    end if;
    perform private.hit(v_rl_key, c_dup_max, c_dup_window);
    return jsonb_build_object('ok', false, 'code', 'DUPLICATE', 'field', v_dup, 'employee_id', v_emp.id);
  end if;

  -- ---------------------------------------------------------------- write (the row trigger audits it); nothing changed = nothing written
  v_changed := case when v_have then (v_cur.id_type, v_cur.id_number, v_cur.id_expiry, v_cur.nationality, v_cur.date_of_birth, v_cur.gender,
                                      v_cur.social_insurance_no) is distinct from (v_type, v_number, v_expiry, v_nat, v_dob, v_gender, v_si)
                    else num_nonnulls(v_type, v_number, v_expiry, v_nat, v_dob, v_gender, v_si) > 0 end;
  if v_changed then
    begin
      if v_have then
        update public.employee_identity i
           set id_type = v_type, id_number = v_number, id_expiry = v_expiry, nationality = v_nat, date_of_birth = v_dob, gender = v_gender,
               social_insurance_no = v_si, updated_at = now(), updated_by = auth.uid()
         where i.company_id = p_company_id and i.id = v_cur.id;
      else
        insert into public.employee_identity (company_id, employee_id, id_type, id_number, id_expiry, nationality, date_of_birth, gender,
                                              social_insurance_no, created_by, updated_by)
        values (p_company_id, v_emp.id, v_type, v_number, v_expiry, v_nat, v_dob, v_gender, v_si, auth.uid(), auth.uid());
        v_created := true;
      end if;
    exception when unique_violation then
      -- a concurrent write took the number between the comparison and the write: the same answer as the comparison's (H)
      get stacked diagnostics v_cname = constraint_name;
      v_dup := case v_cname when 'employee_identity_id_number_uq' then 'id_number' when 'employee_identity_si_uq' then 'social_insurance_no' end;
      if v_dup is null then
        raise;
      elsif v_cover then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', v_dup)::text;
      end if;
      perform private.hit(v_rl_key, c_dup_max, c_dup_window);
      return jsonb_build_object('ok', false, 'code', 'DUPLICATE', 'field', v_dup, 'employee_id', v_emp.id);
    end;
  end if;
  if v_expiry is not null and v_expiry < v_today then
    v_warn := v_warn || jsonb_build_object('code', 'ID_EXPIRED', 'id_expiry', v_expiry);
  end if;
  return jsonb_build_object('employee_id', v_emp.id, 'id_type', v_type, 'id_number', v_number, 'id_expiry', v_expiry, 'nationality', v_nat,
                            'date_of_birth', v_dob, 'gender', v_gender, 'social_insurance_no', v_si, 'created', v_created, 'changed', v_changed,
                            'warnings', v_warn);
end $$;
revoke execute on function public.employee_identity_set(uuid, jsonb) from public, anon;
grant execute on function public.employee_identity_set(uuid, jsonb) to authenticated;

-- ================================================================ audit_log_list (latest earlier body: 20270120000010_hr_cash_privacy.sql) (E)
-- Unchanged except the marked M4 lines.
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
  v_pay boolean;    -- T5-7 (fix round 1, I3)
  v_adv boolean;    -- T5-7 (fix round 1, I3)
  v_hid uuid[];     -- T5-8b
  v_idn boolean;    -- M4
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7
  v_hid := private.hr_cash_hidden_ids(p_company_id);                                           -- T5-8b
  v_idn := private.has_permission(p_company_id, 'hr.employees.manage');                        -- M4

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
             -- T5-7 (fix round 1, I3; q9): salaries and pay components (their row images carry the amounts) only with hr.payroll.view;
             -- advances and their installments (amounts, schedules, postponements) with hr.advances.manage or hr.payroll.view
             and (v_pay or l.table_name not in ('employee_salary', 'employee_components'))
             and (v_adv or l.table_name not in ('employee_advances', 'advance_installments'))
             -- T5-8 (carry 4): the payroll rows (lines, adjustments, payments, runs) and the pay component rates only with hr.payroll.view
             and (v_pay or l.table_name not in ('payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments',
                                                'payroll_payment_lines', 'pay_components'))
             -- T5-8b: the rows of a payroll / advance voucher the caller may not read, of its entry and reversal, and of their lines
             and (cardinality(v_hid) = 0
                  or not coalesce(case l.table_name
                            when 'vouchers' then l.record_id = any (v_hid)
                            when 'journal_entries' then l.record_id = any (v_hid)
                            when 'journal_lines' then (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid = any (v_hid)
                            when 'voucher_allocations' then (coalesce(l.new_data, l.old_data) ->> 'voucher_id')::uuid = any (v_hid)
                            else false end, false))
             -- M4: an employee's identity (its row images carry the document and insurance numbers) only with hr.employees.manage, and
             -- only for an employee of the caller's branches (the employee's current branch: the rule of the table's own policy)
             and (l.table_name <> 'employee_identity'
                  or (v_idn and exists (select 1 from public.employees e
                                         where e.company_id = p_company_id
                                           and e.id = (coalesce(l.new_data, l.old_data) ->> 'employee_id')::uuid
                                           and private.can_access_branch(e.company_id, e.branch_id))))
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;
revoke execute on function public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.audit_log_list(uuid, jsonb) to authenticated;

-- ================================================================ import_employees_validate / import_employees_apply (F)
-- latest earlier bodies: 20270120000007_hr_core.sql. Unchanged except the marked M4 lines.
create or replace function public.import_employees_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_max constant int := 1000;
  v_member uuid;
  v_all boolean;
  v_mine uuid[];
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_errs jsonb[] := '{}';
  v_prev jsonb[] := '{}';
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_n0 int;
  v_txt text;
  v_code text;
  v_name text;
  v_phone text;
  v_dept text;
  v_job text;
  v_hired date;
  v_pay text;
  v_bank text;
  v_basic numeric;
  v_scur text;
  v_tok text;
  v_b jsonb;
  v_bid uuid;
  v_bbad boolean;
  v_single uuid;
  v_nactive int;
  v_branches jsonb;
  v_have jsonb;
  v_codes jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_seen_code jsonb := '{}'::jsonb;
  v_key text;
  v_salaries int := 0;
  v_valid boolean;
  v_today date;                              -- M4
  v_itype text; v_inum text; v_iexp date; v_inat text; v_idob date; v_igen text; v_isi text;   -- M4
  v_ibad text[];                             -- M4: the identity fields refused for their shape
  v_have_id jsonb; v_have_si jsonb;          -- M4
  v_seen_id jsonb := '{}'::jsonb;            -- M4
  v_seen_si jsonb := '{}'::jsonb;            -- M4
  v_identities int := 0;                     -- M4
  v_warn jsonb[] := '{}';                    -- M4: ID_EXPIRED of the rows that pass
  v_cover boolean;                           -- M4 (H): the caller covers every branch of the company
begin
  v_member := private.authorize(p_company_id, 'hr.employees.manage', null, false);

  -- ---------------------------------------------------------------- shape (as import_suppliers_validate)
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id' or p_rows ? 'file_name') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_rows -> 'request_id') <> 'string' then raise exception 'x'; end if;
        perform (p_rows ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null'
       and (jsonb_typeof(p_rows -> 'file_name') <> 'string' or char_length(p_rows ->> 'file_name') > 200) then
      v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;
  -- a salary needs hr.payroll.view (asked before anything is read)
  if exists (select 1 from jsonb_array_elements(v_rows) r
              where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'basic_salary') in ('string', 'number')
                and private.trim_ws(r ->> 'basic_salary') <> '') then
    perform private.authorize(p_company_id, 'hr.payroll.view', null, false);
  end if;

  -- ---------------------------------------------------------------- reference data, read ONCE
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_mine := array(select mb.branch_id from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_member order by mb.branch_id);
  select count(*)::int, (array_agg(b.id))[1] into v_nactive, v_single from public.branches b where b.company_id = p_company_id and b.is_active;
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('id', x.id, 'a', x.a, 'n', x.n)), '{}'::jsonb) into v_branches
    from (select y.k, (array_agg(y.id order by y.o, y.id))[1] as id, (array_agg(y.a order by y.o, y.id))[1] as a, count(distinct y.id) as n
            from (select lower(private.trim_ws(b.name_ar)) as k, b.id, b.is_active as a, 1 as o from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.code)), b.id, b.is_active, 2 from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.name_en)), b.id, b.is_active, 3 from public.branches b where b.company_id = p_company_id and b.name_en is not null) y
           group by y.k) x;
  select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have
    from (select distinct lower(private.trim_ws(e.full_name)) || '|' || regexp_replace(coalesce(e.phone, ''), '[^0-9+]', '', 'g') as k
            from public.employees e where e.company_id = p_company_id) x;
  select coalesce(jsonb_object_agg(lower(e.code), true), '{}'::jsonb) into v_codes from public.employees e where e.company_id = p_company_id;
  -- M4: the company's day, and the documents and insurance numbers already held (the unique indexes' keys: private.identity_doc_key, the
  -- insurance number's letters and digits). (H) Read only for a caller who covers every branch of the company (who reads every identity):
  -- for anyone else the id_number and social_insurance_no columns are refused (out_of_scope), so nothing they send is compared.
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_cover := not exists (select 1 from public.branches b where b.company_id = p_company_id and not private.can_access_branch(p_company_id, b.id));
  v_have_id := '{}'::jsonb;
  v_have_si := '{}'::jsonb;
  if v_cover then
    select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have_id
      from (select distinct private.identity_doc_key(i.id_type, i.id_number, i.nationality) as k
              from public.employee_identity i where i.company_id = p_company_id
               and private.identity_doc_key(i.id_type, i.id_number, i.nationality) is not null) x;
    select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have_si
      from (select distinct regexp_replace(i.social_insurance_no, '[^0-9A-Z]', '', 'g') as k
              from public.employee_identity i where i.company_id = p_company_id and i.social_insurance_no is not null) x;
  end if;

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_code := null; v_name := null; v_phone := null; v_dept := null; v_job := null; v_hired := null; v_pay := 'cash'; v_bank := null;
    v_basic := null; v_scur := 'SDG'; v_bid := null; v_bbad := false;
    v_itype := null; v_inum := null; v_iexp := null; v_inat := null; v_idob := null; v_igen := null; v_isi := null; v_ibad := '{}';   -- M4
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('code', 'full_name', 'phone', 'branch', 'department', 'job_title', 'hired_on', 'pay_method', 'bank_account',
                     'basic_salary', 'salary_currency',
                     'id_type', 'id_number', 'id_expiry', 'nationality', 'date_of_birth', 'gender', 'social_insurance_no') then   -- M4
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      elsif jsonb_typeof(v_row -> v_k) in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
      end if;
    end loop;
    -- code (optional: E00001.. at apply)
    if jsonb_typeof(v_row -> 'code') in ('string', 'number') then
      v_code := nullif(translate(private.trim_ws(v_row ->> 'code'), c_from, c_to), '');
      if v_code is not null and (char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
        v_code := null;
      elsif v_code is not null then
        if v_seen_code ? lower(v_code) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'duplicate_row', 'value', (v_seen_code ->> lower(v_code))::int));
        else
          v_seen_code := v_seen_code || jsonb_build_object(lower(v_code), v_i);
          if v_codes ? lower(v_code) then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'duplicate'));
          end if;
        end if;
      end if;
    end if;
    -- full_name
    v_name := case when jsonb_typeof(v_row -> 'full_name') in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'full_name'), '') end;
    if v_name is null then
      if coalesce(jsonb_typeof(v_row -> 'full_name'), 'null') not in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'required'));
      end if;
    elsif char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'invalid'));
    end if;
    -- phone
    if jsonb_typeof(v_row -> 'phone') in ('string', 'number') then
      v_phone := nullif(translate(private.trim_ws(v_row ->> 'phone'), c_from, c_to), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'phone', 'code', 'invalid'));
        v_phone := null;
      end if;
    end if;
    -- department, job_title, bank_account
    if jsonb_typeof(v_row -> 'department') in ('string', 'number') then
      v_dept := nullif(private.trim_ws(v_row ->> 'department'), '');
      if char_length(v_dept) > 120 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'department', 'code', 'invalid')); end if;
    end if;
    if jsonb_typeof(v_row -> 'job_title') in ('string', 'number') then
      v_job := nullif(private.trim_ws(v_row ->> 'job_title'), '');
      if char_length(v_job) > 120 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'job_title', 'code', 'invalid')); end if;
    end if;
    if jsonb_typeof(v_row -> 'bank_account') in ('string', 'number') then
      v_bank := nullif(translate(private.trim_ws(v_row ->> 'bank_account'), c_from, c_to), '');
      if char_length(v_bank) > 60 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'bank_account', 'code', 'invalid')); end if;
    end if;
    -- pay_method
    if jsonb_typeof(v_row -> 'pay_method') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'pay_method')), '');
      v_pay := case when v_txt is null or v_txt in ('cash', 'نقد', 'نقدا', 'نقداً', 'كاش') then 'cash'
                    when v_txt in ('bank', 'بنك', 'بنكك') then 'bank' end;
      if v_pay is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'pay_method', 'code', 'invalid'));
        v_pay := 'cash';
      end if;
    end if;
    -- hired_on (required): YYYY-MM-DD or DD/MM/YYYY
    v_txt := case when jsonb_typeof(v_row -> 'hired_on') in ('string', 'number') then nullif(translate(private.trim_ws(v_row ->> 'hired_on'), c_from, c_to), '') end;
    if v_txt is null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'hired_on', 'code', 'required'));
    else
      begin
        if v_txt ~ '^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$' then
          v_hired := to_date(v_txt, 'YYYY-MM-DD');
          if to_char(v_hired, 'YYYY-FMMM-FMDD') <> regexp_replace(v_txt, '-0', '-', 'g') then raise exception 'x'; end if;
        elsif v_txt ~ '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$' then
          v_hired := to_date(v_txt, 'DD/MM/YYYY');
          if to_char(v_hired, 'FMDD/FMMM/YYYY') <> regexp_replace(regexp_replace(v_txt, '^0', ''), '/0', '/', 'g') then raise exception 'x'; end if;
        else
          raise exception 'x';
        end if;
        if v_hired < date '1950-01-01' or v_hired > current_date + 366 then raise exception 'x'; end if;
      exception when others then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'hired_on', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_hired := null;
      end;
    end if;
    -- basic_salary, salary_currency
    if jsonb_typeof(v_row -> 'salary_currency') in ('string', 'number') then
      v_txt := nullif(upper(private.trim_ws(v_row ->> 'salary_currency')), '');
      v_scur := case when v_txt is null or v_txt in ('SDG', 'جنيه') then 'SDG' when v_txt in ('USD', 'دولار') then 'USD' end;
      if v_scur is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'salary_currency', 'code', 'invalid'));
        v_scur := 'SDG';
      end if;
    end if;
    if jsonb_typeof(v_row -> 'basic_salary') in ('string', 'number') then
      v_txt := nullif(replace(translate(private.trim_ws(v_row ->> 'basic_salary'), c_from, c_to), ',', ''), '');
      if v_txt is not null then
        if v_txt ~ '^[0-9]{1,12}(\.[0-9]+)?$' and v_txt::numeric < 1000000000000 and v_txt::numeric = round(v_txt::numeric, 2) then
          v_basic := v_txt::numeric;
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'basic_salary', 'code', 'invalid'));
        end if;
      end if;
    end if;
    -- branch: given (name_ar, code or name_en), else the caller's only branch, else the company's only active branch
    if jsonb_typeof(v_row -> 'branch') in ('string', 'number') then
      v_tok := private.trim_ws(v_row ->> 'branch');
      if v_tok <> '' then
        v_b := v_branches -> lower(v_tok);
        v_bbad := true;
        if v_b is null or (v_b ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'not_found', 'value', v_tok));
        elsif not (v_b ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'inactive', 'value', v_tok));
        elsif not v_all and not ((v_b ->> 'id')::uuid = any (v_mine)) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'out_of_scope', 'value', v_tok));
        else
          v_bbad := false;
          v_bid := (v_b ->> 'id')::uuid;
        end if;
      end if;
    end if;
    if v_bid is null and not v_bbad then
      v_bid := coalesce(case when not v_all and cardinality(v_mine) = 1 then v_mine[1] end, case when v_nactive = 1 then v_single end);
      if v_bid is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'required'));
      end if;
    end if;
    -- M4: the identity (written after the employee by employee_identity_set, whose rules - private.employee_identity_errors - are
    -- applied here too, on the row's own hire date). Words a sheet may use for the type and the gender; digits in any script.
    if jsonb_typeof(v_row -> 'id_type') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'id_type')), '');
      v_itype := case when v_txt is null then null
                      when v_txt in ('national_id', 'national id', 'رقم وطني', 'الرقم الوطني', 'رقم قومي', 'الرقم القومي', 'بطاقة قومية',
                                     'البطاقة القومية', 'هوية', 'الهوية') then 'national_id'
                      when v_txt in ('passport', 'جواز', 'جواز سفر', 'جواز السفر') then 'passport'
                      when v_txt in ('residence', 'residence permit', 'إقامة', 'اقامة', 'الإقامة', 'الاقامة') then 'residence' end;
      if v_txt is not null and v_itype is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_type', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'id_type'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'id_number') in ('string', 'number') then
      v_inum := private.identity_code(v_row ->> 'id_number');
    end if;
    if jsonb_typeof(v_row -> 'social_insurance_no') in ('string', 'number') then
      v_isi := private.identity_code(v_row ->> 'social_insurance_no');
    end if;
    -- (H) a caller who does not cover every branch may not import a document or insurance number: whether it is held elsewhere would be
    -- the answer (a bulk test of numbers held at branches they cannot read). Refused whatever it is, never compared.
    if not v_cover and v_inum is not null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'out_of_scope'));
      v_ibad := v_ibad || 'id_number'::text;
    end if;
    if not v_cover and v_isi is not null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'out_of_scope'));
      v_ibad := v_ibad || 'social_insurance_no'::text;
    end if;
    if jsonb_typeof(v_row -> 'nationality') in ('string', 'number') then
      v_inat := nullif(private.trim_ws(v_row ->> 'nationality'), '');
    end if;
    if jsonb_typeof(v_row -> 'gender') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'gender')), '');
      v_igen := case when v_txt is null then null when v_txt in ('male', 'm', 'ذكر') then 'male' when v_txt in ('female', 'f', 'أنثى', 'انثى') then 'female' end;
      if v_txt is not null and v_igen is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'gender', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'gender'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'id_expiry') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'id_expiry'), c_from, c_to), '');
      v_iexp := private.identity_import_day(v_txt);
      if v_txt is not null and v_iexp is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_expiry', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'id_expiry'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'date_of_birth') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'date_of_birth'), c_from, c_to), '');
      v_idob := private.identity_import_day(v_txt);
      if v_txt is not null and v_idob is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'date_of_birth', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'date_of_birth'::text;
      end if;
    end if;
    select v_errs || coalesce(array_agg(x.e || jsonb_build_object('row', v_i) order by x.n), '{}'::jsonb[]) into v_errs
      from jsonb_array_elements(private.employee_identity_errors(v_hired, v_today, v_itype, v_inum, v_iexp, v_inat, v_idob, v_igen, v_isi))
           with ordinality x(e, n)
     where not (x.e ->> 'field') = any (v_ibad);
    -- one person per document and per insurance number: twice in the file, or already in the company
    v_key := case when v_cover then private.identity_doc_key(v_itype, v_inum, v_inat) end;   -- null: no number, a passport without a
                                                                                              -- nationality, or not compared (H)
    if v_key is not null then
      if v_seen_id ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'duplicate_row', 'value', (v_seen_id ->> v_key)::int));
      else
        v_seen_id := v_seen_id || jsonb_build_object(v_key, v_i);
        if v_have_id ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if v_cover and v_isi is not null then   -- (H)
      v_key := regexp_replace(v_isi, '[^0-9A-Z]', '', 'g');
      if v_seen_si ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'duplicate_row', 'value', (v_seen_si ->> v_key)::int));
      else
        v_seen_si := v_seen_si || jsonb_build_object(v_key, v_i);
        if v_have_si ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    -- the same person twice in the file, or already in the company (lower(trimmed name) | the phone's digits and +)
    if v_name is not null then
      v_key := lower(v_name) || '|' || regexp_replace(coalesce(v_phone, ''), '[^0-9+]', '', 'g');
      if v_seen ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'duplicate_row', 'value', (v_seen ->> v_key)::int));
      else
        v_seen := v_seen || jsonb_build_object(v_key, v_i);
        if v_have ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if cardinality(v_errs) = v_n0 then
      v_prev := array_append(v_prev, jsonb_build_object('row', v_i, 'code', v_code, 'full_name', v_name, 'phone', v_phone, 'branch_id', v_bid,
        'department', v_dept, 'job_title', v_job, 'hired_on', v_hired, 'pay_method', v_pay, 'bank_account', v_bank,
        'basic_salary', v_basic, 'salary_currency', case when v_basic is not null then v_scur end)
        -- M4
        || jsonb_build_object('id_type', v_itype, 'id_number', v_inum, 'id_expiry', v_iexp, 'nationality', v_inat, 'date_of_birth', v_idob,
                              'gender', v_igen, 'social_insurance_no', v_isi));
      if v_basic is not null then v_salaries := v_salaries + 1; end if;
      if num_nonnulls(v_itype, v_inum, v_iexp, v_inat, v_idob, v_igen, v_isi) > 0 then v_identities := v_identities + 1; end if;   -- M4
      if v_iexp is not null and v_iexp < v_today then   -- M4: employee_identity_set's warning, with the row (stored all the same)
        v_warn := array_append(v_warn, jsonb_build_object('code', 'ID_EXPIRED', 'row', v_i, 'id_expiry', v_iexp));
      end if;
    end if;
  end loop;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors from unnest(v_errs) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;
  v_valid := jsonb_array_length(v_errors) = 0 and not v_trunc;
  return jsonb_build_object('valid', v_valid, 'errors', v_errors, 'truncated', v_trunc, 'rows', jsonb_array_length(v_rows),
    'employees', case when v_valid then cardinality(v_prev) else 0 end, 'salaries', case when v_valid then v_salaries else 0 end,
    'identities', case when v_valid then v_identities else 0 end,   -- M4
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end,
    'warnings', case when v_valid then to_jsonb(v_warn) else '[]'::jsonb end);   -- M4: ID_EXPIRED {row, id_expiry}
end $$;
revoke execute on function public.import_employees_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_employees_validate(uuid, jsonb) to authenticated;

-- ================================================================ import_employees_apply (L)
create or replace function public.import_employees_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_rows jsonb;
  v_req uuid;
  v_file text;
  v_md5 text;
  v_prev public.import_jobs%rowtype;
  v_val jsonb;
  v_job uuid := gen_random_uuid();
  v_p jsonb;
  v_e jsonb;
  v_n int := 0;
  v_sal int := 0;
  v_idn int := 0;   -- M4
  v_ir jsonb;       -- M4 (H): employee_identity_set's answer
  v_next bigint;
  v_state text;
  v_msg text;
  v_det text;
  v_detail jsonb;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' then
    v_rows := p_rows -> 'rows';
    begin
      v_req := case when jsonb_typeof(p_rows -> 'request_id') = 'string' then (p_rows ->> 'request_id')::uuid end;
    exception when others then
      v_req := null;
    end;
    v_file := case when jsonb_typeof(p_rows -> 'file_name') = 'string' and char_length(p_rows ->> 'file_name') <= 200
                   then nullif(private.trim_ws(p_rows ->> 'file_name'), '') end;
  end if;
  -- a salary needs hr.payroll.view, as a write (before the replay, so a replay never shows what the caller may not write)
  if jsonb_typeof(v_rows) = 'array'
     and exists (select 1 from jsonb_array_elements(v_rows) r
                  where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'basic_salary') in ('string', 'number')
                    and private.trim_ws(r ->> 'basic_salary') <> '') then
    perform private.authorize(p_company_id, 'hr.payroll.view');
  end if;

  -- ---------------------------------------------------------------- the import lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('import_employees:' || p_company_id::text, 0));
  if v_req is not null and jsonb_typeof(v_rows) = 'array' then
    v_md5 := md5(v_rows::text);
    select * into v_prev from public.import_jobs j where j.company_id = p_company_id and j.kind = 'employees' and j.client_request_id = v_req;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':import_employees_apply', 10, 3600);

  v_val := public.import_employees_validate(p_company_id, p_rows);
  if not (v_val ->> 'valid')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_val -> 'errors', 'truncated', (v_val ->> 'truncated')::boolean)::text;
  end if;
  v_md5 := md5(v_rows::text);

  -- ---------------------------------------------------------------- write: each row through employee_upsert (+ employee_salary_set)
  -- the E00001 codes: employee_upsert's rule, read once under the code lock and passed explicitly (no code scan per row)
  perform pg_advisory_xact_lock(hashtextextended('employee_code:' || p_company_id::text, 0));
  select coalesce(max(substr(e.code, 2)::bigint), 0) into v_next
    from public.employees e where e.company_id = p_company_id and e.code ~* '^E[0-9]{1,15}$';
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      if coalesce(jsonb_typeof(v_p -> 'code'), 'null') = 'null' then
        loop
          v_next := v_next + 1;
          exit when not exists (select 1 from public.employees e where e.company_id = p_company_id and lower(e.code) = lower('E' || lpad(v_next::text, 5, '0')))
                and not exists (select 1 from jsonb_array_elements(v_val -> 'preview') x where lower(x ->> 'code') = lower('E' || lpad(v_next::text, 5, '0')));
        end loop;
        v_p := v_p || jsonb_build_object('code', 'E' || lpad(v_next::text, 5, '0'));
      end if;
      v_e := public.employee_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object(
               'code', v_p -> 'code', 'full_name', v_p -> 'full_name', 'phone', v_p -> 'phone', 'branch_id', v_p -> 'branch_id',
               'department_name', v_p -> 'department', 'job_title', v_p -> 'job_title', 'hired_on', v_p -> 'hired_on',
               'pay_method', v_p -> 'pay_method', 'bank_account_display', v_p -> 'bank_account')));
      v_n := v_n + 1;
      if coalesce(jsonb_typeof(v_p -> 'basic_salary'), 'null') <> 'null' then
        perform public.employee_salary_set(p_company_id, (v_e ->> 'id')::uuid, jsonb_build_object(
          'effective_from', v_p -> 'hired_on', 'basic', v_p -> 'basic_salary', 'currency', v_p -> 'salary_currency'));
        v_sal := v_sal + 1;
      end if;
      -- M4: the row's identity, by employee_identity_set (hr.employees.manage at the employee's branch; its rules again)
      if num_nonnulls(v_p ->> 'id_type', v_p ->> 'id_number', v_p ->> 'id_expiry', v_p ->> 'nationality', v_p ->> 'date_of_birth',
                      v_p ->> 'gender', v_p ->> 'social_insurance_no') > 0 then
        v_ir := public.employee_identity_set(p_company_id, jsonb_strip_nulls(jsonb_build_object(
          'employee_id', v_e -> 'id', 'id_type', v_p -> 'id_type', 'id_number', v_p -> 'id_number', 'id_expiry', v_p -> 'id_expiry',
          'nationality', v_p -> 'nationality', 'date_of_birth', v_p -> 'date_of_birth', 'gender', v_p -> 'gender',
          'social_insurance_no', v_p -> 'social_insurance_no')));
        -- (H) the unraised collision answer of a caller who does not cover every branch: never reached from here (validate refuses their
        -- id_number / social_insurance_no columns, so no row of theirs carries a number), raised all the same if it ever is
        if (v_ir ->> 'ok') = 'false' then
          raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', v_ir ->> 'field')::text;
        end if;
        v_idn := v_idn + 1;
      end if;
    exception when others then
      -- the row's own refusal, with its row number; the whole import rolls back
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if v_state <> 'P0001' then
        raise exception using errcode = v_state, message = v_msg,
          detail = jsonb_build_object('row', (v_p ->> 'row')::int, 'detail', nullif(v_det, ''))::text;
      end if;
      begin
        v_detail := coalesce(nullif(v_det, '')::jsonb, '{}'::jsonb);
        if jsonb_typeof(v_detail) <> 'object' then v_detail := jsonb_build_object('detail', v_detail); end if;
      exception when others then
        v_detail := jsonb_build_object('detail', v_det);
      end;
      raise exception using errcode = 'P0001', message = v_msg, detail = (v_detail || jsonb_build_object('row', (v_p ->> 'row')::int))::text;
    end;
  end loop;

  -- M4: the stored result (import_jobs, its audit row) keeps 'warnings' [] as before M4 - an ID_EXPIRED warning carries a document's
  -- expiry and its row, identity data that import_jobs' readers (hr.employees.manage of any branch) and audit.view may not see; only the
  -- live answer carries validate's warnings, and a replay answers [] (the job's result)
  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal,
                                 'identities', v_idn,   -- M4
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'employees', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_employees_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal, 'identities', v_idn));   -- M4
  return v_result || jsonb_build_object('warnings', coalesce(v_val -> 'warnings', '[]'::jsonb));   -- M4: validate's ID_EXPIRED {row, id_expiry}
end $$;
revoke execute on function public.import_employees_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_employees_apply(uuid, jsonb) to authenticated;


-- ================================================================ report_payroll_summary (latest earlier body: 20270120000009_hr_reports_payslip.sql) (G)
-- Unchanged except the marked M4 lines.
create or replace function public.report_payroll_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzhrps$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_group text := 'branch';
  v_emp uuid;
  v_a record;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
  v_idn boolean;   -- M4
begin
  -- pay is read with hr.payroll.view only (q9, Review Focus 4)
  v_member := private.authorize(p_company_id, 'hr.payroll.view', null, false);
  v_idn := private.has_permission(p_company_id, 'hr.employees.manage');   -- M4
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string' or (v_f ->> 'group_by') not in ('branch', 'month', 'employee') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_id') <> 'string' or (v_f ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'invalid');
    else
      v_emp := (v_f ->> 'employee_id')::uuid;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- branch_ids, from, to, limit (an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'group_by' - 'employee_id', 'prof');

  with ln as (
    select l.employee_id, l.branch_id, l.run_id, r.month, l.created_at,
           l.basic, l.absence, l.late, l.overtime, l.allowances, l.deductions, l.employer_contributions, l.adjustments, l.advances, l.net, l.paid_amount
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = p_company_id and r.status in ('approved', 'paid')   -- regular and correction runs: each delta once
       and r.month between date_trunc('month', v_a.o_from)::date and v_a.o_to
       and l.branch_id = any (v_a.o_branches) and (v_emp is null or l.employee_id = v_emp)),
  g as (
    select case v_group when 'branch' then x.branch_id::text when 'month' then to_char(x.month, 'YYYY-MM') else x.employee_id::text end as key,
           count(distinct x.employee_id) as employees, count(distinct x.run_id) as runs,
           sum(x.basic) as basic, sum(x.absence) as absence, sum(x.late) as late, sum(x.overtime) as overtime, sum(x.allowances) as allowances,
           sum(x.deductions) as deductions, sum(x.employer_contributions) as employer_contributions, sum(x.adjustments) as adjustments,
           sum(x.advances) as advances, sum(x.net) as net, sum(x.paid_amount) as paid,
           (array_agg(x.branch_id order by x.month desc, x.created_at desc))[1] as last_branch
      from ln x group by 1),
  lab as (
    select g.*,
           case v_group when 'branch' then (select jsonb_build_object('branch_id', b.id, 'branch_code', b.code, 'branch_name_ar', b.name_ar)
                                              from public.branches b where b.company_id = p_company_id and b.id = g.key::uuid)
                        when 'month' then jsonb_build_object('month', g.key)
                        else (select jsonb_build_object('employee_id', e.id, 'code', e.code, 'full_name', e.full_name, 'branch_id', g.last_branch)
                                     -- M4: the social insurance number, to a caller who may read the employee's identity (hr.employees.manage
                                     -- and the employee's current branch, the rule of employee_identity's policy); the key is absent otherwise
                                     || case when v_idn and private.can_access_branch(e.company_id, e.branch_id)
                                             then jsonb_build_object('social_insurance_no',
                                                    (select i.social_insurance_no from public.employee_identity i
                                                      where i.company_id = e.company_id and i.employee_id = e.id))
                                             else '{}'::jsonb end
                                from public.employees e where e.company_id = p_company_id and e.id = g.key::uuid) end as head,
           case v_group when 'branch' then (select b.code from public.branches b where b.company_id = p_company_id and b.id = g.key::uuid)
                        when 'employee' then (select e.code from public.employees e where e.company_id = p_company_id and e.id = g.key::uuid)
                        else g.key end as sort_key
      from g),
  fin as (
    select lab.*, row_number() over (order by lab.sort_key collate "C", lab.key) as rn from lab)
  select (select coalesce(jsonb_agg(f.head || jsonb_build_object(
                    'employees', f.employees, 'runs', f.runs, 'basic', f.basic, 'absence', f.absence, 'late', f.late, 'overtime', f.overtime,
                    'allowances', f.allowances, 'deductions', f.deductions, 'employer_contributions', f.employer_contributions,
                    'adjustments', f.adjustments, 'advances', f.advances, 'net', f.net, 'paid', f.paid, 'outstanding', f.net - f.paid,
                    'wages', f.basic - f.absence - f.late + f.overtime + f.adjustments)
                  order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from fin),
         (select jsonb_build_object(
                   'employees', count(distinct x.employee_id), 'runs', count(distinct x.run_id),
                   'basic', coalesce(sum(x.basic), 0), 'absence', coalesce(sum(x.absence), 0), 'late', coalesce(sum(x.late), 0),
                   'overtime', coalesce(sum(x.overtime), 0), 'allowances', coalesce(sum(x.allowances), 0),
                   'deductions', coalesce(sum(x.deductions), 0), 'employer_contributions', coalesce(sum(x.employer_contributions), 0),
                   'adjustments', coalesce(sum(x.adjustments), 0), 'advances', coalesce(sum(x.advances), 0), 'net', coalesce(sum(x.net), 0),
                   'paid', coalesce(sum(x.paid_amount), 0), 'outstanding', coalesce(sum(x.net - x.paid_amount), 0),
                   'wages', coalesce(sum(x.basic - x.absence - x.late + x.overtime + x.adjustments), 0))
            from ln x)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', date_trunc('month', v_a.o_from)::date, 'to', v_a.o_to, 'group_by', v_group, 'rows', v_rows,
                            'totals', v_totals, 'truncated', v_trunc);
end $mzhrps$;
revoke execute on function public.report_payroll_summary(uuid, jsonb) from public, anon;
grant execute on function public.report_payroll_summary(uuid, jsonb) to authenticated;
