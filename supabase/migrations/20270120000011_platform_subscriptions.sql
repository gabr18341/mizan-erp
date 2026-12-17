-- T005 Task 10b: subscriptions and payment requests (plan-T005 task-10b brief; owner decisions of 2026-12-12).
set local lock_timeout = '5s';
--
-- Redefines: NO existing function. The plan limits are already enforced where the brief asks (branch_upsert: max_branches/limit,
-- 20270113000003; member_invite: max_users/limit, 20261201000014; member_invite_reissue / member_reinstate: 20270113000010;
-- terminal_approve: max_terminals/limit, 20261201000014). An approved request WRITES the paid limits (plan + add-ons) into
-- companies.max_branches / max_users / max_terminals, so those unchanged checks enforce the add-ons too (tests sub_07).
-- New tables: public.subscription_requests; private.payment_methods; private.platform_settings.
-- New columns: plans.name_en, price_yearly, extra_branch_monthly, extra_user_monthly, sort, updated_at; subscription_events.request_id.
-- New RPCs (added to scripts/rpc-signatures.json): subscription_overview, subscription_request_submit, admin_billing_overview,
--   admin_subscription_requests, admin_subscription_request_approve, admin_subscription_request_reject, admin_plan_upsert,
--   admin_payment_method_upsert, admin_platform_settings_set.
-- New private helper: private.is_platform_admin() (ruling R1 below): the storage select policy of the receipt images must let platform
--   admins sign a link, and platform_admins is invisible to API roles, so a policy cannot read it without a definer helper. Granted to
--   authenticated like the other RLS helpers (invariant 08 lists it).
-- New bucket: subscription-receipts (private, 5 MB, jpeg/png/webp/pdf) with policies subscription_receipts_insert / _select.
--
-- Decisions
--  A. PLANS (owner 2): each plan includes max_branches and max_users (both exist since 20261201000014: dukkan 1/3, matjar 3/10, muassasa
--     10/unlimited; kept as they are - no new default is invented for max_users). New, editable from /admin only (admin_plan_upsert):
--       price_yearly          the price of 12 months; backfilled to 10 x price_monthly (the earlier rule "12 months for the price of 10",
--                             20261201000014 header) only where it is NULL, so a second run or an admin's edit is never overwritten;
--       extra_branch_monthly  per extra branch per month; NULL = the add-on is not offered on this plan (default; the owner sets prices);
--       extra_user_monthly    per extra user per month; NULL = not offered (always refused on a plan with unlimited users);
--       name_en, sort         display.
--  B. PRICE (frozen on the request): months = 1 (month) | 12 (year); base = price_monthly | coalesce(price_yearly, 12 x price_monthly);
--     add-ons = (extra_branches x extra_branch_monthly + extra_users x extra_user_monthly) x months; total = round(base + add-ons, 2),
--     in the plan's currency. The unit prices, the total and the limits granted (max_branches = plan + extra_branches; max_users = plan +
--     extra_users, NULL stays unlimited; max_terminals = plan + extra_branches, NULL stays unlimited - ruling R3: an extra branch without
--     a till would be useless) are copied onto the request: a later price edit never changes a request (test sub_08).
--  C. PAYMENT METHODS (owner 1): private.payment_methods (bank transfer today: Bankak), edited only through admin_payment_method_upsert.
--     Account numbers are typed by the owner in /admin: no row is seeded here. The company side sees the ACTIVE methods through
--     subscription_overview (definer), nothing else reads the table.
--  D. COMPANY SIDE (owner 3). subscription_overview(company) and subscription_request_submit(company, payload): settings.manage (the owner
--     by default), authorize(..., p_write => false) so a READ-ONLY or suspended company can still pay. One PENDING request per company
--     (partial unique index + check under the company row lock: DUPLICATE {field:'status', reason:'pending_exists', number}). Payload keys:
--     request_id (uuid, required; a replay returns the stored request with replayed:true and writes nothing), plan_code, period
--     (month|year), extra_branches (0..100), extra_users (0..500), payment_method_id (an active method), transaction_no (required, 1..100),
--     transfer_date (YYYY-MM-DD, at most 1 year ago and not after tomorrow), amount (> 0, 2 decimals), receipt_path (required: an object of
--     bucket subscription-receipts under '<company>/'); any other key {field:<key>, code:'unknown'}. Errors: plan_code/invalid,
--     period/invalid, extra_branches|extra_users invalid | not_offered | below_usage (the limits granted would be below the company's active
--     branches / seats: a downgrade must first stop branches or members), payment_method_id/invalid, transaction_no required|too_long,
--     transfer_date/invalid, amount/invalid, receipt_path required|invalid|not_found. Rate limit c:<company>:subreq 10 per hour.
--     The request number SR-000001.. comes from private.platform_settings (gapless, one counter for the platform).
--     The company reference code written on the transfer: 'MZ-' + the first 8 hex digits of the company id, upper case.
--     A rejected request stays in the history with its reason; the owner submits a new one.
--  E. ADMIN (owner 5), platform_admins only (as admin_subscription_extend; INSUFFICIENT_PERMISSION before anything is read):
--     admin_subscription_requests(filters {status?, request_id?, limit 1..100, offset 0..100000}): pending first (oldest first), then the
--     decided ones (newest first), with the company, its reference code and status; pending_count for the badge.
--     admin_subscription_request_approve(request, note): company row locked FIRST, then the request (the order of submit, so the two never
--     deadlock); must be pending (status/not_pending). Start = greatest(now, the current end: trial_ends_at on trial, else
--     subscription_ends_at, else trial_ends_at); end = start + 1 or 12 months. The company becomes active (a suspended one stays suspended,
--     as admin_subscription_extend), takes the plan and the frozen limits. subscription_events 'activated' (no plan before, on trial, expired,
--     or another plan) or 'extended', with amount = amount paid and request_id. A receipt number SUBR-000001.. (gapless) is issued.
--     (fix round 1, m3) approve also refuses below_usage (extra_branches | extra_users) when the company now uses more than the request grants.
--     admin_subscription_request_reject(request, reason 1..500): reason shown to the owner.
--     admin_plan_upsert(plan jsonb), admin_payment_method_upsert(method jsonb), admin_platform_settings_set(settings jsonb: whatsapp_number
--     digits 8..15 with an optional '+', or null) and admin_billing_overview(). Every write is audited (audit.log; platform-level rows have
--     company_id NULL, request rows carry the company).
--  F. RECEIPT IMAGES: bucket subscription-receipts, paths '<company_id>/<uuid>.<ext>'. Insert: settings.manage in that company. Select: a
--     subscription_requests row the caller can read names the object (RLS: settings.manage of the company), or the caller is a platform
--     admin. An upload no request names is readable by nobody (the payment-attachments rule, 20270113000019).
--  G. EMAIL and WHATSAPP are sent by the app after the RPC succeeds (src/features/billing), never by the database.
--  H. (fix round 1, m8) re-runnable: every table, index, policy and trigger is created with if-not-exists / drop-if-exists guards, the
--     backfills touch only NULL / 0 values, and the settings row is inserted on conflict do nothing.
-- Rulings: R1 private.is_platform_admin (above). R2 approve does not redefine admin_subscription_activate: it writes the same company columns
--   plus the add-on limits and links the event to the request. R3 extra branch also adds a terminal (B).
--
-- T005 Task 10c (owner decision 2026-12-17, option 2): PLAN CHANGE WITH PRORATION AND A COMPANY CREDIT. Amends this file in place
-- (unreleased). Changes are marked "10c" in the bodies. Still no existing function redefined.
--  I. MODEL: a request has a MODE, decided by the server at submit and re-checked at approval:
--     renew  - every full-period purchase: first purchase, trial, expired, read-only, or the SAME terms (plan + extra branches + extra users)
--              as the current paid period (a plain renewal; the period, month or year, is free). As before: full period price, the period
--              starts at greatest(now, current end), the limits apply at approval.
--     change - the company HAS a current paid period and asks for DIFFERENT terms. The new limits (and plan) apply at approval, the period
--              end does NOT move, the period basis (month|year) is the current one (period/change_basis otherwise), and only the prorated
--              difference is due (upgrade) or credited (downgrade). Change + renew is NOT one request: the owner sends the change, then a
--              renewal (the simplest correct model: each request is either "a new period" or "new terms inside this period").
--     CURRENT PAID PERIOD = the company's latest approved request L (decided_at desc) when the company is active or suspended, L.period_end
--     > now, and the company's subscription_ends_at and plan_code are still L's (a manual activate/extend in /admin replaces them, after
--     which the next request is a renew). A change is refused while a later period is already paid (plan_code/renewal_queued: an approved
--     request ending at another date is still running), and across currencies (plan_code/currency_mismatch).
--  J. FORMULA (private.subscription_quote, the one SQL copy; src/features/billing/proration.ts is the TS copy in cents, both tested
--     against the same table): D = round((L.period_end - L.period_start) / 1 day), R = least(D, ceil((L.period_end - greatest(now,
--     L.period_start)) / 1 day)) - today counts as a remaining day, a period not started yet has R = D. current value = round(L.period_price
--     x R / D, 2) with L's FROZEN period price; new value = round(new period price x R / D, 2) with today's list (frozen on the request at
--     submit); difference = new - current. Each value is rounded half-up to the cent on its own, so the difference is exact in cents.
--     Upgrade: due = difference. Downgrade: due 0, credit earned = -difference. Renew: due = the full period price.
--     Credit used = least(credit balance of the company in the plan's currency, due); amount due = due - credit used (never below 0; any
--     leftover credit stays). Nothing is paid when the amount due is 0: the payment keys must then be absent (<key>/not_needed).
--  K. APPROVAL RECOMPUTES the quote at approval time (the days moved since submit, the balance now); the submit quote stays on the request
--     (quote, total = amount due at submit) next to the approved one (approved_quote): the admin sees both, the event records the actual
--     (amount = the amount paid as typed, payment_note = the recomputed due and the credit used / earned). A change whose base period is no
--     longer the current one (expired, replaced by a manual activation, a renewal queued) is refused status/stale. An overpayment is NOT
--     credited (the amount paid is typed by the owner and unchecked until the transfer is verified).
--  L. CREDIT LEDGER public.company_credit_movements (company, request, currency, amount +/-, reason downgrade|applied, created_by, at):
--     RLS forced, select for settings.manage of the company, no write policy; only admin_subscription_request_approve writes, under the
--     company row lock (company -> request -> settings, the approve order), at most one movement per reason per request; balance = sum,
--     checked never negative after the writes. A manual activate/extend in /admin leaves the credit untouched (it stays for the next request).
--  New private helper (10c ruling R11): private.subscription_quote, invoker, no grant to API roles - the formula exists once in SQL for
--     submit, approve, the page's current period and the /admin queue.
--  Changed (10b functions only, unreleased): subscription_request_submit (payment keys optional when nothing is due; returns mode, quote,
--     amount_due), admin_subscription_request_approve (change mode, credit, returns the recomputed quote), subscription_overview (current,
--     credit), admin_subscription_requests (mode, quotes, credit balance, quote_now), admin_billing_overview (credits). No signature changed.

