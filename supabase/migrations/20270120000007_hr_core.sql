-- T005 Task 7: core HR (الموارد البشرية الأساسية) - employees, salary and pay components, exception-based attendance, leave balances,
-- employee advances, employee import - the DATABASE half (plan-T005 task-7 brief and carry; docs/database.md §6, docs/prd/06-hr-payroll.md).
-- Owner decisions of 2026-12-11: q4 = a USD salary is accepted and fixed in SDG at the rate of the payroll APPROVAL day (T005 Task 8 converts;
-- this task stores the currency); q6 = attendance by EXCEPTIONS only (everyone present by default; the branch manager records absence,
-- leave, lateness and overtime; a fingerprint-file import exists; a direct device link is later); q9 = salaries are read with
-- hr.payroll.view only, the branch manager records attendance and never reads a salary.
-- The UI is T005 Task 12; payroll runs are T005 Task 8.
-- New tables: departments, employees, employee_salary, pay_components, employee_components, hr_settings, leave_types, leave_balances,
--   attendance_days, employee_advances, advance_installments.
-- New RPCs (added to scripts/rpc-signatures.json): employee_upsert, employee_salary_set, employee_component_set, pay_component_upsert,
--   attendance_record, attendance_import, advance_create, advance_installment_postpone, import_employees_validate, import_employees_apply.
-- New private trigger function: private.employee_advance_voucher_cancel() (decision K; the brief does not name it - see K).
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "T5-7" in the bodies):
--   private.journal_line_counterparty()      latest earlier body: 20270120000002_pur_suppliers.sql (G)
--   public.voucher_save_draft(uuid, jsonb)   latest earlier body: 20270120000006_pur_payments_reports.sql (G)
--   public.journal_save_draft(uuid, jsonb)   latest earlier body: 20270120000002_pur_suppliers.sql (G)
--   private.opening_rows(uuid, jsonb)        latest earlier body: 20270120000002_pur_suppliers.sql (G)
--   public.onboarding_create_company(jsonb)  latest earlier body: 20270113000001_inv_negative_stock_default.sql (J)
--   public.audit_log_list(uuid, jsonb)       latest earlier body: 20261218000005_acc_cost_confidentiality.sql (fix round 1, I3)
-- Changed policy: import_jobs_select (latest: 20270120000002) - an employees import job is read with hr.employees.manage.
-- Fix round 1 (review of 66cf260; this file was edited in place - it is not on production; a dev database that applied the earlier
--   000007 must be rebuilt): I1 a planned (future) leave may be cleared or changed; I2 advances, installments and pay components are not
--   read with hr.attendance.manage alone (the branch manager reads none); I3 audit_log_list hides the payroll and advance rows (above);
--   m1 employee_component_set locks the employee FOR NO KEY UPDATE; m2 employee_component_set refuses after_end; m4 attendance_import
--   checks the 3000-row cap before resolving codes.
-- New role grant: ('branch_manager', 'hr.attendance.manage') (PRD 06 §7; plan gap 3), in BACKFILL T005-7 (re-runnable, no change twice).
-- No new top-level error code: VALIDATION_FAILED details {field, code}, DUPLICATE, NOT_FOUND, BRANCH_OUT_OF_SCOPE, INSUFFICIENT_PERMISSION, IN_USE.
-- Decisions:
--  A. Rights. Writes: employee_upsert, employee import, pay_component_upsert - hr.employees.manage (at the employee's branch, old and new);
--     employee_salary_set and employee_component_set - hr.employees.manage AND hr.payroll.view at the employee's branch (ruling: who writes a
--     salary must be allowed to read it); attendance_record / attendance_import - hr.attendance.manage at the employee's branch
--     (BRANCH_OUT_OF_SCOPE otherwise); advance_create / advance_installment_postpone - hr.advances.manage at the employee's branch (and at the
--     box's branch). Reads (RLS, forced, select-only grants, no write grant, the audit trigger on every table):
--       * departments, pay_components, leave_types, hr_settings: any hr.* right (company-wide reference data; no individual pay);
--       * employees, attendance_days, leave_balances, employee_advances (+ advance_installments): any hr.* right AND the row's branch;
--       * employee_salary, employee_components: hr.payroll.view AND the employee's branch (q9: the branch manager reads 0 rows).
--     "any hr.* right" = hr.view, hr.employees.manage, hr.attendance.manage, hr.advances.manage, hr.payroll.view, hr.payroll.prepare,
--     hr.payroll.post (written out in each policy; no helper).
--  B. employees (database.md §6): code (E00001 per company, serialized by the lock 'employee_code:<company>', unique case-insensitive),
--     full_name, phone, branch_id, department_id?, job_title?, member_id? (a member of the same company - composite FK - linked to ONE
--     employee: unique (company_id, member_id), else DUPLICATE {field:'member_id'}; a suspended member may stay linked), pay_method
--     ('cash'|'bank'), bank_account_display (display only), hired_on, ended_on?, status ('active'|'ended', = ended_on is null or not),
--     notes. End of service = ended_on (>= hired_on); never deleted; clearing ended_on re-activates. employee_upsert(p_company_id,
--     p_employee {id?, code?, full_name, phone?, branch_id, department_id? | department_name? (found case-insensitively, else created),
--     job_title?, member_id?, pay_method?, bank_account_display?, hired_on, ended_on?, notes?}): only the keys present change on update, a
--     json null clears a nullable field, an unknown key = {field, code:'unknown'}. Result {id, code, created, status}.
--  C. employee_salary (effective_from, basic, currency 'SDG'|'USD'): employee_salary_set(p_company_id, p_employee_id, {effective_from, basic,
--     currency?}) - one row per (employee, effective_from), a second call on the same date replaces it; effective_from not before hired_on
--     (before_hire) nor after ended_on (after_end). A USD basic is stored in USD (q4: Task 8 fixes it at the approval-day rate).
--  D. pay_components (kind 'allowance'|'deduction'|'employer_contribution', calc 'fixed'|'percent_of_basic', rate (an amount for fixed, a
--     PERCENT 0..100 of the basic for percent_of_basic), expense_account_id (allowance, employer_contribution), liability_account_id
--     (deduction, employer_contribution)). pay_component_upsert(p_company_id, {id?, code?, name_ar, kind, calc, rate?, expense_account_id?,
--     liability_account_id?, is_active?}) - hr.employees.manage; the kind is fixed once created (kind/immutable); an account must be an
--     active leaf of the company, NOT a control account and NOT a box (cash_accounts) (brief), and of the right type (expense / liability;
--     ruling) - {field, code: not_found | group | inactive | control | cash_account | wrong_type | required | not_allowed}. Code C001.. when
--     absent. Template (onboarding and BACKFILL T005-7, all percent_of_basic at rate 0, to be set after the legal accountant's review):
--     HOUSING «بدل سكن» (allowance, 5212), TRANSPORT «بدل مواصلات» (allowance, 5212), SI_EMPLOYEE «تأمينات اجتماعية - حصة الموظف»
--     (deduction, 2125), SI_EMPLOYER «تأمينات اجتماعية - حصة صاحب العمل» (employer_contribution, 5213 / 2125), INCOME_TAX «ضريبة الدخل
--     الشخصي» (deduction, 2133). employee_components (component_id, rate? (null = the component's rate), effective_from, effective_to?):
--     employee_component_set(p_company_id, p_employee_id, {component_id, rate?, effective_from, effective_to?}) - the same (component,
--     effective_from) is replaced; a new start closes the open earlier row the day before; a start before a later row of the same component
--     is refused (effective_from/not_latest).
--  E. hr_settings (one row per company): absence_divisor 30, late_rule {"grace_minutes": 0, "unit": "minute"} (a late minute beyond the
--     grace costs basic / absence_divisor / 8 / 60 - read by T005 Task 8), overtime_rate 1.5, default_present true (q6). No setter in this
--     task (the brief names none); the template values are the defaults.
--  F. Attendance (q6). attendance_days (unique (company_id, employee_id, day)) holds EXCEPTIONS only: status 'absent' | 'leave' (with its
--     leave_type_id) | 'present' with late_minutes > 0 and/or overtime_hours > 0. A row {status:'present'} without lateness or overtime
--     CLEARS the day (the default). attendance_record(p_company_id, p_rows [{employee_id, day, status, leave_type_id?, late_minutes?,
--     overtime_hours?, note?}], at most 3000) upserts by (employee, day) and is atomic (any error: nothing written; errors [{row, field,
--     code}]). Row codes: employee_id/not_found, day/before_hire | after_end | future (an absence, lateness or overtime after today; a leave
--     may be planned up to a year ahead) | duplicate_row | payroll_approved, leave_type_id/not_found | inactive | required | not_allowed,
--     leave/insufficient_balance {available}. The branch is authorized per employee BEFORE the state checks (BRANCH_OUT_OF_SCOPE). The row
--     stores the employee's branch at that time (the branch manager's view). day/payroll_approved: the day's month is in a non-draft,
--     non-cancelled payroll run that holds the employee; the tables are T005 Task 8's (payroll_runs.month/status, payroll_lines.run_id/
--     employee_id per its plan), so the check is a dynamic query that runs only once public.payroll_lines exists (to_regclass) - Task 8 may
--     replace it with a static one. attendance_import(p_company_id, p_rows | {rows, file_name?}): the same rows, where employee_code may
--     stand for employee_id and leave_type_code for leave_type_id (resolved first: {row, field, code:'not_found'}), then attendance_record
--     itself with source 'import' (one call: atomic); 30 imports per hour per company (private.hit); audit attendance_import.
--  G. Leave balances: leave_types (code, name_ar, annual_days (null = no balance kept), paid). Seeded (onboarding and BACKFILL T005-7):
--     ANNUAL «سنوية» 20 days paid, SICK «مرضية» no balance paid, UNPAID «بدون راتب» no balance unpaid (values to confirm with the legal
--     accountant; no setter in this task). leave_balances (employee, leave type, calendar year of the day, entitled, used): created on the first
--     leave day of that year with entitled = annual_days (no proration in this task); a leave day adds 1 to used, a day that stops being that
--     leave gives it back; used > entitled = leave/insufficient_balance {available} (the batch rolls back).
--  H. Advances: advance_create(p_company_id, {request_id, employee_id, amount, installments | installment_amount, start_month, cash_account_id,
--     notes?}). A T002 'payment' voucher with party employee (Dr employee_advances 1151, party = the employee / Cr the box) created and posted
--     in one call by private.voucher_post_core (supplier_payment_post's pattern: number PAY-<branch>-<n>, discount 0), plus the schedule.
--     The box must be SDG (ruling: q4 pays salaries in SDG, so an advance deducted from them is SDG; cash_account_id/currency_mismatch).
--     installments n (1..60) => n equal parts to the cent, the remainder on the last; installment_amount k => ceil(amount / k) parts of k,
--     the rest last (more than 60 = installment_amount/too_small). start_month 'YYYY-MM' (or a date: its month) not before the advance's
--     month and at most 24 months after. An ended employee = employee_id/ended. Idempotency (Review Focus 2, supplier_payment_post's rule):
--     advisory lock on the request; the same request + user + payload = the stored result with replayed:true; another user = DUPLICATE
--     {field:'request_id'}; another payload (or a cancelled advance) = request_id/conflict. Lock order (carry 6): the employee row FOR NO KEY
--     UPDATE first, then the documents. Result {id, number, employee_id, advance_date, amount, installments, installment_amount,
--     start_month, cash_account_id, voucher_id, journal_entry_id, status, schedule:[{id, seq, month, amount, status}], warnings}.
--  I. advance_installment_postpone(p_company_id, p_installment_id, p_reason): a SCHEDULED installment of an active advance becomes 'postponed'
--     (with the reason) and a new scheduled installment of the same amount is added after the last one (the month after the latest month of
--     the schedule). Codes: installment_id/not_scheduled | not_active, reason/required | invalid. Locks employee -> advance -> installments.
--  J. onboarding_create_company: the new company gets hr_settings, the three leave types and the five pay components (D) on its own chart.
--     BACKFILL T005-7 (re-runnable; inserts only what is absent, never touches a company's own values, O3): the role grant, hr_settings,
--     the leave types by code, the pay components by code where the company's accounts 5212 / 5213 / 2125 / 2133 are usable leaves.
--  K. Cancelling the voucher of an advance (voucher_cancel, cash.vouchers.post) cancels the advance (status 'cancelled', its schedule is
--     no longer deducted) - refused with IN_USE {reason:'has_deductions'} once an installment was deducted by a payroll (Task 8). A trigger on
--     vouchers (private.employee_advance_voucher_cancel) because every cancel path updates that row; the brief does not name it (ruling).
--  L. Employee import (the import_suppliers pattern): import_employees_validate (hr.employees.manage, p_write false) / import_employees_apply.
--     Row keys: code?, full_name (required), phone, branch (name_ar, code or name_en; blank = the caller's only branch, else the company's only
--     active branch, else branch/required), department (a name; created when absent), job_title, hired_on (required; YYYY-MM-DD or
--     DD/MM/YYYY, Arabic digits accepted), pay_method ('cash'|'bank'|نقد|بنك|بنكك), bank_account, basic_salary, salary_currency (SDG|USD).
--     basic_salary needs hr.payroll.view (asked first). Duplicates: the same code in the file (code/duplicate_row) or in the company
--     (code/duplicate); the same name and phone (full_name/duplicate_row | duplicate; the suppliers' key). At most 1000 rows. apply: lock
--     'import_employees:<company>', replay by request_id (import_jobs kind 'employees'), 10 per hour, validate, then per row employee_upsert
--     (+ employee_salary_set effective hired_on); a row's refusal carries {row} and rolls everything back. Audit import_employees_apply.
--  M. Party existence (carry 2, 20270120000002 G completed): private.journal_line_counterparty, voucher_save_draft, journal_save_draft and
--     private.opening_rows also refuse an EMPLOYEE party that is not in public.employees ({field:'party_id', code:'not_found'} with its line
--     / row). Production guard (carry 3, plan L1): the migration aborts naming the companies when any voucher or journal line has an employee
--     party that is not an employee (before this task no employee existed, so ANY employee party line aborts; the controller verified 0).
set local lock_timeout = '5s';

-- ================================================================ departments (A, B)
create table public.departments (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  name_ar    text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id)
);
create unique index departments_company_name_uq on public.departments (company_id, lower(btrim(name_ar)));

-- ================================================================ employees (B)
create table public.employees (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete restrict,
  branch_id            uuid not null,
  department_id        uuid,
  member_id            uuid,
  code                 text not null check (btrim(code) <> '' and char_length(code) <= 30 and code !~ '[[:space:]]'),
  full_name            text not null check (btrim(full_name) <> '' and char_length(full_name) <= 200),
  phone                text check (phone is null or phone ~ '^[+0-9][0-9 ()+-]{3,29}$'),
  job_title            text check (job_title is null or (btrim(job_title) <> '' and char_length(job_title) <= 120)),
  pay_method           text not null default 'cash' check (pay_method in ('cash', 'bank')),
  bank_account_display text check (bank_account_display is null or (btrim(bank_account_display) <> '' and char_length(bank_account_display) <= 60)),
  hired_on             date not null,
  ended_on             date,
  status               text not null default 'active' check (status in ('active', 'ended')),
  notes                text check (notes is null or char_length(notes) <= 1000),
  created_at           timestamptz not null default now(),
  created_by           uuid,
  updated_at           timestamptz not null default now(),
  updated_by           uuid,
  unique (company_id, id),
  unique (company_id, member_id),   -- a member is ONE employee (nulls are distinct)
  check ((status = 'ended') = (ended_on is not null)),
  check (ended_on is null or ended_on >= hired_on),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, department_id) references public.departments (company_id, id) on delete restrict,
  foreign key (company_id, member_id) references public.company_members (company_id, id) on delete restrict
);
create unique index employees_company_code_uq on public.employees (company_id, lower(code));
create index employees_branch_idx on public.employees (company_id, branch_id, status);
create index employees_department_idx on public.employees (company_id, department_id);
create index employees_name_trgm_idx on public.employees using gin (full_name extensions.gin_trgm_ops);

-- ==== BEGIN GUARD T005-7 ====
-- M (carry 3, plan L1): an employee party must be an employee. Re-runnable (CI runs it again after the migration: it finds nothing).
do $$
declare
  v_msg text;
begin
  select string_agg(format('company %s: %s %s employee parties that are not employees', x.company_id, x.n, x.what), '; ' order by x.company_id, x.what)
    into v_msg
    from (select l.company_id, 'journal_lines' as what, count(*) as n
            from public.journal_lines l
           where l.party_type = 'employee'
             and not exists (select 1 from public.employees e where e.company_id = l.company_id and e.id = l.party_id)
           group by l.company_id
          union all
          select v.company_id, 'vouchers', count(*)
            from public.vouchers v
           where v.party_type = 'employee'
             and not exists (select 1 from public.employees e where e.company_id = v.company_id and e.id = v.party_id)
           group by v.company_id) x;
  if v_msg is not null then
    raise exception 'T005-7 precondition (plan L1): %', v_msg;
  end if;
end $$;
-- ==== END GUARD T005-7 ====

-- ================================================================ employee_salary (C)
create table public.employee_salary (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  employee_id    uuid not null,
  effective_from date not null,
  basic          numeric(20, 2) not null check (basic >= 0 and basic < 1000000000000),
  currency       text not null default 'SDG' check (currency in ('SDG', 'USD')),
  created_at     timestamptz not null default now(),
  created_by     uuid,
  updated_at     timestamptz not null default now(),
  updated_by     uuid,
  unique (company_id, id),
  unique (company_id, employee_id, effective_from),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict
);

-- ================================================================ pay_components, employee_components (D)
create table public.pay_components (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete restrict,
  code                 text not null check (btrim(code) <> '' and char_length(code) <= 30 and code !~ '[[:space:]]'),
  name_ar              text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  kind                 text not null check (kind in ('allowance', 'deduction', 'employer_contribution')),
  calc                 text not null check (calc in ('fixed', 'percent_of_basic')),
  rate                 numeric(20, 4) not null default 0 check (rate >= 0 and rate < 1000000000000),
  expense_account_id   uuid,
  liability_account_id uuid,
  is_active            boolean not null default true,
  created_at           timestamptz not null default now(),
  created_by           uuid,
  updated_at           timestamptz not null default now(),
  updated_by           uuid,
  unique (company_id, id),
  check (calc <> 'percent_of_basic' or rate <= 100),
  check ((kind = 'deduction') = (expense_account_id is null)),
  check ((kind = 'allowance') = (liability_account_id is null)),
  foreign key (company_id, expense_account_id) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, liability_account_id) references public.accounts (company_id, id) on delete restrict
);
create unique index pay_components_company_code_uq on public.pay_components (company_id, lower(code));
create index pay_components_expense_idx on public.pay_components (company_id, expense_account_id);
create index pay_components_liability_idx on public.pay_components (company_id, liability_account_id);

create table public.employee_components (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  employee_id    uuid not null,
  component_id   uuid not null,
  rate           numeric(20, 4) check (rate is null or (rate >= 0 and rate < 1000000000000)),   -- null = the component's rate
  effective_from date not null,
  effective_to   date,
  created_at     timestamptz not null default now(),
  created_by     uuid,
  updated_at     timestamptz not null default now(),
  updated_by     uuid,
  unique (company_id, id),
  unique (company_id, employee_id, component_id, effective_from),
  check (effective_to is null or effective_to >= effective_from),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict,
  foreign key (company_id, component_id) references public.pay_components (company_id, id) on delete restrict
);
create index employee_components_component_idx on public.employee_components (company_id, component_id);

-- ================================================================ hr_settings (E)
create table public.hr_settings (
  company_id      uuid primary key references public.companies (id) on delete restrict,
  absence_divisor int not null default 30 check (absence_divisor between 1 and 31),
  late_rule       jsonb not null default '{"grace_minutes": 0, "unit": "minute"}'::jsonb check (jsonb_typeof(late_rule) = 'object'),
  overtime_rate   numeric(6, 3) not null default 1.5 check (overtime_rate >= 0 and overtime_rate <= 10),
  default_present boolean not null default true,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid
);

-- ================================================================ leave_types, leave_balances (G)
create table public.leave_types (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete restrict,
  code        text not null check (btrim(code) <> '' and char_length(code) <= 30 and code !~ '[[:space:]]'),
  name_ar     text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  name_en     text check (name_en is null or char_length(name_en) <= 120),
  annual_days int check (annual_days is null or annual_days between 0 and 366),   -- null = no balance kept
  paid        boolean not null default true,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  created_by  uuid,
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  unique (company_id, id)
);
create unique index leave_types_company_code_uq on public.leave_types (company_id, lower(code));

create table public.leave_balances (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  employee_id   uuid not null,
  leave_type_id uuid not null,
  year          int not null check (year between 2000 and 2200),
  entitled      numeric(6, 1) not null check (entitled >= 0),
  used          numeric(6, 1) not null default 0 check (used >= 0),
  created_at    timestamptz not null default now(),
  created_by    uuid,
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  unique (company_id, id),
  unique (company_id, employee_id, leave_type_id, year),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict,
  foreign key (company_id, leave_type_id) references public.leave_types (company_id, id) on delete restrict
);
create index leave_balances_type_idx on public.leave_balances (company_id, leave_type_id);

-- ================================================================ attendance_days (F)
create table public.attendance_days (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  employee_id    uuid not null,
  branch_id      uuid not null,   -- the employee's branch when the day was recorded
  day            date not null,
  status         text not null check (status in ('present', 'absent', 'leave')),
  leave_type_id  uuid,
  late_minutes   int not null default 0 check (late_minutes between 0 and 1440),
  overtime_hours numeric(5, 2) not null default 0 check (overtime_hours >= 0 and overtime_hours <= 24),
  source         text not null default 'manual' check (source in ('manual', 'import')),
  note           text check (note is null or char_length(note) <= 200),
  recorded_by    uuid,
  created_at     timestamptz not null default now(),
  created_by     uuid,
  updated_at     timestamptz not null default now(),
  updated_by     uuid,
  unique (company_id, id),
  unique (company_id, employee_id, day),
  check ((status = 'leave') = (leave_type_id is not null)),
  check (status = 'present' or (late_minutes = 0 and overtime_hours = 0)),
  check (status <> 'present' or late_minutes > 0 or overtime_hours > 0),   -- q6: a plain present day is the default, never stored
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, leave_type_id) references public.leave_types (company_id, id) on delete restrict
);
create index attendance_days_branch_idx on public.attendance_days (company_id, branch_id, day);
create index attendance_days_leave_type_idx on public.attendance_days (company_id, leave_type_id);

-- ================================================================ employee_advances, advance_installments (H, I)
create table public.employee_advances (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  employee_id        uuid not null,
  branch_id          uuid not null,   -- the employee's branch when the advance was paid
  voucher_id         uuid not null,
  number             text not null,   -- the payment voucher's number
  advance_date       date not null,
  amount             numeric(20, 2) not null check (amount > 0 and amount < 1000000000000),
  installments       int not null check (installments between 1 and 60),
  installment_amount numeric(20, 2) not null check (installment_amount > 0),
  start_month        date not null check (start_month = date_trunc('month', start_month)::date),
  status             text not null default 'active' check (status in ('active', 'settled', 'cancelled')),
  notes              text check (notes is null or char_length(notes) <= 500),
  request_id         uuid not null,
  request_hash       text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  cancelled_at       timestamptz,
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, id),
  unique (company_id, request_id),
  unique (company_id, voucher_id),
  check ((status = 'cancelled') = (cancelled_at is not null)),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, voucher_id) references public.vouchers (company_id, id) on delete restrict
);
create index employee_advances_employee_idx on public.employee_advances (company_id, employee_id, status);
create index employee_advances_branch_idx on public.employee_advances (company_id, branch_id);

