-- T005 Task 8: payroll runs (مسير الرواتب) with privacy-preserving entries - the DATABASE half (plan-T005 task-8 brief and carry;
-- docs/prd/06-hr-payroll.md §6, §7, §9). The UI is T005 Task 12; the payslip and the payroll reports are T005 Task 9.
-- Owner decisions: 2026-11-25 = a basic is prorated by the days served in the month (basic x days served / absence_divisor); 2026-12-11 q4 = a
-- USD salary is paid in SDG at the rate of the APPROVAL day (the draft shows today's rate as an estimate); q5 = end of service is a manual amount
-- on a payroll line; q9 = pay is read with hr.payroll.view only.
-- New tables: payroll_runs, payroll_lines, payroll_adjustments, payroll_payments, payroll_payment_lines.
-- New RPCs (added to scripts/rpc-signatures.json): payroll_run_create, payroll_run_recalculate, payroll_line_adjust, payroll_run_approve,
--   payroll_run_pay, payroll_run_cancel, payroll_run_correct (controller ruling, carry 1); fix round 1 (I3b): advance_cancel (Q).
-- Changed table (fix round 1, I3b): employee_advances (Task 7) - voucher_id nullable, + payroll_line_id, entry_id (Q).
-- New private functions (rulings, see N and P): private.payroll_run_compute(uuid, uuid, timestamptz) and the trigger function
--   private.payroll_payment_voucher_cancel().
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "T5-8" in the bodies):
--   public.attendance_record(uuid, jsonb)                      latest earlier body: 20270120000007_hr_core.sql (carry 2: static check)
--   public.audit_log_list(uuid, jsonb)                         latest earlier body: 20270120000007_hr_core.sql (carry 4)
--   private.voucher_post_core(uuid, uuid, timestamptz, timestamptz) latest earlier body: 20270120000006_pur_payments_reports.sql (F)
--   public.voucher_cancel(uuid, uuid, text)                    latest earlier body: 20261215000005_acc_cash_vouchers.sql (M; fix round 1, I1)
-- Fix round 1 (review of 7614e90; this file was edited in place - it is not on production; a dev database that applied the earlier 000008 must
--   be rebuilt): I1 voucher_cancel pre-locks the advance (after its employee) or the pay record and its run before reverse_journal takes the
--   journal sequence row (two deadlock cycles, concurrency 29e / 29f); I2 approve refuses run_id/changed when the recomputation would add or
--   remove an employee or drop an adjustment; I3 pay nets the approved negative correction deltas (G); minors: K no longer redefines
--   advance_installment_postpone (the installment's own status decides), the duplicated revoke / grant pairs are gone; I3b (owner decision)
--   a negative correction delta the regular pay can no longer absorb becomes an employee advance at the correction's approve (Q).
-- Fix round 2 (re-review of fd8f45b; edited in place): N1 a correction's approve locks the corrected run's regular lines before the
--   recomputation and post_journal (concurrency 29g); N2 voucher_cancel also pre-locks a pay voucher's payroll lines.
-- No new top-level error code: VALIDATION_FAILED details {field, code}, DUPLICATE {field, run_id}, DOCUMENT_NOT_DRAFT {status}, NOT_FOUND,
--   BRANCH_OUT_OF_SCOPE, INSUFFICIENT_PERMISSION.
-- No backfill: the tables start empty; hr_settings, the pay components and the account mappings 2121 / 5211 exist since T005-7 / T002.
-- Decisions:
--  A. Rights. payroll_run_create / _recalculate / _cancel / _correct and payroll_line_adjust: hr.payroll.prepare; approve and pay:
--     hr.payroll.post; every one of them ALSO hr.payroll.view (ruling: their results carry the lines; whoever prepares or posts pay must be
--     allowed to read it - an override that withdraws hr.payroll.view stops them, Review Focus 4). Each is authorized at the run's branch, and
--     at the branch of EVERY line it writes or posts (an all-branches run needs every branch it holds), and pay at the box's branch.
--     Reads (RLS forced, select-only grants, the audit trigger on every table):
--       * payroll_runs (no amount): hr.payroll.view, .prepare or .post, and the run's branch (null = all branches: any member with the right);
--       * payroll_lines, payroll_payments, payroll_payment_lines: hr.payroll.view AND the row's branch;
--       * payroll_adjustments: hr.payroll.view and its line (read through the line's policy).
--  B. A run: (month, branch_id? (null = all branches), kind 'regular'|'correction', corrects_run_id?, status 'draft'|'approved'|'paid'|
--     'cancelled', exchange_rate (the USD rate used: today's at draft, the approval-day rate once approved; null without a USD salary),
--     entry_id). Number PAYROLL-<branch>-<n> (private.next_number; the run's branch, else the first branch by code).
--     payroll_run_create(p_company_id, p_month, p_branch_id): p_month is any day of the month (its month is kept); a month after this one
--     = month/future. A regular run of the month that is not cancelled and covers the same employees (the same branch, an all-branches run,
--     or a branch run under a new all-branches run) = DUPLICATE {field:'month', run_id} (serialized by the lock 'payroll:<company>:<month>'
--     and a partial unique index). An employee already in another live regular run of the month is never taken twice.
--  C. Who is in a regular run: every employee active on a day of the month (hired_on <= month end and (ended_on null or >= month start)), on
--     the branch of his LAST day of service in the month. The branch history is the audit log of employees (Task 7 keeps no history table;
--     ruling): the branch at the end of day D is the old branch of the first later update that changed branch_id, else the current one.
--  D. The line (private.payroll_run_compute; amounts rounded to the cent, SDG):
--       salary = the employee_salary row effective on the last day of service (none = 0, warning no_salary); a USD salary x the rate (q4);
--       basic = the whole salary for a whole month, else min(salary, salary x days served / absence_divisor) (owner 25 Nov: 300,000 from day
--               16 of a 30-day month = 150,000);
--       absence = salary / divisor x (absent days + unpaid-leave days) in the days served, at most the basic;
--       late = per hr_settings.late_rule {grace_minutes, unit}: minutes beyond the grace on each day x salary / divisor / 8 / 60 ('minute'),
--              or whole started hours x salary / divisor / 8 ('hour'); at most what the absence leaves of the basic;
--       overtime = hours x overtime_rate x salary / divisor / 8;
--       components (employee_components effective on the last day of service, the component active): percent_of_basic = rate% of the
--              (prorated) basic; fixed = the rate x min(1, days served / divisor) for a part month (ruling); allowances, deductions
--              (the employee's share) and employer contributions (not in the net), with their accounts, kept in payroll_lines.components;
--       adjustments = the manual rows (bonus, end_of_service (q5), other: +amount; penalty: -amount);
--       advances = the scheduled installments of his active advances whose month is this month or earlier (all of them when he ends in the
--              month), capped by the net before advances (never below 0);
--       net = basic - absence - late + overtime + allowances - deductions + adjustments - advances.
--     hr_settings is read (never hard-coded; carry 8). A correction line holds its adjustments only (net = adjustments).
--  E. payroll_run_recalculate: a draft only (DOCUMENT_NOT_DRAFT); the lines are recomputed in place (same ids), the manual adjustments are kept;
--     a line whose employee left the run is removed with its adjustments (warning adjustments_dropped). payroll_line_adjust(p_company_id,
--     p_line_id, {kind, amount, reason, id?, remove?}): kind bonus | penalty | end_of_service | other, reason required (<= 400), amount > 0 on a
--     regular run, <> 0 on a correction run (signed); id edits (or with remove:true deletes) an adjustment of that line; the run is recomputed.
--  F. payroll_run_approve (fix round 1, I2: the recomputation may move amounts in place - rate, attendance, advances - but an added or
--     removed employee or a dropped adjustment refuses VALIDATION_FAILED {field:'run_id', code:'changed', added, removed,
--     adjustments_dropped}: recalculate first): the employees of the month FOR NO KEY UPDATE (by id), then the run FOR UPDATE (not a draft = DOCUMENT_NOT_DRAFT
--     {status}), then their active advances and installments FOR UPDATE; the run is recomputed at the approval instant (attendance, advances
--     and the USD rate as they stand now); a negative net on a regular run = net/negative {employee_id}. The installments become 'deducted'
--     (payroll_line_id = the line) in month order; one only partly covered is cut: the deducted part keeps the row, the rest becomes a new
--     scheduled installment after the last one (pay_03); an advance with nothing scheduled left becomes 'settled'. The entry (source
--     'payroll_run', dated the month's last day): ONE line per (branch x account), signed sums turned into a side, no employee party except
--     the 1151 lines (one per employee, party = the employee):
--       Dr 5211 (mapping salaries_expense of the branch) basic - absence - late + overtime + adjustments (ruling: adjustments are wages);
--       Dr the allowance's expense account (5212); Dr the employer contribution's expense account (5213) / Cr its liability account (2125);
--       Cr the deduction's liability account (2125, 2133); Cr 1151 (employee_advances) the installments; Cr 2121 (salaries_payable) the net.
--     Each employee sits in one branch, so each branch nets to zero (no 1155 line). A run whose every amount is 0 posts no entry.
--  G. payroll_run_pay(p_company_id, p_run_id, p_cash_account_id, p_employee_ids): an approved run (draft / cancelled = run_id/not_approved;
--     a paid run = employee_id/already_paid); the box SDG (q4), active; p_employee_ids null = every line still owed, else those employees
--     (not in the run = employee_id/not_found; nothing left = employee_id/already_paid - the signature carries no request_id, so a repeat is
--     refused by paid_amount <= net). Fix round 1 (I3, ruling): a regular line's pay absorbs the approved, not yet absorbed negative deltas of
--     the corrections of this run for the same employee (a payment line with a negative amount on the correction line, whose paid_amount
--     goes down to its net); the cash falls by as much, never below 0 per employee; with nothing left in cash the pay record has no voucher
--     (amount 0). A delta whose regular line was already paid stays open on 2121 (recovery pending an owner decision). ONE payment voucher per call (number PAY-<box branch>-<n>, no party, counter account 2121), posted by
--     private.voucher_post_core: Dr 2121 per line branch / Cr the box; a box of another branch gets the 1155 lines from the engine. The run
--     becomes 'paid' when every line with a positive net is paid. Cancelling the voucher (voucher_cancel) gives the amounts back (P).
--  H. payroll_run_cancel(p_company_id, p_run_id, p_reason): a draft only; an approved run is corrected (I).
--  I. Correction run (controller ruling, carry 1): payroll_run_correct(p_company_id, p_run_id, p_reason): an approved or paid REGULAR run
--     (else run_id/not_approved | not_regular); one open (draft) correction per run (else DUPLICATE {run_id}); a draft run kind 'correction'
--     with corrects_run_id, the same month and branch, one zero line per line of the corrected run (same employee, same branch). Changes are
--     payroll_line_adjust rows (signed); approve posts only these deltas (Dr/Cr 5211 against 2121, F's rules); a line whose net is negative
--     (an overpayment) is a debit on 2121, absorbed by the pay of the regular line (G, fix round 1 I3); payroll_run_pay pays the positive lines.
--  J. Attendance lock (carry 2): attendance_record's day/payroll_approved is now a STATIC check: the day's month is in an approved or paid run
--     (regular or correction) that holds the employee. A draft or cancelled run does not lock.
--  K. Postpone (carry 3; fix round 1): the installment's own status decides - a deducted one is refused (not_scheduled, Task 7); one still
--     scheduled in a month an approved run covers was NOT deducted by it (its net was 0) and may be postponed, so the month check of
--     7614e90 is dropped and advance_installment_postpone is not redefined. An approve and a postpone queue on the employee row (M).
--  L. Audit privacy (carry 4): audit_log_list shows the rows of payroll_runs, payroll_lines, payroll_adjustments, payroll_payments,
--     payroll_payment_lines and pay_components (their rates) only to a caller holding hr.payroll.view.
--  M. Lock order (carry 7; fix round 1 I1): ONE global order: employees (FOR NO KEY UPDATE, by id) -> the run / the advances -> installments
--     -> the branch's journal sequence row (private.next_number, held to commit). approve: employees -> run -> advances -> installments ->
--     sequence (a correction run also locks the corrected run's regular lines of its employees before the recomputation and the sequence -
--     fix round 2, N1); attendance_record takes the employees FOR SHARE first and advance_installment_postpone the employee FOR NO KEY UPDATE first,
--     so they queue behind an approve and then see its result. pay: the run -> its lines -> (the new voucher) -> sequence. voucher_cancel: the
--     voucher -> (an advance voucher: its employee -> its advance; a pay voucher: its pay record -> its run -> its payroll lines (fix round 2,
--     N2)) -> sequence (reverse_journal); advance_cancel: employee -> advance -> its correction line -> sequence;
--     before fix round 1 the cancel took the sequence row before its triggers locked the advance / the run and deadlocked (29e, 29f).
--     Nothing locks an existing voucher after one of these rows. scripts/db-concurrency.sh section 29.
--  N. private.payroll_run_compute (ruling, not named by the brief): create, recalculate, adjust and approve compute the same lines (approve
--     recomputes at the approval instant for q4's rate and the latest attendance); one body instead of four copies.
--  O. Privacy of the entries (Review Focus 4, PRD 06 §7): the payroll entry and the pay voucher's entry carry branch totals; memos carry no
--     name. A branch with ONE employee shows that employee's pay as its branch total to whoever reads that branch's ledger (inherent).
--  Q. Overpayment -> advance (fix round 1, I3b, owner decision). Moment: the approve of the correction run (ruling). For each negative
--     delta, the part above what the pay of the employee's regular line can still absorb (its unpaid rest; 0 once paid) converts at once
--     into an employee advance: no voucher, no box; number ADVANCE-<branch>-<n>; one installment the month after the run's month (recovered
--     by the next payroll through the normal installment rules); its own entry (source 'payroll_advance', dated the month's end) Dr 1151
--     (party = the employee) / Cr 2121 on the line's branch; the correction line counts it as absorbed (paid_amount towards its net), so
--     2121 = net - paid and 1151 = scheduled installments stay exact. The rest is absorbed by the regular pay (G). Cancel:
--     advance_cancel(p_company_id, p_advance_id, p_reason) (new, the smallest route - an advance without a voucher has no voucher_cancel):
--     hr.advances.manage at its branch, refused once an installment was deducted (IN_USE has_deductions) or for an advance with a voucher
--     (advance_id/has_voucher: voucher_cancel); it reverses the entry (the delta is open on 2121 again, to be settled manually) and gives the
--     absorption back to the correction line.
--  P. private.payroll_payment_voucher_cancel (trigger on vouchers, ruling like Task 7 K): every cancel path updates the voucher row, so the
--     paid amounts of a cancelled pay voucher are given back to the lines and a 'paid' run returns to 'approved'.
set local lock_timeout = '5s';

-- ================================================================ payroll_runs (B, I)
create table public.payroll_runs (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  number          text not null,
  month           date not null check (month = date_trunc('month', month)::date),
  branch_id       uuid,             -- null = all branches
  kind            text not null default 'regular' check (kind in ('regular', 'correction')),
  corrects_run_id uuid,
  status          text not null default 'draft' check (status in ('draft', 'approved', 'paid', 'cancelled')),
  exchange_rate   numeric(20, 8) check (exchange_rate > 0),
  entry_id        uuid,
  reason          text check (reason is null or (btrim(reason) <> '' and char_length(reason) <= 400)),
  approved_at     timestamptz,
  approved_by     uuid,
  cancel_reason   text check (cancel_reason is null or (btrim(cancel_reason) <> '' and char_length(cancel_reason) <= 400)),
  cancelled_at    timestamptz,
  cancelled_by    uuid,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  unique (company_id, id),
  unique (company_id, number),
  check ((kind = 'correction') = (corrects_run_id is not null)),
  check ((kind = 'correction') = (reason is not null)),
  check ((status = 'cancelled') = (cancelled_at is not null)),
  check ((status in ('approved', 'paid')) = (approved_at is not null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, corrects_run_id) references public.payroll_runs (company_id, id) on delete restrict,
  foreign key (company_id, entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index payroll_runs_regular_uq on public.payroll_runs (company_id, month, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid))
  where kind = 'regular' and status <> 'cancelled';
create unique index payroll_runs_open_correction_uq on public.payroll_runs (company_id, corrects_run_id) where kind = 'correction' and status = 'draft';
create index payroll_runs_corrects_idx on public.payroll_runs (company_id, corrects_run_id);
create index payroll_runs_month_idx on public.payroll_runs (company_id, month, status);
create index payroll_runs_branch_idx on public.payroll_runs (company_id, branch_id);
create index payroll_runs_entry_idx on public.payroll_runs (company_id, entry_id);

-- ================================================================ payroll_lines (D)
create table public.payroll_lines (
  id                     uuid primary key default gen_random_uuid(),
  company_id             uuid not null references public.companies (id) on delete restrict,
  run_id                 uuid not null,
  employee_id            uuid not null,
  branch_id              uuid not null,   -- the employee's branch on his last day of service in the month (C)
  salary_currency        text not null default 'SDG' check (salary_currency in ('SDG', 'USD')),
  salary_basic           numeric(20, 2) not null default 0 check (salary_basic >= 0),   -- the monthly basic in its currency
  days_served            int not null default 0 check (days_served between 0 and 31),
  absent_days            numeric(5, 1) not null default 0 check (absent_days >= 0),
  late_minutes           int not null default 0 check (late_minutes >= 0),
  overtime_hours         numeric(7, 2) not null default 0 check (overtime_hours >= 0),
  basic                  numeric(20, 2) not null default 0 check (basic >= 0),
  allowances             numeric(20, 2) not null default 0 check (allowances >= 0),
  deductions             numeric(20, 2) not null default 0 check (deductions >= 0),
  employer_contributions numeric(20, 2) not null default 0 check (employer_contributions >= 0),
  absence                numeric(20, 2) not null default 0 check (absence >= 0),
  late                   numeric(20, 2) not null default 0 check (late >= 0),
  overtime               numeric(20, 2) not null default 0 check (overtime >= 0),
  advances               numeric(20, 2) not null default 0 check (advances >= 0),
  adjustments            numeric(20, 2) not null default 0,
  net                    numeric(20, 2) not null default 0,
  paid_amount            numeric(20, 2) not null default 0,
  components             jsonb not null default '[]'::jsonb check (jsonb_typeof(components) = 'array'),
  created_at             timestamptz not null default now(),
  created_by             uuid,
  updated_at             timestamptz not null default now(),
  updated_by             uuid,
  unique (company_id, id),
  unique (company_id, run_id, employee_id),
  check (paid_amount between least(net, 0) and greatest(net, 0)),   -- fix round 1 (I3): a negative correction line is absorbed down to its net
  check (net = basic - absence - late + overtime + allowances - deductions + adjustments - advances),
  foreign key (company_id, run_id) references public.payroll_runs (company_id, id) on delete restrict,
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index payroll_lines_employee_idx on public.payroll_lines (company_id, employee_id);
create index payroll_lines_branch_idx on public.payroll_lines (company_id, branch_id);

-- ================================================================ payroll_adjustments (E, I)
create table public.payroll_adjustments (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  line_id    uuid not null,
  kind       text not null check (kind in ('bonus', 'penalty', 'end_of_service', 'other')),
  amount     numeric(20, 2) not null check (amount <> 0 and abs(amount) < 1000000000000),
  reason     text not null check (btrim(reason) <> '' and char_length(reason) <= 400),
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (company_id, id),
  foreign key (company_id, line_id) references public.payroll_lines (company_id, id) on delete restrict
);
create index payroll_adjustments_line_idx on public.payroll_adjustments (company_id, line_id);

-- ================================================================ payroll_payments, payroll_payment_lines (G, P)
create table public.payroll_payments (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  run_id          uuid not null,
  voucher_id      uuid,             -- fix round 1 (I3): null when the absorbed corrections leave no cash to pay (amount 0)
  branch_id       uuid not null,   -- the box's branch
  cash_account_id uuid not null,
  amount          numeric(20, 2) not null check (amount >= 0),
  status          text not null default 'posted' check (status in ('posted', 'cancelled')),
  cancelled_at    timestamptz,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  unique (company_id, id),
  unique (company_id, voucher_id),
  check ((status = 'cancelled') = (cancelled_at is not null)),
  check ((voucher_id is null) = (amount = 0)),
  foreign key (company_id, run_id) references public.payroll_runs (company_id, id) on delete restrict,
  foreign key (company_id, voucher_id) references public.vouchers (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, cash_account_id) references public.cash_accounts (company_id, id) on delete restrict
);
create index payroll_payments_run_idx on public.payroll_payments (company_id, run_id);
create index payroll_payments_branch_idx on public.payroll_payments (company_id, branch_id);
create index payroll_payments_box_idx on public.payroll_payments (company_id, cash_account_id);

create table public.payroll_payment_lines (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  payment_id uuid not null,
  line_id    uuid not null,
  branch_id  uuid not null,   -- the line's branch (the side of 2121 the voucher debits)
  amount     numeric(20, 2) not null check (amount <> 0),   -- fix round 1 (I3): negative = a correction delta absorbed
  created_at timestamptz not null default now(),
  created_by uuid,
  unique (company_id, id),
  unique (company_id, payment_id, line_id),
  foreign key (company_id, payment_id) references public.payroll_payments (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.payroll_lines (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index payroll_payment_lines_line_idx on public.payroll_payment_lines (company_id, line_id);
create index payroll_payment_lines_branch_idx on public.payroll_payment_lines (company_id, branch_id);

-- ================================================================ employee_advances: an advance converted from an overpayment (Q, fix round 1 I3b)
-- Owner decision (fix round 1): a negative correction delta left over once the employee's regular line is paid becomes an employee advance
-- recovered by installments; it has no voucher (no box): its own entry Dr 1151 (the employee) / Cr 2121, and the correction line it came from.
alter table public.employee_advances alter column voucher_id drop not null;
alter table public.employee_advances add column payroll_line_id uuid;   -- the correction line whose delta it converts
alter table public.employee_advances add column entry_id uuid;          -- its entry Dr 1151 / Cr 2121 (voucher-less advances only)
alter table public.employee_advances add constraint employee_advances_source_check check ((voucher_id is null) = (payroll_line_id is not null));
alter table public.employee_advances add constraint employee_advances_entry_check check ((payroll_line_id is null) = (entry_id is null));
alter table public.employee_advances add constraint employee_advances_payroll_line_fkey
  foreign key (company_id, payroll_line_id) references public.payroll_lines (company_id, id) on delete restrict;
alter table public.employee_advances add constraint employee_advances_entry_fkey
  foreign key (company_id, entry_id) references public.journal_entries (company_id, id) on delete restrict;
create unique index employee_advances_payroll_line_uq on public.employee_advances (company_id, payroll_line_id);   -- nulls are distinct
create index employee_advances_entry_idx on public.employee_advances (company_id, entry_id);

-- ================================================================ RLS, grants, audit (A)
do $$
declare
  t text;
begin
  foreach t in array array['payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function private.audit_trigger()', t);
  end loop;
end $$;

create policy payroll_runs_select on public.payroll_runs for select to authenticated
  using (((select private.has_permission(company_id, 'hr.payroll.view')) or (select private.has_permission(company_id, 'hr.payroll.prepare'))
          or (select private.has_permission(company_id, 'hr.payroll.post')))
         and (branch_id is null or (select private.can_access_branch(company_id, branch_id))));
create policy payroll_lines_select on public.payroll_lines for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view')) and (select private.can_access_branch(company_id, branch_id)));
create policy payroll_adjustments_select on public.payroll_adjustments for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view'))
         and exists (select 1 from public.payroll_lines l where l.company_id = payroll_adjustments.company_id and l.id = payroll_adjustments.line_id));
create policy payroll_payments_select on public.payroll_payments for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view')) and (select private.can_access_branch(company_id, branch_id)));
create policy payroll_payment_lines_select on public.payroll_payment_lines for select to authenticated
  using ((select private.has_permission(company_id, 'hr.payroll.view')) and (select private.can_access_branch(company_id, branch_id)));

-- ================================================================ private.payroll_run_compute (D, E, N)
-- (Re)computes the lines of a DRAFT run in place and returns the run as the RPCs answer it. The caller has authorized, locked the run
-- FOR UPDATE and checked that it is a draft. p_rate_at: the instant whose USD rate converts a USD salary (q4).
create or replace function private.payroll_run_compute(p_company uuid, p_run uuid, p_rate_at timestamptz)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_tz text;
  v_ms date;
  v_me date;
  v_div int := 30;
  v_otr numeric := 1.5;
  v_rule jsonb := '{}'::jsonb;
  v_grace int := 0;
  v_unit text := 'minute';
  r_e record;
  r_c record;
  v_from date;
  v_to date;
  v_days int;
  v_branch uuid;
  v_scur text;
  v_sbasic numeric;
  v_rate numeric;
  v_basic numeric;
  v_daily numeric;
  v_full boolean;
  v_factor numeric;
  v_earned numeric;
  v_abs_days numeric;
  v_late_min int;
  v_late_hours int;
  v_ot_h numeric;
  v_absence numeric;
  v_late numeric;
  v_ot numeric;
  v_allow numeric;
  v_ded numeric;
  v_empc numeric;
  v_amt numeric;
  v_comps jsonb;
  v_line uuid;
  v_adj numeric;
  v_net0 numeric;
  v_due numeric;
  v_adv numeric;
  v_keep uuid[] := '{}';
  v_warn jsonb := '[]'::jsonb;
  v_n int;
  v_uid uuid := auth.uid();
begin
  select * into v_run from public.payroll_runs r where r.company_id = p_company and r.id = p_run;
  v_ms := v_run.month;
  v_me := (v_ms + interval '1 month' - interval '1 day')::date;

  if v_run.kind = 'correction' then
    -- I: a correction line carries its adjustments only
    update public.payroll_lines l
       set adjustments = x.adj, net = x.adj, updated_at = now(), updated_by = v_uid
      from (select l2.id, coalesce((select sum(case when a.kind = 'penalty' then - a.amount else a.amount end) from public.payroll_adjustments a
                                      where a.company_id = p_company and a.line_id = l2.id), 0) as adj
              from public.payroll_lines l2 where l2.company_id = p_company and l2.run_id = p_run) x
     where l.company_id = p_company and l.id = x.id and (l.adjustments <> x.adj or l.net <> x.adj);
  else
    select c2.timezone into v_tz from public.companies c2 where c2.id = p_company;
    -- E (carry 8): the settings are read, never hard-coded (the defaults only stand in for a missing row)
    select s.absence_divisor, s.overtime_rate, s.late_rule into v_div, v_otr, v_rule from public.hr_settings s where s.company_id = p_company;
    v_div := coalesce(v_div, 30);
    v_otr := coalesce(v_otr, 1.5);
    v_rule := coalesce(v_rule, '{}'::jsonb);
    if jsonb_typeof(v_rule -> 'grace_minutes') = 'number' then
      v_grace := greatest(trunc((v_rule ->> 'grace_minutes')::numeric), 0)::int;
    end if;
    if v_rule ->> 'unit' = 'hour' then
      v_unit := 'hour';
    end if;

    for r_e in select x.id, x.code, x.branch_id, x.hired_on, x.ended_on from public.employees x
              where x.company_id = p_company and x.hired_on <= v_me and (x.ended_on is null or x.ended_on >= v_ms)
              order by x.id loop
      v_from := greatest(r_e.hired_on, v_ms);
      v_to := least(coalesce(r_e.ended_on, v_me), v_me);
      -- C: the branch at the end of his last day of service (the audit log of employees holds the moves)
      v_branch := coalesce((select (l.old_data ->> 'branch_id')::uuid from audit.log l
                             where l.company_id = p_company and l.table_name = 'employees' and l.record_id = r_e.id and l.action = 'update'
                               and l.occurred_at >= ((v_to + 1)::timestamp at time zone v_tz)
                               and (l.old_data ->> 'branch_id') is distinct from (l.new_data ->> 'branch_id')
                             order by l.occurred_at, l.id limit 1), r_e.branch_id);
      if v_run.branch_id is not null and v_branch <> v_run.branch_id then
        continue;
      end if;
      -- B: never twice in the month's live regular runs
      if exists (select 1 from public.payroll_lines pl join public.payroll_runs r on r.company_id = pl.company_id and r.id = pl.run_id
                  where pl.company_id = p_company and pl.employee_id = r_e.id and r.month = v_ms and r.kind = 'regular'
                    and r.status <> 'cancelled' and r.id <> p_run) then
        continue;
      end if;

      -- the salary effective on his last day of service; a USD salary at the rate of p_rate_at (q4)
      v_scur := 'SDG'; v_sbasic := null;
      select s.currency, s.basic into v_scur, v_sbasic from public.employee_salary s
       where s.company_id = p_company and s.employee_id = r_e.id and s.effective_from <= v_to
       order by s.effective_from desc limit 1;
      if v_sbasic is null then
        v_scur := 'SDG'; v_sbasic := 0;
        v_warn := v_warn || jsonb_build_object('code', 'no_salary', 'employee_id', r_e.id, 'employee_code', r_e.code);
      end if;
      if v_scur = 'USD' then
        if v_rate is null then
          v_rate := private.current_rate(p_company, 'USD', p_rate_at);
        end if;
        v_basic := round(v_sbasic * v_rate, 2);
      else
        v_basic := v_sbasic;
      end if;

      v_days := v_to - v_from + 1;
      v_full := v_from = v_ms and v_to = v_me;
      v_daily := v_basic / v_div;
      v_earned := case when v_full then v_basic else least(v_basic, round(v_basic * v_days / v_div, 2)) end;
      v_factor := case when v_full then 1 else least(1, v_days::numeric / v_div) end;

      -- attendance exceptions in the days served (q6)
      select coalesce(count(*) filter (where a.status = 'absent' or (a.status = 'leave' and not t.paid)), 0),
             coalesce(sum(greatest(a.late_minutes - v_grace, 0)) filter (where a.status = 'present'), 0),
             coalesce(sum(ceil(greatest(a.late_minutes - v_grace, 0) / 60.0)) filter (where a.status = 'present'), 0),
             coalesce(sum(a.overtime_hours), 0)
        into v_abs_days, v_late_min, v_late_hours, v_ot_h
        from public.attendance_days a
        left join public.leave_types t on t.company_id = a.company_id and t.id = a.leave_type_id
       where a.company_id = p_company and a.employee_id = r_e.id and a.day between v_from and v_to;
      v_absence := least(round(v_daily * v_abs_days, 2), v_earned);
      v_late := case when v_unit = 'hour' then round(v_daily / 8 * v_late_hours, 2) else round(v_daily / 8 / 60 * v_late_min, 2) end;
      v_late := least(v_late, v_earned - v_absence);
      v_ot := round(v_ot_h * v_otr * v_daily / 8, 2);

      -- the components effective on his last day of service
      v_allow := 0; v_ded := 0; v_empc := 0; v_comps := '[]'::jsonb;
      for r_c in select p.id, p.code, p.name_ar, p.kind, p.calc, coalesce(ec.rate, p.rate) as rate, p.expense_account_id, p.liability_account_id
                 from public.employee_components ec
                 join public.pay_components p on p.company_id = ec.company_id and p.id = ec.component_id
                where ec.company_id = p_company and ec.employee_id = r_e.id and ec.effective_from <= v_to
                  and (ec.effective_to is null or ec.effective_to >= v_to) and p.is_active
                order by p.code collate "C" loop
        v_amt := case when r_c.calc = 'fixed' then round(r_c.rate * v_factor, 2) else round(v_earned * r_c.rate / 100, 2) end;
        continue when v_amt <= 0;
        if r_c.kind = 'allowance' then
          v_allow := v_allow + v_amt;
        elsif r_c.kind = 'deduction' then
          v_ded := v_ded + v_amt;
        else
          v_empc := v_empc + v_amt;
        end if;
        v_comps := v_comps || jsonb_build_object('component_id', r_c.id, 'code', r_c.code, 'name_ar', r_c.name_ar, 'kind', r_c.kind, 'amount', v_amt,
                                                 'expense_account_id', r_c.expense_account_id, 'liability_account_id', r_c.liability_account_id);
      end loop;

      select l.id into v_line from public.payroll_lines l where l.company_id = p_company and l.run_id = p_run and l.employee_id = r_e.id;
      v_adj := 0;
      if v_line is not null then
        select coalesce(sum(case when a.kind = 'penalty' then - a.amount else a.amount end), 0) into v_adj
          from public.payroll_adjustments a where a.company_id = p_company and a.line_id = v_line;
      end if;
      v_net0 := v_earned - v_absence - v_late + v_ot + v_allow - v_ded + v_adj;
      -- the installments due: this month or earlier (all of them when he ends in this month), capped by the net
      select coalesce(sum(i.amount), 0) into v_due
        from public.advance_installments i
        join public.employee_advances a on a.company_id = i.company_id and a.id = i.advance_id
       where i.company_id = p_company and a.employee_id = r_e.id and a.status = 'active' and i.status = 'scheduled'
         and (i.month <= v_ms or (r_e.ended_on is not null and r_e.ended_on <= v_me));
      v_adv := least(v_due, greatest(v_net0, 0));
      if v_net0 < 0 then
        v_warn := v_warn || jsonb_build_object('code', 'negative_net', 'employee_id', r_e.id, 'employee_code', r_e.code);
      end if;

      insert into public.payroll_lines (company_id, run_id, employee_id, branch_id, salary_currency, salary_basic, days_served, absent_days,
                                        late_minutes, overtime_hours, basic, allowances, deductions, employer_contributions, absence, late,
                                        overtime, advances, adjustments, net, components, created_by, updated_by)
      values (p_company, p_run, r_e.id, v_branch, v_scur, v_sbasic, v_days, v_abs_days, v_late_min, v_ot_h, v_earned, v_allow, v_ded, v_empc,
              v_absence, v_late, v_ot, v_adv, v_adj, v_net0 - v_adv, v_comps, v_uid, v_uid)
      on conflict (company_id, run_id, employee_id) do update
        set branch_id = excluded.branch_id, salary_currency = excluded.salary_currency, salary_basic = excluded.salary_basic,
            days_served = excluded.days_served, absent_days = excluded.absent_days, late_minutes = excluded.late_minutes,
            overtime_hours = excluded.overtime_hours, basic = excluded.basic, allowances = excluded.allowances, deductions = excluded.deductions,
            employer_contributions = excluded.employer_contributions, absence = excluded.absence, late = excluded.late,
            overtime = excluded.overtime, advances = excluded.advances, adjustments = excluded.adjustments, net = excluded.net,
            components = excluded.components, updated_at = now(), updated_by = v_uid
      returning id into v_line;
      v_keep := v_keep || v_line;
    end loop;

    -- E: an employee who left the run (his branch or dates changed): his line goes, with its adjustments
    select count(*)::int into v_n from public.payroll_adjustments a
      join public.payroll_lines l on l.company_id = a.company_id and l.id = a.line_id
     where l.company_id = p_company and l.run_id = p_run and l.id <> all (v_keep);
    if v_n > 0 then
      v_warn := v_warn || jsonb_build_object('code', 'adjustments_dropped', 'count', v_n);
      delete from public.payroll_adjustments a using public.payroll_lines l
       where l.company_id = a.company_id and l.id = a.line_id and l.company_id = p_company and l.run_id = p_run and l.id <> all (v_keep);
    end if;
    delete from public.payroll_lines l where l.company_id = p_company and l.run_id = p_run and l.id <> all (v_keep);
    update public.payroll_runs r set exchange_rate = v_rate, updated_at = now(), updated_by = v_uid
     where r.company_id = p_company and r.id = p_run and r.exchange_rate is distinct from v_rate;
  end if;

  return (
    select jsonb_build_object(
      'id', r.id, 'number', r.number, 'month', r.month, 'branch_id', r.branch_id, 'kind', r.kind, 'corrects_run_id', r.corrects_run_id,
      'status', r.status, 'exchange_rate', r.exchange_rate, 'entry_id', r.entry_id,
      'lines', coalesce((select jsonb_agg(jsonb_build_object(
                 'id', l.id, 'employee_id', l.employee_id, 'employee_code', x.code, 'full_name', x.full_name, 'branch_id', l.branch_id,
                 'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                 'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                 'basic', l.basic, 'allowances', l.allowances, 'deductions', l.deductions, 'employer_contributions', l.employer_contributions,
                 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'advances', l.advances, 'adjustments', l.adjustments,
                 'net', l.net, 'paid_amount', l.paid_amount, 'components', l.components,
                 'adjustment_rows', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'amount', a.amount, 'reason', a.reason)
                                                               order by a.created_at, a.id)
                                                from public.payroll_adjustments a where a.company_id = l.company_id and a.line_id = l.id), '[]'::jsonb))
                 order by x.code collate "C")
                 from public.payroll_lines l join public.employees x on x.company_id = l.company_id and x.id = l.employee_id
                where l.company_id = r.company_id and l.run_id = r.id), '[]'::jsonb),
      'totals', (select jsonb_build_object('employees', count(*), 'basic', coalesce(sum(l.basic), 0), 'allowances', coalesce(sum(l.allowances), 0),
                                           'deductions', coalesce(sum(l.deductions), 0), 'employer_contributions', coalesce(sum(l.employer_contributions), 0),
                                           'absence', coalesce(sum(l.absence), 0), 'late', coalesce(sum(l.late), 0), 'overtime', coalesce(sum(l.overtime), 0),
                                           'advances', coalesce(sum(l.advances), 0), 'adjustments', coalesce(sum(l.adjustments), 0),
                                           'net', coalesce(sum(l.net), 0), 'paid', coalesce(sum(l.paid_amount), 0))
                   from public.payroll_lines l where l.company_id = r.company_id and l.run_id = r.id),
      'warnings', v_warn)
    from public.payroll_runs r where r.company_id = p_company and r.id = p_run);
end $$;
revoke execute on function private.payroll_run_compute(uuid, uuid, timestamptz) from public, anon, authenticated;

-- ================================================================ payroll_run_create (A, B)
create or replace function public.payroll_run_create(p_company_id uuid, p_month date, p_branch_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_today date;
  v_month date;
  v_dup uuid;
  v_nb uuid;
  v_id uuid := gen_random_uuid();
  v_res jsonb;
  r_b record;
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  if p_branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.prepare', p_branch_id);
  end if;
  if p_month is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'month', 'code', 'required')))::text;
  end if;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_month := date_trunc('month', p_month)::date;
  if v_month > date_trunc('month', v_today)::date then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'month', 'code', 'future')))::text;
  end if;

  -- B: one live regular run per month and set of employees
  perform pg_advisory_xact_lock(hashtextextended('payroll:' || p_company_id::text || ':' || v_month::text, 0));
  select r.id into v_dup from public.payroll_runs r
   where r.company_id = p_company_id and r.month = v_month and r.kind = 'regular' and r.status <> 'cancelled'
     and (p_branch_id is null or r.branch_id is null or r.branch_id = p_branch_id)
   order by r.created_at, r.id limit 1;
  if v_dup is not null then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'month', 'run_id', v_dup)::text;
  end if;

  select coalesce(p_branch_id, (select x.id from public.branches x where x.company_id = p_company_id order by x.code collate "C" limit 1)) into v_nb;
  insert into public.payroll_runs (id, company_id, number, month, branch_id, kind, status, created_by, updated_by)
  values (v_id, p_company_id, private.next_number(p_company_id, v_nb, 'payroll'), v_month, p_branch_id, 'regular', 'draft', auth.uid(), auth.uid());
  v_res := private.payroll_run_compute(p_company_id, v_id, clock_timestamp());
  -- A: the caller covers the branch of every line he creates
  for r_b in select distinct l.branch_id from public.payroll_lines l where l.company_id = p_company_id and l.run_id = v_id order by 1 loop
    perform private.authorize(p_company_id, 'hr.payroll.prepare', r_b.branch_id);
  end loop;
  perform private.audit_event(p_company_id, 'payroll_run_create', 'payroll_runs', v_id, v_res ->> 'number',
    jsonb_build_object('month', v_month, 'branch_id', p_branch_id, 'employees', v_res -> 'totals' -> 'employees'));
  return v_res;
end $$;
revoke execute on function public.payroll_run_create(uuid, date, uuid) from public, anon;
grant execute on function public.payroll_run_create(uuid, date, uuid) to authenticated;

-- ================================================================ payroll_run_recalculate (A, E)
create or replace function public.payroll_run_recalculate(p_company_id uuid, p_run_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_res jsonb;
  r_b record;
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_run.branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.prepare', v_run.branch_id);
  end if;
  if v_run.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_run.status)::text;
  end if;
  v_res := private.payroll_run_compute(p_company_id, p_run_id, clock_timestamp());
  for r_b in select distinct l.branch_id from public.payroll_lines l where l.company_id = p_company_id and l.run_id = p_run_id order by 1 loop
    perform private.authorize(p_company_id, 'hr.payroll.prepare', r_b.branch_id);
  end loop;
  perform private.audit_event(p_company_id, 'payroll_run_recalculate', 'payroll_runs', p_run_id, v_run.number,
    jsonb_build_object('employees', v_res -> 'totals' -> 'employees'));
  return v_res;
end $$;
revoke execute on function public.payroll_run_recalculate(uuid, uuid) from public, anon;
grant execute on function public.payroll_run_recalculate(uuid, uuid) to authenticated;

-- ================================================================ payroll_line_adjust (A, E, I)
create or replace function public.payroll_line_adjust(p_company_id uuid, p_line_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_line public.payroll_lines%rowtype;
  v_run public.payroll_runs%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_remove boolean := false;
  v_kind text;
  v_amount numeric;
  v_reason text;
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  select l.* into v_line from public.payroll_lines l where l.company_id = p_company_id and l.id = p_line_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.payroll.prepare', v_line.branch_id);
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = v_line.run_id for update;
  if v_run.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_run.status)::text;
  end if;

  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('id', 'kind', 'amount', 'reason', 'remove') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'id') <> 'string' or (p_adjustment ->> 'id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    else
      select a.id into v_id from public.payroll_adjustments a
       where a.company_id = p_company_id and a.id = (p_adjustment ->> 'id')::uuid and a.line_id = v_line.id;
      if v_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'not_found');
      end if;
    end if;
  end if;
  if coalesce(jsonb_typeof(p_adjustment -> 'remove'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'remove') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'remove', 'code', 'invalid');
    else
      v_remove := (p_adjustment ->> 'remove')::boolean;
      if v_remove and coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'required');
      end if;
    end if;
  end if;
  if not v_remove then
    if jsonb_typeof(p_adjustment -> 'kind') = 'string' and (p_adjustment ->> 'kind') in ('bonus', 'penalty', 'end_of_service', 'other') then
      v_kind := p_adjustment ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind',
                                                 'code', case when coalesce(jsonb_typeof(p_adjustment -> 'kind'), 'null') = 'null' then 'required' else 'invalid' end);
    end if;
    -- I: positive on a regular run; signed (not 0) on a correction run
    if coalesce(jsonb_typeof(p_adjustment -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'amount') <> 'number'
          or (p_adjustment ->> 'amount')::numeric <> round((p_adjustment ->> 'amount')::numeric, 2)
          or abs((p_adjustment ->> 'amount')::numeric) >= 1000000000000
          or (p_adjustment ->> 'amount')::numeric = 0
          or (v_run.kind = 'regular' and (p_adjustment ->> 'amount')::numeric < 0) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_adjustment ->> 'amount')::numeric;
    end if;
    if jsonb_typeof(p_adjustment -> 'reason') = 'string' and btrim(p_adjustment ->> 'reason') <> '' and char_length(btrim(p_adjustment ->> 'reason')) <= 400 then
      v_reason := btrim(p_adjustment ->> 'reason');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reason',
                                                 'code', case when coalesce(jsonb_typeof(p_adjustment -> 'reason'), 'null') = 'null'
                                                                   or btrim(p_adjustment ->> 'reason') = '' then 'required' else 'invalid' end);
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_remove then
    delete from public.payroll_adjustments a where a.company_id = p_company_id and a.id = v_id;
  elsif v_id is not null then
    update public.payroll_adjustments a set kind = v_kind, amount = v_amount, reason = v_reason, updated_at = now(), updated_by = auth.uid()
     where a.company_id = p_company_id and a.id = v_id;
  else
    insert into public.payroll_adjustments (company_id, line_id, kind, amount, reason, created_by, updated_by)
    values (p_company_id, v_line.id, v_kind, v_amount, v_reason, auth.uid(), auth.uid())
    returning id into v_id;
  end if;
  v_res := private.payroll_run_compute(p_company_id, v_run.id, clock_timestamp());
  perform private.audit_event(p_company_id, 'payroll_line_adjust', 'payroll_adjustments', v_id, v_run.number,
    jsonb_build_object('run_id', v_run.id, 'line_id', v_line.id, 'employee_id', v_line.employee_id, 'kind', v_kind, 'amount', v_amount,
                       'reason', v_reason, 'removed', v_remove));
  return v_res || jsonb_build_object('adjustment_id', v_id, 'line_id', v_line.id, 'removed', v_remove);