-- ================================================================ plans: prices editable from /admin
alter table public.plans
  add column if not exists name_en text check (name_en is null or char_length(name_en) <= 120),
  add column if not exists price_yearly numeric(20,4) check (price_yearly is null or price_yearly >= 0),
  add column if not exists extra_branch_monthly numeric(20,4) check (extra_branch_monthly is null or extra_branch_monthly >= 0),
  add column if not exists extra_user_monthly numeric(20,4) check (extra_user_monthly is null or extra_user_monthly >= 0),
  add column if not exists sort int not null default 0,
  add column if not exists updated_at timestamptz not null default now();

comment on column public.plans.price_yearly is 'Price of 12 months (a discount or 12 x monthly). NULL = 12 x price_monthly.';
comment on column public.plans.extra_branch_monthly is 'Price of one extra branch per month. NULL = add-on not offered.';
comment on column public.plans.extra_user_monthly is 'Price of one extra user (seat) per month. NULL = add-on not offered.';

-- backfill: only where unset (a rerun or an admin's edit is never overwritten)
update public.plans set price_yearly = price_monthly * 10 where price_yearly is null;
update public.plans set name_en = case code when 'dukkan' then 'Dukkan' when 'matjar' then 'Matjar' when 'muassasa' then 'Muassasa' end
 where name_en is null and code in ('dukkan', 'matjar', 'muassasa');
update public.plans set sort = case code when 'dukkan' then 1 when 'matjar' then 2 when 'muassasa' then 3 end
 where sort = 0 and code in ('dukkan', 'matjar', 'muassasa');

-- ================================================================ private.payment_methods
create table if not exists private.payment_methods (
  id              uuid primary key default gen_random_uuid(),
  kind            text not null default 'bank_transfer' check (kind in ('bank_transfer')),
  name_ar         text not null check (char_length(name_ar) between 1 and 120),
  name_en         text check (name_en is null or char_length(name_en) <= 120),
  bank_name       text check (bank_name is null or char_length(bank_name) <= 120),
  account_holder  text check (account_holder is null or char_length(account_holder) <= 120),
  account_number  text check (account_number is null or char_length(account_number) <= 60),
  instructions_ar text check (instructions_ar is null or char_length(instructions_ar) <= 1000),
  instructions_en text check (instructions_en is null or char_length(instructions_en) <= 1000),
  is_active       boolean not null default true,
  sort            int not null default 0,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid
);
alter table private.payment_methods enable row level security;
alter table private.payment_methods force row level security;   -- no policy: definer functions only
revoke all on private.payment_methods from public, anon, authenticated;

-- ================================================================ private.platform_settings (one row)
create table if not exists private.platform_settings (
  id              boolean primary key default true check (id),
  whatsapp_number text check (whatsapp_number is null or whatsapp_number ~ '^\+?[0-9]{8,15}$'),
  request_seq     bigint not null default 0,
  receipt_seq     bigint not null default 0,
  updated_at      timestamptz not null default now(),
  updated_by      uuid
);
alter table private.platform_settings enable row level security;
alter table private.platform_settings force row level security;
revoke all on private.platform_settings from public, anon, authenticated;
insert into private.platform_settings (id) values (true) on conflict (id) do nothing;

-- ================================================================ public.subscription_requests
create table if not exists public.subscription_requests (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete restrict,
  number              text not null unique,
  request_id          uuid not null,
  status              text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  plan_code           text not null references public.plans (code) on delete restrict,
  period              text not null check (period in ('month', 'year')),
  extra_branches      int not null default 0 check (extra_branches between 0 and 100),
  extra_users         int not null default 0 check (extra_users between 0 and 500),
  currency            text not null,
  plan_price          numeric(20,4) not null check (plan_price >= 0),
  extra_branch_price  numeric(20,4) not null default 0 check (extra_branch_price >= 0),
  extra_user_price    numeric(20,4) not null default 0 check (extra_user_price >= 0),
  -- 10c: mode (decision I), the full price of the terms for one period (the proration basis of a later change), the submit and approval
  -- quotes (decision K); total = the amount DUE at submit (after proration and credit)
  mode                text not null default 'renew' check (mode in ('renew', 'change')),
  base_request_id     uuid references public.subscription_requests (id) on delete restrict,
  period_price        numeric(20,4) not null check (period_price >= 0),
  quote               jsonb not null default '{}'::jsonb,
  approved_quote      jsonb,
  total               numeric(20,4) not null check (total >= 0),
  max_branches        int not null check (max_branches > 0),
  max_users           int check (max_users is null or max_users > 0),
  max_terminals       int check (max_terminals is null or max_terminals > 0),
  -- 10c: no payment when nothing is due (amount_paid 0 and every payment column null)
  payment_method_id   uuid references private.payment_methods (id) on delete restrict,
  payment_method_name text,
  transaction_no      text check (transaction_no is null or char_length(transaction_no) between 1 and 100),
  transfer_date       date,
  amount_paid         numeric(20,4) not null default 0 check (amount_paid >= 0),
  receipt_path        text check (receipt_path is null or char_length(receipt_path) <= 500),
  reject_reason       text check (reject_reason is null or char_length(reject_reason) <= 500),
  admin_note          text check (admin_note is null or char_length(admin_note) <= 500),
  receipt_number      text unique,
  period_start        timestamptz,
  period_end          timestamptz,
  decided_at          timestamptz,
  decided_by          uuid,
  created_at          timestamptz not null default now(),
  created_by          uuid,
  updated_at          timestamptz not null default now(),
  updated_by          uuid,
  check ((status = 'rejected') = (reject_reason is not null)),
  check ((status = 'approved') = (receipt_number is not null)),
  check ((mode = 'change') = (base_request_id is not null)),
  check ((amount_paid = 0 and payment_method_id is null and payment_method_name is null and transaction_no is null and transfer_date is null
          and receipt_path is null)
      or (amount_paid > 0 and payment_method_id is not null and payment_method_name is not null and transaction_no is not null
          and transfer_date is not null and receipt_path is not null)),
  check (amount_paid > 0 or total = 0),
  check ((status = 'approved') = (approved_quote is not null))
);
create index if not exists subscription_requests_base_idx on public.subscription_requests (base_request_id);
create index if not exists subscription_requests_company_idx on public.subscription_requests (company_id, created_at desc);
create unique index if not exists subscription_requests_request_uq on public.subscription_requests (company_id, request_id);
create unique index if not exists subscription_requests_one_pending on public.subscription_requests (company_id) where status = 'pending';
create index if not exists subscription_requests_queue_idx on public.subscription_requests (status, created_at);
create index if not exists subscription_requests_plan_idx on public.subscription_requests (plan_code);
create index if not exists subscription_requests_method_idx on public.subscription_requests (payment_method_id);
create index if not exists subscription_requests_receipt_idx on public.subscription_requests (company_id, receipt_path);

alter table public.subscription_requests enable row level security;
alter table public.subscription_requests force row level security;
revoke all on public.subscription_requests from public, anon, authenticated;
grant select on public.subscription_requests to authenticated;
drop policy if exists subscription_requests_select on public.subscription_requests;
create policy subscription_requests_select on public.subscription_requests
  for select to authenticated using ((select private.has_permission(company_id, 'settings.manage')));
drop trigger if exists audit_subscription_requests on public.subscription_requests;
create trigger audit_subscription_requests after insert or update or delete on public.subscription_requests
  for each row execute function private.audit_trigger();

-- ================================================================ subscription_events: which request paid for it
alter table public.subscription_events
  add column if not exists request_id uuid references public.subscription_requests (id) on delete restrict;
create index if not exists subscription_events_request_idx on public.subscription_events (request_id);

-- ================================================================ 10c: public.company_credit_movements (decision L)
create table if not exists public.company_credit_movements (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete restrict,
  request_id  uuid not null references public.subscription_requests (id) on delete restrict,
  currency    text not null,
  amount      numeric(20,4) not null check (amount <> 0),
  reason      text not null check (reason in ('downgrade', 'applied')),
  created_at  timestamptz not null default now(),
  created_by  uuid,
  check ((reason = 'downgrade') = (amount > 0))
);
create index if not exists company_credit_movements_company_idx on public.company_credit_movements (company_id, currency, created_at desc);
create unique index if not exists company_credit_movements_request_uq on public.company_credit_movements (request_id, reason);

alter table public.company_credit_movements enable row level security;
alter table public.company_credit_movements force row level security;
revoke all on public.company_credit_movements from public, anon, authenticated;
grant select on public.company_credit_movements to authenticated;
drop policy if exists company_credit_movements_select on public.company_credit_movements;
create policy company_credit_movements_select on public.company_credit_movements
  for select to authenticated using ((select private.has_permission(company_id, 'settings.manage')));
drop trigger if exists audit_company_credit_movements on public.company_credit_movements;
create trigger audit_company_credit_movements after insert or update or delete on public.company_credit_movements
  for each row execute function private.audit_trigger();

-- ================================================================ 10c: private.subscription_quote (decisions I, J; ruling R11)
-- The price of a request for p_company_id at p_at: its mode, the current paid period, the proration and the credit. p_period_price is the
-- full price of the requested terms for one period (frozen on the request). Read-only; the callers hold the company row lock when it
-- matters (submit, approve). Errors (queued, currency, basis) are the callers' to raise.
create or replace function private.subscription_quote(p_company_id uuid, p_plan_code text, p_extra_branches int, p_extra_users int,
  p_period text, p_currency text, p_period_price numeric, p_at timestamptz)
returns jsonb
language plpgsql stable set search_path = ''
as $$
declare
  v_c public.companies%rowtype;
  v_b public.subscription_requests%rowtype;
  v_paid boolean;
  v_queued boolean := false;
  v_mode text := 'renew';
  v_days int;
  v_rem int;
  v_cur numeric;
  v_new numeric;
  v_diff numeric;
  v_gross numeric;
  v_earned numeric := 0;
  v_bal numeric;
  v_used numeric;
begin
  select c.* into v_c from public.companies c where c.id = p_company_id;
  select r.* into v_b from public.subscription_requests r
   where r.company_id = p_company_id and r.status = 'approved'
   order by r.decided_at desc, r.receipt_number desc limit 1;   -- the gapless receipt number breaks a tie of one transaction
  v_paid := v_b.id is not null and v_c.status in ('active', 'suspended') and v_b.period_end > p_at
            and v_c.subscription_ends_at is not distinct from v_b.period_end and v_c.plan_code is not distinct from v_b.plan_code;
  if v_paid then
    -- another approved period still running or queued (an early renewal): a change would cover only part of the paid time
    v_queued := exists (select 1 from public.subscription_requests x
                         where x.company_id = p_company_id and x.status = 'approved' and x.period_end > p_at and x.period_end <> v_b.period_end);
    if (v_b.plan_code, v_b.extra_branches, v_b.extra_users) is distinct from (p_plan_code, p_extra_branches, p_extra_users) then
      v_mode := 'change';
    end if;
  end if;

  if v_mode = 'change' then
    v_days := greatest(1, round(extract(epoch from (v_b.period_end - v_b.period_start)) / 86400)::int);
    v_rem := least(v_days, greatest(0, ceil(extract(epoch from (v_b.period_end - greatest(p_at, v_b.period_start))) / 86400)::int));
    v_cur := round(v_b.period_price * v_rem / v_days, 2);      -- half-up to the cent (values are >= 0)
    v_new := round(p_period_price * v_rem / v_days, 2);
    v_diff := v_new - v_cur;
    v_gross := greatest(v_diff, 0);
    v_earned := greatest(-v_diff, 0);
  else
    v_gross := round(coalesce(p_period_price, 0), 2);
  end if;
  v_bal := coalesce((select sum(m.amount) from public.company_credit_movements m
                      where m.company_id = p_company_id and m.currency = p_currency), 0);
  v_used := greatest(0, least(v_bal, v_gross));

  return jsonb_build_object(
    'mode', v_mode, 'queued', v_queued, 'at', p_at,
    'current', case when v_paid then jsonb_build_object(
        'request_id', v_b.id, 'number', v_b.number, 'plan_code', v_b.plan_code, 'period', v_b.period, 'extra_branches', v_b.extra_branches,
        'extra_users', v_b.extra_users, 'period_price', v_b.period_price, 'currency', v_b.currency, 'period_start', v_b.period_start,
        'period_end', v_b.period_end) end,
    'period_days', v_days, 'remaining_days', v_rem, 'current_value', v_cur, 'new_value', v_new, 'difference', v_diff,
    'period_price', round(coalesce(p_period_price, 0), 2), 'gross_due', round(v_gross, 2), 'credit_balance', round(v_bal, 2),
    'credit_used', round(v_used, 2), 'credit_earned', round(v_earned, 2), 'amount_due', round(v_gross - v_used, 2));
end $$;
revoke execute on function private.subscription_quote(uuid, text, int, int, text, text, numeric, timestamptz) from public, anon, authenticated;

-- ================================================================ private.is_platform_admin (ruling R1)
create or replace function private.is_platform_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select auth.uid() is not null and exists (select 1 from public.platform_admins a where a.user_id = auth.uid());
$$;
revoke execute on function private.is_platform_admin() from public, anon;
grant execute on function private.is_platform_admin() to authenticated;

-- ================================================================ storage: receipt images (decision F)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('subscription-receipts', 'subscription-receipts', false, 5242880, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do nothing;

drop policy if exists subscription_receipts_insert on storage.objects;
create policy subscription_receipts_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'subscription-receipts' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'settings.manage')
             else false end));