create table public.advance_installments (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  advance_id      uuid not null,
  seq             int not null check (seq between 1 and 1000),
  month           date not null check (month = date_trunc('month', month)::date),
  amount          numeric(20, 2) not null check (amount > 0),
  status          text not null default 'scheduled' check (status in ('scheduled', 'deducted', 'postponed')),
  payroll_line_id uuid,             -- T005 Task 8 (the payroll line that deducted it)
  postponed_from  uuid,             -- the postponed installment this one replaces (I)
  postpone_reason text check (postpone_reason is null or (btrim(postpone_reason) <> '' and char_length(postpone_reason) <= 400)),
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  unique (company_id, id),
  unique (company_id, advance_id, seq),
  check ((status = 'postponed') = (postpone_reason is not null)),
  foreign key (company_id, advance_id) references public.employee_advances (company_id, id) on delete restrict,
  foreign key (company_id, postponed_from) references public.advance_installments (company_id, id) on delete restrict
);
create index advance_installments_month_idx on public.advance_installments (company_id, month, status);
create index advance_installments_postponed_idx on public.advance_installments (company_id, postponed_from);

-- ================================================================ RLS, grants, audit (A)
do $$
declare
  t text;
begin
  foreach t in array array['departments', 'employees', 'employee_salary', 'pay_components', 'employee_components', 'hr_settings',
                           'leave_types', 'leave_balances', 'attendance_days', 'employee_advances', 'advance_installments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function private.audit_trigger()', t);
  end loop;