end $$;
revoke execute on function public.payroll_line_adjust(uuid, uuid, jsonb) from public, anon;
grant execute on function public.payroll_line_adjust(uuid, uuid, jsonb) to authenticated;

-- ================================================================ payroll_run_approve (A, F)
create or replace function public.payroll_run_approve(p_company_id uuid, p_run_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_ms date;
  v_me date;
  v_res jsonb;
  v_bad jsonb;
  r_b record;
  r_l record;
  r_i record;
  v_left numeric;
  v_jl jsonb;
  v_hb uuid;
  v_entry uuid;
  v_before uuid[];   -- fix round 1 (I2)
  v_after uuid[];    -- fix round 1 (I2)
  v_nadj int;        -- fix round 1 (I2)
  v_conv numeric;    -- fix round 1 (I3b)
  v_adv uuid;        -- fix round 1 (I3b)
  v_aentry uuid;     -- fix round 1 (I3b)
  v_convs jsonb := '[]'::jsonb;   -- fix round 1 (I3b)
  v_uid uuid := auth.uid();
begin
  perform private.authorize(p_company_id, 'hr.payroll.post');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_run.branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.post', v_run.branch_id);
  end if;
  v_ms := v_run.month;
  v_me := (v_ms + interval '1 month' - interval '1 day')::date;

  -- M: the employees of the month first (attendance_record and the postpone queue behind them), then the run, then the advances
  perform 1 from public.employees x
   where x.company_id = p_company_id and x.hired_on <= v_me and (x.ended_on is null or x.ended_on >= v_ms)
   order by x.id for no key update of x;
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id for update;
  if v_run.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_run.status)::text;
  end if;
  perform 1 from public.employee_advances a
    join public.employees x on x.company_id = a.company_id and x.id = a.employee_id
   where a.company_id = p_company_id and a.status = 'active' and x.hired_on <= v_me and (x.ended_on is null or x.ended_on >= v_ms)
   order by a.id for update of a;
  perform 1 from public.advance_installments i
    join public.employee_advances a on a.company_id = i.company_id and a.id = i.advance_id
    join public.employees x on x.company_id = a.company_id and x.id = a.employee_id
   where i.company_id = p_company_id and a.status = 'active' and i.status = 'scheduled'
     and x.hired_on <= v_me and (x.ended_on is null or x.ended_on >= v_ms)
   order by i.id for update of i;
  -- fix round 2 (N1): a correction also locks the corrected run's regular lines of its employees NOW (Q reads their unpaid rest), before
  -- the recomputation writes the correction lines and before post_journal takes the journal sequence row: payroll_run_pay locks the same
  -- regular lines, then the correction lines, then the sequence row (the same relative order; locking them after post_journal deadlocked
  -- against a pay of the corrected run, concurrency 29g)
  if v_run.kind = 'correction' then
    perform 1 from public.payroll_lines rl
     where rl.company_id = p_company_id and rl.run_id = v_run.corrects_run_id
       and rl.employee_id in (select cl.employee_id from public.payroll_lines cl where cl.company_id = p_company_id and cl.run_id = p_run_id)
     order by rl.id for update of rl;
  end if;

  -- fix round 1 (I2): the line set and the adjustments the preparer saw, before the recomputation
  select coalesce(array_agg(pl.employee_id order by pl.employee_id), '{}'),
         (select count(*)::int from public.payroll_adjustments a join public.payroll_lines x on x.company_id = a.company_id and x.id = a.line_id
           where x.company_id = p_company_id and x.run_id = p_run_id)
    into v_before, v_nadj
    from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id;
  -- F: recomputed at the approval instant (q4: the approval-day rate; the latest attendance and advances)
  v_res := private.payroll_run_compute(p_company_id, p_run_id, clock_timestamp());
  -- fix round 1 (I2): amounts may move in place (rate, attendance, advances); an added or removed employee or a dropped adjustment may not:
  -- the preparer recalculates and looks again (the raise rolls the recomputation back)
  select coalesce(array_agg(pl.employee_id order by pl.employee_id), '{}') into v_after
    from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id;
  if v_after <> v_before or (select count(*)::int from public.payroll_adjustments a join public.payroll_lines x on x.company_id = a.company_id and x.id = a.line_id
                              where x.company_id = p_company_id and x.run_id = p_run_id) <> v_nadj then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'run_id', 'code', 'changed',
        'added', to_jsonb(array(select x from unnest(v_after) x except select y from unnest(v_before) y order by 1)),
        'removed', to_jsonb(array(select y from unnest(v_before) y except select x from unnest(v_after) x order by 1)),
        'adjustments_dropped', v_nadj - (select count(*)::int from public.payroll_adjustments a join public.payroll_lines x on x.company_id = a.company_id and x.id = a.line_id
                                          where x.company_id = p_company_id and x.run_id = p_run_id))))::text;
  end if;
  for r_b in select distinct pl.branch_id from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id order by 1 loop
    perform private.authorize(p_company_id, 'hr.payroll.post', r_b.branch_id);
  end loop;
  if v_run.kind = 'regular' then
    select jsonb_agg(jsonb_build_object('field', 'net', 'code', 'negative', 'employee_id', pl.employee_id, 'net', pl.net) order by pl.employee_id)
      into v_bad from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.net < 0;
    if v_bad is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_bad)::text;
    end if;
  end if;

  -- F: the installments become deducted, in month order; one only partly covered is cut, its rest scheduled after the last one
  for r_l in select pl.id, pl.employee_id, pl.advances, x.ended_on from public.payroll_lines pl
             join public.employees x on x.company_id = pl.company_id and x.id = pl.employee_id
            where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.advances > 0 order by pl.employee_id loop
    v_left := r_l.advances;
    for r_i in select ai.id, ai.advance_id, ai.amount from public.advance_installments ai
               join public.employee_advances a on a.company_id = ai.company_id and a.id = ai.advance_id
              where ai.company_id = p_company_id and a.employee_id = r_l.employee_id and a.status = 'active' and ai.status = 'scheduled'
                and (ai.month <= v_ms or (r_l.ended_on is not null and r_l.ended_on <= v_me))
              order by ai.month, a.advance_date, a.id, ai.seq loop
      exit when v_left <= 0;
      if r_i.amount > v_left then
        insert into public.advance_installments (company_id, advance_id, seq, month, amount, created_by, updated_by)
        select p_company_id, r_i.advance_id, max(x.seq) + 1, (max(x.month) + interval '1 month')::date, r_i.amount - v_left, v_uid, v_uid
          from public.advance_installments x where x.company_id = p_company_id and x.advance_id = r_i.advance_id;
        update public.advance_installments x set amount = v_left, status = 'deducted', payroll_line_id = r_l.id, updated_at = now(), updated_by = v_uid
         where x.company_id = p_company_id and x.id = r_i.id;
        v_left := 0;
      else
        update public.advance_installments x set status = 'deducted', payroll_line_id = r_l.id, updated_at = now(), updated_by = v_uid
         where x.company_id = p_company_id and x.id = r_i.id;
        v_left := v_left - r_i.amount;
      end if;
    end loop;
    if v_left <> 0 then
      raise exception 'payroll_run_approve: installments of employee % do not cover the line (% left)', r_l.employee_id, v_left;
    end if;
  end loop;
  update public.employee_advances a set status = 'settled', updated_at = now(), updated_by = v_uid
   where a.company_id = p_company_id and a.status = 'active'
     and a.employee_id in (select pl.employee_id from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.advances > 0)
     and not exists (select 1 from public.advance_installments x where x.company_id = a.company_id and x.advance_id = a.id and x.status = 'scheduled');

  -- F: one line per (branch x account), the employee only on 1151
  with x as (
    select pl.branch_id, 'salaries_expense' as k, null::uuid as acc, null::uuid as emp,
           pl.basic - pl.absence - pl.late + pl.overtime + pl.adjustments as dr
      from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id
    union all
    select pl.branch_id, null, (c ->> 'expense_account_id')::uuid, null, (c ->> 'amount')::numeric
      from public.payroll_lines pl cross join lateral jsonb_array_elements(pl.components) c
     where pl.company_id = p_company_id and pl.run_id = p_run_id and c ->> 'kind' in ('allowance', 'employer_contribution')
    union all
    select pl.branch_id, null, (c ->> 'liability_account_id')::uuid, null, - (c ->> 'amount')::numeric
      from public.payroll_lines pl cross join lateral jsonb_array_elements(pl.components) c
     where pl.company_id = p_company_id and pl.run_id = p_run_id and c ->> 'kind' in ('deduction', 'employer_contribution')
    union all
    select pl.branch_id, 'employee_advances', null, pl.employee_id, - pl.advances
      from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.advances > 0
    union all
    select pl.branch_id, 'salaries_payable', null, null, - pl.net
      from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id),
  s as (
    select x.branch_id, x.k, x.acc, x.emp, sum(x.dr) as amt from x group by 1, 2, 3, 4 having sum(x.dr) <> 0)
  select jsonb_agg(
           case when s.k is not null then jsonb_build_object('account_key', s.k) else jsonb_build_object('account_id', s.acc) end
           || jsonb_build_object('branch_id', s.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                                 case when s.amt > 0 then 'debit' else 'credit' end, abs(s.amt))
           || case when s.emp is not null then jsonb_build_object('party_type', 'employee', 'party_id', s.emp) else '{}'::jsonb end
           order by (s.amt < 0), br.code collate "C", s.k collate "C" nulls last, s.acc, s.emp)
    into v_jl
    from s join public.branches br on br.company_id = p_company_id and br.id = s.branch_id;

  if v_jl is not null then
    v_hb := coalesce(v_run.branch_id,
                     (select pl.branch_id from public.payroll_lines pl join public.branches br on br.company_id = pl.company_id and br.id = pl.branch_id
                       where pl.company_id = p_company_id and pl.run_id = p_run_id order by br.code collate "C" limit 1));
    v_entry := private.post_journal(p_company_id, v_hb, v_me, 'payroll_run', p_run_id,
                 left(case when v_run.kind = 'correction' then 'تصحيح مسير رواتب ' else 'مسير رواتب ' end || to_char(v_ms, 'YYYY-MM') || ' - ' || v_run.number, 500),
                 v_jl);
  end if;
  -- Q (fix round 1, I3b, owner decision): on a correction, the part of each negative delta that the pay of the employee's regular line can no
  -- longer absorb (its unpaid rest is smaller) becomes an employee advance at once: Dr 1151 (the employee) / Cr 2121 on the line's branch
  -- (no box), one installment the month after the run's month; the correction line counts it as absorbed (paid_amount towards its net).
  -- The corrected run's regular lines were locked above, before any journal sequence row (fix round 2, N1).
  if v_run.kind = 'correction' then
    for r_l in select cl.id, cl.employee_id, cl.branch_id, cl.paid_amount - cl.net as open, x.code, x.full_name,
                      coalesce((select greatest(rl.net - rl.paid_amount, 0) from public.payroll_lines rl
                                 where rl.company_id = cl.company_id and rl.run_id = v_run.corrects_run_id and rl.employee_id = cl.employee_id), 0) as due
                 from public.payroll_lines cl join public.employees x on x.company_id = cl.company_id and x.id = cl.employee_id
                where cl.company_id = p_company_id and cl.run_id = p_run_id and cl.net < 0 and cl.paid_amount > cl.net
                order by cl.employee_id loop
      v_conv := r_l.open - least(r_l.open, r_l.due);
      continue when v_conv <= 0;
      v_adv := gen_random_uuid();
      v_aentry := private.post_journal(p_company_id, r_l.branch_id, v_me, 'payroll_advance', v_adv,
                    left('تحويل زيادة صرف إلى سلفة - ' || v_run.number, 500),
                    jsonb_build_array(
                      jsonb_build_object('account_key', 'employee_advances', 'branch_id', r_l.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                                         'debit', v_conv, 'party_type', 'employee', 'party_id', r_l.employee_id),
                      jsonb_build_object('account_key', 'salaries_payable', 'branch_id', r_l.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                                         'credit', v_conv)));
      insert into public.employee_advances (id, company_id, employee_id, branch_id, voucher_id, number, advance_date, amount, installments,
                                            installment_amount, start_month, notes, request_id, request_hash, payroll_line_id, entry_id, created_by, updated_by)
      values (v_adv, p_company_id, r_l.employee_id, r_l.branch_id, null, private.next_number(p_company_id, r_l.branch_id, 'advance'),
              (select (now() at time zone c.timezone)::date from public.companies c where c.id = p_company_id), v_conv, 1, v_conv,
              (v_ms + interval '1 month')::date, left('تحويل زيادة صرف إلى سلفة: ' || v_run.number, 500), gen_random_uuid(),
              md5('payroll_line:' || r_l.id::text), r_l.id, v_aentry, v_uid, v_uid);
      insert into public.advance_installments (company_id, advance_id, seq, month, amount, created_by, updated_by)
      values (p_company_id, v_adv, 1, (v_ms + interval '1 month')::date, v_conv, v_uid, v_uid);
      update public.payroll_lines cl set paid_amount = cl.paid_amount - v_conv, updated_at = now(), updated_by = v_uid
       where cl.company_id = p_company_id and cl.id = r_l.id;
      v_convs := v_convs || jsonb_build_object('employee_id', r_l.employee_id, 'advance_id', v_adv, 'amount', v_conv);
      perform private.audit_event(p_company_id, 'payroll_advance_convert', 'employee_advances', v_adv, v_run.number,
        jsonb_build_object('employee_id', r_l.employee_id, 'amount', v_conv, 'payroll_line_id', r_l.id, 'entry_id', v_aentry));
    end loop;
  end if;
  update public.payroll_runs r set status = 'approved', entry_id = v_entry, approved_at = now(), approved_by = v_uid, updated_at = now(), updated_by = v_uid
   where r.company_id = p_company_id and r.id = p_run_id;
  perform private.audit_event(p_company_id, 'payroll_run_approve', 'payroll_runs', p_run_id, v_run.number,
    jsonb_build_object('entry_id', v_entry, 'employees', v_res -> 'totals' -> 'employees', 'net', v_res -> 'totals' -> 'net',
                       'exchange_rate', v_res -> 'exchange_rate'));
  return v_res || jsonb_build_object('status', 'approved', 'entry_id', v_entry, 'advances', v_convs);