drop policy if exists subscription_receipts_select on storage.objects;
create policy subscription_receipts_select on storage.objects for select to authenticated
  using (bucket_id = 'subscription-receipts' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then (exists (select 1 from public.subscription_requests r
                            where r.company_id = ((storage.foldername(name))[1])::uuid and r.receipt_path = name)
                   or (select private.is_platform_admin()))   -- fix round 1 m9: evaluated once per statement
             else false end));

-- ================================================================ subscription_overview
create or replace function public.subscription_overview(p_company_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_c public.companies%rowtype;
  v_end timestamptz;
  v_state text;
  v_last public.subscription_requests%rowtype;
  v_q jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage', null, false);
  select c.* into v_c from public.companies c where c.id = p_company_id;

  v_end := case when v_c.status = 'trial' then v_c.trial_ends_at else coalesce(v_c.subscription_ends_at, v_c.trial_ends_at) end;
  v_state := case when v_c.status = 'suspended' then 'suspended'
                  when v_c.status = 'read_only' then 'read_only'
                  when now() < v_end then case when v_c.status = 'trial' then 'trial' else 'active' end
                  when now() < v_end + interval '3 days' then 'grace'
                  else 'read_only' end;

  select r.* into v_last from public.subscription_requests r
   where r.company_id = p_company_id and r.status = 'approved' order by r.decided_at desc, r.receipt_number desc limit 1;
  -- 10c: the current paid period (the basis of a change, decision I) from the one SQL copy of the rule
  v_q := private.subscription_quote(p_company_id, null, 0, 0, 'month', null, 0, now());

  return jsonb_build_object(
    -- 10c: the page computes the quote before sending (src/features/billing/proration.ts) from these
    'current', v_q -> 'current',
    'current_queued', v_q -> 'queued',
    'now', now(),   -- the clock of the page's quote (the days left are counted as the server counts them)
    'credit', jsonb_build_object(
      'balances', coalesce((select jsonb_agg(jsonb_build_object('currency', x.currency, 'balance', x.balance) order by x.currency)
                              from (select m.currency, sum(m.amount) as balance from public.company_credit_movements m
                                     where m.company_id = p_company_id group by m.currency) x), '[]'::jsonb),
      'movements', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
                      select m.id, m.amount, m.currency, m.reason, m.created_at, r.number as request_number
                        from public.company_credit_movements m join public.subscription_requests r on r.id = m.request_id
                       where m.company_id = p_company_id order by m.created_at desc limit 20) x), '[]'::jsonb)),
    'company', jsonb_build_object(
      'id', v_c.id, 'name', v_c.name, 'status', v_c.status, 'state', v_state, 'plan_code', v_c.plan_code,
      'trial_ends_at', v_c.trial_ends_at, 'subscription_ends_at', v_c.subscription_ends_at, 'ends_at', v_end,
      'write_until', v_end + interval '3 days',
      'reference_code', 'MZ-' || upper(left(replace(v_c.id::text, '-', ''), 8)),
      'max_branches', v_c.max_branches, 'max_users', v_c.max_users, 'max_terminals', v_c.max_terminals,
      'extra_branches', coalesce(v_last.extra_branches, 0), 'extra_users', coalesce(v_last.extra_users, 0)),
    'usage', jsonb_build_object(
      'branches', (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active),
      -- the seats rule of member_invite: active members + open (unexpired) invites
      'users', (select count(*) from public.company_members m
                 where m.company_id = p_company_id and m.status in ('active', 'invited')
                   and (m.user_id is not null or m.invite_expires_at > now())),
      'terminals', (select count(*) from public.pos_terminals t where t.company_id = p_company_id and t.status = 'active')),
    'plans', coalesce((select jsonb_agg(jsonb_build_object(
                'code', p.code, 'name', p.name, 'name_en', p.name_en, 'max_branches', p.max_branches, 'max_users', p.max_users,
                'max_terminals', p.max_terminals, 'price_monthly', p.price_monthly, 'price_yearly', p.price_yearly,
                'extra_branch_monthly', p.extra_branch_monthly, 'extra_user_monthly', p.extra_user_monthly, 'currency', p.currency)
              order by p.sort, p.code) from public.plans p where p.is_active), '[]'::jsonb),
    'methods', coalesce((select jsonb_agg(jsonb_build_object(
                'id', m.id, 'kind', m.kind, 'name_ar', m.name_ar, 'name_en', m.name_en, 'bank_name', m.bank_name,
                'account_holder', m.account_holder, 'account_number', m.account_number,
                'instructions_ar', m.instructions_ar, 'instructions_en', m.instructions_en)
              order by m.sort, m.name_ar) from private.payment_methods m where m.is_active), '[]'::jsonb),
    'whatsapp_number', (select s.whatsapp_number from private.platform_settings s where s.id),
    'requests', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc) from (
                select r.id, r.number, r.status, r.plan_code, r.period, r.extra_branches, r.extra_users, r.currency, r.total,
                       r.amount_paid, r.payment_method_name, r.transaction_no, r.transfer_date, r.reject_reason, r.receipt_number,
                       r.period_start, r.period_end, r.created_at, r.decided_at,
                       r.mode, r.period_price, r.quote, r.approved_quote   -- 10c
                  from public.subscription_requests r where r.company_id = p_company_id
                 order by r.created_at desc limit 20) x), '[]'::jsonb));