end $$;

-- company-wide reference data: any hr.* right
create policy departments_select on public.departments for select to authenticated
  using ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
         or (select private.has_permission(company_id, 'hr.attendance.manage')) or (select private.has_permission(company_id, 'hr.advances.manage'))
         or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
         or (select private.has_permission(company_id, 'hr.payroll.post')));
-- fix round 1 (I2 / m3): pay components are pay policy - hr.employees.manage or hr.payroll.view only (not the branch manager's attendance right)
create policy pay_components_select on public.pay_components for select to authenticated
  using ((select private.has_permission(company_id, 'hr.employees.manage')) or (select private.has_permission(company_id, 'hr.payroll.view')));
create policy leave_types_select on public.leave_types for select to authenticated
  using ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
         or (select private.has_permission(company_id, 'hr.attendance.manage')) or (select private.has_permission(company_id, 'hr.advances.manage'))
         or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
         or (select private.has_permission(company_id, 'hr.payroll.post')));
create policy hr_settings_select on public.hr_settings for select to authenticated
  using ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
         or (select private.has_permission(company_id, 'hr.attendance.manage')) or (select private.has_permission(company_id, 'hr.advances.manage'))
         or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
         or (select private.has_permission(company_id, 'hr.payroll.post')));
-- branch-scoped: any hr.* right AND the row's branch
create policy employees_select on public.employees for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
              or (select private.has_permission(company_id, 'hr.attendance.manage')) or (select private.has_permission(company_id, 'hr.advances.manage'))
              or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
              or (select private.has_permission(company_id, 'hr.payroll.post'))));
create policy attendance_days_select on public.attendance_days for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
              or (select private.has_permission(company_id, 'hr.attendance.manage')) or (select private.has_permission(company_id, 'hr.advances.manage'))
              or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
              or (select private.has_permission(company_id, 'hr.payroll.post'))));
-- fix round 1 (I2, PRD 06 §7): advances are read with hr.view, hr.advances.manage or a payroll right, never with the attendance right alone
create policy employee_advances_select on public.employee_advances for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.advances.manage'))
              or (select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
              or (select private.has_permission(company_id, 'hr.payroll.post'))));
-- read with their parent row (the subquery runs under the parent's policy)
create policy leave_balances_select on public.leave_balances for select to authenticated
  using (exists (select 1 from public.employees e where e.company_id = leave_balances.company_id and e.id = leave_balances.employee_id));
create policy advance_installments_select on public.advance_installments for select to authenticated
  using (exists (select 1 from public.employee_advances a where a.company_id = advance_installments.company_id and a.id = advance_installments.advance_id));
-- pay: hr.payroll.view AND the employee (his branch) (q9)
create policy employee_salary_select on public.employee_salary for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view'))
         and exists (select 1 from public.employees e where e.company_id = employee_salary.company_id and e.id = employee_salary.employee_id));
create policy employee_components_select on public.employee_components for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view'))
         and exists (select 1 from public.employees e where e.company_id = employee_components.company_id and e.id = employee_components.employee_id));

-- ================================================================ import_jobs_select (latest: 20270120000002; L)
drop policy import_jobs_select on public.import_jobs;
create policy import_jobs_select on public.import_jobs for select to authenticated
  using (case when kind = 'customers' then (select private.has_permission(company_id, 'sales.customers.manage'))
              when kind = 'suppliers' then (select private.has_permission(company_id, 'purchases.suppliers.manage'))
              when kind = 'employees' then (select private.has_permission(company_id, 'hr.employees.manage'))   -- T5-7
              else (select private.has_permission(company_id, 'inventory.items.manage')) end);

-- ================================================================ private.journal_line_counterparty (latest earlier body: 20270120000002; M)
-- A line carries counterparty_branch_id exactly when its account is the company's interbranch account (1155), whoever
-- writes it. T5-3: a line's party exists in the company (customer / supplier; T5-7: employee). SECURITY DEFINER: reads the account
-- and the party whatever the inserting role may see.
create or replace function private.journal_line_counterparty()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_ib boolean;
begin
  select a.system_key is not distinct from 'interbranch' into v_ib
    from public.accounts a where a.company_id = new.company_id and a.id = new.account_id;
  if coalesce(v_ib, false) <> (new.counterparty_branch_id is not null) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
        'field', 'counterparty_branch_id', 'code', case when coalesce(v_ib, false) then 'required' else 'not_allowed' end,
        'line', new.line_no)))::text;
  end if;
  -- T5-3 (P23): the party exists in the company
  if (new.party_type = 'customer'
      and not exists (select 1 from public.customers c where c.company_id = new.company_id and c.id = new.party_id))
     or (new.party_type = 'supplier'
      and not exists (select 1 from public.suppliers s where s.company_id = new.company_id and s.id = new.party_id))
     or (new.party_type = 'employee'   -- T5-7
      and not exists (select 1 from public.employees x where x.company_id = new.company_id and x.id = new.party_id)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
        'field', 'party_id', 'code', 'not_found', 'line', new.line_no)))::text;
  end if;
  return new;
end $$;
revoke execute on function private.journal_line_counterparty() from public, anon, authenticated;

-- ================================================================ private.employee_advance_voucher_cancel (K)
-- The voucher of an advance is cancelled (voucher_cancel): the advance is cancelled with it, unless a payroll already deducted an installment.
create or replace function private.employee_advance_voucher_cancel()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_adv uuid;
begin
  select a.id into v_adv from public.employee_advances a
   where a.company_id = new.company_id and a.voucher_id = new.id and a.status <> 'cancelled'
   for update;
  if v_adv is null then
    return new;
  end if;
  if exists (select 1 from public.advance_installments i where i.company_id = new.company_id and i.advance_id = v_adv and i.status = 'deducted') then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_deductions', 'advance_id', v_adv)::text;
  end if;
  update public.employee_advances a set status = 'cancelled', cancelled_at = now(), updated_at = now(), updated_by = auth.uid()
   where a.company_id = new.company_id and a.id = v_adv;
  return new;
end $$;
revoke execute on function private.employee_advance_voucher_cancel() from public, anon, authenticated;
create trigger vouchers_employee_advance_cancel after update of status on public.vouchers
  for each row when (old.status = 'posted' and new.status = 'cancelled' and new.party_type = 'employee')
  execute function private.employee_advance_voucher_cancel();


-- ================================================================ voucher_save_draft (latest earlier body: 20270120000006; M)
-- Unchanged except the marked T5-7 clause: an employee party must exist in public.employees (party_id/not_found).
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
      -- T5-3 (P23): the party must exist in the company. customer: public.customers, supplier: public.suppliers (never deleted, so this
      -- is a payload error, not a soft one); T5-7: employee: public.employees (never deleted either).
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pid))
              or (v_ptype = 'employee' and not exists (select 1 from public.employees x where x.company_id = p_company_id and x.id = v_pid))) then   -- T5-7
        v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found');
      end if;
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

  -- allocations: only a customer receipt, a supplier payment or (T5-6) a receipt from a supplier settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')
            or (v_type = 'receipt' and v_ptype = 'supplier')) then   -- T5-6 (A)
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
        elsif not exists (select 1 from private.settlement_sources s
                           where s.document_type = v_dtype
                             and coalesce(s.voucher_type, case s.party_type when 'customer' then 'receipt' else 'payment' end) = v_type) then
          -- T5-6 (A): the direction rule of private.allocate_settlement, judged at save too
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'wrong_direction', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
      -- T5-6 fix round 1 (m1): naming a purchase document (an invoice, a supplier credit line, a return) also needs the rights of
      -- supplier_payment_post AND inventory.cost.view (q8), at the voucher's branch and at each document's branch
      if v_allocs is not null and exists (select 1 from jsonb_array_elements(v_allocs) e
                                           where e ->> 'document_type' in ('purchase_invoice', 'supplier_credit', 'purchase_return')) then
        perform private.authorize(p_company_id, 'purchases.payment.post', v_cash.branch_id);
        perform private.authorize(p_company_id, 'inventory.cost.view', v_cash.branch_id);
        perform private.authorize(p_company_id, 'purchases.payment.post', x.b)
           from (select coalesce(pi.branch_id, pr.branch_id, jl.branch_id) as b
                   from jsonb_array_elements(v_allocs) e
                   left join public.purchase_invoices pi on e ->> 'document_type' = 'purchase_invoice' and pi.company_id = p_company_id
                                                        and pi.id = (e ->> 'document_id')::uuid
                   left join public.purchase_returns pr on e ->> 'document_type' = 'purchase_return' and pr.company_id = p_company_id
                                                       and pr.id = (e ->> 'document_id')::uuid
                   left join public.journal_lines jl on e ->> 'document_type' = 'supplier_credit' and jl.company_id = p_company_id
                                                    and jl.id = (e ->> 'document_id')::uuid) x
          where x.b is not null;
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

revoke execute on function public.voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ journal_save_draft (latest earlier body: 20270120000002; M)
-- Unchanged except the marked T5-7 clauses: an employee party of a line must exist in public.employees, refused at save with its line.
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
    -- T5-3 (P23, fix round 1 I2): a well-formed customer / supplier party must exist in the company, refused at save with its line
    -- (the shape of the party stays post_journal's check at posting; parties are never deleted, so this is a payload error, not a soft one;
    -- T5-7: and an employee party, in public.employees)
    if jsonb_typeof(v_line -> 'party_type') = 'string' and (v_line ->> 'party_type') in ('customer', 'supplier', 'employee')   -- T5-7
       and jsonb_typeof(v_line -> 'party_id') = 'string'
       and (v_line ->> 'party_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and ((v_line ->> 'party_type') = 'customer'
            and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = (v_line ->> 'party_id')::uuid)
            or (v_line ->> 'party_type') = 'supplier'
            and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = (v_line ->> 'party_id')::uuid)
            or (v_line ->> 'party_type') = 'employee'   -- T5-7
            and not exists (select 1 from public.employees x where x.company_id = p_company_id and x.id = (v_line ->> 'party_id')::uuid)) then
      v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found', 'line', v_i);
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

revoke execute on function public.journal_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.journal_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ private.opening_rows (latest earlier body: 20270120000002; M)
-- Unchanged except the marked T5-7 clause: an employee party must exist, reported with its row ({row, field:'party_id', code:'not_found'}).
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
      -- T5-3 (P23, fix round 1 I2): the party exists in the company (customer / supplier; T5-7: employee), reported with its row
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company and s.id = v_pid))
              or (v_ptype = 'employee' and not exists (select 1 from public.employees x where x.company_id = p_company and x.id = v_pid))) then   -- T5-7
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'party_id', 'code', 'not_found');
      end if;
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