end $$;
revoke execute on function public.payroll_run_approve(uuid, uuid) from public, anon;
grant execute on function public.payroll_run_approve(uuid, uuid) to authenticated;

-- ================================================================ payroll_run_pay (A, G)
create or replace function public.payroll_run_pay(p_company_id uuid, p_run_id uuid, p_cash_account_id uuid, p_employee_ids uuid[] default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_box public.cash_accounts%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_today date;
  v_ids uuid[];
  v_lines jsonb;
  v_amount numeric;
  v_n int;
  v_vid uuid := gen_random_uuid();
  v_pid uuid := gen_random_uuid();
  v_post jsonb;
  v_status text;
  r_b record;
  r_l record;          -- fix round 1 (I3)
  r_c record;          -- fix round 1 (I3)
  v_left numeric;      -- fix round 1 (I3)
  v_x numeric;         -- fix round 1 (I3)
  v_off jsonb := '[]'::jsonb;   -- fix round 1 (I3): [{line_id, branch_id, amount < 0}]
  v_offset numeric := 0;        -- fix round 1 (I3)
  v_uid uuid := auth.uid();
begin
  perform private.authorize(p_company_id, 'hr.payroll.post');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_run.branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.post', v_run.branch_id);
  end if;
  if v_run.status in ('draft', 'cancelled') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'run_id', 'code', 'not_approved', 'status', v_run.status)))::text;
  end if;
  -- the box: SDG (q4), active, at a branch the caller covers
  if p_cash_account_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  else
    select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = p_cash_account_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
    else
      perform private.authorize(p_company_id, 'hr.payroll.post', v_box.branch_id);
      if not v_box.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
      elsif v_box.currency <> 'SDG' then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
      end if;
    end if;
  end if;
  -- the lines to pay (G: paid_amount never passes net - a repeat finds nothing left)
  if p_employee_ids is null then
    select coalesce(array_agg(pl.employee_id order by pl.employee_id), '{}') into v_ids
      from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.net > pl.paid_amount;
    if cardinality(v_ids) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'already_paid');
    end if;
  else
    select coalesce(array_agg(distinct x), '{}') into v_ids from unnest(p_employee_ids) x where x is not null;
    if cardinality(v_ids) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'employee_ids', 'code', 'invalid');
    end if;
    select v_errors || coalesce(jsonb_agg(case when pl.id is null then jsonb_build_object('field', 'employee_id', 'code', 'not_found', 'employee_id', x)
                                               else jsonb_build_object('field', 'employee_id', 'code', 'already_paid', 'employee_id', x) end
                                          order by x), '[]'::jsonb)
      into v_errors
      from unnest(v_ids) x
      left join public.payroll_lines pl on pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = x
     where pl.id is null or pl.net <= pl.paid_amount;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  perform 1 from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = any (v_ids)
   order by pl.id for update of pl;
  for r_b in select distinct pl.branch_id from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id
                                                                     and pl.employee_id = any (v_ids) order by 1 loop
    perform private.authorize(p_company_id, 'hr.payroll.post', r_b.branch_id);
  end loop;
  select sum(pl.net - pl.paid_amount), count(*)::int into v_amount, v_n
    from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = any (v_ids);
  -- fix round 1 (I3, ruling): a regular line's pay absorbs the approved negative correction deltas of the same employee (corrections of this
  -- run, same month, same branch) that are not yet absorbed; the cash paid falls by as much (never below 0 per employee). The absorption is a
  -- payment line with a negative amount on the correction line (its paid_amount goes down to its net): it is never netted twice, and
  -- 2121 = net - paid holds per line. A delta whose regular line is already paid stays open (recovery: owner decision pending).
  if v_run.kind = 'regular' then
    perform 1 from public.payroll_lines cl join public.payroll_runs cr on cr.company_id = cl.company_id and cr.id = cl.run_id
     where cl.company_id = p_company_id and cr.corrects_run_id = p_run_id and cr.kind = 'correction' and cr.status in ('approved', 'paid')
       and cl.employee_id = any (v_ids) and cl.paid_amount > cl.net
     order by cl.id for update of cl;
    for r_l in select pl.employee_id, pl.net - pl.paid_amount as due from public.payroll_lines pl
                where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = any (v_ids) order by pl.employee_id loop
      v_left := r_l.due;
      for r_c in select cl.id, cl.branch_id, cl.paid_amount - cl.net as open from public.payroll_lines cl
                   join public.payroll_runs cr on cr.company_id = cl.company_id and cr.id = cl.run_id
                  where cl.company_id = p_company_id and cr.corrects_run_id = p_run_id and cr.kind = 'correction'
                    and cr.status in ('approved', 'paid') and cl.employee_id = r_l.employee_id and cl.paid_amount > cl.net
                  order by cl.id loop
        exit when v_left <= 0;
        v_x := least(v_left, r_c.open);
        v_off := v_off || jsonb_build_object('line_id', r_c.id, 'branch_id', r_c.branch_id, 'amount', - v_x);
        v_left := v_left - v_x;
        v_offset := v_offset + v_x;
      end loop;
    end loop;
    v_amount := v_amount - v_offset;
  end if;

  -- G: one payment voucher (no party; counter account 2121), its lines per payroll line, posted by the voucher engine (F);
  -- fix round 1 (I3): no voucher when the absorbed corrections leave nothing to pay
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  if v_amount = 0 then
    v_vid := null;
  else
  insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate,
                               amount, notes, created_by)
  values (v_vid, p_company_id, v_box.branch_id, 'payment', 'draft', v_today, v_box.id,
          private.mapped_account(p_company_id, v_box.branch_id, 'salaries_payable'), 'SDG', 1, v_amount,
          left('صرف رواتب ' || v_run.number || ' (' || v_n || ' موظف)', 500), v_uid);
  end if;
  insert into public.payroll_payments (id, company_id, run_id, voucher_id, branch_id, cash_account_id, amount, created_by, updated_by)
  values (v_pid, p_company_id, p_run_id, v_vid, v_box.branch_id, v_box.id, v_amount, v_uid, v_uid);
  insert into public.payroll_payment_lines (company_id, payment_id, line_id, branch_id, amount, created_by)
  select p_company_id, v_pid, pl.id, pl.branch_id, pl.net - pl.paid_amount, v_uid
    from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = any (v_ids);
  -- fix round 1 (I3): the absorbed correction deltas
  insert into public.payroll_payment_lines (company_id, payment_id, line_id, branch_id, amount, created_by)
  select p_company_id, v_pid, (o ->> 'line_id')::uuid, (o ->> 'branch_id')::uuid, (o ->> 'amount')::numeric, v_uid
    from jsonb_array_elements(v_off) o;
  update public.payroll_lines cl set paid_amount = cl.paid_amount + (o ->> 'amount')::numeric, updated_at = now(), updated_by = v_uid
    from jsonb_array_elements(v_off) o
   where cl.company_id = p_company_id and cl.id = (o ->> 'line_id')::uuid;
  if v_vid is not null then
    perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_vid for update;
    v_post := private.voucher_post_core(p_company_id, v_vid, clock_timestamp(), clock_timestamp());
  end if;

  update public.payroll_lines pl set paid_amount = pl.net, updated_at = now(), updated_by = v_uid
   where pl.company_id = p_company_id and pl.run_id = p_run_id and pl.employee_id = any (v_ids);
  v_status := case when exists (select 1 from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id
                                                                     and pl.net > pl.paid_amount) then 'approved' else 'paid' end;
  if v_status <> v_run.status then
    update public.payroll_runs r set status = v_status, updated_at = now(), updated_by = v_uid where r.company_id = p_company_id and r.id = p_run_id;
  end if;
  perform private.audit_event(p_company_id, 'payroll_run_pay', 'payroll_runs', p_run_id, v_run.number,
    jsonb_build_object('payment_id', v_pid, 'voucher_id', v_vid, 'voucher_number', v_post ->> 'number', 'amount', v_amount, 'employees', v_n,
                       'offset', v_offset, 'cash_account_id', v_box.id, 'status', v_status));
  return jsonb_build_object('run_id', p_run_id, 'payment_id', v_pid, 'voucher_id', v_vid, 'voucher_number', v_post ->> 'number',
                            'journal_entry_id', v_post ->> 'journal_entry_id', 'amount', v_amount, 'offset', v_offset, 'employees', v_n, 'status', v_status,
                            'warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $$;
revoke execute on function public.payroll_run_pay(uuid, uuid, uuid, uuid[]) from public, anon;
grant execute on function public.payroll_run_pay(uuid, uuid, uuid, uuid[]) to authenticated;

-- ================================================================ payroll_run_cancel (A, H)
create or replace function public.payroll_run_cancel(p_company_id uuid, p_run_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_reason text := nullif(btrim(p_reason), '');
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_run.branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.prepare', v_run.branch_id);
  end if;
  if v_run.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_run.status)::text;
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason',
                                                                                  'code', case when v_reason is null then 'required' else 'invalid' end)))::text;
  end if;
  update public.payroll_runs r set status = 'cancelled', cancel_reason = v_reason, cancelled_at = now(), cancelled_by = auth.uid(),
                                   updated_at = now(), updated_by = auth.uid()
   where r.company_id = p_company_id and r.id = p_run_id;
  perform private.audit_event(p_company_id, 'payroll_run_cancel', 'payroll_runs', p_run_id, v_run.number, jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', p_run_id, 'number', v_run.number, 'status', 'cancelled');
end $$;
revoke execute on function public.payroll_run_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.payroll_run_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ payroll_run_correct (A, I; controller ruling, carry 1)
create or replace function public.payroll_run_correct(p_company_id uuid, p_run_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_run public.payroll_runs%rowtype;
  v_reason text := nullif(btrim(p_reason), '');
  v_dup uuid;
  v_nb uuid;
  v_id uuid := gen_random_uuid();
  v_res jsonb;
  r_b record;
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_run.branch_id is not null then
    perform private.authorize(p_company_id, 'hr.payroll.prepare', v_run.branch_id);
  end if;
  perform pg_advisory_xact_lock(hashtextextended('payroll:' || p_company_id::text || ':' || v_run.month::text, 0));
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = p_run_id for share;
  if v_run.kind <> 'regular' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'run_id', 'code', 'not_regular')))::text;
  elsif v_run.status not in ('approved', 'paid') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'run_id', 'code', 'not_approved', 'status', v_run.status)))::text;
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason',
                                                                                  'code', case when v_reason is null then 'required' else 'invalid' end)))::text;
  end if;
  select r.id into v_dup from public.payroll_runs r
   where r.company_id = p_company_id and r.corrects_run_id = p_run_id and r.kind = 'correction' and r.status = 'draft';
  if v_dup is not null then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'run_id', 'run_id', v_dup)::text;
  end if;

  select coalesce(v_run.branch_id, (select x.id from public.branches x where x.company_id = p_company_id order by x.code collate "C" limit 1)) into v_nb;
  insert into public.payroll_runs (id, company_id, number, month, branch_id, kind, corrects_run_id, status, reason, created_by, updated_by)
  values (v_id, p_company_id, private.next_number(p_company_id, v_nb, 'payroll'), v_run.month, v_run.branch_id, 'correction', p_run_id, 'draft',
          v_reason, auth.uid(), auth.uid());
  insert into public.payroll_lines (company_id, run_id, employee_id, branch_id, salary_currency, salary_basic, created_by, updated_by)
  select p_company_id, v_id, pl.employee_id, pl.branch_id, pl.salary_currency, pl.salary_basic, auth.uid(), auth.uid()
    from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = p_run_id;
  for r_b in select distinct pl.branch_id from public.payroll_lines pl where pl.company_id = p_company_id and pl.run_id = v_id order by 1 loop
    perform private.authorize(p_company_id, 'hr.payroll.prepare', r_b.branch_id);
  end loop;
  v_res := private.payroll_run_compute(p_company_id, v_id, clock_timestamp());
  perform private.audit_event(p_company_id, 'payroll_run_correct', 'payroll_runs', v_id, v_res ->> 'number',
    jsonb_build_object('corrects_run_id', p_run_id, 'reason', v_reason));
  return v_res;
