-- T004 Task 6: the POS on the server (TRD 04 §3-§6, PRD 04): shifts and the cash drawer, the device's reference data (pos_bootstrap / pos_delta), the
-- idempotent upload of device documents (pos_sync) and the review of what could not post (sync_issues, sync_issue_resolve).
--
-- Decisions taken here (documented in docs/trd/03-rpc-catalog.md §7):
--   * A device invoice posts through the SAME engine as the back office: public.sales_invoice_post becomes a thin wrapper around
--     private.sales_invoice_post_core(company, invoice, approval, p_pos). p_pos null = the back-office path, unchanged. p_pos = {member_id, number,
--     approver_member_id?}: the caller (pos_sync / sync_issue_resolve) has judged the device and the cashier; the invoice keeps the DEVICE number
--     (<terminal code>-<6+ digits>) and a missing discount / credit approval is a warning (DISCOUNT_UNAPPROVED / CREDIT_UNAPPROVED) that opens a sync_issue
--     for review instead of a refusal (TRD 04 §4: the sale happened and the money was taken).
--   * sales_invoices.id = the device client_uuid (TRD 04 §5): a resend is a duplicate, never a second invoice.
--   * Every document of a batch runs in its own subtransaction: one bad document is 'rejected' (a sync_issue keeps its payload) and the rest posts.
--   * POS returns are not uploaded by pos_sync in this version (type 'return' = rejected): a return is made online (sales_return_post).
--   * The drawer: a shift is opened and closed on the terminal; cash movements in/out change only the drawer (no journal entry: the cash stays in the same box).
--     Expected cash = opening + SDG cash taken by the shift's invoices (net of the change) - the SDG change of dollar payments + in - out. The close posts the
--     difference counted - expected to the drawer box against cash_over_short (source 'pos_shift').
--   * pos_delta finds changed items through private.pos_item_touches (a row per item, stamped by triggers on the item tables, deletions included).

-- ================================================================ shifts
create table public.pos_shifts (
  id                   uuid primary key,                                    -- the device client_uuid
  company_id           uuid not null references public.companies (id) on delete restrict,
  branch_id            uuid not null,
  terminal_id          uuid not null,
  cash_account_id      uuid not null,                                       -- the drawer: the branch SDG cash box
  cashier_member_id    uuid not null,
  status               text not null default 'open' check (status in ('open', 'closed')),
  opened_at            timestamptz not null,
  opening_cash         numeric(20, 2) not null check (opening_cash >= 0),
  closed_at            timestamptz,
  closed_by_member_id  uuid,
  counted_cash         numeric(20, 2) check (counted_cash >= 0),
  expected_cash        numeric(20, 2),
  device_expected_cash numeric(20, 2),
  over_short_entry_id  uuid,
  created_at           timestamptz not null default now(),
  created_by           uuid,
  updated_at           timestamptz not null default now(),
  updated_by           uuid,
  unique (company_id, id),
  check (status = 'open' or (closed_at is not null and counted_cash is not null and expected_cash is not null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, terminal_id) references public.pos_terminals (company_id, id) on delete restrict,
  foreign key (company_id, cash_account_id) references public.cash_accounts (company_id, id) on delete restrict,
  foreign key (company_id, cashier_member_id) references public.company_members (company_id, id) on delete restrict,
  foreign key (company_id, closed_by_member_id) references public.company_members (company_id, id) on delete restrict,
  foreign key (company_id, over_short_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create unique index pos_shifts_one_open_uq on public.pos_shifts (company_id, terminal_id) where status = 'open';
create index pos_shifts_branch_idx on public.pos_shifts (company_id, branch_id, opened_at);
create index pos_shifts_terminal_idx on public.pos_shifts (company_id, terminal_id);
create index pos_shifts_cash_idx on public.pos_shifts (company_id, cash_account_id);
create index pos_shifts_cashier_idx on public.pos_shifts (company_id, cashier_member_id);
create index pos_shifts_closed_by_idx on public.pos_shifts (company_id, closed_by_member_id);
create index pos_shifts_entry_idx on public.pos_shifts (company_id, over_short_entry_id);

create table public.pos_cash_movements (
  id                uuid primary key,                                       -- the device client_uuid
  company_id        uuid not null references public.companies (id) on delete restrict,
  branch_id         uuid not null,
  shift_id          uuid not null,
  kind              text not null check (kind in ('in', 'out')),
  amount            numeric(20, 2) not null check (amount > 0),
  reason            text check (reason is null or char_length(reason) <= 200),
  member_id         uuid not null,
  client_created_at timestamptz not null,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, shift_id) references public.pos_shifts (company_id, id) on delete restrict,
  foreign key (company_id, member_id) references public.company_members (company_id, id) on delete restrict
);
create index pos_cash_movements_shift_idx on public.pos_cash_movements (company_id, shift_id);
create index pos_cash_movements_branch_idx on public.pos_cash_movements (company_id, branch_id);
create index pos_cash_movements_member_idx on public.pos_cash_movements (company_id, member_id);

-- ================================================================ quick buttons (the POS grid; a null branch = every branch)
create table public.pos_quick_buttons (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  branch_id    uuid,
  item_id      uuid not null,
  item_unit_id uuid,
  position     int not null check (position between 0 and 999),
  label        text check (label is null or char_length(label) <= 40),
  created_at   timestamptz not null default now(),
  created_by   uuid,
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, item_unit_id) references public.item_units (company_id, item_id, id) on delete restrict
);
create index pos_quick_buttons_item_idx on public.pos_quick_buttons (company_id, item_id, item_unit_id);
create index pos_quick_buttons_branch_idx on public.pos_quick_buttons (company_id, branch_id, position);

-- ================================================================ uploads and their issues
create table public.sync_batches (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete restrict,
  branch_id   uuid not null,
  terminal_id uuid not null,
  member_id   uuid not null,                                                -- the signed-in member of the device
  received_at timestamptz not null default clock_timestamp(),
  documents   int not null default 0,
  posted      int not null default 0,
  duplicates  int not null default 0,
  rejected    int not null default 0,
  unique (company_id, id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, terminal_id) references public.pos_terminals (company_id, id) on delete restrict,
  foreign key (company_id, member_id) references public.company_members (company_id, id) on delete restrict
);
create index sync_batches_terminal_idx on public.sync_batches (company_id, terminal_id, received_at);
create index sync_batches_branch_idx on public.sync_batches (company_id, branch_id);
create index sync_batches_member_idx on public.sync_batches (company_id, member_id);

-- kind 'rejected': the document did not post (payload kept for a retry); kind 'review': it posted, someone must look at it (an unapproved discount / credit)
create table public.sync_issues (
  id                    uuid primary key default gen_random_uuid(),
  company_id            uuid not null references public.companies (id) on delete restrict,
  branch_id             uuid not null,
  terminal_id           uuid not null,
  batch_id              uuid,
  doc_type              text not null check (doc_type in ('invoice', 'shift', 'cash_movement', 'shift_close')),
  client_uuid           uuid not null,
  kind                  text not null check (kind in ('rejected', 'review')),
  status                text not null default 'open' check (status in ('open', 'resolved', 'discarded')),
  error_code            text not null check (error_code ~ '^[A-Z][A-Z_]{0,63}$'),
  error_detail          jsonb,
  payload               jsonb not null,
  invoice_id            uuid,
  created_at            timestamptz not null default clock_timestamp(),
  resolved_at           timestamptz,
  resolved_by_member_id uuid,
  resolution            text check (resolution in ('retry', 'discard')),
  unique (company_id, id),
  unique (company_id, doc_type, client_uuid, kind),
  check ((status = 'open') = (resolved_at is null)),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, terminal_id) references public.pos_terminals (company_id, id) on delete restrict,
  foreign key (company_id, batch_id) references public.sync_batches (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.sales_invoices (company_id, id) on delete restrict,
  foreign key (company_id, resolved_by_member_id) references public.company_members (company_id, id) on delete restrict
);
create index sync_issues_open_idx on public.sync_issues (company_id, branch_id, status, created_at);
create index sync_issues_terminal_idx on public.sync_issues (company_id, terminal_id, resolved_at);
create index sync_issues_batch_idx on public.sync_issues (company_id, batch_id);
create index sync_issues_invoice_idx on public.sync_issues (company_id, invoice_id);
create index sync_issues_resolver_idx on public.sync_issues (company_id, resolved_by_member_id);

-- ================================================================ the device fields of an invoice
alter table public.sales_invoices
  add column terminal_id       uuid,
  add column shift_id          uuid,
  add column cashier_member_id uuid,
  add column client_created_at timestamptz,
  add constraint sales_invoices_pos_fields_ck check (origin = 'pos' or (terminal_id is null and shift_id is null and cashier_member_id is null and client_created_at is null)),
  add constraint sales_invoices_terminal_fk foreign key (company_id, terminal_id) references public.pos_terminals (company_id, id) on delete restrict,
  add constraint sales_invoices_shift_fk foreign key (company_id, shift_id) references public.pos_shifts (company_id, id) on delete restrict,
  add constraint sales_invoices_cashier_fk foreign key (company_id, cashier_member_id) references public.company_members (company_id, id) on delete restrict;
create index sales_invoices_terminal_idx on public.sales_invoices (company_id, terminal_id);
create index sales_invoices_shift_idx on public.sales_invoices (company_id, shift_id);
create index sales_invoices_cashier_idx on public.sales_invoices (company_id, cashier_member_id);

-- ================================================================ RLS, grants, audit
do $mzpos_rls$
declare t text;
begin
  foreach t in array array['pos_shifts', 'pos_cash_movements', 'pos_quick_buttons', 'sync_batches', 'sync_issues'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()', 'audit_' || t, t);
  end loop;
end $mzpos_rls$;

-- the drawer is read by the POS users of the branch and by who reviews the uploads; the uploads and their issues by who reviews them
create policy pos_shifts_select on public.pos_shifts for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'pos.use')) or (select private.has_permission(company_id, 'pos.sync.resolve'))));
create policy pos_cash_movements_select on public.pos_cash_movements for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id))
         and ((select private.has_permission(company_id, 'pos.use')) or (select private.has_permission(company_id, 'pos.sync.resolve'))));
create policy pos_quick_buttons_select on public.pos_quick_buttons for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'pos.use')));
create policy sync_batches_select on public.sync_batches for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'pos.sync.resolve')));
create policy sync_issues_select on public.sync_issues for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)) and (select private.has_permission(company_id, 'pos.sync.resolve')));

-- ================================================================ the item touches (pos_delta)
create table private.pos_item_touches (
  company_id uuid not null,
  item_id    uuid not null,
  touched_at timestamptz not null,
  primary key (company_id, item_id)
);
create index pos_item_touches_at_idx on private.pos_item_touches (company_id, touched_at);
revoke all on private.pos_item_touches from public, anon, authenticated;

create or replace function private.pos_touch_item()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;   -- one trigger for five tables: read the row as JSON
  v_company uuid := (v_row ->> 'company_id')::uuid;
  v_item uuid;
begin
  if tg_table_name = 'items' then
    v_item := (v_row ->> 'id')::uuid;
  elsif tg_table_name = 'branch_item_prices' then
    select u.item_id into v_item from public.item_units u where u.company_id = v_company and u.id = (v_row ->> 'item_unit_id')::uuid;
  else
    v_item := (v_row ->> 'item_id')::uuid;
  end if;
  if v_item is not null then
    insert into private.pos_item_touches (company_id, item_id, touched_at) values (v_company, v_item, clock_timestamp())
    on conflict (company_id, item_id) do update set touched_at = excluded.touched_at;
  end if;
  return null;