end $$;

-- ================================================================ subscription_request_submit
create or replace function public.subscription_request_submit(p_company_id uuid, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_payload, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_request uuid;
  v_plan public.plans%rowtype;
  v_period text;
  v_eb int := 0;
  v_eu int := 0;
  v_method private.payment_methods%rowtype;
  v_tx text;
  v_date date;
  v_amount numeric;
  v_path text;
  v_months int;
  v_total numeric;
  v_max_b int; v_max_u int; v_max_t int;
  v_prev public.subscription_requests%rowtype;
  v_seq bigint;
  v_id uuid := gen_random_uuid();
  v_number text;
  v_price numeric;      -- 10c: the full price of the terms for one period
  v_q jsonb;            -- 10c: the quote (decision J)
  v_due numeric;        -- 10c: null while the plan or period is invalid
begin
  perform private.authorize(p_company_id, 'settings.manage', null, false);   -- a read-only company can still pay
  perform private.hit('c:' || p_company_id::text || ':subreq', 10, 3600);

  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('request_id', 'plan_code', 'period', 'extra_branches', 'extra_users', 'payment_method_id', 'transaction_no',
                     'transfer_date', 'amount', 'receipt_path') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  begin
    if jsonb_typeof(v_p -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (v_p ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise the company's requests (one pending at a time) and replays; the approve RPC takes this row first too
  perform 1 from public.companies c where c.id = p_company_id for no key update;
  select r.* into v_prev from public.subscription_requests r where r.company_id = p_company_id and r.request_id = v_request;
  if found then
    return jsonb_build_object('id', v_prev.id, 'number', v_prev.number, 'status', v_prev.status, 'total', v_prev.total,
                              'currency', v_prev.currency, 'amount_paid', v_prev.amount_paid, 'plan_code', v_prev.plan_code,
                              'period', v_prev.period, 'replayed', true, 'mode', v_prev.mode, 'amount_due', v_prev.total,
                              'quote', v_prev.quote);
  end if;

  -- ---------------------------------------------------------------- validation
  if jsonb_typeof(v_p -> 'plan_code') = 'string' then
    select p.* into v_plan from public.plans p where p.code = v_p ->> 'plan_code' and p.is_active;
  end if;
  if v_plan.code is null then
    v_errors := v_errors || jsonb_build_object('field', 'plan_code', 'code', 'invalid');
  end if;

  v_period := case when jsonb_typeof(v_p -> 'period') = 'string' then v_p ->> 'period' end;
  if v_period is null or v_period not in ('month', 'year') then
    v_errors := v_errors || jsonb_build_object('field', 'period', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(v_p -> 'extra_branches'), 'null') <> 'null' then
    if jsonb_typeof(v_p -> 'extra_branches') = 'number' and (v_p ->> 'extra_branches')::numeric = trunc((v_p ->> 'extra_branches')::numeric)
       and (v_p ->> 'extra_branches')::numeric between 0 and 100 then
      v_eb := (v_p ->> 'extra_branches')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'extra_branches', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(v_p -> 'extra_users'), 'null') <> 'null' then
    if jsonb_typeof(v_p -> 'extra_users') = 'number' and (v_p ->> 'extra_users')::numeric = trunc((v_p ->> 'extra_users')::numeric)
       and (v_p ->> 'extra_users')::numeric between 0 and 500 then
      v_eu := (v_p ->> 'extra_users')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'extra_users', 'code', 'invalid');
    end if;
  end if;
  if v_plan.code is not null then
    if v_eb > 0 and v_plan.extra_branch_monthly is null then
      v_errors := v_errors || jsonb_build_object('field', 'extra_branches', 'code', 'not_offered');
    end if;
    if v_eu > 0 and (v_plan.max_users is null or v_plan.extra_user_monthly is null) then
      v_errors := v_errors || jsonb_build_object('field', 'extra_users', 'code', 'not_offered');
    end if;
  end if;

  -- 10c: the price and the quote (decisions I, J), before the payment keys: nothing is paid when the amount due is 0
  if v_plan.code is not null and v_period in ('month', 'year') then
    v_months := case when v_period = 'year' then 12 else 1 end;
    v_price := round(case when v_period = 'year' then coalesce(v_plan.price_yearly, v_plan.price_monthly * 12) else v_plan.price_monthly end
                     + (v_eb * coalesce(v_plan.extra_branch_monthly, 0) + v_eu * coalesce(v_plan.extra_user_monthly, 0)) * v_months, 2);
    v_q := private.subscription_quote(p_company_id, v_plan.code, v_eb, v_eu, v_period, v_plan.currency, v_price, now());
    if v_q ->> 'mode' = 'change' then
      if (v_q ->> 'queued')::boolean then
        v_errors := v_errors || jsonb_build_object('field', 'plan_code', 'code', 'renewal_queued');
      elsif v_q -> 'current' ->> 'currency' <> v_plan.currency then
        v_errors := v_errors || jsonb_build_object('field', 'plan_code', 'code', 'currency_mismatch');
      elsif v_q -> 'current' ->> 'period' <> v_period then
        v_errors := v_errors || jsonb_build_object('field', 'period', 'code', 'change_basis');
      end if;
    end if;
    v_due := (v_q ->> 'amount_due')::numeric;
  end if;

  if v_due = 0 then
    -- 10c: nothing to pay (a downgrade, or the credit covers it): no transfer, so the payment keys must be absent or null
    foreach v_key in array array['amount', 'payment_method_id', 'receipt_path', 'transaction_no', 'transfer_date'] loop
      if coalesce(jsonb_typeof(v_p -> v_key), 'null') <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_needed');
      end if;
    end loop;
  else
    begin
      if jsonb_typeof(v_p -> 'payment_method_id') is distinct from 'string' then raise exception 'x'; end if;
      select m.* into v_method from private.payment_methods m where m.id = (v_p ->> 'payment_method_id')::uuid and m.is_active;
      if v_method.id is null then raise exception 'x'; end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'payment_method_id', 'code', 'invalid');
    end;

    v_tx := case when jsonb_typeof(v_p -> 'transaction_no') = 'string' then private.trim_ws(v_p ->> 'transaction_no') end;
    if v_tx is null or v_tx = '' then
      v_errors := v_errors || jsonb_build_object('field', 'transaction_no', 'code', 'required');
    elsif char_length(v_tx) > 100 then
      v_errors := v_errors || jsonb_build_object('field', 'transaction_no', 'code', 'too_long');
    end if;

    begin
      if jsonb_typeof(v_p -> 'transfer_date') is distinct from 'string' or (v_p ->> 'transfer_date') !~ '^\d{4}-\d{2}-\d{2}$' then
        raise exception 'x';
      end if;
      v_date := (v_p ->> 'transfer_date')::date;
      if v_date < current_date - 366 or v_date > current_date + 1 then raise exception 'x'; end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'transfer_date', 'code', 'invalid');
    end;

    if jsonb_typeof(v_p -> 'amount') = 'number' and (v_p ->> 'amount')::numeric > 0 and (v_p ->> 'amount')::numeric < 1000000000000
       and (v_p ->> 'amount')::numeric = round((v_p ->> 'amount')::numeric, 2) then
      v_amount := (v_p ->> 'amount')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    end if;

    v_path := case when jsonb_typeof(v_p -> 'receipt_path') = 'string' then v_p ->> 'receipt_path' end;
    if v_path is null or v_path = '' then
      v_errors := v_errors || jsonb_build_object('field', 'receipt_path', 'code', 'required');
    elsif char_length(v_path) > 500 or v_path not like p_company_id::text || '/%' or position('..' in v_path) > 0 then
      v_errors := v_errors || jsonb_build_object('field', 'receipt_path', 'code', 'invalid');
    elsif not exists (select 1 from storage.objects o where o.bucket_id = 'subscription-receipts' and o.name = v_path) then
      v_errors := v_errors || jsonb_build_object('field', 'receipt_path', 'code', 'not_found');
    end if;
  end if;

  -- the limits this request grants must cover what the company already uses (a downgrade first stops branches / members)
  if v_plan.code is not null then
    v_max_b := v_plan.max_branches + v_eb;
    v_max_u := case when v_plan.max_users is null then null else v_plan.max_users + v_eu end;
    v_max_t := case when v_plan.max_terminals is null then null else v_plan.max_terminals + v_eb end;   -- ruling R3
    if (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) > v_max_b then
      v_errors := v_errors || jsonb_build_object('field', 'extra_branches', 'code', 'below_usage');
    end if;
    if v_max_u is not null
       and (select count(*) from public.company_members m
             where m.company_id = p_company_id and m.status in ('active', 'invited')
               and (m.user_id is not null or m.invite_expires_at > now())) > v_max_u then
      v_errors := v_errors || jsonb_build_object('field', 'extra_users', 'code', 'below_usage');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select r.* into v_prev from public.subscription_requests r where r.company_id = p_company_id and r.status = 'pending';
  if found then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'status', 'reason', 'pending_exists', 'number', v_prev.number)::text;
  end if;

  -- ---------------------------------------------------------------- price (decision B), frozen on the row
  -- 10c: total = the amount DUE now (decision J); the full period price is period_price
  v_total := v_due;

  update private.platform_settings s set request_seq = s.request_seq + 1 where s.id returning s.request_seq into v_seq;
  v_number := 'SR-' || lpad(v_seq::text, 6, '0');

  insert into public.subscription_requests (id, company_id, number, request_id, status, plan_code, period, extra_branches, extra_users,
    currency, plan_price, extra_branch_price, extra_user_price, mode, base_request_id, period_price, quote, total, max_branches, max_users,
    max_terminals, payment_method_id, payment_method_name, transaction_no, transfer_date, amount_paid, receipt_path, created_by)
  values (v_id, p_company_id, v_number, v_request, 'pending', v_plan.code, v_period, v_eb, v_eu, v_plan.currency,
    case when v_period = 'year' then coalesce(v_plan.price_yearly, v_plan.price_monthly * 12) else v_plan.price_monthly end,
    coalesce(v_plan.extra_branch_monthly, 0), coalesce(v_plan.extra_user_monthly, 0),
    v_q ->> 'mode', case when v_q ->> 'mode' = 'change' then (v_q -> 'current' ->> 'request_id')::uuid end, v_price, v_q,   -- 10c
    v_total, v_max_b, v_max_u, v_max_t,
    v_method.id, v_method.name_ar, v_tx, v_date, coalesce(v_amount, 0), v_path, auth.uid());

  perform private.audit_event(p_company_id, 'subscription_request_submit', 'subscription_requests', v_id, v_number,
    jsonb_build_object('plan_code', v_plan.code, 'period', v_period, 'extra_branches', v_eb, 'extra_users', v_eu, 'total', v_total,
                       'amount_paid', coalesce(v_amount, 0), 'transaction_no', v_tx, 'mode', v_q ->> 'mode', 'period_price', v_price,
                       'quote', v_q));

  return jsonb_build_object('id', v_id, 'number', v_number, 'status', 'pending', 'total', v_total, 'currency', v_plan.currency,
                            'amount_paid', coalesce(v_amount, 0), 'plan_code', v_plan.code, 'period', v_period, 'replayed', false,
                            'mode', v_q ->> 'mode', 'amount_due', v_total, 'quote', v_q);   -- 10c