end $$;
revoke execute on function public.payroll_run_correct(uuid, uuid, text) from public, anon;
grant execute on function public.payroll_run_correct(uuid, uuid, text) to authenticated;

-- ================================================================ advance_cancel (Q, fix round 1 I3b)
-- The smallest cancel route for an advance WITHOUT a voucher (converted from an overpayment): an advance paid by a voucher is cancelled by
-- voucher_cancel (Task 7 K). Refused once an installment was deducted. Reverses its entry (1151 back to 2121: the delta is open on 2121 again,
-- to be settled manually) and gives the absorption back to the correction line. Locks: employee -> advance -> line -> sequence (M).
create or replace function public.advance_cancel(p_company_id uuid, p_advance_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_adv public.employee_advances%rowtype;
  v_reason text := nullif(btrim(p_reason), '');
  v_today date;
  v_rev uuid;
begin
  perform private.authorize(p_company_id, 'hr.advances.manage');
  select a.* into v_adv from public.employee_advances a where a.company_id = p_company_id and a.id = p_advance_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform 1 from public.employees e where e.company_id = p_company_id and e.id = v_adv.employee_id for no key update of e;
  select a.* into v_adv from public.employee_advances a where a.company_id = p_company_id and a.id = p_advance_id for update of a;
  perform private.authorize(p_company_id, 'hr.advances.manage', v_adv.branch_id);
  if v_reason is null or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason',
                                                                                  'code', case when v_reason is null then 'required' else 'invalid' end)))::text;
  end if;
  if v_adv.voucher_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'advance_id', 'code', 'has_voucher',
                                                                                  'voucher_id', v_adv.voucher_id)))::text;
  end if;
  if v_adv.status <> 'active' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'advance_id', 'code', 'not_active', 'status', v_adv.status)))::text;
  end if;
  if exists (select 1 from public.advance_installments i where i.company_id = p_company_id and i.advance_id = v_adv.id and i.status = 'deducted') then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_deductions', 'advance_id', v_adv.id)::text;
  end if;
  perform 1 from public.payroll_lines l where l.company_id = p_company_id and l.id = v_adv.payroll_line_id for update of l;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_rev := private.reverse_journal(p_company_id, v_adv.entry_id, v_today, v_reason);
  update public.employee_advances a set status = 'cancelled', cancelled_at = now(), updated_at = now(), updated_by = auth.uid()
   where a.company_id = p_company_id and a.id = v_adv.id;
  update public.payroll_lines l set paid_amount = l.paid_amount + v_adv.amount, updated_at = now(), updated_by = auth.uid()
   where l.company_id = p_company_id and l.id = v_adv.payroll_line_id;
  perform private.audit_event(p_company_id, 'advance_cancel', 'employee_advances', v_adv.id, v_adv.number,
    jsonb_build_object('reason', v_reason, 'amount', v_adv.amount, 'reversal_entry_id', v_rev, 'payroll_line_id', v_adv.payroll_line_id));
  return jsonb_build_object('id', v_adv.id, 'number', v_adv.number, 'status', 'cancelled', 'reversal_entry_id', v_rev);