end $$;
revoke execute on function private.pos_touch_item() from public, anon, authenticated;
create trigger pos_touch_items after insert or update or delete on public.items for each row execute function private.pos_touch_item();
create trigger pos_touch_item_units after insert or update or delete on public.item_units for each row execute function private.pos_touch_item();
create trigger pos_touch_item_barcodes after insert or update or delete on public.item_barcodes for each row execute function private.pos_touch_item();
create trigger pos_touch_item_prices after insert or update or delete on public.item_prices for each row execute function private.pos_touch_item();
create trigger pos_touch_branch_item_prices after insert or update or delete on public.branch_item_prices for each row execute function private.pos_touch_item();

create or replace function private.sales_invoice_post_core(p_company_id uuid, p_invoice_id uuid, p_approval jsonb, p_pos jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_core$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_cost boolean;
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_wh public.warehouses%rowtype;
  v_cust public.customers%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_tz text;
  v_at timestamptz := now();
  v_inst timestamptz := clock_timestamp();
  v_date date;
  v_today date;
  v_mat timestamptz;
  v_derr jsonb;
  v_items uuid[];
  r record;
  a record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_cur text;
  v_rate numeric := 1;
  v_age int;
  v_prn numeric;
  v_max numeric;
  v_eff numeric := 0;
  v_rd text;
  v_rc text;
  v_ver text;
  v_need_d boolean := false;
  v_need_c boolean := false;
  v_own_d boolean;
  v_own_c boolean;
  v_tok_d text;
  v_tok_c text;
  v_appr_d uuid;
  v_appr_c uuid;
  v_ap_d jsonb;
  v_ap_c jsonb;
  v_cc jsonb;
  -- payments
  v_dp jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_m text;
  v_pc text;
  v_amt numeric;
  v_box public.cash_accounts%rowtype;
  v_boxf boolean;
  v_kind text;
  v_prows jsonb := '[]'::jsonb;
  v_others numeric := 0;
  v_credit numeric := 0;
  v_credit_n int := 0;
  v_usd_n int := 0;
  v_usd_amt numeric := 0;
  v_usd_idx int;
  v_t numeric;
  v_rem numeric;
  v_change numeric := 0;
  v_d numeric := 0;
  v_step numeric;
  v_chbox public.cash_accounts%rowtype;
  v_n0 int;
  -- journal
  v_number text;
  v_jl jsonb := '[]'::jsonb;
  v_fx jsonb;
  v_entry uuid;
  v_cogs uuid;
  v_cost_total numeric := 0;
  v_net numeric;
  v_dsc numeric;
  v_desc text;
  v_due date;
begin
  if p_pos is null then
    v_member := private.authorize(p_company_id, 'sales.invoice.post');
    v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  else
    v_member := (p_pos ->> 'member_id')::uuid;                                   -- the cashier of the device invoice (judged by the caller)
    v_cost := false;
  end if;
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if p_pos is null then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_pre.branch_id);
  end if;

  -- ---------------------------------------------------------------- the approval shape
  if p_approval is not null then
    if jsonb_typeof(p_approval) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_approval) k loop
        if v_k not in ('token', 'discount_token', 'credit_token') or jsonb_typeof(p_approval -> v_k) <> 'string' then
          v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
          exit;
        end if;
      end loop;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- the document row lock, then the state (the scope is judged again on the locked row)
  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if p_pos is null and v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.post', v_doc.branch_id);
  end if;
  if v_doc.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_dp := coalesce(v_doc.draft_payments, '[]'::jsonb);
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id for key share;
  if v_wh.kind = 'transit' or not v_wh.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                 'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end, 'warehouse_id', v_wh.id)))::text;
  end if;

  -- ---------------------------------------------------------------- the customer: locked (no key update) when a credit portion exists, before the credit check
  if exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'credit') then
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for no key update;
  else
    select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_doc.customer_id for key share;
  end if;
  if not v_cust.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
  elsif not v_cust.all_branches
        and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_doc.branch_id) then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
  end if;
  if v_cust.currency <> v_doc.currency then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
  end if;
  v_cur := v_doc.currency;
  if v_doc.total <= 0 then
    v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
  end if;

  -- ---------------------------------------------------------------- the items ascending, the date, the period
  select array_agg(distinct l.item_id) into v_items from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  perform private.lock_items(v_items);
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (v_at at time zone v_tz)::date;
  v_date := coalesce(v_doc.invoice_date, v_today);
  if v_date > v_today then
    v_errors := v_errors || jsonb_build_object('field', 'invoice_date', 'code', 'future');
  else
    select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'invoice_date')), '[]'::jsonb) into v_derr
      from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
             (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
               where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'))) e;
    v_errors := v_errors || v_derr;
  end if;

  -- ---------------------------------------------------------------- the lines as they are now (active item / tax, R54)
  for r in select l.line_no, l.item_id, l.qty, l.factor, l.tax_id, i.is_active as item_active, iu.unit_id, t.is_active as tax_active
             from public.sales_invoice_lines l
             join public.items i on i.company_id = l.company_id and i.id = l.item_id
             join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
             left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id order by l.line_no loop
    if not r.item_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'item_id', 'code', 'inactive');
    end if;
    if r.tax_id is not null and not r.tax_active then
      v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', r.tax_id);
    end if;
    v_w := private.qty_fraction_check(p_company_id, r.item_id, r.unit_id, r.qty, r.factor);
    if v_w is not null then
      v_errors := v_errors || (jsonb_build_object('line', r.line_no, 'field', 'qty') || v_w);
    end if;
  end loop;

  -- ---------------------------------------------------------------- the rate (a USD invoice, or a dollar payment)
  if v_cur = 'USD' or exists (select 1 from jsonb_array_elements(v_dp) e where e ->> 'method' = 'cash_usd') then
    v_inst := private.sales_rate_at(p_company_id, v_date);                       -- the rate in force on the invoice date (today's for today)
    v_rate := private.current_rate(p_company_id, 'USD', v_inst);
    v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
    if v_age > 1440 then
      v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
    end if;
  end if;
  -- the prices of USD-priced items were resolved at save at v_doc.price_rate; when the rate in force for this posting differs, say so (a warning, never a refusal;
  -- the saved prices stand). No cost figure is involved.
  if v_doc.price_rate is not null then
    v_prn := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
    if v_prn is distinct from v_doc.price_rate then
      v_warn := v_warn || jsonb_build_object('code', 'PRICE_RATE_CHANGED', 'detail', jsonb_build_object('saved_rate', v_doc.price_rate, 'current_rate', v_prn));
    end if;
  end if;

  -- ---------------------------------------------------------------- the payments: boxes, methods, the sum
  if jsonb_array_length(v_dp) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'required');
  end if;
  for v_p in select e from jsonb_array_elements(v_dp) e loop
    v_pi := v_pi + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_m := v_p ->> 'method';
    v_pc := v_p ->> 'currency';
    v_amt := (v_p ->> 'amount')::numeric;
    v_box := null; v_boxf := false;
    if v_m = 'credit' then
      if v_cust.is_cash_customer then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'credit_cash_customer');
      end if;
      if v_credit_n > 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_credit');
      end if;
      if v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      end if;
      v_credit_n := v_credit_n + 1;
      v_credit := v_credit + v_amt;
      v_others := v_others + v_amt;
    else
      if v_m = 'cash_usd' then
        if v_cur <> 'SDG' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_not_allowed');
        end if;
        if v_pc <> 'USD' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
        end if;
        if v_usd_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_cash_usd');
        end if;
        v_usd_n := v_usd_n + 1;
        v_usd_amt := v_amt;
        v_usd_idx := v_pi;
      elsif v_pc <> v_cur then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
      else
        v_others := v_others + v_amt;
      end if;
      v_kind := case when v_m = 'bank' then 'bank' else 'cash' end;
      if v_p ? 'cash_account_id' then
        select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
        elsif not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
        elsif v_box.branch_id <> v_doc.branch_id then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
        elsif v_box.currency <> v_pc then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
        elsif v_box.kind <> v_kind then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
        else
          v_boxf := true;
        end if;
      else
        select x.* into v_box from public.cash_accounts x
         where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = v_kind and x.currency = v_pc and x.is_active
         order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                             and mm.key in ('cash', 'bank_default') and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
         limit 1;
        v_boxf := found;
        if not v_boxf then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_required');
        end if;
      end if;
    end if;
    if jsonb_array_length(v_errors) = v_n0 then
      v_prows := v_prows || jsonb_build_object('line_no', v_pi, 'method', v_m, 'cash_account_id', v_box.id, 'account_id', v_box.account_id, 'currency', v_pc,
        'amount', v_amt, 'reference', v_p -> 'reference', 'attachment_path', v_p -> 'attachment_path');
    end if;
  end loop;
  -- the sum: the payments cover the total exactly; a dollar payment covers the rest and the change leaves the SDG box. Change is paid out of CASH tendered only
  -- (I-4): never beside a credit portion (change_with_credit), never as much as the whole dollar tender or when the dollars are not needed (overtender).
  if jsonb_array_length(v_errors) = 0 then
    if v_usd_n = 0 then
      if v_others <> v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);
      end if;
    else
      v_rem := v_doc.total - v_others;
      v_t := private.round_money(v_usd_amt * v_rate);
      if v_others > v_doc.total then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others);   -- the non-dollar methods alone exceed the total
      elsif v_rem <= 0 then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');                          -- the dollars are not needed
      elsif v_t < v_rem then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_doc.total, 'paid', v_others + v_t);
      else
        select case when jsonb_typeof(c.settings -> 'price_rounding_step') = 'number' then (c.settings ->> 'price_rounding_step')::numeric end
          into v_step from public.companies c where c.id = p_company_id;
        v_change := private.round_to_step(v_t - v_rem, v_step);
        v_d := v_t - v_change - v_rem;
        if v_change >= v_t then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'overtender');
        elsif v_change > 0 and v_credit_n > 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'change_with_credit');
        elsif v_change > 0 then
          select x.* into v_chbox from public.cash_accounts x
           where x.company_id = p_company_id and x.branch_id = v_doc.branch_id and x.kind = 'cash' and x.currency = 'SDG' and x.is_active
           order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                               and mm.key = 'cash' and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
           limit 1;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_usd_idx, 'code', 'change_box_missing');
          end if;
        end if;
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the approvals: a discount above the branch limit, a credit the check refuses
  -- The discount of a line is its EFFECTIVE percentage against the list price frozen at save (ruling S18), measured NET OF TAX on both sides so a tax basis
  -- (inclusive / exclusive) can never hide a reduction: 1 - line net / net of (list_price x qty) (the line net is after the line and invoice discounts); a line with no list price is measured against its own gross; a price above the list is never a discount. The line and the
  -- invoice discount count together (10% + 10% is about 19%). The limit is branches.settings.max_discount_pct; absent, malformed or above 100 = 0, so any
  -- discount needs approval (provisional ruling S19). The amounts are the stored ones: post does not re-resolve the list price.
  select case when (b.settings ->> 'max_discount_pct') ~ '^[0-9]{1,3}(\.[0-9]{1,4})?$' and (b.settings ->> 'max_discount_pct')::numeric <= 100
              then (b.settings ->> 'max_discount_pct')::numeric end into v_max
    from public.branches b where b.company_id = p_company_id and b.id = v_doc.branch_id;
  v_max := coalesce(v_max, 0);
  select coalesce(max(case when x.base > 0 and x.after < x.base then (x.base - x.after) * 100 / x.base else 0 end), 0),
         coalesce(bool_or(x.base > 0 and (x.base - x.after) * 100 > v_max * x.base), false)
    into v_eff, v_need_d
    from (select case when y.tax_rate is null then y.b0 else (select t.net from private.compute_tax(y.b0, y.tax_rate, y.tax_inclusive) t) end as base,
                 y.net as after
            from (select l.net, l.tax_rate, l.tax_inclusive,
                         case when l.list_price is null then l.gross else private.round_money(l.list_price * l.qty) end as b0
                    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id) y) x;
  if v_credit > 0 then
    v_cc := private.check_credit(p_company_id, v_cust.id, v_credit);
    v_need_c := not (v_cc ->> 'ok')::boolean;
  end if;
  if p_pos is null then
    v_own_d := v_need_d and private.has_permission(p_company_id, 'sales.discount.approve');
    v_own_c := v_need_c and private.has_permission(p_company_id, 'sales.credit.override');
    -- a token is bound to the FIGURES it approved and to the draft's version (I-2): the context's reason carries the maximum effective percentage (discount) or
    -- the credit amount, the invoice total and the draft's updated_at (microseconds); any save after the request changes it, so the token no longer matches.
    -- The context the app must request the token with is returned in the refusal (detail.context).
    v_ver := (extract(epoch from v_doc.updated_at) * 1000000)::bigint::text;
    v_rd := 'discount:' || round(v_eff, 4)::text || ':' || v_doc.total::text || ':' || v_ver;
    v_rc := 'credit:' || v_credit::text || ':' || v_doc.total::text || ':' || v_ver;
    if v_need_d then
      if v_own_d then
        v_appr_d := v_member;
      else
        v_tok_d := coalesce(p_approval ->> 'discount_token', case when not (v_need_c and not v_own_c) then p_approval ->> 'token' end);
        if v_tok_d is null then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
            detail = jsonb_build_object('reason', 'discount', 'max_discount_pct', v_max, 'effective_pct', round(v_eff, 4),
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rd))::text;
        end if;
        v_ap_d := jsonb_build_object('token', v_tok_d);
        v_appr_d := private.verify_approval(p_company_id, v_ap_d, 'sales.discount.approve', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rd));
      end if;
    end if;
    if v_need_c then
      if v_own_c then
        v_appr_c := v_member;
      else
        v_tok_c := coalesce(p_approval ->> 'credit_token', case when not (v_need_d and not v_own_d) then p_approval ->> 'token' end);
        if v_tok_c is null then
          raise exception using errcode = 'P0001', message = 'CREDIT_LIMIT_EXCEEDED',
            detail = jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue',
                                        'context', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc))::text;
        end if;
        v_ap_c := jsonb_build_object('token', v_tok_c);
        v_appr_c := private.verify_approval(p_company_id, v_ap_c, 'sales.credit.override', jsonb_build_object('type', 'sales_invoice', 'id', v_doc.id::text, 'reason', v_rc));
      end if;
    end if;
  else
    -- a device invoice (TRD 04 §4): the sale happened, so a missing approval never refuses it. The approver is the cashier when the cashier holds the
    -- permission, else the member the device named (approver_member_id, checked by PIN on the device) when that member holds it at the branch; neither
    -- = a warning, and pos_sync opens a sync_issue for review.
    if v_need_d then
      v_appr_d := private.pos_approver(p_company_id, v_doc.branch_id, v_member, nullif(p_pos ->> 'approver_member_id', '')::uuid, 'sales.discount.approve');
      if v_appr_d is null then
        v_warn := v_warn || jsonb_build_object('code', 'DISCOUNT_UNAPPROVED', 'detail', jsonb_build_object('max_discount_pct', v_max, 'effective_pct', round(v_eff, 4)));
      end if;
    end if;
    if v_need_c then
      v_appr_c := private.pos_approver(p_company_id, v_doc.branch_id, v_member, nullif(p_pos ->> 'approver_member_id', '')::uuid, 'sales.credit.override');
      if v_appr_c is null then
        v_warn := v_warn || jsonb_build_object('code', 'CREDIT_UNAPPROVED',
                    'detail', jsonb_build_object('limit', v_cc -> 'limit', 'balance', v_cc -> 'balance', 'new_amount', v_credit, 'overdue', v_cc -> 'overdue'));
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- the fiscal period, then the moves (the engine returns the amounts; the entry posts them)
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
  for r in select l.id, l.line_no, l.item_id, l.base_qty, l.batch_id, i.track_batches
             from public.sales_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and i.kind = 'stock'
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    if r.batch_id is null and r.track_batches then
      for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty, v_date) f loop
        v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, a.batch_id, - a.base_qty, null,
                  'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, a.batch_id, a.base_qty)
        on conflict (company_id, line_id, batch_id) do update set base_qty = public.sales_invoice_line_batches.base_qty + excluded.base_qty;
      end loop;
    else
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                'sale', 'sales_invoice', v_doc.id, r.id, v_mat);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_cost_total := v_cost_total - (v_mv ->> 'cost_amount')::numeric;
      if r.batch_id is not null then
        insert into public.sales_invoice_line_batches (company_id, invoice_id, line_id, item_id, batch_id, base_qty)
        values (p_company_id, v_doc.id, r.id, r.item_id, r.batch_id, r.base_qty);
      end if;
    end if;
  end loop;

  -- ---------------------------------------------------------------- the number (late: the sequence row is held to the end), then the entries
  v_number := coalesce(p_pos ->> 'number', private.next_number(p_company_id, v_doc.branch_id, 'sales_invoice'));   -- a device invoice keeps its device number
  v_desc := 'فاتورة مبيعات ' || v_number;
  v_fx := case when v_cur = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
  for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' in ('cash', 'bank') loop
    v_jl := v_jl || (jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', (v_p ->> 'amount')::numeric, 'branch_id', v_doc.branch_id,
                                        'memo', v_desc) || v_fx);
  end loop;
  if v_usd_n > 0 then
    for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' = 'cash_usd' loop
      v_jl := v_jl || jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'debit', v_usd_amt, 'currency', 'USD', 'exchange_rate', v_rate,
                                         'branch_id', v_doc.branch_id, 'memo', v_desc);
    end loop;
    if v_change > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_chbox.account_id, 'credit', v_change, 'currency', 'SDG', 'branch_id', v_doc.branch_id,
                                         'memo', v_desc || ' - الباقي');
    end if;
    if v_d > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'credit', v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    elsif v_d < 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', 'debit', - v_d, 'currency', 'SDG', 'branch_id', v_doc.branch_id, 'memo', v_desc);
    end if;
  end if;
  if v_credit > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'ar', 'debit', v_credit, 'branch_id', v_doc.branch_id, 'party_type', 'customer', 'party_id', v_cust.id,
                                        'memo', v_desc) || v_fx);
  end if;
  -- the revenue legs (decision O34): revenue is credited GROSS of the explicit discounts (net of tax) and the discounts are debited to the Discounts Allowed
  -- account (key 'sales_discount', 4122; unmapped = VALIDATION_FAILED account_mapping/missing from the engine). v_dsc = sum over the lines of
  -- (net of tax of the gross) - (the line's net), i.e. the line discounts and the invoice-discount shares taken out of the tax; so Cr sales = v_net + v_dsc
  -- balances against the Dr leg and every other leg exactly (a rounding remainder stays with the revenue leg). A price lowered by pos.price.override is not a
  -- discount: the line's gross is already the lower price. Zero discount = no discount leg. Cancel reverses the whole entry.
  select coalesce(sum(l.net), 0),
         coalesce(sum(case when l.tax_rate is null then l.gross else (select t.net from private.compute_tax(l.gross, l.tax_rate, l.tax_inclusive) t) end - l.net), 0)
    into v_net, v_dsc
    from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id;
  if v_net + v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales', 'credit', v_net + v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  if v_dsc > 0 then
    v_jl := v_jl || (jsonb_build_object('account_key', 'sales_discount', 'debit', v_dsc, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end if;
  for r in select t.account_out as acc, sum(l.tax_amount) as amt
             from public.sales_invoice_lines l left join public.taxes t on t.company_id = l.company_id and t.id = l.tax_id
            where l.company_id = p_company_id and l.invoice_id = v_doc.id and l.tax_amount > 0
            group by t.account_out order by t.account_out nulls last loop
    v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_output') else jsonb_build_object('account_id', r.acc) end
                     || jsonb_build_object('credit', r.amt, 'branch_id', v_doc.branch_id, 'memo', v_desc) || v_fx);
  end loop;
  v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice', v_doc.id, v_desc, v_jl);
  if v_cost_total > 0 then
    v_cogs := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'sales_invoice_cogs', v_doc.id, 'تكلفة مبيعات ' || v_number,
      jsonb_build_array(jsonb_build_object('account_key', 'cogs', 'branch_id', v_doc.branch_id, 'debit', v_cost_total, 'memo', v_desc),
                        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_cost_total, 'memo', v_desc)));
  end if;

  -- ---------------------------------------------------------------- the payment rows and the document
  for v_p in select e from jsonb_array_elements(v_prows) e loop
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base,
                                          change_amount, reference, attachment_path, created_by)
    values (p_company_id, v_doc.branch_id, 'sales_invoice', v_doc.id, (v_p ->> 'line_no')::int, v_p ->> 'method', nullif(v_p ->> 'cash_account_id', '')::uuid,
            v_p ->> 'currency', (v_p ->> 'amount')::numeric,
            case when v_p ->> 'currency' = 'USD' then v_rate else 1 end,
            case when v_p ->> 'method' = 'cash_usd' then v_t else private.round_money((v_p ->> 'amount')::numeric * case when v_p ->> 'currency' = 'USD' then v_rate else 1 end) end,
            case when v_p ->> 'method' = 'cash_usd' then v_change else 0 end, v_p ->> 'reference', v_p ->> 'attachment_path', v_uid);
  end loop;
  v_due := coalesce(v_doc.due_date, case when v_credit > 0 and v_cust.payment_terms_days is not null then v_date + v_cust.payment_terms_days end);
  update public.sales_invoices i
     set status = 'posted', number = v_number, invoice_date = v_date, due_date = v_due, exchange_rate = v_rate,
         total_base = private.round_money(i.total * v_rate), paid_amount = i.total - v_credit, balance_due = v_credit, change_amount = v_change,
         approved_by = coalesce(v_appr_c, v_appr_d), journal_entry_id = v_entry, cogs_entry_id = v_cogs, draft_payments = null,
         posted_at = v_at, posted_by = v_uid, updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = 'draft'
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_post', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('customer_id', v_doc.customer_id, 'total', v_doc.total, 'currency', v_doc.currency, 'balance_due', v_doc.balance_due,
                       'entry_id', v_entry, 'approved_by', v_doc.approved_by, 'self_approved_discount', coalesce(v_need_d and v_appr_d = v_member, false),
                       'self_approved_credit', coalesce(v_need_c and v_appr_c = v_member, false)));

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'branch_id', v_doc.branch_id, 'warehouse_id', v_doc.warehouse_id,
    'customer_id', v_doc.customer_id, 'invoice_date', v_doc.invoice_date, 'due_date', v_doc.due_date, 'currency', v_doc.currency,
    'exchange_rate', v_doc.exchange_rate, 'subtotal', v_doc.subtotal, 'discount_total', v_doc.discount_total, 'tax_total', v_doc.tax_total, 'total', v_doc.total,
    'total_base', v_doc.total_base, 'paid_amount', v_doc.paid_amount, 'balance_due', v_doc.balance_due, 'change_amount', v_doc.change_amount,
    'journal_entry_id', v_doc.journal_entry_id, 'approved_by', v_doc.approved_by,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty, 'base_qty', l.base_qty,
                       'unit_price', l.unit_price, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_doc.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'batch_id', b.batch_id, 'base_qty', b.base_qty)
                                         order by l.line_no, bt.expiry_date nulls last, bt.batch_no), '[]'::jsonb)
                  from public.sales_invoice_line_batches b join public.sales_invoice_lines l on l.company_id = b.company_id and l.id = b.line_id
                  join public.batches bt on bt.company_id = b.company_id and bt.id = b.batch_id
                 where b.company_id = p_company_id and b.invoice_id = v_doc.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id, 'currency', x.currency,
                       'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base, 'change_amount', x.change_amount) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'sales_invoice' and x.document_id = v_doc.id),
    'warnings', v_warn)
    || case when v_cost then jsonb_build_object('cogs_entry_id', v_doc.cogs_entry_id) else '{}'::jsonb end;
