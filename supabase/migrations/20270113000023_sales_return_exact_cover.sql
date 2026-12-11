-- T004 follow-ups Task 10 (N-4, ruling S27): the return replay uses the engine's reversal records (20270113000022), so a return after a reversed
-- outbound move below zero books the exact cost. REPLAY ONLY: nothing else of sales_return_post changes (marked "N-4" in the body).
-- What was wrong (20270112000003 decision E, "KNOWN LIMITATION N-4", pinned by sret_21): an outbound move posted after the returned sale while the
-- item's company quantity is negative, then reversed by an inbound move before the receipt that refills the sale's deficit. The reversing inbound
-- refilled the OLDEST open positions (the sale's), so the replay credited the reversal to the sale and the later receipt partly to the reversed
-- outbound. Example: sale 10 below zero (booked 100), a 5-unit auto-receive transfer, a receipt of 10 @ 20: the return booked 150, exact 200.
-- Decisions:
--  A. "Covered" (the brief's rule): an inbound move covers least(qty, greatest(-Q_before, 0)) (engine record covered_qty); an outbound move opens
--     the part that went below zero (neg_qty). An inbound move that reverses an outbound move (reverses_move_id) FIRST gives back that outbound's own
--     open deficit positions; only the rest of its cover refills the oldest open positions (FIFO). A sale's refilled quantity is the covers
--     attributed to its positions by that rule; its return cost is the booked cost of the unrefilled part plus the covering receipts' cost for the
--     refilled part. S25 and S27 (unrefilled part first, two halves = one full return), I-1, I-2 and I-3 are otherwise unchanged.
--  B. The replay still computes the cover of each move from the company quantity it replays (the same figure the engine records); the engine's
--     reverses_move_id is the only new input. The outbound moves of the window that some inbound move reverses are tracked as ranges of their own
--     (not the line's): their reversal removes positions from the top of the range and every later position moves down, exactly like I-2. I-2 and
--     the exit test consider the line's own ranges only.
--  C. No backfill (Open decision 7): a cost row written before 20270113000022 has no reverses_move_id, so such a reversal is a FIFO cover as before
--     (tested: cov_12).
--  D. No cost figure is added to any result (R20); signature, security definer, search_path and grants unchanged.
-- Redefined (latest bodies; changes marked "N-4"): public.sales_return_post (latest earlier body: 20270112000003_sales_returns.sql).
set local lock_timeout = '5s';

-- ================================================================ sales_return_post (latest earlier body: 20270112000003_sales_returns.sql)
-- Creates and posts a return in one transaction (decisions A-K). Needs sales.return.post at the return's branch.
-- Result {id, number, status:'posted', branch_id, warehouse_id, original_invoice_id, customer_id, return_date, currency, exchange_rate, subtotal, discount_total, tax_total,
-- total, total_base, cash_refund, balance_credit, journal_entry_id, approved_by, lines:[{line_id, line_no, original_line_id, item_id, qty, base_qty, unit_price, net,
-- tax_amount, line_total}], batches:[{line_no, batch_id, base_qty}], payments:[{line_no, method, cash_account_id, currency, amount, rate, amount_base}], warnings:[{code,
-- line?, detail?}]} plus cogs_entry_id only for inventory.cost.view, plus replayed:true on a repeat of the same request. No cost figure is ever returned.
-- Errors: INSUFFICIENT_PERMISSION {sales.return.post}, BRANCH_OUT_OF_SCOPE (pre-read and the locked invoice), SUBSCRIPTION_READ_ONLY, NOT_FOUND (invoice), DUPLICATE
-- {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: request_id (required | invalid | conflict), invoice_id (invalid | not_posted {status}), unknown /
-- not_allowed keys, lines (invalid | too_many_lines), per line original_line_id (required | invalid | not_found | duplicate), qty (invalid | R54 codes | exceeds_returnable {sold,
-- returned, returnable}), batch_id (invalid | not_found | not_tracked | not_original | required), item_id / unit_price / discount / tax_id (as an invoice line),
-- warehouse_id (required | invalid | not_found | transit | inactive {warehouse_id} | branch_mismatch), branch_id (invalid | not_found | mismatch), customer_id (invalid | not_found |
-- inactive | branch_not_allowed | mismatch), currency, price_list_id, return_date (invalid | future | before_invoice {invoice_date} | before_count | before_opening | no_fiscal_period),
-- total/not_positive, payments (required | method_invalid | method_not_allowed | amount_invalid | currency_invalid | currency_mismatch | cash_account_* | duplicate_credit |
-- credit_cash_customer | sum_mismatch {total, paid} | refund_exceeds_paid {max}), notes, approval; APPROVAL_REQUIRED {reason:'no_invoice', context}, INVALID_APPROVER, PERIOD_CLOSED.
create or replace function public.sales_return_post(p_company_id uuid, p_return jsonb, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsr_post$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_member uuid;
  v_cost boolean;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_n0 int;
  v_req uuid;
  v_hash text;
  v_replay boolean := false;
  v_has_inv boolean;
  v_inv_id uuid;
  v_pre public.sales_invoices%rowtype;
  v_inv public.sales_invoices%rowtype;
  v_ret public.sales_returns%rowtype;
  v_prev public.sales_returns%rowtype;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_bid uuid;
  v_branch uuid;
  v_cust public.customers%rowtype;
  v_custf boolean := false;
  v_cur text;
  v_pl uuid;
  v_allowed uuid;
  v_plr public.price_lists%rowtype;
  v_pr numeric;
  v_disc numeric := 0;
  v_notes text;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_mat timestamptz;
  v_derr jsonb;
  v_lines jsonb;
  v_calc jsonb;
  v_rows jsonb := '[]'::jsonb;
  v_row jsonb;
  v_line jsonb;
  v_i int := 0;
  v_ol public.sales_invoice_lines%rowtype;
  v_item public.items%rowtype;
  v_seen uuid[] := '{}';
  v_olid uuid;
  v_qty numeric;
  v_base numeric;
  v_nb uuid;
  v_nbf boolean;
  v_prev_q numeric;
  v_prev_gross numeric;
  v_prev_disc numeric;
  v_prev_hdr numeric;
  v_prev_net numeric;
  v_prev_tax numeric;
  v_prev_dn numeric;
  v_cq numeric;
  v_gn numeric;
  v_gross numeric;
  v_dsc numeric;
  v_hdr numeric;
  v_net numeric;
  v_tax numeric;
  v_dn numeric;
  v_taxacc uuid;
  v_alloc jsonb;
  v_left numeric;
  v_take numeric;
  v_acost numeric;
  v_bq jsonb;
  v_x jsonb;
  v_cov jsonb;
  v_fc timestamptz;
  v_fid uuid;
  v_q0 numeric;
  v_rq numeric;
  v_rn numeric;
  v_rc numeric;
  v_rhi numeric;
  v_ns int;
  v_nseen int;
  v_kx int;
  v_ov numeric;
  v_su numeric;
  v_seg numeric;
  v_ucost numeric;
  v_ids uuid[];
  v_los numeric[];
  v_his numeric[];
  v_cqs numeric[];
  v_ccs numeric[];
  v_bts uuid[];
  v_owns boolean[];   -- N-4: the tracked range is the line's own sale move (true) or a reversed outbound move of another source (false)
  v_kr int;            -- N-4: the tracked range of the outbound move an inbound move reverses
  v_rem numeric;
  v_jx int;
  mv record;
  v_bad boolean;
  a record;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_items uuid[];
  v_rate numeric := 1;
  v_lr numeric;
  v_prate numeric;
  v_age int;
  v_inst timestamptz;
  v_has_stock boolean := false;
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_tot numeric := 0;
  v_sdn numeric := 0;
  v_cost_total numeric := 0;
  v_fraction jsonb;
  -- payments
  v_pay jsonb;
  v_pays jsonb := '[]'::jsonb;
  v_p jsonb;
  v_pi int := 0;
  v_m text;
  v_pc text;
  v_amt numeric;
  v_box public.cash_accounts%rowtype;
  v_boxf boolean;
  v_kind text;
  v_prows jsonb := '[]'::jsonb;
  v_sum numeric := 0;
  v_cash numeric := 0;
  v_credit numeric := 0;
  v_credit_n int := 0;
  v_paid numeric;
  v_refunded numeric;
  -- approval
  v_ap jsonb;
  v_rr text;
  v_appr uuid;
  v_own boolean;
  -- journal
  v_number text;
  v_desc text;
  v_fx jsonb;
  v_jl jsonb := '[]'::jsonb;
  v_entry uuid;
  v_ret_id uuid := gen_random_uuid();
begin
  v_member := private.authorize(p_company_id, 'sales.return.post');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');

  -- ---------------------------------------------------------------- shape
  if p_return is null or jsonb_typeof(p_return) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'return', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_return -> 'invoice_id'), 'null') <> 'null' then
    if jsonb_typeof(p_return -> 'invoice_id') = 'string' and (p_return ->> 'invoice_id') ~* c_uuid then
      v_inv_id := (p_return ->> 'invoice_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'invoice_id', 'code', 'invalid');
    end if;
  end if;
  v_has_inv := v_inv_id is not null;
  for v_k in select k from jsonb_object_keys(p_return) k loop
    if v_k not in ('request_id', 'invoice_id', 'branch_id', 'warehouse_id', 'return_date', 'notes', 'lines', 'payments', 'customer_id', 'price_list_id', 'currency', 'discount') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    elsif v_has_inv and v_k in ('customer_id', 'price_list_id', 'currency', 'discount') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_return -> 'request_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  elsif jsonb_typeof(p_return -> 'request_id') = 'string' and (p_return ->> 'request_id') ~* c_uuid then
    v_req := (p_return ->> 'request_id')::uuid;
  else
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end if;
  v_lines := p_return -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if p_approval is not null then
    if jsonb_typeof(p_approval) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
    else
      for v_k in select k from jsonb_object_keys(p_approval) k loop
        if v_k <> 'token' or jsonb_typeof(p_approval -> v_k) <> 'string' then
          v_errors := v_errors || jsonb_build_object('field', 'approval', 'code', 'invalid');
          exit;
        end if;
      end loop;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the invoice's branch (pre-read), then the replay of an earlier call of the same request
  if v_has_inv then
    select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = v_inv_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'sales.return.post', v_pre.branch_id);
  end if;
  v_hash := md5((p_return - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('sales_return_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.sales_returns x where x.company_id = p_company_id and x.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'sales.return.post', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_ret := v_prev;
  end if;

  if not v_replay then
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;

    -- -------------------------------------------------------------- the document row lock first (an invoice), the state, the customer
    if v_has_inv then
      select * into v_inv from public.sales_invoices i where i.company_id = p_company_id and i.id = v_inv_id for update;
      if v_inv.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'sales.return.post', v_inv.branch_id);
      end if;
      if v_inv.status <> 'posted' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)))::text;
      end if;
      v_branch := v_inv.branch_id;
      v_cur := v_inv.currency;
      v_rate := v_inv.exchange_rate;
      select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = v_inv.customer_id for key share;
      v_custf := true;
    end if;

    -- -------------------------------------------------------------- the branch and the receiving warehouse
    if coalesce(jsonb_typeof(p_return -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'branch_id') <> 'string' or (p_return ->> 'branch_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
      elsif not exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = (p_return ->> 'branch_id')::uuid) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      elsif v_has_inv and (p_return ->> 'branch_id')::uuid <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      else
        v_bid := (p_return ->> 'branch_id')::uuid;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_return -> 'warehouse_id'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'warehouse_id') <> 'string' or (p_return ->> 'warehouse_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
      else
        select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_return ->> 'warehouse_id')::uuid for key share;
        v_whf := found;
        if not v_whf then
          v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
        end if;
      end if;
    elsif v_has_inv then
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_inv.warehouse_id for key share;       -- the sale's own warehouse
      v_whf := found;
    elsif v_bid is not null then
      select * into v_wh from public.warehouses w
       where w.company_id = p_company_id and w.branch_id = v_bid and w.kind = 'normal' and w.is_default_sales and w.is_active for key share;
      v_whf := found;
      if not v_whf then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;
    if v_whf then
      if v_wh.kind = 'transit' or v_wh.branch_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
        v_whf := false;
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', v_wh.id);   -- S13: stock never enters a stopped warehouse
      elsif v_has_inv and v_wh.branch_id <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
      elsif v_bid is not null and v_wh.branch_id <> v_bid then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'mismatch');
      end if;
    end if;
    if not v_has_inv and v_whf then
      v_branch := v_wh.branch_id;
      perform private.authorize(p_company_id, 'sales.return.post', v_branch);
    end if;

    -- -------------------------------------------------------------- the customer, currency and price list of a return WITHOUT an invoice
    if not v_has_inv then
      if coalesce(jsonb_typeof(p_return -> 'customer_id'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'customer_id') <> 'string' or (p_return ->> 'customer_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
        else
          select * into v_cust from public.customers c where c.company_id = p_company_id and c.id = (p_return ->> 'customer_id')::uuid for key share;
          v_custf := found;
          if not v_custf then
            v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
          end if;
        end if;
      else
        select * into v_cust from public.customers c where c.company_id = p_company_id and c.is_cash_customer for key share;
        v_custf := found;
        if not v_custf then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
        end if;
      end if;
      if v_custf then
        if not v_cust.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
        elsif v_branch is not null and not v_cust.all_branches
              and not exists (select 1 from public.customer_branches cb where cb.company_id = p_company_id and cb.customer_id = v_cust.id and cb.branch_id = v_branch) then
          v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
        end if;
        v_cur := v_cust.currency;
      end if;
      if coalesce(jsonb_typeof(p_return -> 'currency'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'currency') <> 'string' or (p_return ->> 'currency') not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
        elsif v_cur is not null and (p_return ->> 'currency') <> v_cur then
          v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
        end if;
      end if;
      -- the price list (ruling S21): the customer's default list (the company's when he has none or his is stopped); another list needs pos.price.override
      if coalesce(jsonb_typeof(p_return -> 'price_list_id'), 'null') <> 'null' then
        if jsonb_typeof(p_return -> 'price_list_id') <> 'string' or (p_return ->> 'price_list_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
        else
          select * into v_plr from public.price_lists l where l.company_id = p_company_id and l.id = (p_return ->> 'price_list_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
          elsif not v_plr.is_active then
            v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'inactive');
          else
            v_pl := v_plr.id;
          end if;
        end if;
      end if;
      if v_custf then
        v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.id = v_cust.price_list_id and l.is_active);
        if v_allowed is null then
          v_allowed := (select l.id from public.price_lists l where l.company_id = p_company_id and l.is_default);
          if v_cust.price_list_id is not null then
            v_warn := v_warn || jsonb_build_object('code', 'CUSTOMER_LIST_INACTIVE', 'detail', jsonb_build_object('price_list_id', v_cust.price_list_id));
          end if;
        end if;
        if v_pl is null then
          v_pl := v_allowed;
        elsif v_pl is distinct from v_allowed and not private.has_permission(p_company_id, 'pos.price.override') then
          v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_customer_list', 'price_list_id', v_allowed);
        end if;
      end if;
      if coalesce(jsonb_typeof(p_return -> 'discount'), 'null') <> 'null' then
        v_txt := case when jsonb_typeof(p_return -> 'discount') in ('number', 'string') then p_return ->> 'discount' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
          v_disc := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('field', 'discount', 'code', 'invalid');
        end if;
      end if;
    end if;

    -- -------------------------------------------------------------- the date, the notes
    v_date := v_today;
    if coalesce(jsonb_typeof(p_return -> 'return_date'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'return_date') = 'string' and (p_return ->> 'return_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        begin
          v_date := (p_return ->> 'return_date')::date;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
        end;
      else
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
      end if;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'future');
      elsif v_has_inv and v_date < v_inv.invoice_date then
        v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
      end if;
    end if;
    if coalesce(jsonb_typeof(p_return -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_return -> 'notes') = 'string' and char_length(btrim(p_return ->> 'notes')) <= 400 then
        v_notes := nullif(btrim(p_return ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    if v_has_inv then
      -- the items of the original lines are locked here (after the invoice, customer and warehouse), so the cost replay below reads them without a concurrent move
      perform private.lock_items((select array_agg(distinct l.item_id order by l.item_id) from public.sales_invoice_lines l
                                   where l.company_id = p_company_id and l.invoice_id = v_inv.id
                                     and l.id in (select (e ->> 'original_line_id')::uuid from jsonb_array_elements(v_lines) e
                                                   where jsonb_typeof(e) = 'object' and (e ->> 'original_line_id') ~* c_uuid)));
      -- WITH an invoice: each line names an original line and a quantity in its unit; the amounts are the proportional, cumulative parts (decision D), the
      -- batches and the cost come from the sale moves of the original line (decision E)
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_n0 := jsonb_array_length(v_errors);
        v_ol := null; v_item := null; v_qty := null; v_base := null; v_nb := null; v_olid := null; v_alloc := '[]'::jsonb; v_bq := null; v_bad := false;
        if jsonb_typeof(v_line) <> 'object' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_line) k loop
          if v_k not in ('original_line_id', 'qty', 'batch_id', 'batches') then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
          end if;
        end loop;
        if coalesce(jsonb_typeof(v_line -> 'original_line_id'), 'null') = 'null' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'required');
        elsif jsonb_typeof(v_line -> 'original_line_id') <> 'string' or (v_line ->> 'original_line_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'invalid');
        else
          v_olid := (v_line ->> 'original_line_id')::uuid;
          select * into v_ol from public.sales_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id = v_olid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'not_found');
            v_ol := null;
          elsif v_olid = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
            v_ol := null;
          else
            v_seen := v_seen || v_olid;
          end if;
        end if;
        v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
        if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
          v_qty := v_txt::numeric;
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' then
          if jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          else
            v_nb := (v_line ->> 'batch_id')::uuid;
          end if;
        end if;
        if coalesce(jsonb_typeof(v_line -> 'batches'), 'null') <> 'null' then
          -- batches:[{batch_id, qty}] (qty in the line's unit): the exact split of a line that was sold from several batches (M-2)
          if v_nb is not null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'conflict');
          elsif jsonb_typeof(v_line -> 'batches') <> 'array' or jsonb_array_length(v_line -> 'batches') not between 1 and 50 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
          else
            v_bq := '[]'::jsonb;
            for v_x in select e from jsonb_array_elements(v_line -> 'batches') e loop
              if jsonb_typeof(v_x) <> 'object' then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
                v_bq := null;
                exit;
              end if;
              v_txt := case when jsonb_typeof(v_x -> 'qty') in ('number', 'string') then v_x ->> 'qty' end;
              if exists (select 1 from jsonb_object_keys(v_x) k where k not in ('batch_id', 'qty'))
                 or jsonb_typeof(v_x -> 'batch_id') is distinct from 'string' or (v_x ->> 'batch_id') !~* c_uuid
                 or v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
                v_bq := null;
                exit;
              elsif exists (select 1 from jsonb_array_elements(v_bq) y where (y ->> 'batch_id')::uuid = (v_x ->> 'batch_id')::uuid) then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'duplicate');
                v_bq := null;
                exit;
              end if;
              v_bq := v_bq || jsonb_build_object('batch_id', (v_x ->> 'batch_id')::uuid, 'qty', v_txt::numeric);
            end loop;
          end if;
        end if;
        if v_ol.id is null or v_qty is null or jsonb_array_length(v_errors) > v_n0 then
          continue;
        end if;
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = v_ol.item_id;
        v_base := v_qty * v_ol.factor;
        if v_bq is not null then
          select coalesce(jsonb_agg(jsonb_build_object('batch_id', y ->> 'batch_id', 'base_qty', (y ->> 'qty')::numeric * v_ol.factor)), '[]'::jsonb) into v_bq from jsonb_array_elements(v_bq) y;
          if (select coalesce(sum((y ->> 'base_qty')::numeric), 0) from jsonb_array_elements(v_bq) y) <> v_base then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'sum_mismatch', 'qty', trim_scale(v_qty));
            continue;
          end if;
        end if;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
          continue;
        end if;
        -- what earlier returns of this line already took (the invoice row is locked: nobody adds a return meanwhile)
        select coalesce(sum(x.base_qty), 0), coalesce(sum(x.gross), 0), coalesce(sum(x.discount), 0), coalesce(sum(x.header_discount), 0), coalesce(sum(x.net), 0),
               coalesce(sum(x.tax_amount), 0), coalesce(sum(x.discount_net), 0)
          into v_prev_q, v_prev_gross, v_prev_disc, v_prev_hdr, v_prev_net, v_prev_tax, v_prev_dn
          from public.sales_return_lines x where x.company_id = p_company_id and x.original_line_id = v_ol.id;
        if v_prev_q + v_base > v_ol.base_qty then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', v_ol.qty,
                                                     'returned', trim_scale(v_prev_q / v_ol.factor), 'returnable', trim_scale((v_ol.base_qty - v_prev_q) / v_ol.factor));
          continue;
        end if;
        v_cq := v_prev_q + v_base;
        -- the parts of the line, cumulative to the cent (decision D)
        v_gn := case when v_ol.tax_rate is null then v_ol.gross else (select t.net from private.compute_tax(v_ol.gross, v_ol.tax_rate, v_ol.tax_inclusive) t) end;
        v_gross := round(v_ol.gross * v_cq / v_ol.base_qty, 2) - v_prev_gross;
        v_dsc := round(v_ol.discount * v_cq / v_ol.base_qty, 2) - v_prev_disc;
        v_hdr := round(v_ol.header_discount * v_cq / v_ol.base_qty, 2) - v_prev_hdr;
        v_net := round(v_ol.net * v_cq / v_ol.base_qty, 2) - v_prev_net;
        v_tax := round(v_ol.tax_amount * v_cq / v_ol.base_qty, 2) - v_prev_tax;
        v_dn := round((v_gn - v_ol.net) * v_cq / v_ol.base_qty, 2) - v_prev_dn;
        v_taxacc := (select t.account_out from public.taxes t where t.company_id = p_company_id and t.id = v_ol.tax_id);
        -- the batches and the original cost (stock items only)
        if v_item.kind <> 'stock' and (v_nb is not null or v_bq is not null) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bq is not null then 'batches' else 'batch_id' end, 'code', 'not_tracked');
          continue;
        end if;
        if v_item.kind = 'stock' then
          if (v_nb is not null or v_bq is not null) and not v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bq is not null then 'batches' else 'batch_id' end, 'code', 'not_tracked');
            continue;
          end if;
          if v_bq is not null and exists (select 1 from jsonb_array_elements(v_bq) x
                                           where not exists (select 1 from public.stock_moves m where m.company_id = p_company_id and m.source_type = 'sales_invoice'
                                                                and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
                                                                and m.batch_id = (x ->> 'batch_id')::uuid)) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'not_original');
            continue;
          end if;
          -- S25 (units sold below zero): the engine books the real cost of a deficit on the RECEIPT that refills it (cost_diff = deficit covered x (receipt unit
          -- cost - the average before)), so the units that were sold below zero end up costed at the unit cost of the inbound moves that covered them. The item's
          -- non-transit moves are replayed in posting order (created_at, id), the way the engine computes its quantity: the part of a sale move that went below zero
          -- takes the next free positions of the deficit queue, an inbound move into a negative balance refills the oldest open positions first (FIFO), at its
          -- own unit cost (stock_move_costs.unit_cost_base). A refilled unit costs what the covering receipt cost; the part of the sale from positive stock and any
          -- part of the deficit not refilled yet keep the booked cost. The item rows are locked before (see lock_items above the lines), so the replay is not stale.
          --   * Early exit (no replay): the replay can only change a cost when a later move of the item carries a non-zero cost_diff_amount. A cover at v_c = A has
          --     diff 0 and costs exactly the booked cost (A stays fixed while the quantity is <= 0, and a deficit stays open only while it is), so skipping is correct;
          --     a sale that never went below zero has no range and the replay ends at once.
          --   * Bounded window: the replay starts at the line's first sale move (positions are rebased to the open queue at that move: the deficit open before it
          --     comes first) and stops as soon as every deficit range of the line is refilled.
          --   * N-5 / I-2 / I-3: the line's own earlier returns (source_type sales_return, original_line_id = this line) first give back the open positions of the
          --     returned batch (never a cover of those units); only the excess (refilled units) acts as an ordinary inbound at its unit cost (see the loop).
          --   * Return order (h): a return takes the UNREFILLED part of a batch first, at the booked cost of those units, then the refilled part at the receipts' cost, so
          --     two half-returns are the same as one full return, and a return into a partly open deficit leaves no COGS behind. The cost of the first r units of a batch is
          --     f(r) = round(booked cost of the unrefilled part x min(r, U) / U + cost of the refilled part x max(r - U, 0) / refilled, 2), U = sold - refilled; a return takes
          --     f(returned before + this return) - what the earlier returns booked, and a return that crosses U is posted as two moves (unrefilled, then refilled).
          v_cov := '[]'::jsonb;
          v_fid := null;
          select m.created_at, m.id into v_fc, v_fid
            from public.stock_moves m
           where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
           order by m.created_at, m.id limit 1;
          if v_fid is not null and exists (select 1 from public.stock_moves x
                                             join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                                             join public.stock_move_costs kc on kc.company_id = x.company_id and kc.move_id = x.id
                                            where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) > (v_fc, v_fid) and kc.cost_diff_amount <> 0) then
            -- the company quantity just before the line's first sale move = today's quantity (stock_balances, written only by the engine together with each move)
            -- minus the moves from that sale move on: a range scan of stock_moves_item_seq_idx bounded by the sale, not the item's whole history
            v_q0 := (select coalesce(sum(sb.qty), 0) from public.stock_balances sb
                       join public.warehouses wh on wh.company_id = sb.company_id and wh.id = sb.warehouse_id and wh.kind <> 'transit'
                      where sb.company_id = p_company_id and sb.item_id = v_ol.item_id)
                  - (select coalesce(sum(x.qty), 0)
                       from public.stock_moves x join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                      where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) >= (v_fc, v_fid));
            select count(*) into v_ns from public.stock_moves m
             where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale';
            v_rq := v_q0; v_rn := greatest(- v_q0, 0); v_rc := 0; v_rhi := 0; v_nseen := 0;
            v_ids := '{}'; v_los := '{}'; v_his := '{}'; v_cqs := '{}'; v_ccs := '{}'; v_bts := '{}'; v_owns := '{}';
            for mv in
              select x.id, x.qty, x.batch_id, kc.unit_cost_base as uc,
                     kc.reverses_move_id as rv,                                                                   -- N-4
                     (x.qty < 0 and exists (select 1 from public.stock_move_costs z
                                             where z.company_id = x.company_id and z.reverses_move_id = x.id)) as is_rvd,   -- N-4
                     (x.source_type = 'sales_invoice' and x.source_id = v_inv.id and x.source_line_id = v_ol.id and x.move_type = 'sale') as is_sale,
                     (x.source_type = 'sales_return' and x.source_line_id in (select y.id from public.sales_return_lines y
                                                                                where y.company_id = p_company_id and y.original_line_id = v_ol.id)) as is_own
                from public.stock_moves x
                join public.warehouses wh on wh.company_id = x.company_id and wh.id = x.warehouse_id and wh.kind <> 'transit'
                left join public.stock_move_costs kc on kc.company_id = x.company_id and kc.move_id = x.id
               where x.company_id = p_company_id and x.item_id = v_ol.item_id and (x.created_at, x.id) >= (v_fc, v_fid)
               order by x.created_at, x.id
            loop
              if mv.qty < 0 then
                v_ov := greatest(- mv.qty - greatest(v_rq, 0), 0);
                if mv.is_sale then
                  v_nseen := v_nseen + 1;
                  if v_ov > 0 then
                    v_ids := array_append(v_ids, mv.id);
                    v_los := array_append(v_los, v_rn);
                    v_his := array_append(v_his, v_rn + v_ov);
                    v_cqs := array_append(v_cqs, 0::numeric);
                    v_ccs := array_append(v_ccs, 0::numeric);
                    v_bts := array_append(v_bts, mv.batch_id);
                    v_owns := array_append(v_owns, true);
                    v_rhi := v_rn + v_ov;
                  end if;
                elsif mv.is_rvd and v_ov > 0 then
                  -- N-4: an outbound move of another source that a later inbound move reverses: its deficit positions are tracked so that its
                  -- reversal can give them back (below)
                  v_ids := array_append(v_ids, mv.id);
                  v_los := array_append(v_los, v_rn);
                  v_his := array_append(v_his, v_rn + v_ov);
                  v_cqs := array_append(v_cqs, 0::numeric);
                  v_ccs := array_append(v_ccs, 0::numeric);
                  v_bts := array_append(v_bts, mv.batch_id);
                  v_owns := array_append(v_owns, false);
                end if;
                v_rn := v_rn + v_ov;
              else
                v_ov := least(mv.qty, greatest(- v_rq, 0));
                if v_ov > 0 and mv.rv is not null then
                  -- N-4 (ruling S27): an inbound move that reverses an outbound move (engine record reverses_move_id: an invoice cancel, an auto-receive
                  -- or transit transfer) first gives back THAT move's own open positions (from the top of its range; every later position moves down),
                  -- like I-2; only the rest of its cover refills the oldest open positions (FIFO). A reversed move that opened no position inside the
                  -- window (it was posted before the line's first sale) is not tracked: its positions lie below the line's, where giving them back and
                  -- filling FIFO have the same effect on the line. A move posted before 20270113000022 has no link and is a FIFO cover, as before.
                  v_kr := array_position(v_ids, mv.rv);
                  if v_kr is not null and not v_owns[v_kr] then
                    v_su := least(v_ov, v_his[v_kr] - greatest(v_los[v_kr], v_rc));
                    if v_su > 0 then
                      v_his[v_kr] := v_his[v_kr] - v_su;
                      for v_jx in v_kr + 1 .. array_length(v_ids, 1) loop
                        v_los[v_jx] := v_los[v_jx] - v_su;
                        v_his[v_jx] := v_his[v_jx] - v_su;
                      end loop;
                      v_rn := v_rn - v_su;
                      v_ov := v_ov - v_su;
                      v_rhi := 0;
                      for v_jx in 1 .. array_length(v_ids, 1) loop
                        if v_owns[v_jx] then v_rhi := v_his[v_jx]; end if;
                      end loop;
                    end if;
                  end if;
                end if;
                if v_ov > 0 and mv.is_own then
                  -- I-2: the line's own earlier return gives back units of the line's OWN open deficit in the SAME batch (the unrefilled part goes first): it
                  -- removes positions from the top of that batch's open ranges and every later position moves down, instead of filling the oldest open positions
                  -- of the queue (which may belong to another document's older deficit). I-3: what exceeds them (refilled units of that batch) is an ordinary
                  -- inbound at its unit cost: it fills the oldest open positions, which may be another batch of the same line (a cover of that batch).
                  v_rem := v_ov;
                  for v_kx in reverse coalesce(array_length(v_ids, 1), 0) .. 1 loop
                    exit when v_rem <= 0;
                    continue when not v_owns[v_kx];                                                                 -- N-4: the line's own ranges only
                    continue when v_bts[v_kx] is distinct from mv.batch_id;
                    v_su := least(v_rem, v_his[v_kx] - greatest(v_los[v_kx], v_rc));
                    if v_su > 0 then
                      v_his[v_kx] := v_his[v_kx] - v_su;
                      for v_jx in v_kx + 1 .. array_length(v_ids, 1) loop
                        v_los[v_jx] := v_los[v_jx] - v_su;
                        v_his[v_jx] := v_his[v_jx] - v_su;
                      end loop;
                      v_rn := v_rn - v_su;
                      v_rem := v_rem - v_su;
                    end if;
                  end loop;
                  v_rhi := 0;                                                                                     -- N-4: the top of the line's last own range
                  for v_jx in 1 .. coalesce(array_length(v_ids, 1), 0) loop
                    if v_owns[v_jx] then v_rhi := v_his[v_jx]; end if;
                  end loop;
                  v_ov := v_rem;
                end if;
                if v_ov > 0 then
                  for v_kx in 1 .. coalesce(array_length(v_ids, 1), 0) loop
                    v_su := greatest(0, least(v_his[v_kx], v_rc + v_ov) - greatest(v_los[v_kx], v_rc));
                    v_cqs[v_kx] := v_cqs[v_kx] + v_su;
                    v_ccs[v_kx] := v_ccs[v_kx] + v_su * coalesce(mv.uc, 0);
                  end loop;
                  v_rc := v_rc + v_ov;
                end if;
              end if;
              v_rq := v_rq + mv.qty;
              exit when v_nseen >= v_ns and v_rc >= v_rhi;
            end loop;
            v_cov := coalesce((select jsonb_agg(jsonb_build_object('id', t.i, 'q', t.q, 'c', t.c)) from unnest(v_ids, v_cqs, v_ccs) as t(i, q, c) where t.q > 0), '[]'::jsonb);
          end if;
          v_left := v_base;
          for a in
            select s.batch_id, s.sold_q, s.bk, s.cbk, s.cq, s.cc, coalesce(t.ret_q, 0) as ret_q, coalesce(t.ret_k, 0) as ret_k
              from (select m.batch_id, - sum(m.qty) as sold_q, sum(- k.cost_amount) as bk,
                           sum(coalesce(c.q, 0) * (- k.cost_amount) / (- m.qty)) as cbk, sum(coalesce(c.q, 0)) as cq, sum(coalesce(c.c, 0)) as cc
                      from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
                      left join jsonb_to_recordset(v_cov) as c(id uuid, q numeric, c numeric) on c.id = m.id
                     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id and m.source_line_id = v_ol.id and m.move_type = 'sale'
                     group by m.batch_id) s
              left join (select m.batch_id, sum(m.qty) as ret_q, sum(k.cost_amount) as ret_k
                           from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
                          where m.company_id = p_company_id and m.source_type = 'sales_return' and m.move_type = 'sale_return'
                            and m.source_id in (select x.id from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id)
                            and m.source_line_id in (select y.id from public.sales_return_lines y where y.company_id = p_company_id and y.original_line_id = v_ol.id)
                          group by m.batch_id) t on t.batch_id is not distinct from s.batch_id
              left join public.batches bt on bt.company_id = p_company_id and bt.item_id = v_ol.item_id and bt.id = s.batch_id
             order by bt.expiry_date nulls last, bt.batch_no, s.batch_id
          loop
            if v_bq is not null then
              -- the caller split the line: each named batch is capped at what was sold from it minus what already came back to it
              v_take := coalesce((select sum((x ->> 'base_qty')::numeric) from jsonb_array_elements(v_bq) x where (x ->> 'batch_id')::uuid is not distinct from a.batch_id), 0);
              if v_take > a.sold_q - a.ret_q then
                v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'exceeds_returnable', 'batch_id', a.batch_id,
                              'sold', trim_scale(a.sold_q / v_ol.factor), 'returned', trim_scale(a.ret_q / v_ol.factor), 'returnable', trim_scale((a.sold_q - a.ret_q) / v_ol.factor));
                v_bad := true;
                v_take := 0;
              end if;
            elsif v_nb is not null and a.batch_id is distinct from v_nb then
              continue;
            else
              v_take := least(a.sold_q - a.ret_q, v_left);
            end if;
            if v_take <= 0 then
              continue;
            end if;
            -- the unrefilled part U of the batch goes first, then the refilled part (see the return order above)
            v_su := a.sold_q - a.cq;
            v_seg := least(v_take, greatest(v_su - a.ret_q, 0));
            v_acost := greatest(round(case when v_su > 0 then (a.bk - a.cbk) * least(a.ret_q + v_take, v_su) / v_su else 0 end
                                      + case when a.cq > 0 then a.cc * greatest(a.ret_q + v_take - v_su, 0) / a.cq else 0 end, 2) - a.ret_k, 0);
            v_ucost := case when v_seg > 0 then least(v_acost, greatest(round(case when v_su > 0 then (a.bk - a.cbk) * (a.ret_q + v_seg) / v_su else 0 end, 2) - a.ret_k, 0)) else 0 end;
            if v_seg > 0 then
              v_alloc := v_alloc || jsonb_build_object('batch_id', a.batch_id, 'seg', 1, 'base_qty', v_seg, 'cost', v_ucost);
            end if;
            if v_take - v_seg > 0 then
              v_alloc := v_alloc || jsonb_build_object('batch_id', a.batch_id, 'seg', 2, 'base_qty', v_take - v_seg, 'cost', v_acost - v_ucost);
            end if;
            v_left := v_left - v_take;
          end loop;
          if v_bad then
            continue;
          end if;
          if v_nb is not null and not exists (select 1 from jsonb_array_elements(v_alloc) x where (x ->> 'batch_id')::uuid = v_nb)
             and not exists (select 1 from public.stock_moves m where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_inv.id
                                and m.source_line_id = v_ol.id and m.move_type = 'sale' and m.batch_id = v_nb) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_original');
            continue;
          end if;
          if v_left > 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_returnable', 'sold', v_ol.qty,
                          'returned', trim_scale(v_prev_q / v_ol.factor), 'returnable', trim_scale((v_base - v_left) / v_ol.factor));
            if v_nb is not null then
              v_errors := jsonb_set(v_errors, array[(jsonb_array_length(v_errors) - 1)::text, 'batch_id'], to_jsonb(v_nb));
            end if;
            continue;
          end if;
          v_has_stock := true;
        end if;
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'id', gen_random_uuid(), 'original_line_id', v_ol.id, 'item_id', v_ol.item_id, 'item_unit_id', v_ol.item_unit_id,
          'unit_id', (select u.unit_id from public.item_units u where u.company_id = p_company_id and u.id = v_ol.item_unit_id),
          'qty', trim_scale(v_qty), 'factor', trim_scale(v_ol.factor), 'base_qty', trim_scale(v_base), 'unit_price', v_ol.unit_price, 'list_price', v_ol.list_price,
          'gross', v_gross, 'discount', v_dsc, 'header_discount', v_hdr, 'tax_id', v_ol.tax_id, 'tax_rate', v_ol.tax_rate, 'tax_inclusive', v_ol.tax_inclusive,
          'tax_account_out', v_taxacc, 'net', v_net, 'tax_amount', v_tax, 'discount_net', v_dn, 'line_total', v_net + v_tax, 'batch_id', v_nb,
          'kind', v_item.kind, 'track_batches', v_item.track_batches, 'alloc', v_alloc);
      end loop;
    else
      -- WITHOUT an invoice: priced as an invoice line (S18 / S21 / S22); the cost is the current average
      begin
        v_lr := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
      exception when sqlstate 'P0001' then
        v_lr := null;
      end;
      v_calc := private.sales_doc_lines(p_company_id, v_lines, v_disc, true, v_branch, v_pl, v_cur, v_lr, private.has_permission(p_company_id, 'pos.price.override'));
      v_errors := v_errors || (v_calc -> 'errors');
      v_prate := case when (v_calc ->> 'rate_used')::boolean then v_lr end;
      if jsonb_array_length(v_calc -> 'errors') = 0 then
        for v_row in select e from jsonb_array_elements(v_calc -> 'rows') e loop
          if (v_row ->> 'kind') = 'stock' then
            v_has_stock := true;
            if (v_row ->> 'track_batches')::boolean and (v_row ->> 'batch_id') is null then
              v_errors := v_errors || jsonb_build_object('line', (v_row ->> 'line_no')::int, 'field', 'batch_id', 'code', 'required');
            end if;
          end if;
          v_gn := case when (v_row ->> 'tax_rate') is null then (v_row ->> 'gross')::numeric
                       else (select t.net from private.compute_tax((v_row ->> 'gross')::numeric, (v_row ->> 'tax_rate')::numeric, (v_row ->> 'tax_inclusive')::boolean) t) end;
          v_rows := v_rows || (v_row || jsonb_build_object('id', gen_random_uuid(), 'original_line_id', null, 'discount_net', v_gn - (v_row ->> 'net')::numeric,
                                                            'tax_account_out', v_row -> 'tax_account_out', 'alloc', '[]'::jsonb));
        end loop;
      end if;
    end if;
    if v_has_stock and not v_whf and not exists (select 1 from jsonb_array_elements(v_errors) x where x ->> 'field' in ('warehouse_id', 'branch_id')) then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    end if;

    -- -------------------------------------------------------------- the totals
    select coalesce(sum((x ->> 'gross')::numeric), 0), coalesce(sum((x ->> 'discount')::numeric + (x ->> 'header_discount')::numeric), 0),
           coalesce(sum((x ->> 'tax_amount')::numeric), 0), coalesce(sum((x ->> 'line_total')::numeric), 0), coalesce(sum((x ->> 'discount_net')::numeric), 0)
      into v_sub, v_dt, v_tt, v_tot, v_sdn from jsonb_array_elements(v_rows) x;
    if jsonb_array_length(v_errors) = 0 and v_tot <= 0 then
      v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
    end if;

    -- -------------------------------------------------------------- the refund rows (the shape, the boxes, the sum, the cap)
    v_pay := p_return -> 'payments';
    if coalesce(jsonb_typeof(v_pay), 'null') = 'null' or (jsonb_typeof(v_pay) = 'array' and jsonb_array_length(v_pay) = 0) then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'required');
    elsif jsonb_typeof(v_pay) <> 'array' or jsonb_array_length(v_pay) > 10 then
      v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'invalid');
    else
      for v_p in select e from jsonb_array_elements(v_pay) e loop
        v_pi := v_pi + 1;
        v_n0 := jsonb_array_length(v_errors);
        v_box := null; v_boxf := false;
        if jsonb_typeof(v_p) <> 'object' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'invalid');
          continue;
        end if;
        for v_k in select k from jsonb_object_keys(v_p) k loop
          if v_k not in ('method', 'amount', 'currency', 'cash_account_id', 'reference', 'attachment_path') then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'unknown');
          end if;
        end loop;
        v_m := case when jsonb_typeof(v_p -> 'method') = 'string' then v_p ->> 'method' end;
        if v_m = 'cash_usd' then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_not_allowed');
        elsif v_m is null or v_m not in ('cash', 'bank', 'credit') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'method_invalid');
        end if;
        v_txt := case when jsonb_typeof(v_p -> 'amount') in ('number', 'string') then v_p ->> 'amount' end;
        v_amt := null;
        if v_txt is null or v_txt !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' or v_txt::numeric <= 0 then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'amount_invalid');
        else
          v_amt := v_txt::numeric;
        end if;
        v_pc := case when jsonb_typeof(v_p -> 'currency') = 'string' then v_p ->> 'currency' end;
        if v_pc is null or v_pc not in ('SDG', 'USD') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_invalid');
        elsif v_cur is not null and v_pc <> v_cur then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'currency_mismatch');
        end if;
        if coalesce(jsonb_typeof(v_p -> 'reference'), 'null') <> 'null' and (jsonb_typeof(v_p -> 'reference') <> 'string' or char_length(v_p ->> 'reference') > 120) then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'reference_invalid');
        end if;
        if coalesce(jsonb_typeof(v_p -> 'attachment_path'), 'null') <> 'null'
           and (jsonb_typeof(v_p -> 'attachment_path') <> 'string' or char_length(v_p ->> 'attachment_path') > 500
                or (v_p ->> 'attachment_path') not like p_company_id::text || '/%') then
          v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'attachment_invalid');
        end if;
        if v_m = 'credit' then
          if v_custf and v_cust.is_cash_customer then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'credit_cash_customer');
          end if;
          if v_credit_n > 0 then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'duplicate_credit');
          end if;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_allowed');
          end if;
          v_credit_n := v_credit_n + 1;
          v_credit := v_credit + coalesce(v_amt, 0);
        elsif v_m in ('cash', 'bank') then
          v_cash := v_cash + coalesce(v_amt, 0);
          v_kind := case when v_m = 'bank' then 'bank' else 'cash' end;
          if coalesce(jsonb_typeof(v_p -> 'cash_account_id'), 'null') <> 'null' then
            if jsonb_typeof(v_p -> 'cash_account_id') <> 'string' or (v_p ->> 'cash_account_id') !~* c_uuid then
              v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_invalid');
            else
              select * into v_box from public.cash_accounts x where x.company_id = p_company_id and x.id = (v_p ->> 'cash_account_id')::uuid;
              if not found then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_not_found');
              elsif not v_box.is_active then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_inactive');
              elsif v_branch is not null and v_box.branch_id <> v_branch then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_branch');
              elsif v_pc is not null and v_box.currency <> v_pc then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_currency');
              elsif v_box.kind <> v_kind then
                v_errors := v_errors || jsonb_build_object('field', 'payments', 'line', v_pi, 'code', 'cash_account_kind');
              else
                v_boxf := true;
              end if;
            end if;
          elsif v_branch is not null and v_pc is not null then
            select x.* into v_box from public.cash_accounts x
             where x.company_id = p_company_id and x.branch_id = v_branch and x.kind = v_kind and x.currency = v_pc and x.is_active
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
        v_sum := v_sum + coalesce(v_amt, 0);
      end loop;
      if jsonb_array_length(v_errors) = 0 and v_sum <> v_tot then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'sum_mismatch', 'total', v_tot, 'paid', v_sum);
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the items (ascending), R54, the date guards
    select array_agg(distinct (x ->> 'item_id')::uuid) into v_items from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock';
    perform private.lock_items(v_items);
    for v_row in select e from jsonb_array_elements(v_rows) e order by (e ->> 'line_no')::int loop
      v_fraction := private.qty_fraction_check(p_company_id, (v_row ->> 'item_id')::uuid, (v_row ->> 'unit_id')::uuid, (v_row ->> 'qty')::numeric, (v_row ->> 'factor')::numeric);
      if v_fraction is not null then
        v_errors := v_errors || (jsonb_build_object('line', (v_row ->> 'line_no')::int, 'field', 'qty') || v_fraction);
      end if;
    end loop;
    if v_has_stock then
      select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'return_date')), '[]'::jsonb) into v_derr
        from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh.id, v_date,
               (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'item_id', (x ->> 'item_id')::uuid) order by (x ->> 'line_no')::int), '[]'::jsonb)
                  from jsonb_array_elements(v_rows) x where x ->> 'kind' = 'stock'))) e;
      v_errors := v_errors || v_derr;
    end if;
    if v_has_inv and v_cash > 0 then
      -- a cash refund is never larger than what the invoice was paid (net of the cash refunded by its earlier returns): decision G
      v_paid := v_inv.paid_amount + private.document_allocated(p_company_id, 'sales_invoice', v_inv.id);
      select coalesce(sum(x.cash_refund), 0) into v_refunded from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id;
      if v_cash > greatest(v_paid - v_refunded, 0) then
        v_errors := v_errors || jsonb_build_object('field', 'payments', 'code', 'refund_exceeds_paid', 'max', greatest(v_paid - v_refunded, 0));
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the approval of a return WITHOUT an invoice (decision F)
    if not v_has_inv then
      v_rr := 'return:' || v_tot::text || ':' || v_cash::text || ':' || v_cust.id::text || ':' || coalesce(v_wh.id::text, '-') || ':' || v_date::text || ':'
              || md5((select coalesce(string_agg((x ->> 'item_id') || '/' || (x ->> 'item_unit_id') || '/' || (x ->> 'qty') || '/' || (x ->> 'unit_price') || '/'
                                                 || coalesce(x ->> 'batch_id', '-') || '/' || (x ->> 'line_total'), ',' order by (x ->> 'line_no')::int), '')
                        from jsonb_array_elements(v_rows) x)
                     || '|' || (select coalesce(string_agg((y ->> 'method') || '/' || (y ->> 'amount') || '/' || coalesce(y ->> 'cash_account_id', '-') || '/' || coalesce(y ->> 'account_id', '-'), ',' order by (y ->> 'line_no')::int), '')
                                  from jsonb_array_elements(v_prows) y));
      v_own := private.has_permission(p_company_id, 'sales.return.approve');
      if v_own then
        v_appr := v_member;
      else
        if p_approval is null or (p_approval ->> 'token') is null then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED',
            detail = jsonb_build_object('reason', 'no_invoice', 'context', jsonb_build_object('type', 'sales_return', 'id', v_req::text, 'reason', v_rr))::text;
        end if;
        v_ap := jsonb_build_object('token', p_approval ->> 'token');
        v_appr := private.verify_approval(p_company_id, v_ap, 'sales.return.approve', jsonb_build_object('type', 'sales_return', 'id', v_req::text, 'reason', v_rr));
      end if;
    end if;

    -- -------------------------------------------------------------- the rate of a return without an invoice in USD
    if not v_has_inv and v_cur = 'USD' then
      v_inst := private.sales_rate_at(p_company_id, v_date);
      v_rate := private.current_rate(p_company_id, 'USD', v_inst);
      v_age := private.rate_age_minutes(p_company_id, 'USD', v_inst);
      if v_age > 1440 then
        v_warn := v_warn || jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('age_minutes', v_age));
      end if;
    end if;

    -- -------------------------------------------------------------- the fiscal period, then the moves (the engine returns the amounts; the entry posts them)
    perform private.assert_period_open(p_company_id, v_date);
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
    if v_has_inv then
      -- I-1: per item, EVERY unrefilled part (seg 1, booked cost) of every line and batch of the return is posted before ANY refilled part (seg 2, receipt cost):
      -- the unrefilled units give back open deficit positions at the cost they were booked at (the engine charges nothing), and only then do the refilled units
      -- arrive at what the receipts cost. Posting a refilled part into a still-open deficit would let the engine re-value it at the average (COGS left behind).
      for r in select (e ->> 'id')::uuid as id, (e ->> 'line_no')::int as line_no, (e ->> 'item_id')::uuid as item_id, (x ->> 'batch_id')::uuid as batch_id,
                      (x ->> 'base_qty')::numeric as base_qty, (x ->> 'cost')::numeric as cost
                 from jsonb_array_elements(v_rows) e cross join lateral jsonb_array_elements(e -> 'alloc') x
                where e ->> 'kind' = 'stock'
                order by (e ->> 'item_id')::uuid, (x ->> 'seg')::int, (e ->> 'line_no')::int, (x ->> 'batch_id')::uuid nulls first loop
        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat, r.cost);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total + (v_mv ->> 'cost_amount')::numeric;
      end loop;
    else
      for r in select (e ->> 'id')::uuid as id, (e ->> 'line_no')::int as line_no, (e ->> 'item_id')::uuid as item_id, (e ->> 'base_qty')::numeric as base_qty,
                      (e ->> 'batch_id')::uuid as batch_id
                 from jsonb_array_elements(v_rows) e where e ->> 'kind' = 'stock'
                order by (e ->> 'item_id')::uuid, (e ->> 'batch_id')::uuid nulls first, (e ->> 'line_no')::int loop
        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, r.item_id, r.batch_id, r.base_qty, null, 'sale_return', 'sales_return', v_ret_id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w where v_cost or w ->> 'code' <> 'ZERO_COST' loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_cost_total := v_cost_total + (v_mv ->> 'cost_amount')::numeric;
      end loop;
    end if;

    -- -------------------------------------------------------------- the number (late: the sequence row is held to the end), then the entries (decision D)
    v_number := private.next_number(p_company_id, v_branch, 'sales_return');
    v_desc := 'مرتجع مبيعات ' || v_number;
    v_fx := case when v_cur = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    for v_p in select e from jsonb_array_elements(v_prows) e where e ->> 'method' in ('cash', 'bank') loop
      v_jl := v_jl || (jsonb_build_object('account_id', (v_p ->> 'account_id')::uuid, 'credit', (v_p ->> 'amount')::numeric, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end loop;
    if v_credit > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'ar', 'credit', v_credit, 'branch_id', v_branch, 'party_type', 'customer', 'party_id', v_cust.id, 'memo', v_desc) || v_fx);
    end if;
    select coalesce(sum((x ->> 'net')::numeric + (x ->> 'discount_net')::numeric), 0) into v_gross from jsonb_array_elements(v_rows) x;
    if v_gross > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'sales_returns', 'debit', v_gross, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end if;
    if v_sdn > 0 then
      v_jl := v_jl || (jsonb_build_object('account_key', 'sales_discount', 'credit', v_sdn, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end if;
    for r in select x ->> 'tax_account_out' as acc, sum((x ->> 'tax_amount')::numeric) as amt
               from jsonb_array_elements(v_rows) x where (x ->> 'tax_amount')::numeric > 0
              group by x ->> 'tax_account_out' order by x ->> 'tax_account_out' nulls last loop
      v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_output') else jsonb_build_object('account_id', r.acc::uuid) end
                       || jsonb_build_object('debit', r.amt, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
    end loop;
    v_entry := private.post_journal(p_company_id, v_branch, v_date, 'sales_return', v_ret_id, v_desc, v_jl);
    if v_cost_total > 0 then
      perform private.post_journal(p_company_id, v_branch, v_date, 'sales_return_cogs', v_ret_id, 'تكلفة مرتجع مبيعات ' || v_number,
        jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'branch_id', v_branch, 'debit', v_cost_total, 'memo', v_desc),
                          jsonb_build_object('account_key', 'cogs', 'branch_id', v_branch, 'credit', v_cost_total, 'memo', v_desc)));
    end if;

    -- -------------------------------------------------------------- the rows
    insert into public.sales_returns (id, company_id, branch_id, warehouse_id, original_invoice_id, number, return_date, customer_id, price_list_id, currency, price_rate,
                                      exchange_rate, invoice_discount, subtotal, discount_total, tax_total, total, total_base, cash_refund, balance_credit, notes,
                                      client_request_id, request_hash, approved_by, journal_entry_id, created_by)
    values (v_ret_id, p_company_id, v_branch, coalesce(v_wh.id, v_inv.warehouse_id), v_inv_id, v_number, v_date, v_cust.id, v_pl, v_cur, v_prate,
            v_rate, v_disc, v_sub, v_dt, v_tt, v_tot, private.round_money(v_tot * v_rate), v_cash, v_credit, v_notes,
            v_req, v_hash, v_appr, v_entry, v_uid)
    returning * into v_ret;
    insert into public.sales_return_lines (id, company_id, return_id, line_no, original_line_id, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross,
                                           discount, header_discount, tax_id, tax_rate, tax_inclusive, net, tax_amount, discount_net, line_total, batch_id)
    select (x ->> 'id')::uuid, p_company_id, v_ret.id, (x ->> 'line_no')::int, (x ->> 'original_line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'item_unit_id')::uuid,
           (x ->> 'qty')::numeric, (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_price')::numeric, (x ->> 'list_price')::numeric, (x ->> 'gross')::numeric,
           (x ->> 'discount')::numeric, (x ->> 'header_discount')::numeric, (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean,
           (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric, (x ->> 'discount_net')::numeric, (x ->> 'line_total')::numeric, (x ->> 'batch_id')::uuid
      from jsonb_array_elements(v_rows) x;
    for v_p in select e from jsonb_array_elements(v_prows) e loop
      insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base,
                                            change_amount, reference, attachment_path, created_by)
      values (p_company_id, v_branch, 'sales_return', v_ret.id, (v_p ->> 'line_no')::int, v_p ->> 'method', nullif(v_p ->> 'cash_account_id', '')::uuid, v_p ->> 'currency',
              (v_p ->> 'amount')::numeric, case when v_p ->> 'currency' = 'USD' then v_rate else 1 end,
              private.round_money((v_p ->> 'amount')::numeric * case when v_p ->> 'currency' = 'USD' then v_rate else 1 end), 0,
              v_p ->> 'reference', v_p ->> 'attachment_path', v_uid);
    end loop;
    perform private.audit_event(p_company_id, 'sales_return_post', 'sales_returns', v_ret.id, v_ret.number,
      jsonb_build_object('customer_id', v_ret.customer_id, 'original_invoice_id', v_ret.original_invoice_id, 'total', v_ret.total, 'currency', v_ret.currency,
                         'cash_refund', v_ret.cash_refund, 'balance_credit', v_ret.balance_credit, 'entry_id', v_entry, 'approved_by', v_ret.approved_by,
                         'self_approved_return', coalesce(not v_has_inv and v_appr = v_member, false)));
  end if;

  return jsonb_build_object('id', v_ret.id, 'number', v_ret.number, 'status', v_ret.status, 'branch_id', v_ret.branch_id, 'warehouse_id', v_ret.warehouse_id,
    'original_invoice_id', v_ret.original_invoice_id, 'customer_id', v_ret.customer_id, 'return_date', v_ret.return_date, 'currency', v_ret.currency,
    'exchange_rate', v_ret.exchange_rate, 'subtotal', v_ret.subtotal, 'discount_total', v_ret.discount_total, 'tax_total', v_ret.tax_total, 'total', v_ret.total,
    'total_base', v_ret.total_base, 'cash_refund', v_ret.cash_refund, 'balance_credit', v_ret.balance_credit, 'journal_entry_id', v_ret.journal_entry_id,
    'approved_by', v_ret.approved_by,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'original_line_id', l.original_line_id, 'item_id', l.item_id, 'qty', l.qty,
                       'base_qty', l.base_qty, 'unit_price', l.unit_price, 'net', l.net, 'tax_amount', l.tax_amount, 'line_total', l.line_total) order by l.line_no), '[]'::jsonb)
                from public.sales_return_lines l where l.company_id = p_company_id and l.return_id = v_ret.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', g.line_no, 'batch_id', g.batch_id, 'base_qty', g.q) order by g.line_no, g.expiry_date nulls last, g.batch_no), '[]'::jsonb)
                  from (select l.line_no, m.batch_id, bt.expiry_date, bt.batch_no, sum(m.qty) as q
                          from public.stock_moves m join public.sales_return_lines l on l.company_id = m.company_id and l.id = m.source_line_id
                          join public.batches bt on bt.company_id = m.company_id and bt.item_id = m.item_id and bt.id = m.batch_id
                         where m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = v_ret.id and m.batch_id is not null
                         group by l.line_no, m.batch_id, bt.expiry_date, bt.batch_no) g),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'cash_account_id', x.cash_account_id, 'currency', x.currency,
                       'amount', x.amount, 'rate', x.rate, 'amount_base', x.amount_base) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'sales_return' and x.document_id = v_ret.id),
    'warnings', v_warn)
    || case when v_cost then jsonb_build_object('cogs_entry_id', (select e.id from public.journal_entries e
                                                                  where e.company_id = p_company_id and e.source_type = 'sales_return_cogs' and e.source_id = v_ret.id)) else '{}'::jsonb end
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsr_post$;
revoke execute on function public.sales_return_post(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.sales_return_post(uuid, jsonb, jsonb) to authenticated;