end $$;

-- ================================================================ admin_billing_overview
create or replace function public.admin_billing_overview()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  return jsonb_build_object(
    'plans', coalesce((select jsonb_agg(jsonb_build_object(
                'code', p.code, 'name', p.name, 'name_en', p.name_en, 'max_branches', p.max_branches, 'max_users', p.max_users,
                'max_terminals', p.max_terminals, 'price_monthly', p.price_monthly, 'price_yearly', p.price_yearly,
                'extra_branch_monthly', p.extra_branch_monthly, 'extra_user_monthly', p.extra_user_monthly, 'currency', p.currency,
                'is_active', p.is_active, 'sort', p.sort) order by p.sort, p.code) from public.plans p), '[]'::jsonb),
    'methods', coalesce((select jsonb_agg(to_jsonb(m) - 'created_by' - 'updated_by' order by m.sort, m.name_ar)
                from private.payment_methods m), '[]'::jsonb),
    'settings', (select jsonb_build_object('whatsapp_number', s.whatsapp_number) from private.platform_settings s where s.id),
    'pending_count', (select count(*) from public.subscription_requests r where r.status = 'pending'),
    -- 10c (decision L): every company holding (or having held) a credit: the balance per currency and its last 10 movements
    'credits', coalesce((select jsonb_agg(to_jsonb(x) order by x.company_name, x.company_id, x.currency) from (
        select m.company_id, c.name as company_name, m.currency, sum(m.amount) as balance,
               (select jsonb_agg(to_jsonb(y) order by y.created_at desc) from (
                  select z.amount, z.reason, z.created_at, q.number as request_number
                    from public.company_credit_movements z join public.subscription_requests q on q.id = z.request_id
                   where z.company_id = m.company_id and z.currency = m.currency order by z.created_at desc limit 10) y) as movements
          from public.company_credit_movements m join public.companies c on c.id = m.company_id
         group by m.company_id, c.name, m.currency
         order by c.name, m.company_id, m.currency limit 200) x), '[]'::jsonb),
    -- (fix round 1, m7) more than 200 company/currency balances: the list above is cut
    'credits_truncated', (select count(*) > 200 from (select 1 from public.company_credit_movements m group by m.company_id, m.currency) g));