end $mzsi_core$;
revoke execute on function private.sales_invoice_post_core(uuid, uuid, jsonb, jsonb) from public, anon, authenticated;

-- The public RPC is unchanged in behaviour: it judges the caller, then runs the shared core (p_pos null = the back-office path).
create or replace function public.sales_invoice_post(p_company_id uuid, p_invoice_id uuid, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_post$
begin
  perform private.authorize(p_company_id, 'sales.invoice.post');
  return private.sales_invoice_post_core(p_company_id, p_invoice_id, p_approval, null);
end $mzsi_post$;
revoke execute on function public.sales_invoice_post(uuid, uuid, jsonb) from public, anon;
grant execute on function public.sales_invoice_post(uuid, uuid, jsonb) to authenticated;

-- ================================================================ helpers
-- Does an ACTIVE member hold a permission at a branch (role grant with the company override, and the branch scope)? For members other than the caller:
-- the cashier and the approver a device names.
create or replace function private.pos_member_grants(p_company uuid, p_member uuid, p_branch uuid, p_perm text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select private.role_grants(p_company, m.role, p_perm)
                          and (m.all_branches or exists (select 1 from public.member_branches mb
                                                          where mb.company_id = p_company and mb.member_id = m.id and mb.branch_id = p_branch))
                     from public.company_members m
                    where m.company_id = p_company and m.id = p_member and m.status = 'active'), false);