-- ================================================================ onboarding_create_company (latest earlier body: 20270113000001; J)
-- Unchanged except the marked 'T005 Task 7' block before the result.
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz13_onboarding$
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

  -- N5 (owner decision O37, 2026-12-10): negative stock is NOT allowed by default; the key is written explicitly so every reader
  -- (the engine, allocate_fefo, the screens) sees false, and the owner may turn it on in the inventory settings
  v_settings := jsonb_build_object('tax_enabled', v_tax, 'allow_negative_stock', false);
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
  insert into public.units (company_id, name_ar, name_en, allows_fractions, created_by)   -- T003 9c (O22): weight and volume take fractions
  values (v_company, 'حبة', 'Piece', false, v_uid),
         (v_company, 'كرتونة', 'Carton', false, v_uid),
         (v_company, 'كيلو', 'Kilogram', true, v_uid),
         (v_company, 'جرام', 'Gram', true, v_uid),
         (v_company, 'لتر', 'Liter', true, v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  -- ---------------------------------------------------------------- T004 Task 1: the cash customer
  -- «عميل نقدي»: open to every branch, SDG, no credit limit, never deactivated; on the default price list.
  insert into public.customers (company_id, code, name, currency, all_branches, is_cash_customer, price_list_id, created_by)
  select v_company, 'CASH', 'عميل نقدي', 'SDG', true, true, l.id, v_uid
    from public.price_lists l where l.company_id = v_company and l.is_default;
  -- ---------------------------------------------------------------- end T004 Task 1

  -- ---------------------------------------------------------------- T005 Task 7 (J): HR settings, leave types and the pay components template
  -- q6: everyone present by default; the template's rates are 0 until the legal accountant's review (PRD 06 §3); the accounts are the new chart's
  insert into public.hr_settings (company_id, created_by, updated_by) values (v_company, v_uid, v_uid);
  insert into public.leave_types (company_id, code, name_ar, name_en, annual_days, paid, created_by, updated_by)
  values (v_company, 'ANNUAL', 'سنوية', 'Annual', 20, true, v_uid, v_uid),
         (v_company, 'SICK', 'مرضية', 'Sick', null, true, v_uid, v_uid),
         (v_company, 'UNPAID', 'بدون راتب', 'Unpaid', null, false, v_uid, v_uid);
  insert into public.pay_components (company_id, code, name_ar, kind, calc, rate, expense_account_id, liability_account_id, created_by, updated_by)
  select v_company, t.code, t.name_ar, t.kind, 'percent_of_basic', 0,
         (select a.id from public.accounts a where a.company_id = v_company and a.code = t.exp),
         (select a.id from public.accounts a where a.company_id = v_company and a.code = t.lia), v_uid, v_uid
    from (values ('HOUSING', 'بدل سكن', 'allowance', '5212', null),
                 ('TRANSPORT', 'بدل مواصلات', 'allowance', '5212', null),
                 ('SI_EMPLOYEE', 'تأمينات اجتماعية - حصة الموظف', 'deduction', null, '2125'),
                 ('SI_EMPLOYER', 'تأمينات اجتماعية - حصة صاحب العمل', 'employer_contribution', '5213', '2125'),
                 ('INCOME_TAX', 'ضريبة الدخل الشخصي', 'deduction', null, '2133')) as t(code, name_ar, kind, exp, lia);
  -- ---------------------------------------------------------------- end T005 Task 7

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $mz13_onboarding$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;

-- ================================================================ employee_upsert (A, B)
create or replace function public.employee_upsert(p_company_id uuid, p_employee jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.employees%rowtype;
  v_k text;
  v_code text;
  v_name text;
  v_phone text;
  v_branch uuid;
  v_dept uuid;
  v_dname text;
  v_job text;
  v_member uuid;
  v_pay text;
  v_bank text;
  v_hired date;
  v_ended date;
  v_notes text;
  v_n bigint;
  v_cname text;
  v_bactive boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_employee is null or jsonb_typeof(p_employee) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'employee', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- the row to change (the caller must cover its current branch)
  if coalesce(jsonb_typeof(p_employee -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_employee -> 'id') <> 'string' or (p_employee ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_employee ->> 'id')::uuid;
    select e.* into v_cur from public.employees e where e.company_id = p_company_id and e.id = v_id for no key update of e;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'hr.employees.manage', v_cur.branch_id);
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.full_name; v_phone := v_cur.phone; v_branch := v_cur.branch_id; v_dept := v_cur.department_id;
    v_job := v_cur.job_title; v_member := v_cur.member_id; v_pay := v_cur.pay_method; v_bank := v_cur.bank_account_display;
    v_hired := v_cur.hired_on; v_ended := v_cur.ended_on; v_notes := v_cur.notes;
  else
    v_new := true;
    v_pay := 'cash';
  end if;

  -- ---------------------------------------------------------------- fields (only the keys present change; a json null clears a nullable one)
  for v_k in select k from jsonb_object_keys(p_employee) k loop
    if v_k not in ('id', 'code', 'full_name', 'phone', 'branch_id', 'department_id', 'department_name', 'job_title', 'member_id', 'pay_method',
                   'bank_account_display', 'hired_on', 'ended_on', 'notes') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_employee ? 'full_name' then
    v_name := case when jsonb_typeof(p_employee -> 'full_name') = 'string' then btrim(p_employee ->> 'full_name') end;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'full_name', 'code', case when v_name is null or v_name = '' then 'required' else 'invalid' end);
    end if;
  end if;
  if p_employee ? 'code' and coalesce(jsonb_typeof(p_employee -> 'code'), 'null') <> 'null' then
    v_code := case when jsonb_typeof(p_employee -> 'code') = 'string' then btrim(p_employee ->> 'code') end;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_employee -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_employee ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_employee -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'job_title' then
    v_job := null;
    if jsonb_typeof(p_employee -> 'job_title') = 'string' then
      v_job := nullif(btrim(p_employee ->> 'job_title'), '');
      if char_length(v_job) > 120 then v_errors := v_errors || jsonb_build_object('field', 'job_title', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'job_title') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'job_title', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'bank_account_display' then
    v_bank := null;
    if jsonb_typeof(p_employee -> 'bank_account_display') = 'string' then
      v_bank := nullif(btrim(p_employee ->> 'bank_account_display'), '');
      if char_length(v_bank) > 60 then v_errors := v_errors || jsonb_build_object('field', 'bank_account_display', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'bank_account_display') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'bank_account_display', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_employee -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_employee ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'pay_method' then
    if jsonb_typeof(p_employee -> 'pay_method') = 'string' and (p_employee ->> 'pay_method') in ('cash', 'bank') then
      v_pay := p_employee ->> 'pay_method';
    else
      v_errors := v_errors || jsonb_build_object('field', 'pay_method', 'code', 'invalid');
    end if;
  end if;
  -- dates
  if v_new or p_employee ? 'hired_on' then
    v_hired := null;
    if coalesce(jsonb_typeof(p_employee -> 'hired_on'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'hired_on', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_employee -> 'hired_on') <> 'string' or (p_employee ->> 'hired_on') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_hired := (p_employee ->> 'hired_on')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'hired_on', 'code', 'invalid');
      end;
    end if;
  end if;
  if p_employee ? 'ended_on' then
    v_ended := null;
    if jsonb_typeof(p_employee -> 'ended_on') <> 'null' then
      begin
        if jsonb_typeof(p_employee -> 'ended_on') <> 'string' or (p_employee ->> 'ended_on') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_ended := (p_employee ->> 'ended_on')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'ended_on', 'code', 'invalid');
      end;
    end if;
  end if;
  if v_hired is not null and v_ended is not null and v_ended < v_hired then
    v_errors := v_errors || jsonb_build_object('field', 'ended_on', 'code', 'before_hire');
  end if;
  -- the branch (a new or moved employee: an active branch the caller covers)
  if v_new or p_employee ? 'branch_id' then
    if coalesce(jsonb_typeof(p_employee -> 'branch_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    elsif jsonb_typeof(p_employee -> 'branch_id') <> 'string' or (p_employee ->> 'branch_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    else
      select b.is_active into v_bactive from public.branches b where b.company_id = p_company_id and b.id = (p_employee ->> 'branch_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      elsif (p_employee ->> 'branch_id')::uuid is distinct from v_branch then
        perform private.authorize(p_company_id, 'hr.employees.manage', (p_employee ->> 'branch_id')::uuid);
        if not v_bactive then
          v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
        end if;
        v_branch := (p_employee ->> 'branch_id')::uuid;
      end if;
    end if;
  end if;
  -- the department: an id of the company, or a name (found case-insensitively, else created below)
  if p_employee ? 'department_id' and p_employee ? 'department_name'
     and coalesce(jsonb_typeof(p_employee -> 'department_id'), 'null') <> 'null' and coalesce(jsonb_typeof(p_employee -> 'department_name'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'conflict');
  elsif p_employee ? 'department_id' then
    v_dept := null;
    if jsonb_typeof(p_employee -> 'department_id') = 'string' and (p_employee ->> 'department_id') ~ c_uuid then
      v_dept := (p_employee ->> 'department_id')::uuid;
      if not exists (select 1 from public.departments d where d.company_id = p_company_id and d.id = v_dept) then
        v_errors := v_errors || jsonb_build_object('field', 'department_id', 'code', 'not_found');
      end if;
    elsif jsonb_typeof(p_employee -> 'department_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'department_id', 'code', 'invalid');
    end if;
  elsif p_employee ? 'department_name' then
    v_dept := null;
    if jsonb_typeof(p_employee -> 'department_name') = 'string' then
      v_dname := nullif(btrim(p_employee ->> 'department_name'), '');
      if char_length(v_dname) > 120 or v_dname ~ '[\u0001-\u001f\u007f]' then
        v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'invalid');
        v_dname := null;
      end if;
    elsif jsonb_typeof(p_employee -> 'department_name') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'invalid');
    end if;
  end if;
  -- the linked member (B): a member of THIS company, linked to no other employee
  if p_employee ? 'member_id' then
    v_member := null;
    if jsonb_typeof(p_employee -> 'member_id') = 'string' and (p_employee ->> 'member_id') ~ c_uuid then
      v_member := (p_employee ->> 'member_id')::uuid;
      if not exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_member) then
        v_errors := v_errors || jsonb_build_object('field', 'member_id', 'code', 'not_found');
        v_member := null;
      end if;
    elsif jsonb_typeof(p_employee -> 'member_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'member_id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_member is not null and exists (select 1 from public.employees e where e.company_id = p_company_id and e.member_id = v_member
                                                                        and e.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'member_id')::text;
  end if;

  -- ---------------------------------------------------------------- the department by name (created when absent)
  if v_dname is not null then
    select d.id into v_dept from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_dname);
    if v_dept is null then
      insert into public.departments (company_id, name_ar, created_by, updated_by) values (p_company_id, v_dname, auth.uid(), auth.uid())
      on conflict (company_id, lower(btrim(name_ar))) do nothing
      returning id into v_dept;
      if v_dept is null then
        select d.id into v_dept from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_dname);
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- code (new employees: the next E00001, serialized per company)
  if v_new or (p_employee ? 'code' and coalesce(jsonb_typeof(p_employee -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('employee_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_employee ? 'code') or jsonb_typeof(p_employee -> 'code') = 'null') then
    select coalesce(max(substr(e.code, 2)::bigint), 0) + 1 into v_n
      from public.employees e where e.company_id = p_company_id and e.code ~* '^E[0-9]{1,15}$';
    v_code := 'E' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.employees e where e.company_id = p_company_id and lower(e.code) = lower(v_code) and e.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write (the row trigger audits it)
  begin
    if v_new then
      insert into public.employees (company_id, branch_id, department_id, member_id, code, full_name, phone, job_title, pay_method,
                                    bank_account_display, hired_on, ended_on, status, notes, created_by, updated_by)
      values (p_company_id, v_branch, v_dept, v_member, v_code, v_name, v_phone, v_job, v_pay, v_bank, v_hired, v_ended,
              case when v_ended is null then 'active' else 'ended' end, v_notes, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.employees e
         set branch_id = v_branch, department_id = v_dept, member_id = v_member, code = v_code, full_name = v_name, phone = v_phone,
             job_title = v_job, pay_method = v_pay, bank_account_display = v_bank, hired_on = v_hired, ended_on = v_ended,
             status = case when v_ended is null then 'active' else 'ended' end, notes = v_notes, updated_at = now(), updated_by = auth.uid()
       where e.company_id = p_company_id and e.id = v_id;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname = 'employees_company_code_uq' then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
    elsif v_cname = 'employees_company_id_member_id_key' then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'member_id')::text;
    end if;
    raise;
  end;
  if not v_new and v_cur.ended_on is distinct from v_ended then
    perform private.audit_event(p_company_id, case when v_ended is null then 'employee_reactivate' else 'employee_end' end, 'employees', v_id, v_code,
      jsonb_build_object('ended_on', v_ended, 'was', v_cur.ended_on));
  end if;
  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'status', case when v_ended is null then 'active' else 'ended' end);
end $$;
revoke execute on function public.employee_upsert(uuid, jsonb) from public, anon;
grant execute on function public.employee_upsert(uuid, jsonb) to authenticated;

-- ================================================================ employee_salary_set (A, C)
create or replace function public.employee_salary_set(p_company_id uuid, p_employee_id uuid, p_salary jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_emp public.employees%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_from date;
  v_basic numeric;
  v_cur text := 'SDG';
  v_id uuid;
  v_created boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select e.* into v_emp from public.employees e where e.company_id = p_company_id and e.id = p_employee_id for share of e;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.employees.manage', v_emp.branch_id);
  perform private.authorize(p_company_id, 'hr.payroll.view', v_emp.branch_id);
  if p_salary is null or jsonb_typeof(p_salary) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'salary', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_salary) k loop
    if v_k not in ('effective_from', 'basic', 'currency') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_salary -> 'effective_from'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_salary -> 'effective_from') <> 'string' or (p_salary ->> 'effective_from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_from := (p_salary ->> 'effective_from')::date;
      if v_from < v_emp.hired_on then
        v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'before_hire', 'hired_on', v_emp.hired_on);
      elsif v_emp.ended_on is not null and v_from > v_emp.ended_on then
        v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'after_end', 'ended_on', v_emp.ended_on);
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_salary -> 'basic'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'basic', 'code', 'required');
  elsif jsonb_typeof(p_salary -> 'basic') <> 'number' or (p_salary ->> 'basic')::numeric < 0 or (p_salary ->> 'basic')::numeric >= 1000000000000
        or (p_salary ->> 'basic')::numeric <> round((p_salary ->> 'basic')::numeric, 2) then
    v_errors := v_errors || jsonb_build_object('field', 'basic', 'code', 'invalid');
  else
    v_basic := (p_salary ->> 'basic')::numeric;
  end if;
  if coalesce(jsonb_typeof(p_salary -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_salary -> 'currency') = 'string' and (p_salary ->> 'currency') in ('SDG', 'USD') then
      v_cur := p_salary ->> 'currency';   -- q4: a USD basic is fixed in SDG at the approval-day rate by the payroll (T005 Task 8)
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.employee_salary (company_id, employee_id, effective_from, basic, currency, created_by, updated_by)
  values (p_company_id, v_emp.id, v_from, v_basic, v_cur, auth.uid(), auth.uid())
  on conflict (company_id, employee_id, effective_from) do update
    set basic = excluded.basic, currency = excluded.currency, updated_at = now(), updated_by = auth.uid()
  returning id, (xmax = 0) into v_id, v_created;
  return jsonb_build_object('id', v_id, 'employee_id', v_emp.id, 'effective_from', v_from, 'basic', v_basic, 'currency', v_cur, 'created', v_created);
end $$;
revoke execute on function public.employee_salary_set(uuid, uuid, jsonb) from public, anon;
grant execute on function public.employee_salary_set(uuid, uuid, jsonb) to authenticated;

-- ================================================================ pay_component_upsert (A, D)
create or replace function public.pay_component_upsert(p_company_id uuid, p_component jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_new boolean;
  v_id uuid;
  v_cur public.pay_components%rowtype;
  v_k text;
  v_code text;
  v_name text;
  v_kind text;
  v_calc text;
  v_rate numeric := 0;
  v_exp uuid;
  v_lia uuid;
  v_active boolean := true;
  v_f text;
  v_want text;
  v_acc public.accounts%rowtype;
  v_n bigint;
  v_cname text;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_component is null or jsonb_typeof(p_component) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'component', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_component -> 'id') <> 'string' or (p_component ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_component ->> 'id')::uuid;
    select c.* into v_cur from public.pay_components c where c.company_id = p_company_id and c.id = v_id for update of c;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name_ar; v_kind := v_cur.kind; v_calc := v_cur.calc; v_rate := v_cur.rate;
    v_exp := v_cur.expense_account_id; v_lia := v_cur.liability_account_id; v_active := v_cur.is_active;
  else
    v_new := true;
  end if;

  for v_k in select k from jsonb_object_keys(p_component) k loop
    if v_k not in ('id', 'code', 'name_ar', 'kind', 'calc', 'rate', 'expense_account_id', 'liability_account_id', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_component ? 'name_ar' then
    v_name := case when jsonb_typeof(p_component -> 'name_ar') = 'string' then btrim(p_component ->> 'name_ar') end;
    if v_name is null or v_name = '' or char_length(v_name) > 120 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', case when coalesce(v_name, '') = '' then 'required' else 'invalid' end);
    end if;
  end if;
  if p_component ? 'code' and coalesce(jsonb_typeof(p_component -> 'code'), 'null') <> 'null' then
    v_code := case when jsonb_typeof(p_component -> 'code') = 'string' then btrim(p_component ->> 'code') end;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_component ? 'kind' then
    if jsonb_typeof(p_component -> 'kind') = 'string' and (p_component ->> 'kind') in ('allowance', 'deduction', 'employer_contribution') then
      if not v_new and (p_component ->> 'kind') <> v_cur.kind then
        v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'immutable');
      end if;
      v_kind := p_component ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', case when coalesce(jsonb_typeof(p_component -> 'kind'), 'null') = 'null' then 'required' else 'invalid' end);
    end if;
  end if;
  if v_new or p_component ? 'calc' then
    if jsonb_typeof(p_component -> 'calc') = 'string' and (p_component ->> 'calc') in ('fixed', 'percent_of_basic') then
      v_calc := p_component ->> 'calc';
    else
      v_errors := v_errors || jsonb_build_object('field', 'calc', 'code', case when coalesce(jsonb_typeof(p_component -> 'calc'), 'null') = 'null' then 'required' else 'invalid' end);
    end if;
  end if;
  if p_component ? 'rate' then
    if jsonb_typeof(p_component -> 'rate') = 'number' and (p_component ->> 'rate')::numeric >= 0 and (p_component ->> 'rate')::numeric < 1000000000000
       and (p_component ->> 'rate')::numeric = round((p_component ->> 'rate')::numeric, 4) then
      v_rate := (p_component ->> 'rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  if v_calc = 'percent_of_basic' and v_rate > 100 then
    v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid', 'max', 100);
  end if;
  if p_component ? 'is_active' then
    if jsonb_typeof(p_component -> 'is_active') = 'boolean' then
      v_active := (p_component ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- the accounts: per kind (D); an active leaf of the company, not a control account, not a box, of the right type
  foreach v_f in array array['expense_account_id', 'liability_account_id'] loop
    v_want := case v_f when 'expense_account_id' then 'expense' else 'liability' end;
    if p_component ? v_f then
      if v_f = 'expense_account_id' then v_exp := null; else v_lia := null; end if;
      if coalesce(jsonb_typeof(p_component -> v_f), 'null') <> 'null' then
        if jsonb_typeof(p_component -> v_f) <> 'string' or (p_component ->> v_f) !~ c_uuid then
          v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'invalid');
        else
          select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = (p_component ->> v_f)::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'not_found');
          elsif v_acc.is_group then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'group');
          elsif not v_acc.is_active then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'inactive');
          elsif v_acc.is_control then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'control');
          elsif exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'cash_account');
          elsif v_acc.type <> v_want then
            v_errors := v_errors || jsonb_build_object('field', v_f, 'code', 'wrong_type', 'expected', v_want);
          elsif v_f = 'expense_account_id' then
            v_exp := v_acc.id;
          else
            v_lia := v_acc.id;
          end if;
        end if;
      end if;
    end if;
  end loop;
  if v_kind is not null and jsonb_array_length(v_errors) = 0 then
    if v_kind in ('allowance', 'employer_contribution') and v_exp is null then
      v_errors := v_errors || jsonb_build_object('field', 'expense_account_id', 'code', 'required');
    elsif v_kind = 'deduction' and v_exp is not null then
      v_errors := v_errors || jsonb_build_object('field', 'expense_account_id', 'code', 'not_allowed');
    end if;
    if v_kind in ('deduction', 'employer_contribution') and v_lia is null then
      v_errors := v_errors || jsonb_build_object('field', 'liability_account_id', 'code', 'required');
    elsif v_kind = 'allowance' and v_lia is not null then
      v_errors := v_errors || jsonb_build_object('field', 'liability_account_id', 'code', 'not_allowed');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_new or (p_component ? 'code' and coalesce(jsonb_typeof(p_component -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('pay_component_code:' || p_company_id::text, 0));
  end if;
  if v_new and v_code is null then
    select coalesce(max(substr(c.code, 2)::bigint), 0) + 1 into v_n
      from public.pay_components c where c.company_id = p_company_id and c.code ~* '^C[0-9]{1,15}$';
    v_code := 'C' || lpad(v_n::text, 3, '0');
  end if;
  if exists (select 1 from public.pay_components c where c.company_id = p_company_id and lower(c.code) = lower(v_code) and c.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  begin
    if v_new then
      insert into public.pay_components (company_id, code, name_ar, kind, calc, rate, expense_account_id, liability_account_id, is_active, created_by, updated_by)
      values (p_company_id, v_code, v_name, v_kind, v_calc, v_rate, v_exp, v_lia, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.pay_components c
         set code = v_code, name_ar = v_name, calc = v_calc, rate = v_rate, expense_account_id = v_exp, liability_account_id = v_lia,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where c.company_id = p_company_id and c.id = v_id;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'pay_components_company_code_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end;
  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new);
end $$;
revoke execute on function public.pay_component_upsert(uuid, jsonb) from public, anon;
grant execute on function public.pay_component_upsert(uuid, jsonb) to authenticated;

-- ================================================================ employee_component_set (A, D)
create or replace function public.employee_component_set(p_company_id uuid, p_employee_id uuid, p_component jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_emp public.employees%rowtype;
  v_comp public.pay_components%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_rate numeric;
  v_from date;
  v_to date;
  v_id uuid;
  v_created boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  -- fix round 1 (m1): FOR NO KEY UPDATE - two sets of one employee queue, so not_latest / the closing of the earlier row see each other
  select e.* into v_emp from public.employees e where e.company_id = p_company_id and e.id = p_employee_id for no key update of e;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.employees.manage', v_emp.branch_id);
  perform private.authorize(p_company_id, 'hr.payroll.view', v_emp.branch_id);
  if p_component is null or jsonb_typeof(p_component) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'component', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_component) k loop
    if v_k not in ('component_id', 'rate', 'effective_from', 'effective_to') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_component -> 'component_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'required');
  elsif jsonb_typeof(p_component -> 'component_id') <> 'string' or (p_component ->> 'component_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'invalid');
  else
    select c.* into v_comp from public.pay_components c where c.company_id = p_company_id and c.id = (p_component ->> 'component_id')::uuid;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'not_found');
    elsif not v_comp.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'inactive');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'rate'), 'null') <> 'null' then
    if jsonb_typeof(p_component -> 'rate') = 'number' and (p_component ->> 'rate')::numeric >= 0 and (p_component ->> 'rate')::numeric < 1000000000000
       and (p_component ->> 'rate')::numeric = round((p_component ->> 'rate')::numeric, 4)
       and (v_comp.calc is distinct from 'percent_of_basic' or (p_component ->> 'rate')::numeric <= 100) then
      v_rate := (p_component ->> 'rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'effective_from'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_component -> 'effective_from') <> 'string' or (p_component ->> 'effective_from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_from := (p_component ->> 'effective_from')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'effective_to'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_component -> 'effective_to') <> 'string' or (p_component ->> 'effective_to') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_to := (p_component ->> 'effective_to')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_to', 'code', 'invalid');
    end;
  end if;
  if v_from is not null and v_from < v_emp.hired_on then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'before_hire', 'hired_on', v_emp.hired_on);
  elsif v_from is not null and v_emp.ended_on is not null and v_from > v_emp.ended_on then   -- fix round 1 (m2): as employee_salary_set
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'after_end', 'ended_on', v_emp.ended_on);
  end if;
  if v_from is not null and v_to is not null and v_to < v_from then
    v_errors := v_errors || jsonb_build_object('field', 'effective_to', 'code', 'before_start');
  end if;
  if jsonb_array_length(v_errors) = 0
     and exists (select 1 from public.employee_components x where x.company_id = p_company_id and x.employee_id = v_emp.id
                                                               and x.component_id = v_comp.id and x.effective_from > v_from) then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'not_latest');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- a new start closes the open earlier row of the same component the day before (D)
  update public.employee_components x set effective_to = v_from - 1, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.employee_id = v_emp.id and x.component_id = v_comp.id
     and x.effective_from < v_from and (x.effective_to is null or x.effective_to >= v_from);
  insert into public.employee_components (company_id, employee_id, component_id, rate, effective_from, effective_to, created_by, updated_by)
  values (p_company_id, v_emp.id, v_comp.id, v_rate, v_from, v_to, auth.uid(), auth.uid())
  on conflict (company_id, employee_id, component_id, effective_from) do update
    set rate = excluded.rate, effective_to = excluded.effective_to, updated_at = now(), updated_by = auth.uid()
  returning id, (xmax = 0) into v_id, v_created;
  return jsonb_build_object('id', v_id, 'employee_id', v_emp.id, 'component_id', v_comp.id, 'rate', v_rate, 'effective_from', v_from,
                            'effective_to', v_to, 'created', v_created);