end $$;

-- ================================================================ admin_subscription_requests
create or replace function public.admin_subscription_requests(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_status text;
  v_id uuid;
  v_limit int;
  v_offset int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    v_status := nullif(v_f ->> 'status', '');
    v_id := nullif(v_f ->> 'request_id', '')::uuid;
    v_limit := coalesce((v_f ->> 'limit')::int, 50);
    v_offset := coalesce((v_f ->> 'offset')::int, 0);
    if v_limit < 1 or v_limit > 100 or v_offset < 0 or v_offset > 100000
       or (v_status is not null and v_status not in ('pending', 'approved', 'rejected')) then
      raise exception 'x';
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end;

  return jsonb_build_object(
    'pending_count', (select count(*) from public.subscription_requests r where r.status = 'pending'),
    'items', coalesce((select jsonb_agg(to_jsonb(x) order by x.ord) from (
      select row_number() over (order by (r.status <> 'pending'),
                                         case when r.status = 'pending' then r.created_at end asc,
                                         r.created_at desc, r.id) as ord,
             r.id, r.number, r.status, r.plan_code, p.name as plan_name, r.period, r.extra_branches, r.extra_users, r.currency,
             r.plan_price, r.extra_branch_price, r.extra_user_price, r.total, r.max_branches, r.max_users, r.max_terminals,
             r.payment_method_name, r.transaction_no, r.transfer_date, r.amount_paid, r.receipt_path, r.reject_reason, r.admin_note,
             r.receipt_number, r.period_start, r.period_end, r.created_at, r.decided_at,
             r.company_id, c.name as company_name, c.status as company_status,
             'MZ-' || upper(left(replace(c.id::text, '-', ''), 8)) as reference_code,
             -- 10c: the mode, the submit quote, the approval quote, what approving NOW would compute, the company's credit, the base
             r.mode, r.period_price, r.quote, r.approved_quote, b.number as base_number,
             qn.q as quote_now,
             -- (fix round 1, m3) the approve RPC's status/stale rule, evaluated now: approving would be refused
             (qn.q is not null and (qn.q ->> 'mode' <> r.mode
               or (r.mode = 'change' and ((qn.q -> 'current' ->> 'request_id')::uuid is distinct from r.base_request_id
                                          or (qn.q ->> 'queued')::boolean))
               or (r.amount_paid = 0 and (qn.q ->> 'amount_due')::numeric > 0))) as stale_now,
             coalesce((select sum(m.amount) from public.company_credit_movements m
                        where m.company_id = r.company_id and m.currency = r.currency), 0) as credit_balance
        from public.subscription_requests r
        join public.companies c on c.id = r.company_id
        join public.plans p on p.code = r.plan_code
        left join public.subscription_requests b on b.id = r.base_request_id
        left join lateral (select private.subscription_quote(r.company_id, r.plan_code, r.extra_branches, r.extra_users, r.period, r.currency,
                                                             r.period_price, now()) as q where r.status = 'pending') qn on true
       where (v_status is null or r.status = v_status) and (v_id is null or r.id = v_id)
       order by (r.status <> 'pending'), case when r.status = 'pending' then r.created_at end asc, r.created_at desc, r.id
       limit v_limit offset v_offset) x), '[]'::jsonb));
end $$;

-- ================================================================ admin_subscription_request_approve
create or replace function public.admin_subscription_request_approve(p_request_id uuid, p_note text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_company uuid;
  v_c public.companies%rowtype;
  v_r public.subscription_requests%rowtype;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_cur timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_event text;
  v_seq bigint;
  v_receipt text;
  v_q jsonb;              -- 10c: the quote recomputed now (decision K)
  v_base public.subscription_requests%rowtype;
  v_used numeric;
  v_earned numeric;
  v_balance numeric;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'note', 'code', 'too_long')))::text;
  end if;

  -- company row first, then the request (the order of subscription_request_submit)
  select r.company_id into v_company from public.subscription_requests r where r.id = p_request_id;
  if v_company is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'request_id')::text;
  end if;
  select c.* into v_c from public.companies c where c.id = v_company for update;
  select r.* into v_r from public.subscription_requests r where r.id = p_request_id for update;
  if v_r.status <> 'pending' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'not_pending')))::text;
  end if;

  v_cur := case when v_c.status = 'trial' then v_c.trial_ends_at else coalesce(v_c.subscription_ends_at, v_c.trial_ends_at) end;
  v_start := greatest(now(), v_cur);
  v_end := v_start + make_interval(months => case when v_r.period = 'year' then 12 else 1 end);
  -- fix round 1 (m3): the limits granted must still cover what the company uses now (a branch or a member may have been added since the
  -- request was sent); otherwise the approval would set limits under the usage. The admin refuses it and the owner sends a new request.
  if (select count(*) from public.branches b where b.company_id = v_company and b.is_active) > v_r.max_branches then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'extra_branches', 'code', 'below_usage')))::text;
  end if;
  if v_r.max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = v_company and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) > v_r.max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'extra_users', 'code', 'below_usage')))::text;
  end if;

  v_event := case when v_c.plan_code is null or v_c.status in ('trial', 'read_only') or v_cur <= now() or v_c.plan_code <> v_r.plan_code
                  then 'activated' else 'extended' end;

  -- 10c (decision K): recompute the quote now, under the company lock (the credit balance cannot move under us). A change must still
  -- find its base as the current paid period with nothing queued after it; a renew must still be a renew.
  v_q := private.subscription_quote(v_company, v_r.plan_code, v_r.extra_branches, v_r.extra_users, v_r.period, v_r.currency,
                                    v_r.period_price, now());
  -- (fix round 1, m2) a request sent with nothing to pay (no transfer) cannot be approved if something is due now
  if v_q ->> 'mode' <> v_r.mode
     or (v_r.mode = 'change' and ((v_q -> 'current' ->> 'request_id')::uuid is distinct from v_r.base_request_id
                                  or (v_q ->> 'queued')::boolean))
     or (v_r.amount_paid = 0 and (v_q ->> 'amount_due')::numeric > 0) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'stale')))::text;
  end if;
  if v_r.mode = 'change' then
    -- new terms inside the current period: the end does not move, the limits apply now
    select b.* into v_base from public.subscription_requests b where b.id = v_r.base_request_id;
    v_start := v_base.period_start;
    v_end := v_base.period_end;
    v_event := 'activated';
  end if;
  v_used := (v_q ->> 'credit_used')::numeric;
  v_earned := (v_q ->> 'credit_earned')::numeric;

  update public.companies c
     set status = case when c.status = 'suspended' then 'suspended' else 'active' end,
         plan_code = v_r.plan_code, subscription_ends_at = v_end,
         max_branches = v_r.max_branches, max_users = v_r.max_users, max_terminals = v_r.max_terminals,
         updated_at = now(), updated_by = auth.uid()
   where c.id = v_company;

  update private.platform_settings s set receipt_seq = s.receipt_seq + 1 where s.id returning s.receipt_seq into v_seq;
  v_receipt := 'SUBR-' || lpad(v_seq::text, 6, '0');

  update public.subscription_requests r
     set status = 'approved', receipt_number = v_receipt, period_start = v_start, period_end = v_end, admin_note = v_note,
         approved_quote = v_q,   -- 10c
         decided_at = now(), decided_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where r.id = p_request_id;

  -- 10c (decision L): the credit movements of this approval; the company row is locked, so the balance read above is the balance now
  if v_used > 0 then
    insert into public.company_credit_movements (company_id, request_id, currency, amount, reason, created_by)
    values (v_company, p_request_id, v_r.currency, -v_used, 'applied', auth.uid());
  end if;
  if v_earned > 0 then
    insert into public.company_credit_movements (company_id, request_id, currency, amount, reason, created_by)
    values (v_company, p_request_id, v_r.currency, v_earned, 'downgrade', auth.uid());
  end if;
  v_balance := coalesce((select sum(m.amount) from public.company_credit_movements m
                          where m.company_id = v_company and m.currency = v_r.currency), 0);
  if v_balance < 0 then
    raise exception 'company credit below zero for %', v_company;   -- unreachable under the company lock; never silently negative
  end if;

  insert into public.subscription_events (company_id, event, plan_code, period_start, period_end, amount, payment_note, request_id, created_by)
  values (v_company, v_event, v_r.plan_code, v_start::date, v_end::date, v_r.amount_paid,
          left(concat_ws(' · ', v_r.number, v_r.payment_method_name, v_r.transaction_no,
                         v_r.mode || ' due ' || ((v_q ->> 'amount_due')::numeric(20,2))::text,
                         case when v_used > 0 then 'credit -' || v_used::numeric(20,2)::text end,
                         case when v_earned > 0 then 'credit +' || v_earned::numeric(20,2)::text end, v_note), 500),
          p_request_id, auth.uid());

  perform private.audit_event(v_company, 'subscription_request_approve', 'subscription_requests', p_request_id, v_r.number,
    jsonb_build_object('event', v_event, 'receipt_number', v_receipt, 'plan_code', v_r.plan_code, 'period_start', v_start,
                       'period_end', v_end, 'amount_paid', v_r.amount_paid, 'max_branches', v_r.max_branches, 'max_users', v_r.max_users,
                       'mode', v_r.mode, 'submitted_due', v_r.total, 'quote', v_q, 'credit_balance', v_balance));

  return jsonb_build_object('id', p_request_id, 'number', v_r.number, 'status', 'approved', 'receipt_number', v_receipt,
    'event', v_event, 'company_id', v_company, 'company_name', v_c.name, 'plan_code', v_r.plan_code, 'period', v_r.period,
    'period_start', v_start, 'period_end', v_end, 'amount_paid', v_r.amount_paid, 'currency', v_r.currency,
    'payment_method_name', v_r.payment_method_name, 'transaction_no', v_r.transaction_no,
    -- 10c
    'mode', v_r.mode, 'submitted_due', round(v_r.total, 2), 'amount_due', (v_q ->> 'amount_due')::numeric, 'credit_used', v_used,
    'credit_earned', v_earned, 'credit_balance', round(v_balance, 2), 'quote', v_q);