$$;
revoke execute on function private.pos_member_grants(uuid, uuid, uuid, text) from public, anon, authenticated;

-- the approver of a device invoice: the cashier when the cashier holds the permission, else the named approver when that member holds it; else null
create or replace function private.pos_approver(p_company uuid, p_branch uuid, p_cashier uuid, p_approver uuid, p_perm text)
returns uuid
language sql stable security definer set search_path = ''
as $$
  select case when private.pos_member_grants(p_company, p_cashier, p_branch, p_perm) then p_cashier
              when p_approver is not null and private.pos_member_grants(p_company, p_approver, p_branch, p_perm) then p_approver end;
$$;
revoke execute on function private.pos_approver(uuid, uuid, uuid, uuid, text) from public, anon, authenticated;

-- the terminal of a request: in the company and active, else TERMINAL_NOT_ACTIVE (unknown, pending and revoked look the same)
create or replace function private.pos_terminal(p_company uuid, p_terminal uuid)
returns public.pos_terminals
language plpgsql stable security definer set search_path = ''
as $$
declare
  v public.pos_terminals%rowtype;
begin
  select * into v from public.pos_terminals t where t.company_id = p_company and t.id = p_terminal;
  if not found or v.status <> 'active' then
    raise exception using errcode = 'P0001', message = 'TERMINAL_NOT_ACTIVE';
  end if;
  return v;
end $$;
revoke execute on function private.pos_terminal(uuid, uuid) from public, anon, authenticated;

-- the drawer of a branch: its SDG cash box, the one mapped to 'cash' first (the same box the invoice engine takes cash into)
create or replace function private.pos_drawer_box(p_company uuid, p_branch uuid)
returns uuid
language sql stable security definer set search_path = ''
as $$
  select x.id from public.cash_accounts x
   where x.company_id = p_company and x.branch_id = p_branch and x.kind = 'cash' and x.currency = 'SDG' and x.is_active
   order by exists (select 1 from public.account_mappings mm where mm.company_id = x.company_id and mm.account_id = x.account_id
                       and mm.key = 'cash' and (mm.branch_id = x.branch_id or mm.branch_id is null)) desc, x.created_at, x.id
   limit 1;
$$;
revoke execute on function private.pos_drawer_box(uuid, uuid) from public, anon, authenticated;

create or replace function private.pos_fail(p_errors jsonb)
returns void
language plpgsql immutable set search_path = ''
as $$
begin
  if jsonb_array_length(p_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', p_errors)::text;
  end if;
end $$;
revoke execute on function private.pos_fail(jsonb) from public, anon, authenticated;

-- a JSON text as a value of a type, or null (the shape checks of a device document)
create or replace function private.pos_ts(p jsonb)
returns timestamptz
language plpgsql immutable set search_path = ''
as $$
begin
  if jsonb_typeof(p) is distinct from 'string' then
    return null;
  end if;
  return (p #>> '{}')::timestamptz;
exception when others then
  return null;
end $$;
revoke execute on function private.pos_ts(jsonb) from public, anon, authenticated;

create or replace function private.pos_uuid(p jsonb)
returns uuid
language sql immutable set search_path = ''
as $$
  select case when jsonb_typeof(p) = 'string' and (p #>> '{}') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (p #>> '{}')::uuid end;
$$;
revoke execute on function private.pos_uuid(jsonb) from public, anon, authenticated;

create or replace function private.pos_money(p jsonb)
returns numeric
language sql immutable set search_path = ''
as $$
  select case when jsonb_typeof(p) in ('number', 'string') and (p #>> '{}') ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then (p #>> '{}')::numeric end;
$$;
revoke execute on function private.pos_money(jsonb) from public, anon, authenticated;

-- the posting date of a device document: its device day (never after today); a clock more than a day ahead = today + CLOCK_SKEW; a closed period = the
-- first open day after it + POSTED_IN_LATER_PERIOD. Returns {date, warnings}.
create or replace function private.pos_doc_date(p_company uuid, p_at timestamptz)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tz text;
  v_today date;
  v_date date;
  v_open date;
  v_warn jsonb := '[]'::jsonb;
begin
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
  v_today := (now() at time zone v_tz)::date;
  if p_at > now() + interval '1 day' then
    v_date := v_today;
    v_warn := v_warn || jsonb_build_object('code', 'CLOCK_SKEW', 'detail', jsonb_build_object('client_created_at', p_at));
  else
    v_date := least((p_at at time zone v_tz)::date, v_today);
  end if;
  v_open := private.first_open_date(p_company, v_date);
  if v_open > v_date then
    v_warn := v_warn || jsonb_build_object('code', 'POSTED_IN_LATER_PERIOD', 'detail', jsonb_build_object('device_date', v_date, 'posted_date', v_open));
  end if;
  return jsonb_build_object('date', v_open, 'warnings', v_warn);
end $$;
revoke execute on function private.pos_doc_date(uuid, timestamptz) from public, anon, authenticated;

-- opens (or finds) the issue of a device document; one per (document, kind)
create or replace function private.pos_issue_open(p_company uuid, p_branch uuid, p_terminal uuid, p_batch uuid, p_type text, p_client uuid, p_kind text,
                                                  p_code text, p_detail jsonb, p_payload jsonb, p_invoice uuid)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into public.sync_issues (company_id, branch_id, terminal_id, batch_id, doc_type, client_uuid, kind, error_code, error_detail, payload, invoice_id)
  values (p_company, p_branch, p_terminal, p_batch, p_type, p_client, p_kind, p_code, p_detail, p_payload, p_invoice)
  on conflict (company_id, doc_type, client_uuid, kind) do nothing
  returning id into v_id;
  if v_id is null then
    select i.id into v_id from public.sync_issues i
     where i.company_id = p_company and i.doc_type = p_type and i.client_uuid = p_client and i.kind = p_kind;
  end if;
  return v_id;
end $$;
revoke execute on function private.pos_issue_open(uuid, uuid, uuid, uuid, text, uuid, text, text, jsonb, jsonb, uuid) from public, anon, authenticated;

-- ================================================================ shifts and the drawer
-- a shift of a device: {client_uuid, cashier_member_id, opened_at, opening_cash}. One open shift per terminal.
create or replace function private.pos_shift_apply(p_company uuid, p_term public.pos_terminals, p_doc jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid := private.pos_uuid(p_doc -> 'client_uuid');
  v_cashier uuid := private.pos_uuid(p_doc -> 'cashier_member_id');
  v_at timestamptz := private.pos_ts(p_doc -> 'opened_at');
  v_open numeric := private.pos_money(p_doc -> 'opening_cash');
  v_box uuid;
begin
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('client_uuid', 'cashier_member_id', 'opened_at', 'opening_cash') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_id is null then v_errors := v_errors || jsonb_build_object('field', 'client_uuid', 'code', 'invalid'); end if;
  if v_cashier is null then v_errors := v_errors || jsonb_build_object('field', 'cashier_member_id', 'code', 'invalid'); end if;
  if v_at is null then v_errors := v_errors || jsonb_build_object('field', 'opened_at', 'code', 'invalid'); end if;
  if v_open is null then v_errors := v_errors || jsonb_build_object('field', 'opening_cash', 'code', 'invalid'); end if;
  perform private.pos_fail(v_errors);
  if not private.pos_member_grants(p_company, v_cashier, p_term.branch_id, 'pos.use') then
    raise exception using errcode = 'P0001', message = 'CASHIER_NOT_ALLOWED', detail = jsonb_build_object('member_id', v_cashier)::text;
  end if;
  perform 1 from public.pos_terminals t where t.company_id = p_company and t.id = p_term.id for update;          -- one opening at a time per terminal
  if exists (select 1 from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open') then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'terminal_id', 'code', 'shift_open')));
  end if;
  v_box := private.pos_drawer_box(p_company, p_term.branch_id);
  if v_box is null then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'cash_account_id', 'code', 'required')));
  end if;
  insert into public.pos_shifts (id, company_id, branch_id, terminal_id, cash_account_id, cashier_member_id, opened_at, opening_cash, created_by, updated_by)
  values (v_id, p_company, p_term.branch_id, p_term.id, v_box, v_cashier, v_at, v_open, auth.uid(), auth.uid());
  return jsonb_build_object('client_uuid', v_id, 'status', 'posted', 'id', v_id, 'warnings', '[]'::jsonb);
end $$;
revoke execute on function private.pos_shift_apply(uuid, public.pos_terminals, jsonb) from public, anon, authenticated;

-- a drawer movement: {client_uuid, shift_client_uuid, kind 'in'|'out', amount, reason?, created_at}; the shift must be open on this terminal
create or replace function private.pos_cash_move_apply(p_company uuid, p_term public.pos_terminals, p_doc jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid := private.pos_uuid(p_doc -> 'client_uuid');
  v_sid uuid := private.pos_uuid(p_doc -> 'shift_client_uuid');
  v_at timestamptz := private.pos_ts(p_doc -> 'created_at');
  v_amt numeric := private.pos_money(p_doc -> 'amount');
  v_s public.pos_shifts%rowtype;
begin
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('client_uuid', 'shift_client_uuid', 'kind', 'amount', 'reason', 'created_at') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_id is null then v_errors := v_errors || jsonb_build_object('field', 'client_uuid', 'code', 'invalid'); end if;
  if v_sid is null then v_errors := v_errors || jsonb_build_object('field', 'shift_client_uuid', 'code', 'invalid'); end if;
  if v_at is null then v_errors := v_errors || jsonb_build_object('field', 'created_at', 'code', 'invalid'); end if;
  if v_amt is null or v_amt <= 0 then v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid'); end if;
  if jsonb_typeof(p_doc -> 'kind') is distinct from 'string' or (p_doc ->> 'kind') not in ('in', 'out') then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'reason'), 'null') <> 'null' and (jsonb_typeof(p_doc -> 'reason') <> 'string' or char_length(p_doc ->> 'reason') > 200) then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  end if;
  perform private.pos_fail(v_errors);
  select * into v_s from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id for update;
  if not found then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'shift_client_uuid', 'code', 'not_found')));
  elsif v_s.status <> 'open' then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'shift_client_uuid', 'code', 'not_open')));
  end if;
  insert into public.pos_cash_movements (id, company_id, branch_id, shift_id, kind, amount, reason, member_id, client_created_at, created_by)
  values (v_id, p_company, v_s.branch_id, v_s.id, p_doc ->> 'kind', v_amt, nullif(btrim(p_doc ->> 'reason'), ''), v_s.cashier_member_id, v_at, auth.uid());
  return jsonb_build_object('client_uuid', v_id, 'status', 'posted', 'id', v_id, 'warnings', '[]'::jsonb);