end $$;
revoke execute on function public.employee_component_set(uuid, uuid, jsonb) from public, anon;
grant execute on function public.employee_component_set(uuid, uuid, jsonb) to authenticated;

-- ================================================================ attendance_record (A, F, G)
create or replace function public.attendance_record(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  c_max constant int := 3000;
  v_source text := case when current_setting('mizan.attendance_source', true) = 'import' then 'import' else 'manual' end;
  v_errors jsonb := '[]'::jsonb;
  v_row jsonb;
  v_i int := 0;
  v_k text;
  v_emp_ids uuid[] := '{}';
  v_seen jsonb := '{}'::jsonb;
  v_key text;
  v_today date;
  v_status text;
  v_day date;
  v_late int;
  v_ot numeric;
  v_lt uuid;
  v_note text;
  v_ok boolean;
  v_plan jsonb := '[]'::jsonb;
  v_p jsonb;
  e record;
  v_emps jsonb := '{}'::jsonb;
  v_em jsonb;
  v_ltype public.leave_types%rowtype;
  v_old public.attendance_days%rowtype;
  v_action text;
  v_results jsonb := '[]'::jsonb;
  v_created int := 0;
  v_updated int := 0;
  v_cleared int := 0;
  v_unchanged int := 0;
  v_used numeric;
  v_entitled numeric;
  v_locked boolean;
begin
  perform private.authorize(p_company_id, 'hr.attendance.manage');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(p_rows) > c_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', c_max)))::text;
  end if;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;

  -- ---------------------------------------------------------------- 1. the shape of every row
  for v_row in select x from jsonb_array_elements(p_rows) x loop
    v_i := v_i + 1;
    v_ok := true;
    v_status := null; v_day := null; v_late := 0; v_ot := 0; v_lt := null; v_note := null;
    if jsonb_typeof(v_row) <> 'object' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('employee_id', 'day', 'status', 'leave_type_id', 'late_minutes', 'overtime_hours', 'note') then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown');
        v_ok := false;
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_row -> 'employee_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'employee_id', 'code', 'required'); v_ok := false;
    elsif jsonb_typeof(v_row -> 'employee_id') <> 'string' or (v_row ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'employee_id', 'code', 'invalid'); v_ok := false;
    end if;
    begin
      if jsonb_typeof(v_row -> 'day') is distinct from 'string' or (v_row ->> 'day') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_day := (v_row ->> 'day')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'day',
                                                 'code', case when coalesce(jsonb_typeof(v_row -> 'day'), 'null') = 'null' then 'required' else 'invalid' end);
      v_ok := false;
    end;
    if jsonb_typeof(v_row -> 'status') = 'string' and (v_row ->> 'status') in ('present', 'absent', 'leave') then
      v_status := v_row ->> 'status';
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'status',
                                                 'code', case when coalesce(jsonb_typeof(v_row -> 'status'), 'null') = 'null' then 'required' else 'invalid' end);
      v_ok := false;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'late_minutes'), 'null') <> 'null' then
      if jsonb_typeof(v_row -> 'late_minutes') = 'number' and (v_row ->> 'late_minutes')::numeric = trunc((v_row ->> 'late_minutes')::numeric)
         and (v_row ->> 'late_minutes')::numeric between 0 and 1440 then
        v_late := (v_row ->> 'late_minutes')::int;
      else
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'late_minutes', 'code', 'invalid'); v_ok := false;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'overtime_hours'), 'null') <> 'null' then
      if jsonb_typeof(v_row -> 'overtime_hours') = 'number' and (v_row ->> 'overtime_hours')::numeric between 0 and 24
         and (v_row ->> 'overtime_hours')::numeric = round((v_row ->> 'overtime_hours')::numeric, 2) then
        v_ot := (v_row ->> 'overtime_hours')::numeric;
      else
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'overtime_hours', 'code', 'invalid'); v_ok := false;
      end if;
    end if;
    if v_status in ('absent', 'leave') and (v_late > 0 or v_ot > 0) then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', case when v_late > 0 then 'late_minutes' else 'overtime_hours' end, 'code', 'not_allowed');
      v_ok := false;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'leave_type_id'), 'null') <> 'null' then
      if v_status is distinct from 'leave' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'leave_type_id', 'code', 'not_allowed'); v_ok := false;
      elsif jsonb_typeof(v_row -> 'leave_type_id') <> 'string' or (v_row ->> 'leave_type_id') !~ c_uuid then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'leave_type_id', 'code', 'invalid'); v_ok := false;
      else
        v_lt := (v_row ->> 'leave_type_id')::uuid;
      end if;
    elsif v_status = 'leave' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'leave_type_id', 'code', 'required'); v_ok := false;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(v_row -> 'note') = 'string' and char_length(btrim(v_row ->> 'note')) <= 200 then
        v_note := nullif(btrim(v_row ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'note', 'code', 'invalid'); v_ok := false;
      end if;
    end if;
    if v_ok then
      v_key := (v_row ->> 'employee_id') || '|' || v_day::text;
      if v_seen ? v_key then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'day', 'code', 'duplicate_row', 'value', (v_seen ->> v_key)::int);
      else
        v_seen := v_seen || jsonb_build_object(v_key, v_i);
        v_plan := v_plan || jsonb_build_object('row', v_i, 'employee_id', v_row ->> 'employee_id', 'day', v_day, 'status', v_status,
                                               'leave_type_id', v_lt, 'late_minutes', v_late, 'overtime_hours', v_ot, 'note', v_note);
        v_emp_ids := v_emp_ids || (v_row ->> 'employee_id')::uuid;
      end if;
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- 2. the employees (FOR SHARE, by id), then the branch of each (A)
  for e in select x.id, x.branch_id, x.hired_on, x.ended_on from public.employees x
            where x.company_id = p_company_id and x.id = any (v_emp_ids) order by x.id for share of x loop
    v_emps := v_emps || jsonb_build_object(e.id::text, jsonb_build_object('branch_id', e.branch_id, 'hired_on', e.hired_on, 'ended_on', e.ended_on));
  end loop;
  for e in select distinct (v ->> 'branch_id')::uuid as b from jsonb_each(v_emps) t(k, v) order by 1 loop
    perform private.authorize(p_company_id, 'hr.attendance.manage', e.b);
  end loop;

  -- ---------------------------------------------------------------- 3. the state of every row
  for v_p in select x from jsonb_array_elements(v_plan) x loop
    v_em := v_emps -> (v_p ->> 'employee_id');
    v_day := (v_p ->> 'day')::date;
    if v_em is null then
      v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'employee_id', 'code', 'not_found');
      continue;
    end if;
    if v_day < (v_em ->> 'hired_on')::date then
      v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'day', 'code', 'before_hire', 'hired_on', v_em ->> 'hired_on');
    elsif v_em ->> 'ended_on' is not null and v_day > (v_em ->> 'ended_on')::date then
      v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'day', 'code', 'after_end', 'ended_on', v_em ->> 'ended_on');
    elsif v_day > v_today + 366
          or (v_day > v_today and (v_p ->> 'status') <> 'leave'
              -- fix round 1 (I1): a planned leave may be withdrawn: a plain present day clears a stored future leave (its day goes back)
              and not ((v_p ->> 'status') = 'present' and (v_p ->> 'late_minutes')::int = 0 and (v_p ->> 'overtime_hours')::numeric = 0
                       and exists (select 1 from public.attendance_days a where a.company_id = p_company_id
                                     and a.employee_id = (v_p ->> 'employee_id')::uuid and a.day = v_day and a.status = 'leave'))) then
      -- an absence, lateness or overtime is recorded when it happened; a leave may be planned (up to a year ahead), changed or withdrawn
      v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'day', 'code', 'future');
    elsif to_regclass('public.payroll_lines') is not null then
      -- F: the day's month is in a payroll that already holds the employee (T005 Task 8's tables; dynamic until they exist)
      execute 'select exists (select 1 from public.payroll_lines l join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
                               where l.company_id = $1 and l.employee_id = $2 and r.month = date_trunc(''month'', $3::date)::date
                                 and r.status not in (''draft'', ''cancelled''))'
        into v_locked using p_company_id, (v_p ->> 'employee_id')::uuid, v_day;
      if v_locked then
        v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'day', 'code', 'payroll_approved');
      end if;
    end if;
    if v_p ->> 'leave_type_id' is not null then
      select t.* into v_ltype from public.leave_types t where t.company_id = p_company_id and t.id = (v_p ->> 'leave_type_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'leave_type_id', 'code', 'not_found');
      elsif not v_ltype.is_active then
        v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'leave_type_id', 'code', 'inactive');
      end if;
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- 4. write: upsert by (employee, day); a plain present day clears it (q6)
  for v_p in select x from jsonb_array_elements(v_plan) x order by x ->> 'employee_id', x ->> 'day' loop
    v_em := v_emps -> (v_p ->> 'employee_id');
    v_day := (v_p ->> 'day')::date;
    v_status := v_p ->> 'status';
    v_lt := (v_p ->> 'leave_type_id')::uuid;
    v_late := (v_p ->> 'late_minutes')::int;
    v_ot := (v_p ->> 'overtime_hours')::numeric;
    select a.* into v_old from public.attendance_days a
     where a.company_id = p_company_id and a.employee_id = (v_p ->> 'employee_id')::uuid and a.day = v_day for update;
    if not found then
      v_old := null;
    end if;
    -- G: a day that stops being a leave of its type gives the day back
    if v_old.id is not null and v_old.status = 'leave' and v_old.leave_type_id is distinct from v_lt then
      update public.leave_balances b set used = greatest(b.used - 1, 0), updated_at = now(), updated_by = auth.uid()
       where b.company_id = p_company_id and b.employee_id = v_old.employee_id and b.leave_type_id = v_old.leave_type_id
         and b.year = extract(year from v_day)::int;
    end if;
    -- G: a new leave day of a type that keeps a balance takes one day
    if v_status = 'leave' and (v_old.id is null or v_old.leave_type_id is distinct from v_lt) then
      select t.* into v_ltype from public.leave_types t where t.company_id = p_company_id and t.id = v_lt;
      if v_ltype.annual_days is not null then
        insert into public.leave_balances (company_id, employee_id, leave_type_id, year, entitled, used, created_by, updated_by)
        values (p_company_id, (v_p ->> 'employee_id')::uuid, v_lt, extract(year from v_day)::int, v_ltype.annual_days, 1, auth.uid(), auth.uid())
        on conflict (company_id, employee_id, leave_type_id, year) do update
          set used = public.leave_balances.used + 1, updated_at = now(), updated_by = auth.uid()
        returning used, entitled into v_used, v_entitled;
        if v_used > v_entitled then
          v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'leave', 'code', 'insufficient_balance',
                                                     'available', greatest(v_entitled - (v_used - 1), 0), 'year', extract(year from v_day)::int);
        end if;
      end if;
    end if;
    if v_status = 'present' and v_late = 0 and v_ot = 0 then
      if v_old.id is not null then
        delete from public.attendance_days a where a.company_id = p_company_id and a.id = v_old.id;
        v_action := 'cleared'; v_cleared := v_cleared + 1;
      else
        v_action := 'unchanged'; v_unchanged := v_unchanged + 1;
      end if;
    elsif v_old.id is null then
      insert into public.attendance_days (company_id, employee_id, branch_id, day, status, leave_type_id, late_minutes, overtime_hours, source, note,
                                          recorded_by, created_by, updated_by)
      values (p_company_id, (v_p ->> 'employee_id')::uuid, (v_em ->> 'branch_id')::uuid, v_day, v_status, v_lt, v_late, v_ot, v_source,
              v_p ->> 'note', auth.uid(), auth.uid(), auth.uid());
      v_action := 'created'; v_created := v_created + 1;
    elsif v_old.status = v_status and v_old.leave_type_id is not distinct from v_lt and v_old.late_minutes = v_late
          and v_old.overtime_hours = v_ot and v_old.note is not distinct from (v_p ->> 'note') then
      v_action := 'unchanged'; v_unchanged := v_unchanged + 1;
    else
      update public.attendance_days a
         set status = v_status, leave_type_id = v_lt, late_minutes = v_late, overtime_hours = v_ot, source = v_source, note = v_p ->> 'note',
             branch_id = (v_em ->> 'branch_id')::uuid, recorded_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
       where a.company_id = p_company_id and a.id = v_old.id;
      v_action := 'updated'; v_updated := v_updated + 1;
    end if;
    v_results := v_results || jsonb_build_object('row', (v_p ->> 'row')::int, 'employee_id', v_p ->> 'employee_id', 'day', v_day, 'action', v_action);
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    -- the batch is atomic: a leave beyond its balance rolls every row back
    select jsonb_agg(x order by (x ->> 'row')::int) into v_errors from jsonb_array_elements(v_errors) x;
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  perform private.audit_event(p_company_id, case when v_source = 'import' then 'attendance_import_rows' else 'attendance_record' end,
    'attendance_days', null, null,
    jsonb_build_object('rows', jsonb_array_length(p_rows), 'created', v_created, 'updated', v_updated, 'cleared', v_cleared, 'unchanged', v_unchanged));
  select coalesce(jsonb_agg(x order by (x ->> 'row')::int), '[]'::jsonb) into v_results from jsonb_array_elements(v_results) x;
  return jsonb_build_object('rows', jsonb_array_length(p_rows), 'created', v_created, 'updated', v_updated, 'cleared', v_cleared,
                            'unchanged', v_unchanged, 'source', v_source, 'results', v_results);