end $$;

-- ================================================================ admin_subscription_request_reject
create or replace function public.admin_subscription_request_reject(p_request_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_company uuid;
  v_r public.subscription_requests%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if v_reason is null or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason',
        'code', case when v_reason is null then 'required' else 'too_long' end)))::text;
  end if;

  select r.company_id into v_company from public.subscription_requests r where r.id = p_request_id;
  if v_company is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'request_id')::text;
  end if;
  perform 1 from public.companies c where c.id = v_company for no key update;
  select r.* into v_r from public.subscription_requests r where r.id = p_request_id for update;
  if v_r.status <> 'pending' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'status', 'code', 'not_pending')))::text;
  end if;

  update public.subscription_requests r
     set status = 'rejected', reject_reason = v_reason, decided_at = now(), decided_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where r.id = p_request_id;
  perform private.audit_event(v_company, 'subscription_request_reject', 'subscription_requests', p_request_id, v_r.number,
    jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', p_request_id, 'number', v_r.number, 'status', 'rejected', 'reject_reason', v_reason);
end $$;

-- ================================================================ admin_plan_upsert
-- p_plan: {code (^[a-z][a-z0-9_]{1,29}$), name, name_en?, max_branches, max_terminals?, max_users?, price_monthly, price_yearly?,
-- extra_branch_monthly?, extra_user_monthly?, currency (USD|SDG), is_active?, sort?}. A missing optional key keeps the stored value on an
-- update (json null clears it); a new plan needs code, name, max_branches and price_monthly.
create or replace function public.admin_plan_upsert(p_plan jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_plan, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_old public.plans%rowtype;
  v_new public.plans%rowtype;
  v_code text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'plan', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('code', 'name', 'name_en', 'max_branches', 'max_terminals', 'max_users', 'price_monthly', 'price_yearly',
                     'extra_branch_monthly', 'extra_user_monthly', 'currency', 'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  v_code := case when jsonb_typeof(v_p -> 'code') = 'string' then v_p ->> 'code' end;
  if v_code is null or v_code !~ '^[a-z][a-z0-9_]{1,29}$' then
    v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
  end if;
  select p.* into v_old from public.plans p where p.code = v_code for update;
  v_new := v_old;
  v_new.code := v_code;

  if v_p ? 'name' or v_old.code is null then
    if jsonb_typeof(v_p -> 'name') = 'string' and char_length(btrim(v_p ->> 'name')) between 1 and 120 then
      v_new.name := btrim(v_p ->> 'name');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'name_en' then
    if jsonb_typeof(v_p -> 'name_en') = 'null' or (v_p ->> 'name_en') = '' then v_new.name_en := null;
    elsif jsonb_typeof(v_p -> 'name_en') = 'string' and char_length(v_p ->> 'name_en') <= 120 then v_new.name_en := btrim(v_p ->> 'name_en');
    else v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'max_branches' or v_old.code is null then
    if jsonb_typeof(v_p -> 'max_branches') = 'number' and (v_p ->> 'max_branches')::numeric = trunc((v_p ->> 'max_branches')::numeric)
       and (v_p ->> 'max_branches')::numeric between 1 and 1000 then
      v_new.max_branches := (v_p ->> 'max_branches')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_branches', 'code', 'invalid');
    end if;
  end if;
  -- optional counts: json null = unlimited
  foreach v_key in array array['max_terminals', 'max_users'] loop
    if v_p ? v_key then
      if jsonb_typeof(v_p -> v_key) = 'null' then
        if v_key = 'max_terminals' then v_new.max_terminals := null; else v_new.max_users := null; end if;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric = trunc((v_p ->> v_key)::numeric)
            and (v_p ->> v_key)::numeric between 1 and 100000 then
        if v_key = 'max_terminals' then v_new.max_terminals := (v_p ->> v_key)::int; else v_new.max_users := (v_p ->> v_key)::int; end if;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  -- prices: >= 0, < 1e9, at most 2 decimals; price_monthly required, the others json null = unset
  foreach v_key in array array['price_monthly', 'price_yearly', 'extra_branch_monthly', 'extra_user_monthly'] loop
    if v_p ? v_key or (v_key = 'price_monthly' and v_old.code is null) then
      if jsonb_typeof(v_p -> v_key) = 'null' and v_key <> 'price_monthly' then
        case v_key when 'price_yearly' then v_new.price_yearly := null;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := null;
                   else v_new.extra_user_monthly := null; end case;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric >= 0 and (v_p ->> v_key)::numeric < 1000000000
            and (v_p ->> v_key)::numeric = round((v_p ->> v_key)::numeric, 2) then
        case v_key when 'price_monthly' then v_new.price_monthly := (v_p ->> v_key)::numeric;
                   when 'price_yearly' then v_new.price_yearly := (v_p ->> v_key)::numeric;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := (v_p ->> v_key)::numeric;
                   else v_new.extra_user_monthly := (v_p ->> v_key)::numeric; end case;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  if v_p ? 'currency' or v_old.code is null then
    if coalesce(v_p ->> 'currency', 'USD') in ('USD', 'SDG') and coalesce(jsonb_typeof(v_p -> 'currency'), 'string') = 'string' then
      v_new.currency := coalesce(v_p ->> 'currency', 'USD');
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_old.code is null then
    insert into public.plans (code, name, name_en, max_branches, max_terminals, max_users, price_monthly, price_yearly,
                              extra_branch_monthly, extra_user_monthly, currency, is_active, sort)
    values (v_new.code, v_new.name, v_new.name_en, v_new.max_branches, v_new.max_terminals, v_new.max_users, v_new.price_monthly,
            v_new.price_yearly, v_new.extra_branch_monthly, v_new.extra_user_monthly, v_new.currency, coalesce(v_new.is_active, true),
            coalesce(v_new.sort, 0));
  else
    update public.plans p
       set name = v_new.name, name_en = v_new.name_en, max_branches = v_new.max_branches, max_terminals = v_new.max_terminals,
           max_users = v_new.max_users, price_monthly = v_new.price_monthly, price_yearly = v_new.price_yearly,
           extra_branch_monthly = v_new.extra_branch_monthly, extra_user_monthly = v_new.extra_user_monthly, currency = v_new.currency,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now()
     where p.code = v_code;
  end if;
  select p.* into v_new from public.plans p where p.code = v_code;
  perform private.audit_event(null, 'plan_upsert', 'plans', null, v_code,
    jsonb_build_object('old', case when v_old.code is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return to_jsonb(v_new);
end $$;

-- ================================================================ admin_payment_method_upsert
-- p_method: {id? (update), name_ar, name_en?, bank_name?, account_holder?, account_number?, instructions_ar?, instructions_en?, is_active?,
-- sort?}. Text keys: json null or '' clears (name_ar required). Unknown id = NOT_FOUND.
create or replace function public.admin_payment_method_upsert(p_method jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_method, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_id uuid;
  v_old private.payment_methods%rowtype;
  v_new private.payment_methods%rowtype;
  v_txt text;
  v_max int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'method', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('id', 'name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en',
                     'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_p -> 'id'), 'null') <> 'null' then
    begin
      v_id := (v_p ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select m.* into v_old from private.payment_methods m where m.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'id')::text;
    end if;
  end if;
  v_new := v_old;

  foreach v_key in array array['name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en'] loop
    if v_p ? v_key or (v_key = 'name_ar' and v_id is null) then
      v_max := case when v_key like 'instructions%' then 1000 when v_key = 'account_number' then 60 else 120 end;
      if coalesce(jsonb_typeof(v_p -> v_key), 'null') = 'null' then
        v_txt := null;
      elsif jsonb_typeof(v_p -> v_key) = 'string' then
        v_txt := nullif(private.trim_ws(v_p ->> v_key), '');
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
        continue;
      end if;
      if (v_key = 'name_ar' and v_txt is null) or char_length(coalesce(v_txt, '')) > v_max then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', case when v_txt is null then 'required' else 'too_long' end);
        continue;
      end if;
      case v_key when 'name_ar' then v_new.name_ar := v_txt; when 'name_en' then v_new.name_en := v_txt;
                 when 'bank_name' then v_new.bank_name := v_txt; when 'account_holder' then v_new.account_holder := v_txt;
                 when 'account_number' then v_new.account_number := v_txt; when 'instructions_ar' then v_new.instructions_ar := v_txt;
                 else v_new.instructions_en := v_txt; end case;
    end if;
  end loop;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into private.payment_methods (name_ar, name_en, bank_name, account_holder, account_number, instructions_ar, instructions_en,
                                         is_active, sort, created_by, updated_by)
    values (v_new.name_ar, v_new.name_en, v_new.bank_name, v_new.account_holder, v_new.account_number, v_new.instructions_ar,
            v_new.instructions_en, coalesce(v_new.is_active, true), coalesce(v_new.sort, 0), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update private.payment_methods m
       set name_ar = v_new.name_ar, name_en = v_new.name_en, bank_name = v_new.bank_name, account_holder = v_new.account_holder,
           account_number = v_new.account_number, instructions_ar = v_new.instructions_ar, instructions_en = v_new.instructions_en,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now(), updated_by = auth.uid()
     where m.id = v_id;
  end if;
  select m.* into v_new from private.payment_methods m where m.id = v_id;
  perform private.audit_event(null, 'payment_method_upsert', 'payment_methods', v_id, null,
    jsonb_build_object('old', case when v_old.id is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return to_jsonb(v_new) - 'created_by' - 'updated_by';
end $$;

-- ================================================================ admin_platform_settings_set
-- p_settings: {whatsapp_number: '+2499..' | null}. Digits 8..15 after removing spaces and dashes, an optional leading '+'.
create or replace function public.admin_platform_settings_set(p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_p jsonb := coalesce(p_settings, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_wa text;
  v_old text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'settings', 'code', 'invalid')))::text;
  end if;
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key <> 'whatsapp_number' then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_p -> 'whatsapp_number'), 'null') <> 'null' then
    v_wa := regexp_replace(coalesce(v_p ->> 'whatsapp_number', ''), '[[:space:]-]', '', 'g');
    if jsonb_typeof(v_p -> 'whatsapp_number') <> 'string' or v_wa !~ '^\+?[0-9]{8,15}$' then
      v_errors := v_errors || jsonb_build_object('field', 'whatsapp_number', 'code', 'invalid');
    end if;
    v_wa := nullif(v_wa, '');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select s.whatsapp_number into v_old from private.platform_settings s where s.id for update;
  if v_p ? 'whatsapp_number' then
    update private.platform_settings s set whatsapp_number = v_wa, updated_at = now(), updated_by = auth.uid() where s.id;
  end if;
  perform private.audit_event(null, 'platform_settings_set', 'platform_settings', null, null,
    jsonb_build_object('old', jsonb_build_object('whatsapp_number', v_old), 'new', jsonb_build_object('whatsapp_number', v_wa)));
  return (select jsonb_build_object('whatsapp_number', s.whatsapp_number) from private.platform_settings s where s.id);
end $$;

-- ================================================================ grants (only the functions created here)
revoke execute on function public.subscription_overview(uuid) from public, anon;
revoke execute on function public.subscription_request_submit(uuid, jsonb) from public, anon;
revoke execute on function public.admin_billing_overview() from public, anon;
revoke execute on function public.admin_subscription_requests(jsonb) from public, anon;
revoke execute on function public.admin_subscription_request_approve(uuid, text) from public, anon;
revoke execute on function public.admin_subscription_request_reject(uuid, text) from public, anon;
revoke execute on function public.admin_plan_upsert(jsonb) from public, anon;
revoke execute on function public.admin_payment_method_upsert(jsonb) from public, anon;
revoke execute on function public.admin_platform_settings_set(jsonb) from public, anon;

grant execute on function public.subscription_overview(uuid) to authenticated;
grant execute on function public.subscription_request_submit(uuid, jsonb) to authenticated;
grant execute on function public.admin_billing_overview() to authenticated;
grant execute on function public.admin_subscription_requests(jsonb) to authenticated;
grant execute on function public.admin_subscription_request_approve(uuid, text) to authenticated;
grant execute on function public.admin_subscription_request_reject(uuid, text) to authenticated;
grant execute on function public.admin_plan_upsert(jsonb) to authenticated;
grant execute on function public.admin_payment_method_upsert(jsonb) to authenticated;
grant execute on function public.admin_platform_settings_set(jsonb) to authenticated;