end $$;
revoke execute on function private.pos_cash_move_apply(uuid, public.pos_terminals, jsonb) from public, anon, authenticated;

-- closes a shift: expected cash from the server's own figures; counted - expected posts to cash_over_short (source 'pos_shift')
create or replace function private.pos_shift_close_apply(p_company uuid, p_shift uuid, p_counted numeric, p_at timestamptz, p_member uuid, p_device_expected numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_s public.pos_shifts%rowtype;
  v_box public.cash_accounts%rowtype;
  v_code text;
  v_sales numeric;
  v_moves numeric;
  v_expected numeric;
  v_diff numeric;
  v_dd jsonb;
  v_entry uuid;
  v_desc text;
  v_warn jsonb := '[]'::jsonb;
begin
  select * into v_s from public.pos_shifts s where s.company_id = p_company and s.id = p_shift for update;
  if not found then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'shift_id', 'code', 'not_found')));
  end if;
  if v_s.status <> 'open' then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'shift_id', 'code', 'not_open')));
  end if;
  if p_counted is null or p_counted < 0 then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'counted_cash', 'code', 'invalid')));
  end if;
  -- the SDG cash the shift's posted invoices took (net of the change given), less the SDG change of dollar payments; the drawer movements
  select coalesce(sum(case when p.method = 'cash' and p.currency = 'SDG' then p.amount else 0 end), 0)
         - coalesce(sum(case when p.method = 'cash_usd' then p.change_amount else 0 end), 0)
    into v_sales
    from public.document_payments p join public.sales_invoices i on i.company_id = p.company_id and i.id = p.document_id
   where p.company_id = p_company and p.document_type = 'sales_invoice' and i.shift_id = v_s.id and i.status = 'posted';
  select coalesce(sum(case when m.kind = 'in' then m.amount else - m.amount end), 0) into v_moves
    from public.pos_cash_movements m where m.company_id = p_company and m.shift_id = v_s.id;
  v_expected := v_s.opening_cash + v_sales + v_moves;
  v_diff := p_counted - v_expected;
  if p_device_expected is not null and p_device_expected <> v_expected then
    v_warn := v_warn || jsonb_build_object('code', 'EXPECTED_CASH_MISMATCH', 'detail', jsonb_build_object('device', p_device_expected, 'server', v_expected));
  end if;
  if v_diff <> 0 then
    select * into v_box from public.cash_accounts x where x.company_id = p_company and x.id = v_s.cash_account_id;
    select t.code into v_code from public.pos_terminals t where t.company_id = p_company and t.id = v_s.terminal_id;
    v_dd := private.pos_doc_date(p_company, p_at);
    v_warn := v_warn || (v_dd -> 'warnings');
    v_desc := case when v_diff < 0 then 'عجز وردية ' else 'زيادة وردية ' end || v_code;
    v_entry := private.post_journal(p_company, v_s.branch_id, (v_dd ->> 'date')::date, 'pos_shift', v_s.id, v_desc,
      case when v_diff < 0
           then jsonb_build_array(jsonb_build_object('account_key', 'cash_over_short', 'debit', - v_diff, 'branch_id', v_s.branch_id, 'memo', v_desc),
                                  jsonb_build_object('account_id', v_box.account_id, 'credit', - v_diff, 'branch_id', v_s.branch_id, 'memo', v_desc))
           else jsonb_build_array(jsonb_build_object('account_id', v_box.account_id, 'debit', v_diff, 'branch_id', v_s.branch_id, 'memo', v_desc),
                                  jsonb_build_object('account_key', 'cash_over_short', 'credit', v_diff, 'branch_id', v_s.branch_id, 'memo', v_desc)) end);
  end if;
  update public.pos_shifts s
     set status = 'closed', closed_at = p_at, closed_by_member_id = p_member, counted_cash = p_counted, expected_cash = v_expected,
         device_expected_cash = p_device_expected, over_short_entry_id = v_entry, updated_at = now(), updated_by = auth.uid()
   where s.company_id = p_company and s.id = v_s.id;
  return jsonb_build_object('id', v_s.id, 'status', 'closed', 'opening_cash', v_s.opening_cash, 'expected_cash', v_expected, 'counted_cash', p_counted,
                            'difference', v_diff, 'over_short_entry_id', v_entry, 'warnings', v_warn);
end $$;
revoke execute on function private.pos_shift_close_apply(uuid, uuid, numeric, timestamptz, uuid, numeric) from public, anon, authenticated;

-- a shift close of a device: {shift_client_uuid, closed_at, counted_cash, expected_cash?}; the result is keyed by the shift's client_uuid
create or replace function private.pos_shift_close_sync(p_company uuid, p_term public.pos_terminals, p_doc jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_sid uuid := private.pos_uuid(p_doc -> 'shift_client_uuid');
  v_at timestamptz := private.pos_ts(p_doc -> 'closed_at');
  v_counted numeric := private.pos_money(p_doc -> 'counted_cash');
  v_dev numeric;
  v_s public.pos_shifts%rowtype;
  v_r jsonb;
begin
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('shift_client_uuid', 'closed_at', 'counted_cash', 'expected_cash') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_sid is null then v_errors := v_errors || jsonb_build_object('field', 'shift_client_uuid', 'code', 'invalid'); end if;
  if v_at is null then v_errors := v_errors || jsonb_build_object('field', 'closed_at', 'code', 'invalid'); end if;
  if v_counted is null then v_errors := v_errors || jsonb_build_object('field', 'counted_cash', 'code', 'invalid'); end if;
  if coalesce(jsonb_typeof(p_doc -> 'expected_cash'), 'null') <> 'null' then
    if jsonb_typeof(p_doc -> 'expected_cash') in ('number', 'string') and (p_doc ->> 'expected_cash') ~ '^-?[0-9]{1,12}(\.[0-9]{1,2})?$' then
      v_dev := (p_doc ->> 'expected_cash')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expected_cash', 'code', 'invalid');
    end if;
  end if;
  perform private.pos_fail(v_errors);
  select * into v_s from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id;
  if not found then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'shift_client_uuid', 'code', 'not_found')));
  end if;
  v_r := private.pos_shift_close_apply(p_company, v_sid, v_counted, v_at, v_s.cashier_member_id, v_dev);
  return jsonb_build_object('client_uuid', v_sid, 'status', 'posted', 'id', v_sid, 'warnings', v_r -> 'warnings');
end $$;
revoke execute on function private.pos_shift_close_sync(uuid, public.pos_terminals, jsonb) from public, anon, authenticated;