end $$;
revoke execute on function public.attendance_record(uuid, jsonb) from public, anon;
grant execute on function public.attendance_record(uuid, jsonb) to authenticated;

-- ================================================================ attendance_import (F)
create or replace function public.attendance_import(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '30s'
as $$
declare
  v_rows jsonb;
  v_file text;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_row jsonb;
  v_i int := 0;
  v_out jsonb := '[]'::jsonb;
  v_codes jsonb;
  v_lcodes jsonb;
  v_id text;
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'hr.attendance.manage');
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null' then
      if jsonb_typeof(p_rows -> 'file_name') = 'string' and char_length(p_rows ->> 'file_name') <= 200 then
        v_file := nullif(private.trim_ws(p_rows ->> 'file_name'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  end if;
  -- fix round 1 (m4): attendance_record's cap, checked before any row is resolved
  if jsonb_array_length(v_rows) > 3000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', 3000)))::text;
  end if;
  perform private.hit('c:' || p_company_id::text || ':attendance_import', 30, 3600);

  -- the codes of a device file: employee_code -> employee_id, leave_type_code -> leave_type_id (read once)
  select coalesce(jsonb_object_agg(lower(e.code), e.id), '{}'::jsonb) into v_codes from public.employees e where e.company_id = p_company_id;
  select coalesce(jsonb_object_agg(lower(t.code), t.id), '{}'::jsonb) into v_lcodes from public.leave_types t where t.company_id = p_company_id;
  for v_row in select x from jsonb_array_elements(v_rows) x loop
    v_i := v_i + 1;
    if jsonb_typeof(v_row) = 'object' and v_row ? 'employee_code' then
      if v_row ? 'employee_id' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'employee_code', 'code', 'conflict');
      else
        v_id := case when jsonb_typeof(v_row -> 'employee_code') in ('string', 'number')
                     then v_codes ->> lower(private.trim_ws(v_row ->> 'employee_code')) end;
        if v_id is null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'employee_code', 'code', 'not_found',
                                                     'value', left(v_row ->> 'employee_code', 60));
        end if;
        v_row := (v_row - 'employee_code') || jsonb_build_object('employee_id', v_id);
      end if;
    end if;
    if jsonb_typeof(v_row) = 'object' and v_row ? 'leave_type_code' then
      if v_row ? 'leave_type_id' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'leave_type_code', 'code', 'conflict');
      elsif coalesce(jsonb_typeof(v_row -> 'leave_type_code'), 'null') <> 'null' then
        v_id := case when jsonb_typeof(v_row -> 'leave_type_code') = 'string' then v_lcodes ->> lower(private.trim_ws(v_row ->> 'leave_type_code')) end;
        if v_id is null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'leave_type_code', 'code', 'not_found',
                                                     'value', left(v_row ->> 'leave_type_code', 60));
        end if;
        v_row := (v_row - 'leave_type_code') || jsonb_build_object('leave_type_id', v_id);
      else
        v_row := v_row - 'leave_type_code';
      end if;
    end if;
    v_out := v_out || jsonb_build_array(v_row);
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- one call: the same rules, the same atomicity, source 'import' (F)
  perform set_config('mizan.attendance_source', 'import', true);
  v_res := public.attendance_record(p_company_id, v_out);
  perform set_config('mizan.attendance_source', '', true);
  perform private.audit_event(p_company_id, 'attendance_import', 'attendance_days', null, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'file_name', v_file, 'created', v_res -> 'created', 'updated', v_res -> 'updated',
                       'cleared', v_res -> 'cleared'));
  return v_res || jsonb_build_object('file_name', v_file);