end $$;
revoke execute on function public.advance_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.advance_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ private.payroll_payment_voucher_cancel (P)
-- A pay voucher is cancelled (voucher_cancel): its amounts go back to the payroll lines, a 'paid' run is 'approved' again.
create or replace function private.payroll_payment_voucher_cancel()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_pay public.payroll_payments%rowtype;
begin
  select p.* into v_pay from public.payroll_payments p
   where p.company_id = new.company_id and p.voucher_id = new.id and p.status = 'posted' for update;
  if not found then
    return new;
  end if;
  perform 1 from public.payroll_runs r where r.company_id = new.company_id and r.id = v_pay.run_id for update;
  update public.payroll_lines pl set paid_amount = pl.paid_amount - x.amount, updated_at = now(), updated_by = auth.uid()
    from public.payroll_payment_lines x
   where x.company_id = new.company_id and x.payment_id = v_pay.id and pl.company_id = x.company_id and pl.id = x.line_id;
  update public.payroll_payments p set status = 'cancelled', cancelled_at = now(), updated_at = now(), updated_by = auth.uid()
   where p.company_id = new.company_id and p.id = v_pay.id;
  update public.payroll_runs r set status = 'approved', updated_at = now(), updated_by = auth.uid()
   where r.company_id = new.company_id and r.id = v_pay.run_id and r.status = 'paid';
  return new;