-- ================================================================ a device invoice
-- p_doc: the PosInvoice of TRD 04 §4 {client_uuid, number, shift_client_uuid?, cashier_member_id, approver_member_id?, client_created_at, customer_id|null,
-- customer_snapshot?, currency 'SDG', rate_used?, lines:[{item_id, item_unit_id?, qty, unit_price, discount?, tax_id?, batch_id?, weight_from_barcode?, ...}],
-- discount?, totals:{total, ...}, payments:[{method, amount, currency, reference?}], change_due?, type 'invoice', share_token?, notes?}.
-- The lines are priced as the device sold them (pos.price.override semantics: the server never re-prices); the device total must equal the server's arithmetic
-- (TOTAL_MISMATCH). The cash the customer handed over is the cash payment; change_due comes back out of it. Posts through the shared engine.
create or replace function private.pos_invoice_apply(p_company uuid, p_term public.pos_terminals, p_doc jsonb, p_batch uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid := private.pos_uuid(p_doc -> 'client_uuid');
  v_cashier uuid := private.pos_uuid(p_doc -> 'cashier_member_id');
  v_cat timestamptz := private.pos_ts(p_doc -> 'client_created_at');
  v_number text;
  v_cust public.customers%rowtype;
  v_wh uuid;
  v_dd jsonb;
  v_date date;
  v_warn jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_l jsonb;
  v_disc numeric := 0;
  v_calc jsonb;
  v_lr numeric;
  v_prate numeric;
  v_pays jsonb := '[]'::jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_amt numeric;
  v_change numeric := 0;
  v_done boolean := false;
  v_total numeric;
  v_shift uuid;
  v_post jsonb;
  v_review jsonb;
  v_issue uuid;
begin
  if jsonb_typeof(p_doc) is distinct from 'object' then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'invoice', 'code', 'invalid')));
  end if;
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('client_uuid', 'number', 'shift_client_uuid', 'cashier_member_id', 'approver_member_id', 'client_created_at', 'customer_id',
                   'customer_snapshot', 'currency', 'rate_used', 'lines', 'discount', 'totals', 'payments', 'change_due', 'type', 'share_token', 'notes',
                   'original_client_uuid', 'original_invoice_id') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(p_doc ->> 'type', 'invoice') <> 'invoice' then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'not_supported');               -- returns are made online in this version
  end if;
  if v_id is null then v_errors := v_errors || jsonb_build_object('field', 'client_uuid', 'code', 'invalid'); end if;
  if jsonb_typeof(p_doc -> 'number') = 'string' and left(p_doc ->> 'number', char_length(p_term.code) + 1) = p_term.code || '-'
     and substr(p_doc ->> 'number', char_length(p_term.code) + 2) ~ '^[0-9]{6,9}$' then
    v_number := p_doc ->> 'number';
  else
    v_errors := v_errors || jsonb_build_object('field', 'number', 'code', 'invalid');                   -- <this terminal's code>-<6..9 digits>
  end if;
  if v_cashier is null then v_errors := v_errors || jsonb_build_object('field', 'cashier_member_id', 'code', 'invalid'); end if;
  if coalesce(jsonb_typeof(p_doc -> 'approver_member_id'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'approver_member_id') is null then
    v_errors := v_errors || jsonb_build_object('field', 'approver_member_id', 'code', 'invalid');
  end if;
  if v_cat is null then v_errors := v_errors || jsonb_build_object('field', 'client_created_at', 'code', 'invalid'); end if;
  if coalesce(p_doc ->> 'currency', 'SDG') <> 'SDG' then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'not_supported');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'customer_id'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'customer_id') is null then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'shift_client_uuid'), 'null') <> 'null' and private.pos_uuid(p_doc -> 'shift_client_uuid') is null then
    v_errors := v_errors || jsonb_build_object('field', 'shift_client_uuid', 'code', 'invalid');
  end if;
  if jsonb_typeof(p_doc -> 'lines') is distinct from 'array' or jsonb_array_length(p_doc -> 'lines') not between 1 and 500 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'discount'), 'null') <> 'null' then
    v_disc := private.pos_money(p_doc -> 'discount');
    if v_disc is null then v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid'); end if;
  end if;
  v_total := private.pos_money(p_doc -> 'totals' -> 'total');
  if v_total is null then v_errors := v_errors || jsonb_build_object('field', 'totals', 'code', 'invalid'); end if;
  if coalesce(jsonb_typeof(p_doc -> 'change_due'), 'null') <> 'null' then
    v_change := private.pos_money(p_doc -> 'change_due');
    if v_change is null then v_errors := v_errors || jsonb_build_object('field', 'change_due', 'code', 'invalid'); end if;
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'share_token'), 'null') <> 'null' and jsonb_typeof(p_doc -> 'share_token') <> 'string' then
    v_errors := v_errors || jsonb_build_object('field', 'share_token', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_doc -> 'notes'), 'null') <> 'null' and (jsonb_typeof(p_doc -> 'notes') <> 'string' or char_length(p_doc ->> 'notes') > 400) then
    v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
  end if;
  -- the payments: their shape (the engine judges the boxes and the sum)
  if jsonb_typeof(p_doc -> 'payments') is distinct from 'array' or jsonb_array_length(p_doc -> 'payments') not between 1 and 10 then
    v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
  else
    for v_p in select e from jsonb_array_elements(p_doc -> 'payments') e loop
      v_pi := v_pi + 1;
      v_amt := private.pos_money(v_p -> 'amount');
      if jsonb_typeof(v_p) <> 'object' or (v_p ->> 'method') is null or (v_p ->> 'method') not in ('cash', 'bank', 'credit', 'cash_usd')
         or v_amt is null or v_amt <= 0 or (v_p ->> 'currency') is null or (v_p ->> 'currency') not in ('SDG', 'USD')
         or (coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120))
         or exists (select 1 from jsonb_object_keys(v_p) k where k not in ('method', 'amount', 'currency', 'reference')) then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
      else
        v_pays := v_pays || (jsonb_build_object('method', v_p ->> 'method', 'amount', v_amt, 'currency', v_p ->> 'currency')
                             || case when jsonb_typeof(v_p -> 'reference') = 'string' then jsonb_build_object('reference', v_p ->> 'reference') else '{}'::jsonb end);
      end if;
    end loop;
  end if;
  perform private.pos_fail(v_errors);

  -- the cashier: an active member with pos.use at the terminal's branch
  if not private.pos_member_grants(p_company, v_cashier, p_term.branch_id, 'pos.use') then
    raise exception using errcode = 'P0001', message = 'CASHIER_NOT_ALLOWED', detail = jsonb_build_object('member_id', v_cashier)::text;
  end if;
  -- the customer: none = the cash customer (the engine judges active / branch / currency)
  if coalesce(jsonb_typeof(p_doc -> 'customer_id'), 'null') = 'null' then
    select * into v_cust from public.customers c where c.company_id = p_company and c.is_cash_customer;
  else
    select * into v_cust from public.customers c where c.company_id = p_company and c.id = (p_doc ->> 'customer_id')::uuid;
  end if;
  if not found then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'customer_id', 'code', 'not_found')));
  end if;
  -- the warehouse: the branch's sales warehouse
  select w.id into v_wh from public.warehouses w
   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active;
  if v_wh is null then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'required')));
  end if;
  -- the date
  v_dd := private.pos_doc_date(p_company, v_cat);
  v_date := (v_dd ->> 'date')::date;
  v_warn := v_warn || (v_dd -> 'warnings');
  -- the shift: a shift the server does not know (its upload was rejected) never stops the sale
  if coalesce(jsonb_typeof(p_doc -> 'shift_client_uuid'), 'null') <> 'null' then
    select s.id into v_shift from public.pos_shifts s
     where s.company_id = p_company and s.id = (p_doc ->> 'shift_client_uuid')::uuid and s.terminal_id = p_term.id;
    if v_shift is null then
      v_warn := v_warn || jsonb_build_object('code', 'SHIFT_UNKNOWN', 'detail', jsonb_build_object('shift_client_uuid', p_doc ->> 'shift_client_uuid'));
    end if;
  end if;

  -- the lines, priced as sold (only the keys the line engine knows)
  for v_l in select e from jsonb_array_elements(p_doc -> 'lines') e loop
    v_lines := v_lines || case when jsonb_typeof(v_l) = 'object'
                               then (select coalesce(jsonb_object_agg(x.key, x.value), '{}'::jsonb) from jsonb_each(v_l) x
                                      where x.key in ('item_id', 'item_unit_id', 'qty', 'unit_price', 'discount', 'tax_id', 'batch_id', 'weight_from_barcode'))
                               else v_l end;
  end loop;
  begin
    v_lr := private.current_rate(p_company, 'USD', private.sales_rate_at(p_company, v_date));
  exception when sqlstate 'P0001' then
    v_lr := null;
  end;
  v_calc := private.sales_doc_lines(p_company, v_lines, v_disc, true, p_term.branch_id, v_cust.price_list_id, 'SDG', v_lr, true);
  perform private.pos_fail(v_calc -> 'errors');
  v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
  if v_total <> (v_calc ->> 'total')::numeric then
    raise exception using errcode = 'P0001', message = 'TOTAL_MISMATCH',
      detail = jsonb_build_object('device_total', v_total, 'server_total', (v_calc ->> 'total')::numeric)::text;
  end if;

  -- the change comes back out of the SDG cash handed over (with a dollar payment the engine computes the change itself)
  if v_change > 0 and not exists (select 1 from jsonb_array_elements(v_pays) e where e ->> 'method' = 'cash_usd') then
    v_l := '[]'::jsonb;
    for v_p in select e from jsonb_array_elements(v_pays) with ordinality t(e, n) order by n loop
      if not v_done and v_p ->> 'method' = 'cash' and v_p ->> 'currency' = 'SDG' and (v_p ->> 'amount')::numeric > v_change then
        v_p := v_p || jsonb_build_object('amount', (v_p ->> 'amount')::numeric - v_change);   -- only the first such cash line gives the change
        v_done := true;
      end if;
      v_l := v_l || jsonb_build_array(v_p);
    end loop;
    if not v_done then
      perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'change_due', 'code', 'invalid')));
    end if;
    v_pays := v_l;
  end if;

  -- the draft under the device id, then the shared engine with the device number
  insert into public.sales_invoices (id, company_id, branch_id, warehouse_id, invoice_date, customer_id, price_list_id, currency, price_rate, invoice_discount,
                                     subtotal, discount_total, tax_total, total, status, draft_payments, notes, origin, terminal_id, shift_id, cashier_member_id,
                                     client_created_at, created_by, updated_by)
  values (v_id, p_company, p_term.branch_id, v_wh, v_date, v_cust.id, v_cust.price_list_id, 'SDG', v_prate, v_disc,
          (v_calc ->> 'subtotal')::numeric, (v_calc ->> 'discount_total')::numeric, (v_calc ->> 'tax_total')::numeric, (v_calc ->> 'total')::numeric,
          'draft', v_pays, nullif(btrim(p_doc ->> 'notes'), ''), 'pos', p_term.id, v_shift, v_cashier, v_cat, v_uid, v_uid);
  insert into public.sales_invoice_lines (company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross, discount, header_discount,
                                          tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total, batch_id, weight_from_barcode)
  select p_company, v_id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
         (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric, (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric,
         (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
         (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'weight_from_barcode')::boolean
    from jsonb_array_elements(v_calc -> 'rows') x;
  v_post := private.sales_invoice_post_core(p_company, v_id, null,
              jsonb_build_object('member_id', v_cashier, 'number', v_number, 'approver_member_id', p_doc ->> 'approver_member_id'));
  v_warn := v_warn || coalesce(v_post -> 'warnings', '[]'::jsonb);
  if jsonb_typeof(p_doc -> 'share_token') = 'string' then
    perform private.register_share_token(p_company, 'sales_invoice', v_id, p_doc ->> 'share_token', v_cashier);
  end if;
  -- posted, but someone must look at it
  select jsonb_agg(w) into v_review from jsonb_array_elements(v_warn) w where w ->> 'code' in ('DISCOUNT_UNAPPROVED', 'CREDIT_UNAPPROVED');
  if v_review is not null then
    v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', v_review -> 0 ->> 'code',
                                      jsonb_build_object('warnings', v_review), p_doc, v_id);
  end if;
  return jsonb_build_object('client_uuid', v_id, 'status', 'posted', 'id', v_id, 'number', v_post ->> 'number', 'warnings', v_warn)
         || case when v_issue is not null then jsonb_build_object('issue_id', v_issue) else '{}'::jsonb end;
end $$;
revoke execute on function private.pos_invoice_apply(uuid, public.pos_terminals, jsonb, uuid) from public, anon, authenticated;

create or replace function private.pos_doc_apply(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if p_type = 'invoice' then
    return private.pos_invoice_apply(p_company, p_term, p_doc, p_batch);
  elsif p_type = 'shift' then
    return private.pos_shift_apply(p_company, p_term, p_doc);
  elsif p_type = 'cash_movement' then
    return private.pos_cash_move_apply(p_company, p_term, p_doc);
  elsif p_type = 'shift_close' then
    return private.pos_shift_close_sync(p_company, p_term, p_doc);
  end if;
  raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED';
end $$;
revoke execute on function private.pos_doc_apply(uuid, public.pos_terminals, text, jsonb, uuid) from public, anon, authenticated;

-- one document of a batch: duplicate / an earlier rejection / its own subtransaction (a failure = rejected + a sync_issue holding the payload).
-- Transient failures (serialization, deadlock, lock or statement timeout, resources) fail the whole request so the device sends it again.
create or replace function private.pos_doc_sync(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cu uuid := private.pos_uuid(case when p_type = 'shift_close' then p_doc -> 'shift_client_uuid' else p_doc -> 'client_uuid' end);
  v_id uuid;
  v_no text;
  v_iss public.sync_issues%rowtype;
  v_state text;
  v_msg text;
  v_det text;
  v_con text;
  v_code text;
  v_detail jsonb;
  v_issue uuid;
begin
  if v_cu is not null then
    if p_type = 'invoice' then
      select i.id, i.number into v_id, v_no from public.sales_invoices i where i.company_id = p_company and i.id = v_cu;
    elsif p_type = 'shift' then
      select s.id into v_id from public.pos_shifts s where s.company_id = p_company and s.id = v_cu;
    elsif p_type = 'cash_movement' then
      select m.id into v_id from public.pos_cash_movements m where m.company_id = p_company and m.id = v_cu;
    else
      select s.id into v_id from public.pos_shifts s where s.company_id = p_company and s.id = v_cu and s.status = 'closed';
    end if;
    if v_id is not null then
      return jsonb_build_object('client_uuid', v_cu, 'status', 'duplicate', 'id', v_id)
             || case when v_no is not null then jsonb_build_object('number', v_no) else '{}'::jsonb end;
    end if;
    select * into v_iss from public.sync_issues i
     where i.company_id = p_company and i.doc_type = p_type and i.client_uuid = v_cu and i.kind = 'rejected';
    if found and v_iss.status = 'open' then
      return jsonb_build_object('client_uuid', v_cu, 'status', 'rejected', 'issue_id', v_iss.id, 'error_code', v_iss.error_code);
    elsif found and v_iss.status = 'discarded' then
      return jsonb_build_object('client_uuid', v_cu, 'status', 'discarded', 'issue_id', v_iss.id);
    end if;
  end if;

  begin
    return private.pos_doc_apply(p_company, p_term, p_type, p_doc, p_batch);
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail, v_con = constraint_name;
    if v_state like '40%' or v_state in ('55P03', '57014', '53100', '53200', '53300') then
      raise;
    end if;
  end;
  v_code := case when v_state = 'P0001' and v_msg ~ '^[A-Z][A-Z_]{0,63}$' then v_msg
                 when v_state = '23505' and v_con = 'sales_invoices_number_uq' then 'DUPLICATE_NUMBER'
                 else 'VALIDATION_FAILED' end;
  begin
    v_detail := case when v_state = 'P0001' then nullif(v_det, '')::jsonb else jsonb_build_object('sqlstate', v_state, 'constraint', v_con) end;
  exception when others then
    v_detail := jsonb_build_object('message', v_det);
  end;
  if v_cu is null then
    return jsonb_build_object('client_uuid', coalesce(p_doc -> 'client_uuid', p_doc -> 'shift_client_uuid'), 'status', 'rejected', 'error_code', v_code, 'error_detail', v_detail);
  end if;
  v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, p_type, v_cu, 'rejected', v_code, v_detail, p_doc, null);
  return jsonb_build_object('client_uuid', v_cu, 'status', 'rejected', 'issue_id', v_issue, 'error_code', v_code, 'error_detail', v_detail);
end $$;
revoke execute on function private.pos_doc_sync(uuid, public.pos_terminals, text, jsonb, uuid) from public, anon, authenticated;

-- ================================================================ the device's reference data
create or replace function private.pos_rates(p_company uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v numeric;
begin
  begin
    v := private.current_rate(p_company, 'USD', clock_timestamp());
  exception when sqlstate 'P0001' then
    v := null;
  end;
  return jsonb_build_object('USD', v);
end $$;
revoke execute on function private.pos_rates(uuid) from public, anon, authenticated;

-- items as the device keeps them: units, barcodes and the prices of every active list (the branch price over the list price). No cost.
-- p_items null = every active item; else exactly those (inactive ones included, so the device hides them).
create or replace function private.pos_items_json(p_company uuid, p_branch uuid, p_items uuid[])
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'code', i.code, 'name_ar', i.name_ar, 'name_en', i.name_en, 'category_id', i.category_id,
           'kind', i.kind, 'base_unit_id', i.base_unit_id, 'price_currency', i.price_currency, 'tax_id', i.tax_id, 'track_batches', i.track_batches,
           'is_weighed', i.is_weighed, 'scale_code', i.scale_code, 'is_active', i.is_active,
           'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'unit_id', u.unit_id, 'factor', u.factor,
                        'barcodes', (select coalesce(jsonb_agg(b.barcode order by b.barcode), '[]'::jsonb) from public.item_barcodes b
                                      where b.company_id = p_company and b.item_id = i.id and b.item_unit_id = u.id),
                        'prices', (select coalesce(jsonb_agg(jsonb_build_object('price_list_id', pl.id, 'price', coalesce(bp.price, ip.price)) order by pl.id), '[]'::jsonb)
                                     from public.price_lists pl
                                     left join public.item_prices ip on ip.company_id = pl.company_id and ip.price_list_id = pl.id and ip.item_unit_id = u.id
                                     left join public.branch_item_prices bp on bp.company_id = pl.company_id and bp.branch_id = p_branch
                                                                            and bp.price_list_id = pl.id and bp.item_unit_id = u.id
                                    where pl.company_id = p_company and pl.is_active and coalesce(bp.price, ip.price) is not null))
                      order by u.factor, u.id), '[]'::jsonb)
                       from public.item_units u where u.company_id = p_company and u.item_id = i.id))
         order by i.code), '[]'::jsonb)
    from public.items i
   where i.company_id = p_company and (case when p_items is null then i.is_active else i.id = any (p_items) end);