end $$;
revoke execute on function public.attendance_import(uuid, jsonb) from public, anon;
grant execute on function public.attendance_import(uuid, jsonb) to authenticated;

-- ================================================================ advance_create (A, H)
create or replace function public.advance_create(p_company_id uuid, p_advance jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzadv$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_hash text;
  v_prev public.employee_advances%rowtype;
  v_pv public.vouchers%rowtype;
  v_replay boolean := false;
  v_emp public.employees%rowtype;
  v_emp_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_n int;
  v_per numeric;
  v_start date;
  v_today date;
  v_notes text;
  v_vid uuid;
  v_adv uuid;
  v_post jsonb;
  v_at timestamptz;
  v_res jsonb;
  s int;
begin
  perform private.authorize(p_company_id, 'hr.advances.manage');
  if p_advance is null or jsonb_typeof(p_advance) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'advance', 'code', 'invalid')))::text;
  end if;
  -- the request id first: a repeat is answered before anything is judged again (Review Focus 2)
  if coalesce(jsonb_typeof(p_advance -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_advance -> 'request_id') <> 'string' or (p_advance ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_advance ->> 'request_id')::uuid;
  v_hash := md5((p_advance - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('advance_create:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.employee_advances a where a.company_id = p_company_id and a.request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'hr.advances.manage', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status = 'cancelled' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_adv := v_prev.id;
  else
    -- a voucher of another kind under this request id (e.g. a supplier payment) is a conflict, not a new advance
    select * into v_pv from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
    if found then
      if v_pv.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;

    for v_k in select k from jsonb_object_keys(p_advance) k loop
      if v_k not in ('request_id', 'employee_id', 'amount', 'installments', 'installment_amount', 'start_month', 'cash_account_id', 'notes') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    -- the employee first (carry 6: the party row, then the documents); FOR NO KEY UPDATE: advances of one employee queue
    if coalesce(jsonb_typeof(p_advance -> 'employee_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'required');
    elsif jsonb_typeof(p_advance -> 'employee_id') <> 'string' or (p_advance ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'invalid');
    else
      select e.* into v_emp from public.employees e where e.company_id = p_company_id and e.id = (p_advance ->> 'employee_id')::uuid
         for no key update of e;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'not_found');
      else
        perform private.authorize(p_company_id, 'hr.advances.manage', v_emp.branch_id);
        v_emp_id := v_emp.id;
        if v_emp.ended_on is not null then
          v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'ended', 'ended_on', v_emp.ended_on);
        end if;
      end if;
    end if;
    -- the box: SDG (H), active, at a branch the caller covers
    if coalesce(jsonb_typeof(p_advance -> 'cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
    elsif jsonb_typeof(p_advance -> 'cash_account_id') <> 'string' or (p_advance ->> 'cash_account_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    else
      select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = (p_advance ->> 'cash_account_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      else
        perform private.authorize(p_company_id, 'hr.advances.manage', v_box.branch_id);
        v_box_id := v_box.id;
        if not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        elsif v_box.currency <> 'SDG' then
          v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
        end if;
      end if;
    end if;
    -- the amount (to the cent)
    if coalesce(jsonb_typeof(p_advance -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_advance -> 'amount') <> 'number' or (p_advance ->> 'amount')::numeric <= 0
          or (p_advance ->> 'amount')::numeric >= 1000000000000 or (p_advance ->> 'amount')::numeric <> round((p_advance ->> 'amount')::numeric, 2) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_advance ->> 'amount')::numeric;
    end if;
    -- installments | installment_amount (exactly one)
    if coalesce(jsonb_typeof(p_advance -> 'installments'), 'null') <> 'null' and coalesce(jsonb_typeof(p_advance -> 'installment_amount'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'installment_amount', 'code', 'conflict');
    elsif coalesce(jsonb_typeof(p_advance -> 'installments'), 'null') <> 'null' then
      if jsonb_typeof(p_advance -> 'installments') = 'number' and (p_advance ->> 'installments')::numeric = trunc((p_advance ->> 'installments')::numeric)
         and (p_advance ->> 'installments')::numeric between 1 and 60 then
        v_n := (p_advance ->> 'installments')::int;
        if v_amount is not null then
          v_per := trunc(v_amount / v_n, 2);
          if v_per <= 0 then
            v_errors := v_errors || jsonb_build_object('field', 'installments', 'code', 'invalid');
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('field', 'installments', 'code', 'invalid', 'max', 60);
      end if;
    elsif coalesce(jsonb_typeof(p_advance -> 'installment_amount'), 'null') <> 'null' then
      if jsonb_typeof(p_advance -> 'installment_amount') = 'number' and (p_advance ->> 'installment_amount')::numeric > 0
         and (p_advance ->> 'installment_amount')::numeric = round((p_advance ->> 'installment_amount')::numeric, 2) then
        v_per := (p_advance ->> 'installment_amount')::numeric;
        if v_amount is not null then
          if v_per > v_amount then
            v_errors := v_errors || jsonb_build_object('field', 'installment_amount', 'code', 'exceeds_amount');
          elsif ceil(v_amount / v_per) > 60 then
            v_errors := v_errors || jsonb_build_object('field', 'installment_amount', 'code', 'too_small', 'max_installments', 60);
          else
            v_n := ceil(v_amount / v_per)::int;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('field', 'installment_amount', 'code', 'invalid');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'installments', 'code', 'required');
    end if;
    -- the first month of deduction
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    if coalesce(jsonb_typeof(p_advance -> 'start_month'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'start_month', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_advance -> 'start_month') <> 'string' or (p_advance ->> 'start_month') !~ '^[0-9]{4}-[0-9]{2}(-[0-9]{2})?$' then raise exception 'x'; end if;
        v_start := date_trunc('month', (case when char_length(p_advance ->> 'start_month') = 7 then (p_advance ->> 'start_month') || '-01'
                                             else p_advance ->> 'start_month' end)::date)::date;
        if v_start < date_trunc('month', v_today)::date then
          v_errors := v_errors || jsonb_build_object('field', 'start_month', 'code', 'before_advance');
        elsif v_start > (date_trunc('month', v_today) + interval '24 months')::date then
          v_errors := v_errors || jsonb_build_object('field', 'start_month', 'code', 'too_far', 'max_months', 24);
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'start_month', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_advance -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_advance -> 'notes') = 'string' and char_length(btrim(p_advance ->> 'notes')) <= 500 then
        v_notes := nullif(btrim(p_advance ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- the payment voucher (Dr employee_advances 1151, party = the employee / Cr the box), posted by the voucher engine (H)
    v_vid := gen_random_uuid();
    insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                                 amount, notes, created_by, client_request_id, request_hash)
    values (v_vid, p_company_id, v_box.branch_id, 'payment', 'draft', v_today, v_box.id, 'employee', v_emp.id, 'SDG', 1, v_amount,
            left('سلفة: ' || v_emp.full_name || coalesce(' - ' || v_notes, ''), 500), v_uid, v_req, v_hash);
    perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_vid for update;
    v_at := private.sales_rate_at(p_company_id, v_today);
    v_post := private.voucher_post_core(p_company_id, v_vid, v_at, clock_timestamp());

    v_adv := gen_random_uuid();
    insert into public.employee_advances (id, company_id, employee_id, branch_id, voucher_id, number, advance_date, amount, installments,
                                          installment_amount, start_month, notes, request_id, request_hash, created_by, updated_by)
    values (v_adv, p_company_id, v_emp.id, v_emp.branch_id, v_vid, v_post ->> 'number', v_today, v_amount, v_n, v_per, v_start, v_notes,
            v_req, v_hash, v_uid, v_uid);
    for s in 1..v_n loop
      insert into public.advance_installments (company_id, advance_id, seq, month, amount, created_by, updated_by)
      values (p_company_id, v_adv, s, (v_start + make_interval(months => s - 1))::date,
              case when s < v_n then v_per else v_amount - v_per * (v_n - 1) end, v_uid, v_uid);
    end loop;
  end if;

  -- the result, from the stored rows (a replay returns the same figures)
  select jsonb_build_object(
    'id', a.id, 'number', a.number, 'employee_id', a.employee_id, 'advance_date', a.advance_date, 'amount', a.amount,
    'installments', a.installments, 'installment_amount', a.installment_amount, 'start_month', a.start_month, 'status', a.status,
    'cash_account_id', v.cash_account_id, 'voucher_id', a.voucher_id, 'journal_entry_id', v.journal_entry_id,
    'schedule', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'seq', i.seq, 'month', i.month, 'amount', i.amount, 'status', i.status)
                                           order by i.seq), '[]'::jsonb)
                   from public.advance_installments i where i.company_id = a.company_id and i.advance_id = a.id))
    into v_res
    from public.employee_advances a
    join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
   where a.company_id = p_company_id and a.id = v_adv;
  if v_replay then
    return v_res || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;
  perform private.audit_event(p_company_id, 'advance_create', 'employee_advances', v_adv, v_res ->> 'number',
    jsonb_build_object('employee_id', v_emp.id, 'amount', v_amount, 'installments', v_n, 'start_month', v_start, 'voucher_id', v_vid));
  return v_res || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzadv$;
revoke execute on function public.advance_create(uuid, jsonb) from public, anon;
grant execute on function public.advance_create(uuid, jsonb) to authenticated;

-- ================================================================ advance_installment_postpone (A, I)
create or replace function public.advance_installment_postpone(p_company_id uuid, p_installment_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_inst public.advance_installments%rowtype;
  v_adv public.employee_advances%rowtype;
  v_emp_id uuid;
  v_reason text := nullif(btrim(p_reason), '');
  v_seq int;
  v_month date;
  v_new uuid;
begin
  perform private.authorize(p_company_id, 'hr.advances.manage');
  -- pre-read the chain, then lock in the order employee -> advance -> installments (carry 6)
  select a.employee_id into v_emp_id
    from public.advance_installments i join public.employee_advances a on a.company_id = i.company_id and a.id = i.advance_id
   where i.company_id = p_company_id and i.id = p_installment_id;
  if v_emp_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform 1 from public.employees e where e.company_id = p_company_id and e.id = v_emp_id for no key update of e;
  select i.* into v_inst from public.advance_installments i where i.company_id = p_company_id and i.id = p_installment_id;
  select a.* into v_adv from public.employee_advances a where a.company_id = p_company_id and a.id = v_inst.advance_id for update of a;
  perform private.authorize(p_company_id, 'hr.advances.manage', v_adv.branch_id);
  perform 1 from public.advance_installments i where i.company_id = p_company_id and i.advance_id = v_adv.id order by i.seq for update of i;
  select i.* into v_inst from public.advance_installments i where i.company_id = p_company_id and i.id = p_installment_id;

  if v_reason is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
  elsif char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if v_adv.status <> 'active' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'installment_id', 'code', 'not_active',
                                                                                  'status', v_adv.status)))::text;
  end if;
  if v_inst.status <> 'scheduled' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'installment_id', 'code', 'not_scheduled',
                                                                                  'status', v_inst.status)))::text;
  end if;

  -- I: this one is postponed; the same amount is added after the last month of the schedule
  select max(i.seq) + 1, (max(i.month) + interval '1 month')::date into v_seq, v_month
    from public.advance_installments i where i.company_id = p_company_id and i.advance_id = v_adv.id;
  update public.advance_installments i set status = 'postponed', postpone_reason = v_reason, updated_at = now(), updated_by = auth.uid()
   where i.company_id = p_company_id and i.id = v_inst.id;
  insert into public.advance_installments (company_id, advance_id, seq, month, amount, postponed_from, created_by, updated_by)
  values (p_company_id, v_adv.id, v_seq, v_month, v_inst.amount, v_inst.id, auth.uid(), auth.uid())
  returning id into v_new;
  perform private.audit_event(p_company_id, 'advance_installment_postpone', 'advance_installments', v_inst.id, v_adv.number,
    jsonb_build_object('advance_id', v_adv.id, 'month', v_inst.month, 'amount', v_inst.amount, 'new_month', v_month, 'reason', v_reason));
  return jsonb_build_object('id', v_inst.id, 'status', 'postponed', 'advance_id', v_adv.id,
                            'new_installment', jsonb_build_object('id', v_new, 'seq', v_seq, 'month', v_month, 'amount', v_inst.amount, 'status', 'scheduled'));