end $$;
revoke execute on function private.payroll_payment_voucher_cancel() from public, anon, authenticated;
create trigger vouchers_payroll_payment_cancel after update of status on public.vouchers
  for each row when (old.status = 'posted' and new.status = 'cancelled' and new.type = 'payment' and new.party_id is null)
  execute function private.payroll_payment_voucher_cancel();

-- ================================================================ private.voucher_post_core (latest earlier body: 20270120000006; G)
-- Unchanged except the marked T5-8 lines: a payroll pay voucher debits salaries_payable per payroll line branch.
create or replace function private.voucher_post_core(p_company_id uuid, p_voucher_id uuid, p_at timestamptz, p_posted_at timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_to_branch uuid;
  v_at timestamptz;
  v_rate numeric;
  v_base numeric;
  v_d numeric := 0;
  v_cat_type text;
  v_acc public.accounts%rowtype;
  v_key text;
  v_all jsonb;
  v_final jsonb;
  v_party jsonb;
  v_plines jsonb;
  v_pside text;
  v_susd numeric := 0;
  v_rpay numeric;
  v_usd_base numeric;
  v_cashline jsonb;
  v_desc text;
  v_entry uuid;
  v_number text;
  v_warnings jsonb := '[]'::jsonb;
  v_age int;
  v_disc_acc uuid;   -- T5-6 (C): 4214 «خصم مكتسب»
  v_payroll boolean;  -- T5-8 (G)
begin
  -- the caller holds the voucher row FOR UPDATE and has judged permission, scope and status
  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id;

  -- state may have changed since the draft was saved
  select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v.cash_account_id;
  if not v_cash.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account_id', 'code', 'inactive')))::text;
  end if;
  if v.to_cash_account_id is not null then
    select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    if not v_to.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive')))::text;
    end if;
  end if;
  -- T5-8 (G): a payroll pay voucher (payroll_run_pay) debits 2121 (salaries_payable, a system account) per payroll line branch
  v_payroll := exists (select 1 from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id);
  if v.counter_account_id is not null and v.type <> 'expense' and not v_payroll then   -- T5-8: not for a payroll pay voucher
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    if not found or v_acc.is_group or not v_acc.is_active or v_acc.system_key is not null or v_acc.is_control   -- CA
       or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;
  if v.type = 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    v_cat_type := v_acc.type;
    if v_cat_type is distinct from 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_expense')))::text;
    end if;
    if v_acc.system_key is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;

  -- one instant, one rate
  v_at := p_at;
  v_rate := private.current_rate(p_company_id, v.currency, v_at);
  v_base := private.round_money(v.amount * v_rate);
  update public.vouchers x set exchange_rate = v_rate, amount_base = v_base, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  if v.draft_allocations is not null and jsonb_array_length(v.draft_allocations) > 0 then
    v_d := private.allocate_settlement(p_company_id, v.id, v.draft_allocations, v_at);
    select coalesce(sum(al.amount) filter (where al.currency = 'USD'), 0), max(al.rate_pay) filter (where al.currency = 'USD')
      into v_susd, v_rpay
      from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id;
  end if;

  -- Lines in construction order; debits are then listed first, each side in construction order.
  -- The box line is in the box currency. A party line carries the party; with USD documents it is in USD at the voucher's
  -- USD rate (so the party account's amount_currency clears), an SDG adjustment line on the SAME party account brings its
  -- base to the documents' value (D = the sum of the differences: opposite side of the party line when D > 0, the same
  -- side when D < 0) and D goes to fx_gain / fx_loss (a receipt gains when D > 0, a payment loses).
  v_cashline := jsonb_build_object('account_id', v_cash.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                                   'branch_id', v.branch_id, case when v.type = 'receipt' then 'debit' else 'credit' end, v.amount);
  if v.type = 'transfer' then
    v_all := jsonb_build_array(
      jsonb_build_object('account_id', v_to.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                         'branch_id', v_to.branch_id, 'debit', v.amount),
      v_cashline);
  else
    v_pside := case when v.type = 'receipt' then 'credit' else 'debit' end;
    if v.party_id is not null then
      v_key := case v.party_type when 'customer' then 'ar' when 'supplier' then 'ap' else 'employee_advances' end;
      v_party := jsonb_build_object('account_key', v_key, 'branch_id', v.branch_id,
                                    'party_type', v.party_type, 'party_id', v.party_id);
      if v.currency = 'USD' then
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount + v.discount_amount - v_usd_base > 0 then   -- T5-6 (C)
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount + v.discount_amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      end if;
    elsif v_payroll then
      -- T5-8 (G): Dr salaries_payable on the branch of each paid line (a box of another branch: the engine adds the 1155 lines)
      select jsonb_agg(jsonb_build_object('account_key', 'salaries_payable', 'currency', 'SDG', 'exchange_rate', 1, 'branch_id', x.branch_id,
                                          v_pside, x.amt) order by x.branch_id)
        into v_plines
        from (select pl.branch_id, sum(pl.amount) as amt
                from public.payroll_payment_lines pl join public.payroll_payments p on p.company_id = pl.company_id and p.id = pl.payment_id
               where p.company_id = p_company_id and p.voucher_id = v.id group by 1 having sum(pl.amount) <> 0) x;
    else
      v_plines := jsonb_build_array(jsonb_build_object('account_id', v.counter_account_id, 'currency', v.currency,
                                    'exchange_rate', v_rate, 'branch_id', v.branch_id, v_pside, v.amount));
    end if;
    if v.type = 'receipt' then
      v_all := jsonb_build_array(v_cashline) || v_plines;
    else
      v_all := v_plines || jsonb_build_array(v_cashline);
    end if;
    -- T5-6 (C): an earned discount (a supplier payment only): the party line above took amount + discount, the discount is credited to the
    -- company's account 4214 «خصم مكتسب» (an active leaf account; found by its code, as 5112 is) in the box currency at the voucher's rate
    if v.discount_amount > 0 then
      select a.id into v_disc_acc from public.accounts a
       where a.company_id = p_company_id and a.code = '4214' and not a.is_group and a.is_active;
      if v_disc_acc is null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214')))::text;
      end if;
      v_all := v_all || jsonb_build_array(jsonb_build_object('account_id', v_disc_acc, 'currency', v.currency, 'exchange_rate', v_rate,
                                                             'branch_id', v.branch_id, 'credit', v.discount_amount));
    end if;
    if v_d <> 0 then
      v_all := v_all || jsonb_build_array(
        v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                      case when v_d > 0 then (case when v_pside = 'credit' then 'debit' else 'credit' end) else v_pside end,
                                      abs(v_d)),
        jsonb_build_object('account_key', case when (v.type = 'receipt') = (v_d > 0) then 'fx_gain' else 'fx_loss' end,
                           'branch_id', v.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                           case when (v.type = 'receipt') = (v_d > 0) then 'credit' else 'debit' end, abs(v_d)));
    end if;
  end if;
  select coalesce(jsonb_agg(e order by n) filter (where e ? 'debit'), '[]'::jsonb)
         || coalesce(jsonb_agg(e order by n) filter (where e ? 'credit'), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_all) with ordinality as t(e, n);

  v_desc := left(case v.type when 'receipt' then 'سند قبض' when 'payment' then 'سند صرف'
                              when 'expense' then 'مصروف' else 'تحويل بين الصناديق' end
                 || coalesce(' - ' || v.notes, ''), 500);
  v_entry := private.post_journal(p_company_id, v.branch_id, v.voucher_date, 'voucher', v.id, v_desc, v_final);

  v_number := private.next_number(p_company_id, v.branch_id, v.type);
  update public.vouchers x
     set status = 'posted', number = v_number, journal_entry_id = v_entry, draft_allocations = null,
         posted_at = coalesce(p_posted_at, v_at), posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'post', 'vouchers', v.id, v_number,
    jsonb_build_object('type', v.type, 'amount', v.amount, 'currency', v.currency, 'exchange_rate', v_rate,
                       'entry_id', v_entry, 'fx_diff_base', v_d, 'discount_amount', v.discount_amount));   -- T5-6 (C)

  if v.currency <> 'SDG' then
    v_age := private.rate_age_minutes(p_company_id, v.currency, v_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v.currency, 'age_minutes', v_age));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'number', v_number, 'status', 'posted', 'journal_entry_id', v_entry, 'warnings', v_warnings);