$$;
revoke execute on function private.pos_items_json(uuid, uuid, uuid[]) from public, anon, authenticated;

-- the members who may use the POS at the branch, with what the device needs to check a PIN offline and to decide approvals (TRD 04 §7)
create or replace function private.pos_users_json(p_company uuid, p_branch uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'user_id', m.user_id, 'name', coalesce(p.full_name, m.invited_email), 'role', m.role,
           'pin_hash', m.pin_hash,
           'permissions', (select coalesce(jsonb_agg(x.perm order by x.perm), '[]'::jsonb)
                             from unnest(array['pos.use', 'pos.price.override', 'pos.sync.resolve', 'sales.discount.approve', 'sales.credit.override']) x(perm)
                            where private.role_grants(p_company, m.role, x.perm)))
         order by m.id), '[]'::jsonb)
    from public.company_members m left join public.profiles p on p.user_id = m.user_id
   where m.company_id = p_company and m.status = 'active' and private.pos_member_grants(p_company, m.id, p_branch, 'pos.use');
$$;
revoke execute on function private.pos_users_json(uuid, uuid) from public, anon, authenticated;

create or replace function private.pos_customers_json(p_company uuid, p_branch uuid, p_since timestamptz)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name, 'phone', c.phone, 'currency', c.currency,
           'price_list_id', c.price_list_id, 'credit_limit', c.credit_limit, 'payment_terms_days', c.payment_terms_days,
           'is_cash_customer', c.is_cash_customer, 'is_active', c.is_active, 'balance', private.customer_balance(p_company, c.id))
         order by c.code nulls first, c.id), '[]'::jsonb)
    from public.customers c
   where c.company_id = p_company
     and (case when p_since is null then c.is_active else c.updated_at >= p_since end)
     and (c.all_branches or exists (select 1 from public.customer_branches cb where cb.company_id = p_company and cb.customer_id = c.id and cb.branch_id = p_branch));
$$;
revoke execute on function private.pos_customers_json(uuid, uuid, timestamptz) from public, anon, authenticated;

-- what every bootstrap and delta carries in full (small): the settings, the rate, taxes, units, price lists, users, quick buttons, the open shift
create or replace function private.pos_common_json(p_company uuid, p_term public.pos_terminals)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'terminal', jsonb_build_object('id', p_term.id, 'code', p_term.code, 'name', p_term.name, 'branch_id', p_term.branch_id),
    'company', (select jsonb_build_object('id', c.id, 'name', c.name, 'base_currency', c.base_currency, 'timezone', c.timezone,
                        'settings', (select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb) from jsonb_each(coalesce(c.settings, '{}'::jsonb)) s
                                      where s.key in ('allow_negative_stock', 'price_rounding_step', 'scale_barcode', 'receipt', 'whatsapp_template')))
                  from public.companies c where c.id = p_company),
    'subscription_ends_at', (select coalesce(c.subscription_ends_at, c.trial_ends_at) from public.companies c where c.id = p_company),
    'branch', (select jsonb_build_object('id', b.id, 'code', b.code, 'name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone,
                       'settings', coalesce(b.settings, '{}'::jsonb))
                 from public.branches b where b.company_id = p_company and b.id = p_term.branch_id),
    'warehouse', (select jsonb_build_object('id', w.id, 'code', w.code, 'name_ar', w.name_ar) from public.warehouses w
                   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1),
    'cash_account_id', private.pos_drawer_box(p_company, p_term.branch_id),
    'rates', private.pos_rates(p_company),
    'taxes', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name_ar', t.name_ar, 'rate', t.rate, 'is_inclusive', t.is_inclusive, 'is_active', t.is_active)
                                        order by t.name_ar), '[]'::jsonb) from public.taxes t where t.company_id = p_company),
    'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name_ar', u.name_ar, 'name_en', u.name_en, 'is_active', u.is_active) order by u.name_ar), '[]'::jsonb)
                from public.units u where u.company_id = p_company),
    'price_lists', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name_ar', l.name_ar, 'name_en', l.name_en, 'is_default', l.is_default) order by l.name_ar), '[]'::jsonb)
                      from public.price_lists l where l.company_id = p_company and l.is_active),
    'users', private.pos_users_json(p_company, p_term.branch_id),
    'quick_buttons', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'item_id', q.item_id, 'item_unit_id', q.item_unit_id, 'position', q.position, 'label', q.label)
                                                order by q.position, q.id), '[]'::jsonb)
                        from public.pos_quick_buttons q where q.company_id = p_company and (q.branch_id is null or q.branch_id = p_term.branch_id)),
    'open_shift', (select jsonb_build_object('id', s.id, 'opened_at', s.opened_at, 'opening_cash', s.opening_cash, 'cashier_member_id', s.cashier_member_id)
                     from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open'));
$$;
revoke execute on function private.pos_common_json(uuid, public.pos_terminals) from public, anon, authenticated;

-- ================================================================ pos_bootstrap
-- Everything the terminal needs to sell offline for its branch (TRD 04 §3): the common part, every active item, the stock of the branch sales warehouse (with
-- batches), the customers of the branch with their balance, server_time. Needs pos.use at the terminal's branch (allowed when the subscription is read-only:
-- a read). Active terminals only (TERMINAL_NOT_ACTIVE). 6 per terminal per hour (rule rpc:pos_bootstrap). NO cost figure anywhere.
-- server_time = the time to pass as pos_delta's p_since (it lags the clock by a minute so a change committed late is sent twice rather than never).
create or replace function public.pos_bootstrap(p_company_id uuid, p_terminal_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
  v_rule record;
  v_wh uuid;
begin
  perform private.authorize(p_company_id, 'pos.use', null, false);
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id, false);
  select * into v_rule from private.rate_limit_rules r where r.scope = 'rpc:pos_bootstrap';
  if found then
    perform private.hit('term:' || v_t.id::text || ':pos_bootstrap', v_rule.max_hits, v_rule.window_seconds);
  end if;
  update public.pos_terminals t set last_seen_at = clock_timestamp() where t.company_id = p_company_id and t.id = v_t.id;
  select w.id into v_wh from public.warehouses w
   where w.company_id = p_company_id and w.branch_id = v_t.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1;
  return private.pos_common_json(p_company_id, v_t) || jsonb_build_object(
    'items', private.pos_items_json(p_company_id, v_t.branch_id, null),
    'stock', (select coalesce(jsonb_agg(jsonb_build_object('item_id', s.item_id, 'qty', s.qty, 'batches', s.batches) order by s.item_id), '[]'::jsonb)
                from (select sb.item_id, sum(sb.qty) as qty,
                             coalesce(jsonb_agg(jsonb_build_object('batch_id', bt.id, 'batch_no', bt.batch_no, 'expiry_date', bt.expiry_date, 'qty', sb.qty)
                                                order by bt.expiry_date nulls last, bt.batch_no) filter (where sb.batch_id is not null and sb.qty <> 0), '[]'::jsonb) as batches
                        from public.stock_balances sb
                        left join public.batches bt on bt.company_id = sb.company_id and bt.id = sb.batch_id
                       where sb.company_id = p_company_id and sb.warehouse_id = v_wh
                       group by sb.item_id) s),
    'customers', private.pos_customers_json(p_company_id, v_t.branch_id, null),
    'server_time', clock_timestamp() - interval '1 minute');