end $$;
revoke execute on function public.advance_installment_postpone(uuid, uuid, text) from public, anon;
grant execute on function public.advance_installment_postpone(uuid, uuid, text) to authenticated;

-- ================================================================ import_employees_validate (L)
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

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_code := null; v_name := null; v_phone := null; v_dept := null; v_job := null; v_hired := null; v_pay := 'cash'; v_bank := null;
    v_basic := null; v_scur := 'SDG'; v_bid := null; v_bbad := false;
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('code', 'full_name', 'phone', 'branch', 'department', 'job_title', 'hired_on', 'pay_method', 'bank_account',
                     'basic_salary', 'salary_currency') then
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
        'basic_salary', v_basic, 'salary_currency', case when v_basic is not null then v_scur end));
      if v_basic is not null then v_salaries := v_salaries + 1; end if;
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
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end, 'warnings', '[]'::jsonb);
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

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal,
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'employees', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_employees_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal));
  return v_result;
end $$;
revoke execute on function public.import_employees_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_employees_apply(uuid, jsonb) to authenticated;

-- ================================================================ audit_log_list (latest earlier body: 20261218000005_acc_cost_confidentiality.sql; fix round 1 I3)
-- Unchanged except the marked T5-7 lines: the audit rows of employee_salary / employee_components need hr.payroll.view, those of
-- employee_advances / advance_installments need hr.advances.manage or hr.payroll.view (same signature, definer, search_path, grants).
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
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7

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

-- ================================================================ backfill (J): the role grant and the HR setup of every existing company
-- Runs without a request: auth.uid() is null (created_by null). Inserts only what is absent (by company / code); never updates (O3). A second run
-- inserts nothing (CI job db-upgrade runs the block again and compares the fingerprint).
-- ==== BEGIN BACKFILL T005-7 ====
do $$
begin
  -- PRD 06 §7 (plan gap 3, owner q9): the branch manager records attendance (and reads no salary)
  insert into public.role_permissions (role_code, permission) values ('branch_manager', 'hr.attendance.manage')
  on conflict do nothing;

  insert into public.hr_settings (company_id)
  select c.id from public.companies c
   where not exists (select 1 from public.hr_settings s where s.company_id = c.id);

  insert into public.leave_types (company_id, code, name_ar, name_en, annual_days, paid)
  select c.id, t.code, t.name_ar, t.name_en, t.days, t.paid
    from public.companies c
   cross join (values ('ANNUAL', 'سنوية', 'Annual', 20, true), ('SICK', 'مرضية', 'Sick', null::int, true),
                      ('UNPAID', 'بدون راتب', 'Unpaid', null::int, false)) as t(code, name_ar, name_en, days, paid)
   where not exists (select 1 from public.leave_types l where l.company_id = c.id and lower(l.code) = lower(t.code));

  -- a component only where its accounts are usable leaves of the company's chart (active, not a group, not a control account, not a box,
  -- of the right type); a company whose chart lacks them gets none (it defines its own with pay_component_upsert)
  insert into public.pay_components (company_id, code, name_ar, kind, calc, rate, expense_account_id, liability_account_id)
  select x.company_id, x.code, x.name_ar, x.kind, 'percent_of_basic', 0, x.exp_id, x.lia_id
    from (select c.id as company_id, t.code, t.name_ar, t.kind,
                 (select a.id from public.accounts a
                   where a.company_id = c.id and a.code = t.exp and not a.is_group and a.is_active and not a.is_control and a.type = 'expense'
                     and not exists (select 1 from public.cash_accounts k where k.company_id = c.id and k.account_id = a.id)) as exp_id,
                 (select a.id from public.accounts a
                   where a.company_id = c.id and a.code = t.lia and not a.is_group and a.is_active and not a.is_control and a.type = 'liability'
                     and not exists (select 1 from public.cash_accounts k where k.company_id = c.id and k.account_id = a.id)) as lia_id,
                 t.exp, t.lia
            from public.companies c
           cross join (values ('HOUSING', 'بدل سكن', 'allowance', '5212', null),
                              ('TRANSPORT', 'بدل مواصلات', 'allowance', '5212', null),
                              ('SI_EMPLOYEE', 'تأمينات اجتماعية - حصة الموظف', 'deduction', null, '2125'),
                              ('SI_EMPLOYER', 'تأمينات اجتماعية - حصة صاحب العمل', 'employer_contribution', '5213', '2125'),
                              ('INCOME_TAX', 'ضريبة الدخل الشخصي', 'deduction', null, '2133')) as t(code, name_ar, kind, exp, lia)
           where not exists (select 1 from public.pay_components p where p.company_id = c.id and lower(p.code) = lower(t.code))) x
   where (x.exp is null or x.exp_id is not null) and (x.lia is null or x.lia_id is not null);
end $$;
-- ==== END BACKFILL T005-7 ====