end $$;
revoke execute on function private.voucher_post_core(uuid, uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- ================================================================ attendance_record (latest earlier body: 20270120000007; J, carry 2)
-- Unchanged except the marked T5-8 clause (the static payroll_approved check replaces the dynamic one).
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
    -- T5-8 (carry 2): a static check now that the tables exist: the day's month is in an approved or paid run (regular or correction)
    -- that holds the employee; a draft or cancelled run does not lock (the dynamic query of 20270120000007 is gone)
    elsif exists (select 1 from public.payroll_lines l join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
                   where l.company_id = p_company_id and l.employee_id = (v_p ->> 'employee_id')::uuid
                     and r.month = date_trunc('month', v_day)::date and r.status in ('approved', 'paid')) then
      v_errors := v_errors || jsonb_build_object('row', (v_p ->> 'row')::int, 'field', 'day', 'code', 'payroll_approved');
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

-- ================================================================ audit_log_list (latest earlier body: 20270120000007; L, carry 4)
-- Unchanged except the marked T5-8 lines.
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
             -- T5-8 (carry 4): the payroll rows (lines, adjustments, payments, runs) and the pay component rates only with hr.payroll.view
             and (v_pay or l.table_name not in ('payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments',
                                                'payroll_payment_lines', 'pay_components'))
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

-- ================================================================ voucher_cancel (latest earlier body: 20261215000005_acc_cash_vouchers.sql; M, fix round 1 I1)
-- Unchanged except the marked T5-8 block (pre-locks before reverse_journal).
create or replace function public.voucher_cancel(p_company_id uuid, p_voucher_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_to_branch uuid;
  v_reason text := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  v_today date;
  v_rev uuid;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;

  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if v.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;

  if v.status = 'posted' then
    -- T5-8 (fix round 1, I1): the rows the AFTER UPDATE triggers of this cancel lock (private.employee_advance_voucher_cancel,
    -- private.payroll_payment_voucher_cancel) are locked NOW, before reverse_journal takes the branch's journal sequence row: the employee
    -- then his advance (the order of payroll_run_approve: employees -> advances -> sequence), or the pay record then its run (the order of
    -- payroll_run_pay: run -> sequence). Taking them after the sequence row deadlocked against an approve / a pay (concurrency 29e, 29f).
    if v.type = 'payment' and v.party_type = 'employee' then
      perform 1 from public.employees e where e.company_id = p_company_id and e.id = v.party_id for no key update of e;
      perform 1 from public.employee_advances a where a.company_id = p_company_id and a.voucher_id = v.id for update of a;
    elsif v.type = 'payment' and v.party_id is null then
      perform 1 from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id for update of p;
      perform 1 from public.payroll_runs r
       where r.company_id = p_company_id
         and r.id = (select p.run_id from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id)
       for update of r;
      -- fix round 2 (N2): and the payroll lines the trigger will give the amounts back to (an absorbed correction line too: advance_cancel
      -- locks it before the sequence row as well)
      perform 1 from public.payroll_lines l
       where l.company_id = p_company_id
         and l.id in (select x.line_id from public.payroll_payment_lines x join public.payroll_payments p on p.company_id = x.company_id and p.id = x.payment_id
                       where p.company_id = p_company_id and p.voucher_id = v.id)
       order by l.id for update of l;
    end if;
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_rev := private.reverse_journal(p_company_id, v.journal_entry_id, v_today, v_reason);
  end if;

  update public.vouchers x
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = now(), cancelled_by = auth.uid(),
         reversal_entry_id = v_rev, draft_allocations = null, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'cancel', 'vouchers', v.id, v.number,
    jsonb_build_object('reason', v_reason, 'was', v.status, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'cancelled', 'reversal_entry_id', v_rev);
end $$;
revoke execute on function public.voucher_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.voucher_cancel(uuid, uuid, text) to authenticated;