end $$;
revoke execute on function public.pos_bootstrap(uuid, uuid) from public, anon;
grant execute on function public.pos_bootstrap(uuid, uuid) to authenticated;

-- ================================================================ pos_delta
-- What changed since p_since (the server_time of the previous bootstrap / delta): the items touched since (prices, barcodes, units, the item itself; an item
-- deleted since is listed in deleted_items), the customers changed since, the issues of THIS terminal resolved or discarded since (so the device updates
-- their state), and the common part in full (the current rate included: no separate rate request, TRD 04 §3). Stock is not in the delta (bootstrap).
create or replace function public.pos_delta(p_company_id uuid, p_terminal_id uuid, p_since timestamptz)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_t public.pos_terminals%rowtype;
  v_ids uuid[];
begin
  perform private.authorize(p_company_id, 'pos.use', null, false);
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id, false);
  if p_since is null then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'since', 'code', 'required')));
  end if;
  update public.pos_terminals t set last_seen_at = clock_timestamp() where t.company_id = p_company_id and t.id = v_t.id;
  select coalesce(array_agg(x.item_id), '{}'::uuid[]) into v_ids
    from private.pos_item_touches x where x.company_id = p_company_id and x.touched_at >= p_since;
  return private.pos_common_json(p_company_id, v_t) || jsonb_build_object(
    'items', private.pos_items_json(p_company_id, v_t.branch_id, v_ids),
    'deleted_items', (select coalesce(jsonb_agg(d.id), '[]'::jsonb) from unnest(v_ids) d(id)
                       where not exists (select 1 from public.items i where i.company_id = p_company_id and i.id = d.id)),
    'customers', private.pos_customers_json(p_company_id, v_t.branch_id, p_since),
    'issues', (select coalesce(jsonb_agg(jsonb_build_object('issue_id', i.id, 'client_uuid', i.client_uuid, 'doc_type', i.doc_type, 'kind', i.kind,
                                                            'status', i.status, 'invoice_id', i.invoice_id, 'invoice_number', s.number) order by i.resolved_at), '[]'::jsonb)
                 from public.sync_issues i left join public.sales_invoices s on s.company_id = i.company_id and s.id = i.invoice_id
                where i.company_id = p_company_id and i.terminal_id = v_t.id and i.resolved_at >= p_since),
    'server_time', clock_timestamp() - interval '1 minute');
end $$;
revoke execute on function public.pos_delta(uuid, uuid, timestamptz) from public, anon;
grant execute on function public.pos_delta(uuid, uuid, timestamptz) to authenticated;

-- ================================================================ pos_sync
-- p_batch {shifts?, cash_movements?, invoices?, shift_closes?} (arrays; at most 50 documents in all), processed in that order, each document in its own
-- subtransaction (TRD 04 §5). Result {results:[{client_uuid, status:'posted'|'duplicate'|'rejected'|'discarded', id?, number?, issue_id?, error_code?,
-- error_detail?, warnings?}], server_time}. Needs pos.use at the terminal's branch; active terminals only; 30 per terminal per minute (rule rpc:pos_sync).
create or replace function public.pos_sync(p_company_id uuid, p_terminal_id uuid, p_batch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_t public.pos_terminals%rowtype;
  v_rule record;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_n int := 0;
  v_bid uuid;
  v_res jsonb := '[]'::jsonb;
  v_r jsonb;
  g record;
  v_d jsonb;
begin
  v_member := private.authorize(p_company_id, 'pos.use');
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id);
  select * into v_rule from private.rate_limit_rules r where r.scope = 'rpc:pos_sync';
  if found then
    perform private.hit('term:' || v_t.id::text || ':pos_sync', v_rule.max_hits, v_rule.window_seconds);
  end if;
  if jsonb_typeof(p_batch) is distinct from 'object' then
    v_errors := v_errors || jsonb_build_object('field', 'batch', 'code', 'invalid');
  else
    for v_k in select k from jsonb_object_keys(p_batch) k loop
      if v_k not in ('shifts', 'cash_movements', 'invoices', 'shift_closes') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      elsif jsonb_typeof(p_batch -> v_k) <> 'array' then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      else
        v_n := v_n + jsonb_array_length(p_batch -> v_k);
      end if;
    end loop;
    if jsonb_array_length(v_errors) = 0 and v_n > 50 then
      v_errors := v_errors || jsonb_build_object('field', 'batch', 'code', 'too_large');
    end if;
  end if;
  perform private.pos_fail(v_errors);

  insert into public.sync_batches (company_id, branch_id, terminal_id, member_id, documents)
  values (p_company_id, v_t.branch_id, v_t.id, v_member, v_n) returning id into v_bid;
  for g in select * from (values (1, 'shift', 'shifts'), (2, 'cash_movement', 'cash_movements'), (3, 'invoice', 'invoices'), (4, 'shift_close', 'shift_closes')) x(o, t, k)
            order by x.o loop
    for v_d in select e from jsonb_array_elements(coalesce(p_batch -> g.k, '[]'::jsonb)) with ordinality a(e, n) order by a.n loop
      v_r := private.pos_doc_sync(p_company_id, v_t, g.t, v_d, v_bid);
      v_res := v_res || v_r;
    end loop;
  end loop;
  update public.sync_batches b
     set posted = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' = 'posted'),
         duplicates = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' = 'duplicate'),
         rejected = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' in ('rejected', 'discarded'))
   where b.company_id = p_company_id and b.id = v_bid;
  update public.pos_terminals t set last_sync_at = clock_timestamp(), last_seen_at = clock_timestamp() where t.company_id = p_company_id and t.id = v_t.id;
  return jsonb_build_object('results', v_res, 'server_time', clock_timestamp());
end $$;
revoke execute on function public.pos_sync(uuid, uuid, jsonb) from public, anon;
grant execute on function public.pos_sync(uuid, uuid, jsonb) to authenticated;

-- ================================================================ online shifts
-- The same rules as an uploaded shift, for a terminal that is online. pos_shift_open: the caller is the cashier. Result {id, status:'open', terminal_id,
-- opened_at, opening_cash, cashier_member_id}. pos_shift_close: needs pos.use at the shift's branch; result {id, status:'closed', opening_cash,
-- expected_cash, counted_cash, difference, over_short_entry_id, warnings}.
create or replace function public.pos_shift_open(p_company_id uuid, p_terminal_id uuid, p_opening_cash numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_t public.pos_terminals%rowtype;
  v_id uuid := gen_random_uuid();
  v_s public.pos_shifts%rowtype;
begin
  v_member := private.authorize(p_company_id, 'pos.use');
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id);
  perform private.pos_shift_apply(p_company_id, v_t, jsonb_build_object('client_uuid', v_id, 'cashier_member_id', v_member, 'opened_at', now(),
                                                                        'opening_cash', p_opening_cash));
  select * into v_s from public.pos_shifts s where s.company_id = p_company_id and s.id = v_id;
  return jsonb_build_object('id', v_s.id, 'status', v_s.status, 'terminal_id', v_s.terminal_id, 'opened_at', v_s.opened_at, 'opening_cash', v_s.opening_cash,
                            'cashier_member_id', v_s.cashier_member_id);
end $$;
revoke execute on function public.pos_shift_open(uuid, uuid, numeric) from public, anon;
grant execute on function public.pos_shift_open(uuid, uuid, numeric) to authenticated;

create or replace function public.pos_shift_close(p_company_id uuid, p_shift_id uuid, p_counted_cash numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_branch uuid;
begin
  v_member := private.authorize(p_company_id, 'pos.use');
  select s.branch_id into v_branch from public.pos_shifts s where s.company_id = p_company_id and s.id = p_shift_id;
  if v_branch is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.use', v_branch);
  return private.pos_shift_close_apply(p_company_id, p_shift_id, p_counted_cash, now(), v_member, null);
end $$;
revoke execute on function public.pos_shift_close(uuid, uuid, numeric) from public, anon;
grant execute on function public.pos_shift_close(uuid, uuid, numeric) to authenticated;

-- ================================================================ sync_issue_resolve
-- Needs pos.sync.resolve at the issue's branch. 'retry' posts the stored payload again (or p_payload: the corrected document, same client_uuid) as the
-- original terminal; a failure raises as the document's own error and the issue stays open. 'discard' closes it without posting (for a 'review' issue:
-- acknowledged; a 'review' issue cannot be retried: its document is posted). A closed issue = VALIDATION_FAILED issue_id/not_open.
-- Result {id, status:'resolved'|'discarded', invoice_id?, invoice_number?}.
create or replace function public.sync_issue_resolve(p_company_id uuid, p_issue_id uuid, p_action text, p_payload jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_i public.sync_issues%rowtype;
  v_t public.pos_terminals%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_r jsonb;
  v_inv uuid;
begin
  v_member := private.authorize(p_company_id, 'pos.sync.resolve');
  select * into v_i from public.sync_issues i where i.company_id = p_company_id and i.id = p_issue_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.sync.resolve', v_i.branch_id);
  if p_action is null or p_action not in ('retry', 'discard') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'invalid');
  end if;
  if v_i.status <> 'open' then
    v_errors := v_errors || jsonb_build_object('field', 'issue_id', 'code', 'not_open');
  end if;
  if p_action = 'retry' and v_i.kind = 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_retryable');
  end if;
  if p_payload is not null and (p_action is distinct from 'retry' or jsonb_typeof(p_payload) <> 'object'
       or private.pos_uuid(case when v_i.doc_type = 'shift_close' then p_payload -> 'shift_client_uuid' else p_payload -> 'client_uuid' end) is distinct from v_i.client_uuid) then
    v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'invalid');
  end if;
  perform private.pos_fail(v_errors);

  if p_action = 'retry' then
    select * into v_t from public.pos_terminals t where t.company_id = p_company_id and t.id = v_i.terminal_id;
    v_doc := coalesce(p_payload, v_i.payload);
    v_r := private.pos_doc_apply(p_company_id, v_t, v_i.doc_type, v_doc, v_i.batch_id);
    v_inv := case when v_i.doc_type = 'invoice' then (v_r ->> 'id')::uuid end;
    update public.sync_issues i
       set status = 'resolved', resolution = 'retry', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, invoice_id = v_inv,
           payload = v_doc
     where i.company_id = p_company_id and i.id = v_i.id;
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'invoice_id', v_inv, 'invoice_number', v_r ->> 'number',
                              'warnings', coalesce(v_r -> 'warnings', '[]'::jsonb))
           || case when v_r ? 'issue_id' then jsonb_build_object('review_issue_id', v_r -> 'issue_id') else '{}'::jsonb end;
  end if;
  update public.sync_issues i
     set status = 'discarded', resolution = 'discard', resolved_at = clock_timestamp(), resolved_by_member_id = v_member
   where i.company_id = p_company_id and i.id = v_i.id;
  return jsonb_build_object('id', v_i.id, 'status', 'discarded');
end $$;
revoke execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb) from public, anon;
grant execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb) to authenticated;
