-- T012 file 4 of 7: the functions that read an item's quantity, or freeze its identity, take the reservations into account. With nothing reserved each answers
-- as before, so this file is safe alone.
--   purchase_return_post       a price-only credit note re-derives the average as value / Q: Q is the available, or the average would be wrong
--   purchase_invoice_cancel    goods already sold to a customer are "consumed", delivered or not
--   opening_stock_undo         a reservation made since the opening is a later move (the undo restores the old average)
--   item_upsert, unit_upsert   a reservation holds the item's base unit, batch tracking and kind, and its fractions, as stock does
--   warehouse_upsert           a warehouse that owes a delivery, or that a line of a draft invoice names, is not stopped
--   stock_voucher_post         an issue split over batches is judged whole against the available (the engine judges every other issue)
--   stock_count_post           says when a count leaves less than what is reserved (BELOW_RESERVED); the count itself is posted, it states what is there
set local lock_timeout = '5s';

-- ================================================================ public.purchase_return_post (latest earlier body: 20270120000005_pur_returns.sql)
create or replace function public.purchase_return_post(p_company_id uuid, p_return jsonb, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpr_post$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_inv_keys constant text[] := array['original_line_id', 'qty', 'batch_id', 'note'];
  c_free_keys constant text[] := array['item_id', 'unit_id', 'qty', 'unit_cost', 'tax_id', 'batch_id', 'note'];
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_kind text;
  v_hash text;
  v_replay boolean := false;
  v_prev public.purchase_returns%rowtype;
  v_ret public.purchase_returns%rowtype;
  v_has_inv boolean;
  v_inv_id uuid;
  v_pre public.purchase_invoices%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
  v_wh public.warehouses%rowtype;
  v_wh_id uuid;
  v_branch uuid;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_mat timestamptz;
  v_rate numeric;
  v_ref text;
  v_notes text;
  v_lines jsonb;
  v_line jsonb;
  v_i int;
  v_ol record;
  v_item public.items%rowtype;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_cost numeric;
  v_disc numeric;
  v_tax public.taxes%rowtype;
  v_batch uuid;
  v_seen uuid[] := '{}';
  v_prior record;
  v_gross numeric;
  v_damt numeric;
  v_net numeric;
  v_tamt numeric;
  v_rows jsonb := '[]'::jsonb;
  v_items uuid[] := '{}';
  v_sub numeric := 0;
  v_dt numeric := 0;
  v_tt numeric := 0;
  v_total numeric := 0;
  v_amount numeric;
  v_left numeric;
  v_w jsonb;
  v_mv jsonb;
  v_bal numeric;
  v_inv_amt numeric := 0;
  v_cogs numeric := 0;
  v_alloc jsonb;
  v_nbase numeric;
  r record;
  v_q numeric;
  v_ic public.item_costs%rowtype;
  v_part numeric;
  v_id uuid := gen_random_uuid();
  v_number text;
  v_desc text;
  v_fx jsonb;
  v_jl jsonb := '[]'::jsonb;
  v_taxb numeric := 0;
  v_entry uuid;
  v_cn numeric;
  v_ct numeric;
  v_un numeric;
  v_ut numeric;
  v_rn numeric;
  v_rt numeric;
  v_on numeric;
  v_ot numeric;
  v_dtot numeric;
  v_dtax numeric;
  v_pi record;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');   -- q8: a purchase return is cost

  -- ---------------------------------------------------------------- shape (nothing is read yet)
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if p_return is null or jsonb_typeof(p_return) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors || jsonb_build_object('field', 'return', 'code', 'invalid'))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_return) k order by k collate "C" loop
    if v_k <> all (array['kind', 'invoice_id', 'supplier_id', 'warehouse_id', 'branch_id', 'return_date', 'supplier_ref', 'notes', 'lines',
                         'amount', 'tax_id']) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  v_kind := coalesce(nullif(p_return ->> 'kind', ''), 'goods');
  if v_kind not in ('goods', 'price_credit') then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
  end if;
  foreach v_k in array array['invoice_id', 'supplier_id', 'warehouse_id', 'branch_id', 'tax_id'] loop
    if coalesce(jsonb_typeof(p_return -> v_k), 'null') <> 'null'
       and (jsonb_typeof(p_return -> v_k) <> 'string' or (p_return ->> v_k) !~* c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  v_has_inv := coalesce(jsonb_typeof(p_return -> 'invoice_id'), 'null') <> 'null';
  if coalesce(jsonb_typeof(p_return -> 'return_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_return -> 'return_date') <> 'string' or (p_return ->> 'return_date') !~ '^\d{4}-\d{2}-\d{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_return ->> 'return_date')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'invalid');
    end;
  end if;
  v_ref := nullif(btrim(coalesce(p_return ->> 'supplier_ref', '')), '');
  if v_ref is not null and char_length(v_ref) > 60 then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'too_long', 'max', 60);
  end if;
  v_notes := nullif(btrim(coalesce(p_return ->> 'notes', '')), '');
  if v_notes is not null and char_length(v_notes) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'too_long', 'max', 400);
  end if;
  if v_kind = 'goods' then
    foreach v_k in array array['amount', 'tax_id', 'branch_id'] loop
      if p_return ? v_k then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
      end if;
    end loop;
    v_lines := p_return -> 'lines';
    if v_lines is null or jsonb_typeof(v_lines) <> 'array' or jsonb_array_length(v_lines) = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
      v_lines := '[]'::jsonb;
    elsif jsonb_array_length(v_lines) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
      v_lines := '[]'::jsonb;
    end if;
    -- the line shapes (the database checks come after the locks)
    v_i := 0;
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'lines', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k order by k collate "C" loop
        if v_k <> all (case when v_has_inv then c_inv_keys else c_free_keys end) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k,
                                                     'code', case when v_k = any (c_inv_keys || c_free_keys) then 'not_allowed' else 'unknown' end);
        end if;
      end loop;
      foreach v_k in array case when v_has_inv then array['original_line_id', 'batch_id'] else array['item_id', 'unit_id', 'tax_id', 'batch_id'] end loop
        if coalesce(jsonb_typeof(v_line -> v_k), 'null') <> 'null' and (jsonb_typeof(v_line -> v_k) <> 'string' or (v_line ->> v_k) !~* c_uuid) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'invalid');
        end if;
      end loop;
      if coalesce(jsonb_typeof(v_line -> case when v_has_inv then 'original_line_id' else 'item_id' end), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_has_inv then 'original_line_id' else 'item_id' end, 'code', 'required');
      end if;
      if jsonb_typeof(v_line -> 'qty') is distinct from 'number' or (v_line ->> 'qty')::numeric <= 0
         or (v_line ->> 'qty')::numeric <> round((v_line ->> 'qty')::numeric, 6) or (v_line ->> 'qty')::numeric >= 100000000000 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      if not v_has_inv and (jsonb_typeof(v_line -> 'unit_cost') is distinct from 'number' or (v_line ->> 'unit_cost')::numeric < 0
                            or (v_line ->> 'unit_cost')::numeric <> round((v_line ->> 'unit_cost')::numeric, 4)
                            or (v_line ->> 'unit_cost')::numeric >= 1000000000000) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_cost', 'code', 'invalid');
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null'
         and (jsonb_typeof(v_line -> 'note') <> 'string' or char_length(v_line ->> 'note') > 400) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
      end if;
    end loop;
  else
    foreach v_k in array array['lines', 'warehouse_id'] loop
      if p_return ? v_k then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_allowed');
      end if;
    end loop;
    if jsonb_typeof(p_return -> 'amount') is distinct from 'number' or (p_return ->> 'amount')::numeric <= 0
       or (p_return ->> 'amount')::numeric <> round((p_return ->> 'amount')::numeric, 2) or (p_return ->> 'amount')::numeric >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_return ->> 'amount')::numeric;
    end if;
    if not v_has_inv and coalesce(jsonb_typeof(p_return -> 'branch_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    end if;
  end if;
  if not v_has_inv and coalesce(jsonb_typeof(p_return -> 'supplier_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
  end if;
  if v_kind = 'goods' and not v_has_inv and coalesce(jsonb_typeof(p_return -> 'warehouse_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the document's branch (pre-read), then the replay (Review Focus 2)
  if v_has_inv then
    v_inv_id := (p_return ->> 'invoice_id')::uuid;
    select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_branch := v_pre.branch_id;
  elsif v_kind = 'goods' then
    select w.branch_id into v_branch from public.warehouses w where w.company_id = p_company_id and w.id = (p_return ->> 'warehouse_id')::uuid;
  else
    select b.id into v_branch from public.branches b where b.company_id = p_company_id and b.id = (p_return ->> 'branch_id')::uuid;
  end if;
  if v_branch is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', case when v_kind = 'goods' then 'warehouse_id' else 'branch_id' end,
                                                                                 'code', 'not_found')))::text;
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_branch);

  v_hash := md5(p_return::text);
  perform pg_advisory_xact_lock(hashtextextended('purchase_return_post:' || p_company_id::text || ':' || p_request_id::text, 0));
  select * into v_prev from public.purchase_returns x where x.company_id = p_company_id and x.request_id = p_request_id;
  if found then
    perform private.authorize(p_company_id, 'purchases.return.post', v_prev.branch_id);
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
    v_date := coalesce(v_date, v_today);

    -- -------------------------------------------------------------- the locks (decision I): the invoice, the supplier, the warehouse
    if v_has_inv then
      select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv_id for update;
      if v_inv.branch_id is distinct from v_pre.branch_id then
        perform private.authorize(p_company_id, 'purchases.return.post', v_inv.branch_id);
      end if;
      if v_inv.status <> 'posted' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)))::text;
      end if;
      v_branch := v_inv.branch_id;
      if coalesce(jsonb_typeof(p_return -> 'supplier_id'), 'null') <> 'null' and (p_return ->> 'supplier_id')::uuid <> v_inv.supplier_id then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'mismatch');
      end if;
      v_sup_id := v_inv.supplier_id;
    else
      v_sup_id := (p_return ->> 'supplier_id')::uuid;
    end if;
    select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for key share;
    if not found then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'supplier_id', 'code', 'not_found')))::text;
    end if;
    if v_kind = 'goods' then
      v_wh_id := coalesce((p_return ->> 'warehouse_id')::uuid, v_inv.warehouse_id);
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_wh_id for key share;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
      elsif v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', v_wh.id);
      elsif v_wh.branch_id <> v_branch then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'branch_mismatch');
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the rate (decision D) and the date (decision H)
    if v_has_inv then
      v_rate := v_inv.exchange_rate;
    elsif v_sup.currency = 'SDG' then
      v_rate := 1;
    elsif v_date <= v_today then
      v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));   -- none = exchange_rate/missing
    end if;
    if v_date > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'future');
    elsif v_has_inv and v_date < v_inv.invoice_date then
      v_errors := v_errors || jsonb_build_object('field', 'return_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
    end if;

    -- -------------------------------------------------------------- the goods lines (decisions C, D)
    if v_kind = 'goods' then
      v_i := 0;
      for v_line in select e from jsonb_array_elements(v_lines) e loop
        v_i := v_i + 1;
        v_qty := (v_line ->> 'qty')::numeric;
        v_tax := null;
        if v_has_inv then
          select l.*, i.track_batches into v_ol from public.purchase_invoice_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
           where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id = (v_line ->> 'original_line_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'not_found');
            continue;
          end if;
          if v_ol.id = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
            continue;
          end if;
          v_seen := v_seen || v_ol.id;
          if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' and (v_line ->> 'batch_id')::uuid is distinct from v_ol.batch_id then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_original');
          end if;
          v_w := private.qty_fraction_check(p_company_id, v_ol.item_id, v_ol.unit_id, v_qty, v_ol.factor);
          if v_w is not null then
            v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_w);
            continue;
          end if;
          v_base := round(v_qty * v_ol.factor, 6);
          -- what earlier returns of this line took (decision C)
          select coalesce(sum(rl.base_qty), 0) as q
            into v_prior
            from public.purchase_return_lines rl where rl.company_id = p_company_id and rl.original_line_id = v_ol.id;
          if v_prior.q + v_base > v_ol.base_qty then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_invoiced',
                                                       'received', trim_scale(v_ol.qty), 'returned', trim_scale(round(v_prior.q / v_ol.factor, 6)),
                                                       'returnable', trim_scale(greatest(round((v_ol.base_qty - v_prior.q) / v_ol.factor, 6), 0)));
            continue;
          end if;
          -- CHANGED (review I2): the ORIGINAL-price share of these units = the cumulative share after them - the cumulative share before them
          -- (not - what earlier returns took: an earlier return may have taken less, the price credits netted into it, decision D2)
          v_gross := private.round_money(v_ol.gross * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.gross * v_prior.q / v_ol.base_qty);
          v_damt := private.round_money(v_ol.discount_amount * (v_prior.q + v_base) / v_ol.base_qty)
                    - private.round_money(v_ol.discount_amount * v_prior.q / v_ol.base_qty);
          v_net := private.round_money(v_ol.net * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.net * v_prior.q / v_ol.base_qty);
          v_tamt := private.round_money(v_ol.tax_amount * (v_prior.q + v_base) / v_ol.base_qty) - private.round_money(v_ol.tax_amount * v_prior.q / v_ol.base_qty);
          v_rows := v_rows || jsonb_build_object('id', gen_random_uuid(), 'line_no', v_i, 'original_line_id', v_ol.id, 'item_id', v_ol.item_id,
            'unit_id', v_ol.unit_id, 'qty', v_qty, 'factor', v_ol.factor, 'base_qty', v_base, 'unit_cost', v_ol.unit_cost, 'discount', v_ol.discount,
            'tax_id', v_ol.tax_id, 'tax_rate', v_ol.tax_rate, 'tax_inclusive', v_ol.tax_inclusive, 'gross', v_gross, 'discount_amount', v_damt,
            'net', v_net, 'tax_amount', v_tamt, 'batch_id', v_ol.batch_id, 'track', v_ol.track_batches, 'note', v_line ->> 'note');
          v_items := v_items || v_ol.item_id;
        else
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
            continue;
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            continue;
          end if;
          v_unit := coalesce((v_line ->> 'unit_id')::uuid, v_item.base_unit_id);
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          if not found then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
            continue;
          end if;
          v_batch := (v_line ->> 'batch_id')::uuid;
          if v_item.track_batches and v_batch is null then
            raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED',
              detail = jsonb_build_object('line', v_i, 'item_id', v_item.id, 'field', 'batch_id')::text;
          elsif not v_item.track_batches and v_batch is not null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
          elsif v_batch is not null and not exists (select 1 from public.batches b where b.company_id = p_company_id and b.item_id = v_item.id and b.id = v_batch) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
          if coalesce(jsonb_typeof(v_line -> 'tax_id'), 'null') <> 'null' then
            select * into v_tax from public.taxes t where t.company_id = p_company_id and t.id = (v_line ->> 'tax_id')::uuid;
            if not found then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'not_found');
              continue;
            elsif not v_tax.is_active then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'tax_id', 'code', 'inactive');
              continue;
            end if;
          end if;
          v_w := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
          if v_w is not null then
            v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_w);
            continue;
          end if;
          v_base := round(v_qty * v_factor, 6);
          v_cost := (v_line ->> 'unit_cost')::numeric;
          v_gross := private.round_money(v_qty * v_cost);
          v_damt := 0;
          v_net := v_gross;
          v_tamt := 0;
          if v_tax.id is not null then
            select t.net, t.tax into v_net, v_tamt from private.compute_tax(v_gross, v_tax.rate, v_tax.is_inclusive) t;
          end if;
          v_rows := v_rows || jsonb_build_object('id', gen_random_uuid(), 'line_no', v_i, 'original_line_id', null, 'item_id', v_item.id,
            'unit_id', v_unit, 'qty', v_qty, 'factor', v_factor, 'base_qty', v_base, 'unit_cost', v_cost, 'discount', 0,
            'tax_id', v_tax.id, 'tax_rate', v_tax.rate, 'tax_inclusive', case when v_tax.id is not null then v_tax.is_inclusive end,
            'gross', v_gross, 'discount_amount', v_damt, 'net', v_net, 'tax_amount', v_tamt, 'batch_id', v_batch, 'track', v_item.track_batches,
            'note', v_line ->> 'note');
          v_items := v_items || v_item.id;
        end if;
        v_sub := v_sub + v_gross;
        v_dt := v_dt + v_damt;
        v_tt := v_tt + v_tamt;
        v_total := v_total + v_net + v_tamt;
      end loop;
      -- CHANGED (review I2, decision D2): the price credits of the invoice not yet netted into earlier returns are netted into this one
      if v_has_inv and jsonb_array_length(v_errors) = 0 then
        select coalesce(sum(x.subtotal), 0), coalesce(sum(x.tax_total), 0) into v_cn, v_ct
          from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind = 'price_credit';
        if v_cn + v_ct > 0 then
          -- the original-price value of what was returned before (op), the value of the invoice (lv), and what earlier returns took (g)
          select coalesce(sum(private.round_money(l.net * coalesce(q.q, 0) / l.base_qty)), 0) as op_n,
                 coalesce(sum(private.round_money(l.tax_amount * coalesce(q.q, 0) / l.base_qty)), 0) as op_t,
                 coalesce(sum(l.net), 0) as lv_n, coalesce(sum(l.tax_amount), 0) as lv_t,
                 coalesce(sum(q.n), 0) as g_n, coalesce(sum(q.t), 0) as g_t
            into v_pi
            from public.purchase_invoice_lines l
            left join (select rl.original_line_id, sum(rl.base_qty) as q, sum(rl.net) as n, sum(rl.tax_amount) as t
                         from public.purchase_return_lines rl where rl.company_id = p_company_id group by rl.original_line_id) q
              on q.original_line_id = l.id
           where l.company_id = p_company_id and l.invoice_id = v_inv.id;
          -- not yet netted: u = credits - (original value returned before - what those returns took); r = the original value still held
          v_un := v_cn + v_ct - ((v_pi.op_n - v_pi.g_n) + (v_pi.op_t - v_pi.g_t));             -- total
          v_ut := least(greatest(v_ct - (v_pi.op_t - v_pi.g_t), 0), greatest(v_un, 0));          -- of which tax
          v_un := greatest(v_un, 0);
          v_rn := (v_pi.lv_n - v_pi.op_n) + (v_pi.lv_t - v_pi.op_t);                                  -- total held
          v_rt := v_pi.lv_t - v_pi.op_t;                                                            -- tax held
          v_on := v_total;                                                                         -- this return at the original price
          v_ot := v_tt;
          -- pro rata of what this return takes of what is held; the return that empties the invoice takes all that is left
          v_dtot := case when v_on >= v_rn then v_un when v_rn > 0 then private.round_money(v_un * v_on / v_rn) else 0 end;
          v_dtot := least(greatest(v_dtot, 0), v_on);
          v_dtax := case when v_rt <= 0 then 0 when v_ot >= v_rt then v_ut else private.round_money(v_ut * v_ot / v_rt) end;
          v_dtax := least(greatest(v_dtax, greatest(v_dtot - (v_on - v_ot), 0)), v_ot, v_dtot);
          -- over the lines by their net / tax, largest remainder to the cent (the Task 4 rule); gross follows (net, + tax when inclusive)
          v_rows := (select jsonb_agg(z.y || jsonb_build_object('net', (z.y ->> 'net')::numeric - z.dn, 'tax_amount', (z.y ->> 'tax_amount')::numeric - z.dt,
                                                           'gross', greatest((z.y ->> 'gross')::numeric - z.dn
                                                                             - case when coalesce((z.y ->> 'tax_inclusive')::boolean, false) then z.dt else 0 end, 0))
                                      order by z.ln)
                       from (select a.y, a.ln, a.fn + case when a.rn_n <= round((v_dtot - v_dtax - a.sfn) * 100) then 0.01 else 0 end as dn,
                                    a.ft + case when a.rn_t <= round((v_dtax - a.sft) * 100) then 0.01 else 0 end as dt
                               from (select b.*, row_number() over (order by b.en - b.fn desc, b.ln) as rn_n, sum(b.fn) over () as sfn,
                                            row_number() over (order by b.et - b.ft desc, b.ln) as rn_t, sum(b.ft) over () as sft
                                       from (select c.*, floor(c.en * 100) / 100 as fn, floor(c.et * 100) / 100 as ft
                                               from (select e.y, (e.y ->> 'line_no')::int as ln,
                                                            case when v_on - v_ot > 0 then (v_dtot - v_dtax) * (e.y ->> 'net')::numeric / (v_on - v_ot) else 0 end as en,
                                                            case when v_ot > 0 then v_dtax * (e.y ->> 'tax_amount')::numeric / v_ot else 0 end as et
                                                       from jsonb_array_elements(v_rows) e(y)) c) b) a) z);
          select coalesce(sum((y ->> 'gross')::numeric), 0), coalesce(sum((y ->> 'tax_amount')::numeric), 0),
                 coalesce(sum((y ->> 'net')::numeric + (y ->> 'tax_amount')::numeric), 0)
            into v_sub, v_tt, v_total from jsonb_array_elements(v_rows) y;
        end if;
      end if;
      if v_date <= v_today then
        v_errors := v_errors || (select coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'return_date')), '[]'::jsonb)
          from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh.id, v_date,
                 (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'line_no')::int, 'item_id', x ->> 'item_id') order by (x ->> 'line_no')::int), '[]'::jsonb)
                    from jsonb_array_elements(v_rows) x))) e);
      end if;
    else
      -- -------------------------------------------------------------- the credit note's amount (decision A): the tax rule of its tax
      if coalesce(jsonb_typeof(p_return -> 'tax_id'), 'null') <> 'null' then
        select * into v_tax from public.taxes t where t.company_id = p_company_id and t.id = (p_return ->> 'tax_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        elsif not v_tax.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'inactive');
        end if;
      end if;
      v_net := v_amount;
      v_tamt := 0;
      if v_tax.id is not null and v_tax.is_active then
        select t.net, t.tax into v_net, v_tamt from private.compute_tax(v_amount, v_tax.rate, v_tax.is_inclusive) t;
      end if;
      v_sub := v_net;
      v_tt := v_tamt;
      v_total := v_net + v_tamt;
      if v_has_inv then
        select coalesce(array_agg(distinct l.item_id), '{}') into v_items from public.purchase_invoice_lines l
         where l.company_id = p_company_id and l.invoice_id = v_inv.id;
      end if;
    end if;
    if jsonb_array_length(v_errors) = 0 and v_total <= 0 then
      v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'not_positive');
    end if;
    -- the returns and credit notes of an invoice never exceed it (decision D)
    if v_has_inv and jsonb_array_length(v_errors) = 0 then
      select v_inv.total - coalesce(sum(x.total), 0) into v_left from public.purchase_returns x
       where x.company_id = p_company_id and x.original_invoice_id = v_inv.id;
      if v_total > v_left then
        v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'exceeds_invoice', 'max', greatest(v_left, 0));
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_date);

    -- -------------------------------------------------------------- the stock (decision E): at the current average, batch rule, O37
    if v_kind = 'goods' then
      v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;
      for r in select x from jsonb_array_elements(v_rows) x
                order by (x ->> 'item_id'), (x ->> 'batch_id') nulls first, (x ->> 'line_no')::int loop
        if (r.x ->> 'track')::boolean then
          -- Review Focus 3: never more than the batch holds in this warehouse, whatever allow_negative_stock says
          select sb.qty into v_bal from public.stock_balances sb
           where sb.company_id = p_company_id and sb.warehouse_id = v_wh.id and sb.item_id = (r.x ->> 'item_id')::uuid
             and sb.batch_id = (r.x ->> 'batch_id')::uuid;
          v_bal := coalesce(v_bal, 0);
          if v_bal < (r.x ->> 'base_qty')::numeric then
            raise exception using errcode = 'P0001', message = 'INSUFFICIENT_BATCH_QTY',
              detail = jsonb_build_object('line', (r.x ->> 'line_no')::int, 'item_id', r.x ->> 'item_id', 'batch_id', r.x ->> 'batch_id',
                                          'warehouse_id', v_wh.id, 'available', trim_scale(greatest(v_bal, 0)),
                                          'requested', trim_scale((r.x ->> 'base_qty')::numeric))::text;
          end if;
        end if;
        v_mv := private.apply_stock_move(p_company_id, v_branch, v_wh.id, (r.x ->> 'item_id')::uuid, (r.x ->> 'batch_id')::uuid,
                  - (r.x ->> 'base_qty')::numeric, null, 'purchase_return', 'purchase_return', v_id, (r.x ->> 'id')::uuid, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', (r.x ->> 'line_no')::int, 'detail', v_w -> 'detail');
        end loop;
        v_cost := - (v_mv ->> 'cost_amount')::numeric;
        v_inv_amt := v_inv_amt + v_cost;
        v_rows := (select jsonb_agg(case when y ->> 'id' = r.x ->> 'id'
                                         then y || jsonb_build_object('cost_amount', v_cost,
                                                                      'unit_cost_base', round(v_cost / (r.x ->> 'base_qty')::numeric, 6))
                                         else y end order by (y ->> 'line_no')::int)
                     from jsonb_array_elements(v_rows) y);
      end loop;
    elsif v_has_inv then
      -- -------------------------------------------------------------- the credit note lowers the cost of the goods still held (decision G)
      v_nbase := private.round_money(v_net * v_rate);
      v_alloc := '[]'::jsonb;
      for r in
        with g as (select l.item_id, sum(l.net) as v, sum(l.base_qty) as rq,
                          coalesce((select sum(rl.base_qty) from public.purchase_return_lines rl
                                     join public.purchase_invoice_lines l2 on l2.company_id = rl.company_id and l2.id = rl.original_line_id
                                    where rl.company_id = p_company_id and l2.invoice_id = v_inv.id and l2.item_id = l.item_id), 0) as rt
                     from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_inv.id
                    group by l.item_id having sum(l.net) > 0),
             a as (select g.*, v_nbase * g.v / sum(g.v) over () as ex, floor(v_nbase * g.v / sum(g.v) over () * 100) / 100 as f from g),
             b as (select a.*, row_number() over (order by a.ex - a.f desc, a.item_id) as rn, sum(a.f) over () as sf from a)
        select b.item_id, b.f + case when b.rn <= round((v_nbase - b.sf) * 100) then 0.01 else 0 end as share, b.rq - b.rt as kept
          from b order by b.item_id
      loop
        v_part := 0;
        select coalesce(sum(sb.qty), 0) into v_q from public.stock_balances sb
          join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
         where sb.company_id = p_company_id and sb.item_id = r.item_id and w.kind <> 'transit';
/*T12>*/        v_q := v_q - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = r.item_id);      -- sold and not delivered: no part of the value/*<T12*/
        select * into v_ic from public.item_costs ic where ic.company_id = p_company_id and ic.item_id = r.item_id for update;
        if found and r.kept > 0 and v_q > 0 and v_ic.stock_value_base > 0 and r.share > 0 then
          v_part := least(private.round_money(r.share * least(v_q, r.kept) / r.kept), v_ic.stock_value_base);
          update public.item_costs ic
             set stock_value_base = ic.stock_value_base - v_part,
                 avg_cost_base = greatest(round((ic.stock_value_base - v_part) / v_q, 10), 0),
                 updated_at = now()
           where ic.company_id = p_company_id and ic.item_id = r.item_id;
        end if;
        v_inv_amt := v_inv_amt + v_part;
        v_alloc := v_alloc || jsonb_build_object('item_id', r.item_id, 'share', r.share, 'inventory', v_part, 'cogs', r.share - v_part);
      end loop;
    end if;

    -- -------------------------------------------------------------- the number, then the entry (decision F)
    insert into public.document_sequences (company_id, branch_id, doc_type, prefix)
    values (p_company_id, v_branch, 'purchase_return', 'PRT')
    on conflict (company_id, branch_id, doc_type) do nothing;
    v_number := private.next_number(p_company_id, v_branch, 'purchase_return');
    v_desc := case when v_kind = 'goods' then 'مرتجع مشتريات ' else 'إشعار دائن من مورد ' end || v_number
              || coalesce(' - ' || v_inv.number, '') || coalesce(' - ' || v_ref, '');
    v_fx := case when v_sup.currency = 'USD' then jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate) else jsonb_build_object('currency', 'SDG') end;
    v_jl := v_jl || (jsonb_build_object('account_key', 'ap', 'debit', v_total, 'branch_id', v_branch, 'party_type', 'supplier',
                                        'party_id', v_sup.id, 'memo', v_desc) || v_fx);
    if v_inv_amt > 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'inventory', 'credit', v_inv_amt, 'currency', 'SDG', 'branch_id', v_branch, 'memo', v_desc);
    end if;
    for r in select x.acc, sum(x.amt) as amt
               from (select t.account_in as acc, (y ->> 'tax_amount')::numeric as amt
                       from jsonb_array_elements(v_rows) y left join public.taxes t on t.company_id = p_company_id and t.id = (y ->> 'tax_id')::uuid
                     union all
                     select v_tax.account_in, v_tamt where v_kind = 'price_credit') x
              where x.amt > 0 group by x.acc order by x.acc nulls last loop
      v_jl := v_jl || (case when r.acc is null then jsonb_build_object('account_key', 'tax_input') else jsonb_build_object('account_id', r.acc) end
                       || jsonb_build_object('credit', r.amt, 'branch_id', v_branch, 'memo', v_desc) || v_fx);
      v_taxb := v_taxb + private.round_money(r.amt * v_rate);
    end loop;
    -- the price difference (and what conversion rounding leaves): cost of sales, 5111
    v_cogs := private.round_money(v_total * v_rate) - v_inv_amt - v_taxb;
    if v_cogs <> 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'cogs', case when v_cogs > 0 then 'credit' else 'debit' end, abs(v_cogs),
                                         'currency', 'SDG', 'branch_id', v_branch, 'memo', v_desc);
    end if;
    v_entry := private.post_journal(p_company_id, v_branch, v_date, 'purchase_return', v_id, v_desc, v_jl);

    -- -------------------------------------------------------------- the rows
    insert into public.purchase_returns (id, company_id, branch_id, warehouse_id, supplier_id, original_invoice_id, kind, number, return_date, currency,
                                         exchange_rate, supplier_ref, tax_id, subtotal, discount_total, tax_total, total, total_base, inventory_amount,
                                         cogs_amount, cost_allocation, notes, request_id, request_hash, journal_entry_id, created_by)
    values (v_id, p_company_id, v_branch, v_wh.id, v_sup.id, v_inv.id, v_kind, v_number, v_date, v_sup.currency,
            v_rate, v_ref, case when v_kind = 'price_credit' then v_tax.id end, v_sub, v_dt, v_tt, v_total, private.round_money(v_total * v_rate),
            v_inv_amt, v_cogs, v_alloc, v_notes, p_request_id, v_hash, v_entry, v_uid)
    returning * into v_ret;
    insert into public.purchase_return_lines (id, company_id, return_id, line_no, original_line_id, item_id, unit_id, qty, factor, base_qty, unit_cost,
                                              discount, tax_id, tax_rate, tax_inclusive, gross, discount_amount, net, tax_amount, line_total, batch_id,
                                              cost_amount, unit_cost_base, note)
    select (x ->> 'id')::uuid, p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'original_line_id')::uuid, (x ->> 'item_id')::uuid,
           (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, (x ->> 'unit_cost')::numeric,
           (x ->> 'discount')::numeric, (x ->> 'tax_id')::uuid, (x ->> 'tax_rate')::numeric, (x ->> 'tax_inclusive')::boolean, (x ->> 'gross')::numeric,
           (x ->> 'discount_amount')::numeric, (x ->> 'net')::numeric, (x ->> 'tax_amount')::numeric,
           (x ->> 'net')::numeric + (x ->> 'tax_amount')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'cost_amount')::numeric,
           (x ->> 'unit_cost_base')::numeric, nullif(btrim(x ->> 'note'), '')
      from jsonb_array_elements(v_rows) x;
    -- the credit row = the suppliers line of the entry
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate,
                                          amount_base, created_by)
    values (p_company_id, v_branch, 'purchase_return', v_id, 1, 'credit', null, v_sup.currency, v_total, v_rate,
            private.round_money(v_total * v_rate), v_uid);
    perform private.audit_event(p_company_id, 'purchase_return_post', 'purchase_returns', v_id, v_number,
      jsonb_build_object('kind', v_kind, 'supplier_id', v_sup.id, 'original_invoice_id', v_inv.id, 'total', v_total, 'currency', v_sup.currency,
                         'exchange_rate', v_rate, 'entry_id', v_entry, 'request_id', p_request_id));
  end if;

  -- ---------------------------------------------------------------- the result (also the replay's; decision K)
  return jsonb_build_object('id', v_ret.id, 'number', v_ret.number, 'kind', v_ret.kind, 'status', v_ret.status, 'branch_id', v_ret.branch_id,
    'warehouse_id', v_ret.warehouse_id, 'supplier_id', v_ret.supplier_id, 'original_invoice_id', v_ret.original_invoice_id,
    'return_date', v_ret.return_date, 'currency', v_ret.currency, 'exchange_rate', v_ret.exchange_rate, 'supplier_ref', v_ret.supplier_ref,
    'subtotal', v_ret.subtotal, 'discount_total', v_ret.discount_total, 'tax_total', v_ret.tax_total, 'total', v_ret.total,
    'total_base', v_ret.total_base, 'inventory_amount', v_ret.inventory_amount, 'cogs_amount', v_ret.cogs_amount,
    'entry_id', v_ret.journal_entry_id, 'cost_allocation', v_ret.cost_allocation,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'original_line_id', l.original_line_id,
                       'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'unit_cost', l.unit_cost, 'net', l.net,
                       'tax_amount', l.tax_amount, 'line_total', l.line_total, 'batch_id', l.batch_id, 'cost_amount', l.cost_amount,
                       'unit_cost_base', l.unit_cost_base) order by l.line_no), '[]'::jsonb)
                from public.purchase_return_lines l where l.company_id = p_company_id and l.return_id = v_ret.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('line_no', x.line_no, 'method', x.method, 'currency', x.currency, 'amount', x.amount,
                       'rate', x.rate, 'amount_base', x.amount_base) order by x.line_no), '[]'::jsonb)
                   from public.document_payments x where x.company_id = p_company_id and x.document_type = 'purchase_return' and x.document_id = v_ret.id),
    'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzpr_post$;

-- ================================================================ public.purchase_invoice_cancel (latest earlier body: 20270120000006_pur_payments_reports.sql)
create or replace function public.purchase_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_cancel$
declare
  v_uid uuid := auth.uid();
  v_perm text;
  v_pre public.purchase_invoices%rowtype;
  v_doc public.purchase_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_items uuid[];
  v_ret boolean := false;
  r record;
  v_rev uuid;
  v_was text;
begin
  v_perm := case when not private.has_permission(p_company_id, 'purchases.invoice.post') and private.has_permission(p_company_id, 'purchases.order.create')
                 then 'purchases.order.create' else 'purchases.invoice.post' end;
  perform private.authorize(p_company_id, v_perm);
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_invoice_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, case when v_pre.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'too_long', 'max', 400)))::text;
  end if;

  -- T5-6 fix round 1 (I1): the supplier row BEFORE the invoice row, the order of supplier_payment_post (supplier -> the invoices it settles),
  -- so a cancel and a payment allocating to the invoice cannot deadlock. A posted invoice's supplier never changes (a draft's may: the lock
  -- below, on the locked row's supplier, stays as before and is a no-op when it is the same row)
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
  select * into v_doc from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id or v_doc.status is distinct from v_pre.status then
    perform private.authorize(p_company_id, case when v_doc.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_was := v_doc.status;

  if v_doc.status = 'draft' then
    -- a draft: the creator, or a member who holds purchases.invoice.post at its branch (DRAFT_NOT_OWN); no reason needed
    if v_doc.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'purchases.invoice.post') and private.can_access_branch(p_company_id, v_doc.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
  else
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
    end if;
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_doc.supplier_id for no key update;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
     where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id;
    perform private.lock_items(v_items);
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id)
     order by o.id for update;
    -- 1. returns. final fix wave A4: a static query (purchase_returns exists since 20270120000005; the to_regclass + execute of 000004
    -- was for the time before it)
    select exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_doc.id) into v_ret;
    if v_ret then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
    end if;
    -- 2. settlements (a posted voucher allocated to it)
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'purchase_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
    -- 3. consumed (Review Focus 3): the goods are gone when the warehouse (batch) holds less than the invoice received there, or the company less
    --    than it received of the item; refused whatever allow_negative_stock says (read under the item locks)
    for r in select l.line_no, x.item_id, x.batch_id, x.q, x.bal
               from (select m.item_id, m.batch_id, sum(m.qty) as q, min(m.source_line_id::text)::uuid as line_id,
                            coalesce((select sb.qty from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_doc.warehouse_id
                                        and sb.item_id = m.item_id and sb.batch_id is not distinct from m.batch_id), 0) as bal
                       from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
                      group by m.item_id, m.batch_id) x
               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.bal < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id,
                                                        'received', trim_scale(r.q), 'available', trim_scale(greatest(r.bal, 0))))::text;
      end if;
    end loop;
    for r in select l.line_no, x.item_id, x.q,
                    coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                               where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit'), 0)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id)/*<T12*/ as cq
               from (select m.item_id, sum(m.qty) as q, min(m.source_line_id::text)::uuid as line_id from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
                      group by m.item_id) x
               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.cq < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q),
                                      'available', trim_scale(greatest(r.cq, 0)))::text;
      end if;
    end loop;
/*T12>*/    --    and the goods of this warehouse that customers have bought and not taken yet are not there to go back
    for r in select min(l.line_no) as line_no, x.item_id, sum(x.qty) as q, private.stock_available(p_company_id, v_doc.warehouse_id, x.item_id) as av
               from public.stock_moves x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.source_line_id
              where x.company_id = p_company_id and x.source_type = 'purchase_invoice' and x.source_id = v_doc.id and x.move_type = 'purchase_receipt'
                and exists (select 1 from public.stock_reserved sr where sr.warehouse_id = v_doc.warehouse_id and sr.item_id = x.item_id and sr.qty > 0)
              group by x.item_id order by 1 loop
      if r.av < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q), 'available', trim_scale(greatest(r.av, 0)))::text;
      end if;
    end loop;/*<T12*/
    -- 4. the period of today
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    perform private.assert_period_open(p_company_id, v_today);

    -- the goods back to the supplier, move for move, at EXACTLY the cost they came in at (decision J)
    for r in select m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      -- the receipt's own amount: the invoice entry is reversed below; when the item's value cannot carry it, the engine itself posts and records
      -- the shortfall (its cost difference on this move, decision J)
      perform private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.qty, null,
                'purchase_return', 'purchase_invoice', v_doc.id, r.source_line_id, v_at, r.cost_amount);
    end loop;
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);

    -- the orders take back what this invoice received (decision H)
    update public.purchase_order_lines ol
       set received_qty = greatest(ol.received_qty - x.q, 0)
      from (select l.order_line_id, sum(round(l.base_qty / pl.factor, 6)) as q
              from public.purchase_invoice_lines l join public.purchase_order_lines pl on pl.company_id = l.company_id and pl.id = l.order_line_id
             where l.company_id = p_company_id and l.invoice_id = v_doc.id group by l.order_line_id) x
     where ol.company_id = p_company_id and ol.id = x.order_line_id;
    update public.purchase_orders o
       set status = case when not exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                       and ol.received_qty < ol.qty) then 'received'
                         when exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                  and ol.received_qty > 0) then 'partly_received'
                         else 'sent' end,
           updated_at = now(), updated_by = v_uid
     where o.company_id = p_company_id and o.status in ('partly_received', 'received')
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id);
  end if;

  update public.purchase_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
  perform private.audit_event(p_company_id, 'purchase_invoice_cancel', 'purchase_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was', v_was, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzpi_cancel$;

-- ================================================================ public.opening_stock_undo (latest earlier body: 20261218000006_inv_opening_stock.sql)
create or replace function public.opening_stock_undo(p_company_id uuid, p_opening_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_reason text;
  v_doc public.stock_openings%rowtype;
  v_bid uuid;
  v_tz text;
  v_at timestamptz;
  v_items uuid[];
  v_last timestamptz;
  v_bad uuid;
  v_it uuid;
  v_why text;
  v_mv record;
  v_res jsonb;
  v_orig numeric := 0;
  v_rev numeric := 0;
  v_n int := 0;
  v_entry uuid;
begin
  v_member := private.authorize(p_company_id, 'inventory.opening');
  if not exists (select 1 from public.company_members m
                  where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;
  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if p_opening_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'invalid')))::text;
  end if;

  perform private.hit('c:' || p_company_id::text || ':opening_stock_undo', 10, 3600);
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  select * into v_doc from public.stock_openings o where o.company_id = p_company_id and o.id = p_opening_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_doc.status <> 'posted' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  for v_bid in select distinct b from unnest(v_doc.branch_ids) b loop
    perform private.authorize(p_company_id, 'inventory.opening', v_bid);
  end loop;
  -- O12: a closed fiscal year is final. Checked under the opening lock (fiscal_year_close takes the same lock, so a closing cannot race
  -- this check) and before anything is written. The project's code for it is VALIDATION_FAILED {field:'period', code:'year_closed'}.
  if exists (select 1 from public.fiscal_years f
              where f.company_id = p_company_id and f.status = 'closed' and v_doc.entry_date between f.start_date and f.end_date) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'period', 'code', 'year_closed')))::text;
  end if;

  select array_agg(distinct m.item_id), max(m.created_at) into v_items, v_last
    from public.stock_moves m
   where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening';
  perform private.lock_items(v_items);

  -- reversible only while nothing came after the document (any warehouse, any batch of its items). R29: the moves of documents that
  -- are already undone (their openings) and every opening_reversal do not count: each such pair nets quantity, value, average and
  -- last cost to exactly nothing, so an older document is undone after the newer ones.
  -- One probe per item, in item id order (the first blocking item is reported), each an index range on stock_moves_item_created_idx
  -- (company, item, created_at > v_last): it reads only the moves created after the document, so its cost does not grow with the
  -- company's history (fix round 4, I-1). A loop, not one set-based statement: with ORDER BY .. LIMIT 1 (or a semi join) the planner
  -- may walk the whole company's index range in item order instead.
  foreach v_it in array (select array_agg(x.i order by x.i) from unnest(v_items) x(i)) loop
    if exists (select 1 from public.stock_moves m
                where m.company_id = p_company_id and m.item_id = v_it and m.created_at > v_last
                  and m.move_type <> 'opening_reversal'
                  and not (m.source_type = 'opening_stock'
                           and exists (select 1 from public.stock_openings o where o.company_id = p_company_id and o.id = m.source_id and o.status = 'undone'))) then
      v_bad := v_it;
      exit;
    end if;
  end loop;
/*T12>*/  if v_bad is null then
    select m.item_id into v_bad from public.stock_reservation_moves m
     where m.company_id = p_company_id and m.item_id = any (v_items) and m.created_at > v_last order by m.item_id limit 1;
  end if;/*<T12*/
  v_why := 'later_move';
  if v_bad is null then
    select m.item_id into v_bad from public.stock_moves m
      join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
     where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and c.journal_entry_id is not null
     order by m.item_id limit 1;
    v_why := 'cost_difference';
  end if;
  if v_bad is null then
    select x.item_id into v_bad
      from (select m.item_id, sum(m.qty) as dq from public.stock_moves m
             where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening'
             group by m.item_id) x
     where (select coalesce(sum(sb.qty), 0) from public.stock_balances sb
              join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
             where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit')/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id)/*<T12*/ - x.dq < 0
     order by x.item_id limit 1;
    v_why := 'negative_before';
  end if;
  if v_bad is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', v_why, 'item_id', v_bad)))::text;
  end if;

  -- the stock: every opening move reversed with its own quantity and cost_amount (exact issue), on the document's entry date (R30)
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_at := v_doc.entry_date::timestamp at time zone v_tz;
  for v_mv in
    select m.id as move_id, m.branch_id, m.warehouse_id, m.item_id, m.batch_id, m.qty, c.cost_amount
      from public.stock_moves m join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
     where m.company_id = p_company_id and m.source_type = 'opening_stock' and m.source_id = v_doc.id and m.move_type = 'opening'
     order by m.created_at desc, m.id desc
  loop
    v_res := private.apply_stock_move(p_company_id, v_mv.branch_id, v_mv.warehouse_id, v_mv.item_id, v_mv.batch_id, - v_mv.qty, null,
               'opening_reversal', 'opening_stock_undo', v_doc.id, v_mv.move_id, v_at, v_mv.cost_amount);
    v_orig := v_orig + v_mv.cost_amount;
    v_rev := v_rev + (v_res ->> 'cost_amount')::numeric;
    v_n := v_n + 1;
  end loop;
  if v_rev <> - v_orig then
    raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'opening_stock_undo')::text;
  end if;

  -- the books: the document's entry reversed on its own date (R30, as opening_balances_undo does), so opening_balance and inventory net
  -- to zero for the document in its own year; a closed period of that date => PERIOD_CLOSED and everything above is rolled back. A
  -- document without an entry still needs that period open.
  if v_doc.journal_entry_id is not null then
    v_entry := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_doc.entry_date, v_reason);
  else
    perform private.assert_period_open(p_company_id, v_doc.entry_date);
  end if;

  update public.stock_openings o
     set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason, undo_entry_id = v_entry
   where o.company_id = p_company_id and o.id = v_doc.id and o.status = 'posted';
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'undone')::text;
  end if;
  perform private.audit_event(p_company_id, 'opening_stock_undo', 'stock_openings', v_doc.id, null,
    jsonb_build_object('reason', v_reason, 'moves', v_n, 'items', cardinality(v_items), 'entry_id', v_doc.journal_entry_id,
                       'undo_entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'status', 'undone', 'undo_entry_id', v_entry, 'moves', v_n, 'items', cardinality(v_items));
end $$;

-- ================================================================ public.item_upsert (latest earlier body: 20270123000010_item_fields.sql)
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.items%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_category uuid;
  v_kind text;
  v_base uuid;
  v_currency text;
  v_tax uuid;
  v_track boolean;
  v_weighed boolean;
  v_scale text;
  v_alert int;
  v_min numeric;
  v_active boolean;
/*T9-B>*/  v_sale uuid; v_purch uuid;          -- the default sale and purchase units (units.id; null = the base unit)
  v_sellable boolean; v_purchasable boolean;
  v_minp numeric; v_reorder numeric; v_wkg numeric; v_vol numeric;
  v_sup uuid; v_desc text; v_brand text; v_hs text; v_img text; v_thumb text;
  v_k text; v_kept jsonb;/*<T9-B*/
  v_has_units boolean;
  v_has_prices boolean;
  v_units jsonb;
  v_prices jsonb;
  v_pu jsonb := '[]'::jsonb;        -- parsed units: [{unit_id, factor, barcodes | null}]
  v_pp jsonb := '[]'::jsonb;        -- parsed prices: [{price_list_id, unit_id, price}]
  v_unit_ids uuid[] := '{}';
  v_all_barcodes text[] := '{}';
  v_e jsonb;
  v_i int;
  v_b jsonb;
  v_j int;
  v_tmp uuid;
  v_num numeric;
  v_txt text;
  v_moves boolean := false;
  v_prices_change boolean := false;
  v_dup text;
  v_cname text;
  v_pgdetail text;
  v_ref_active boolean;               -- T003 Task 8 (R39 m-2): is the category / unit a NEW reference active
  v_field text;                       -- final fix wave (I-1 / M-1): the stock-identity field that changes
  v_docs jsonb;                       -- final fix wave (I-1): the open documents that hold the item
  v_scale_bad boolean := false;       -- final fix wave (I-4): the scale code itself is wrong (no extra 'required')
  r record;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_item is null or jsonb_typeof(p_item) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'item_upsert', p_item, case when jsonb_typeof(p_item -> 'prices') = 'array' and p_item -> 'prices' <> '[]'::jsonb/*T9-B>*/ or coalesce(jsonb_typeof(p_item -> 'min_sale_price'), 'null') <> 'null'/*<T9-B*/ then 'inventory.prices.manage' end);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_item := p_item - 'request_id';
/*<rq*/

  -- ---------------------------------------------------------------- identity
  if coalesce(jsonb_typeof(p_item -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_item -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_item ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.items i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;

  -- start from the stored row (update) or the defaults (create); a key present then overrides
  if v_new then
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;/*T9-B>*/ v_sellable := true; v_purchasable := true;/*<T9-B*/
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
/*T9-B>*/    v_sale := v_cur.sale_unit_id; v_purch := v_cur.purchase_unit_id; v_sellable := v_cur.is_sellable; v_purchasable := v_cur.is_purchasable;
    v_minp := v_cur.min_sale_price; v_reorder := v_cur.reorder_qty; v_wkg := v_cur.weight_kg; v_vol := v_cur.volume_m3;
    v_sup := v_cur.preferred_supplier_id; v_desc := v_cur.description; v_brand := v_cur.brand; v_hs := v_cur.hs_code;
    v_img := v_cur.image_path; v_thumb := v_cur.thumb_path;/*<T9-B*/
  end if;

  -- ---------------------------------------------------------------- scalar fields
  if v_new or p_item ? 'code' then
    v_code := null;
    -- final fix wave (I-4): the invisible characters at the ends go (private.trim_ws, as the import); one left inside => invalid_chars
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := private.trim_ws(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid_chars');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_item ->> 'name_ar'); end if;   -- I-4
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_item ->> 'name_en'), '');   -- I-4
      if char_length(v_name_en) > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'kind' then
    if jsonb_typeof(p_item -> 'kind') = 'string' and (p_item ->> 'kind') in ('stock', 'service') then
      v_kind := p_item ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'price_currency' then
    if jsonb_typeof(p_item -> 'price_currency') = 'string' and (p_item ->> 'price_currency') in ('SDG', 'USD') then
      v_currency := p_item ->> 'price_currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'price_currency', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'track_batches' then
    if jsonb_typeof(p_item -> 'track_batches') = 'boolean' then
      v_track := (p_item ->> 'track_batches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_weighed' then
    if jsonb_typeof(p_item -> 'is_weighed') = 'boolean' then
      v_weighed := (p_item ->> 'is_weighed')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_weighed', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_active' then
    if jsonb_typeof(p_item -> 'is_active') = 'boolean' then
      v_active := (p_item ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'scale_code' then
    v_scale := null;
    if jsonb_typeof(p_item -> 'scale_code') = 'string' then
      v_scale := private.trim_ws(p_item ->> 'scale_code');   -- I-4
      if v_scale ~ '[^\u0001-\u007f]' then
        -- I-4: Arabic-Indic / Persian digits or a mark inside: invalid_chars, as the import says
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid_chars');
        v_scale := null; v_scale_bad := true;
      elsif v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null; v_scale_bad := true;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
      v_scale_bad := true;
    end if;
  end if;
  if p_item ? 'expiry_alert_days' and jsonb_typeof(p_item -> 'expiry_alert_days') <> 'null' then
    if jsonb_typeof(p_item -> 'expiry_alert_days') = 'number'
       and (p_item ->> 'expiry_alert_days')::numeric = trunc((p_item ->> 'expiry_alert_days')::numeric)
       and (p_item ->> 'expiry_alert_days')::numeric between 0 and 3650 then
      v_alert := (p_item ->> 'expiry_alert_days')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expiry_alert_days', 'code', 'invalid');
    end if;
  elsif p_item ? 'expiry_alert_days' then
    v_alert := 30;
  end if;
  if p_item ? 'min_stock' then
    v_min := null;
    if jsonb_typeof(p_item -> 'min_stock') = 'number' then
      v_num := (p_item ->> 'min_stock')::numeric;
      if v_num < 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
        v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
      else
        v_min := v_num;
      end if;
    elsif jsonb_typeof(p_item -> 'min_stock') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
    end if;
  end if;

/*T9-B>*/  -- ---------------------------------------------------------------- the optional fields (absent = unchanged, null = cleared)
  foreach v_k in array array['is_sellable', 'is_purchasable'] loop
    continue when not p_item ? v_k;
    if jsonb_typeof(p_item -> v_k) <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif v_k = 'is_sellable' then v_sellable := (p_item ->> v_k)::boolean;
    else v_purchasable := (p_item ->> v_k)::boolean;
    end if;
  end loop;
  -- the numbers: as a price (4 decimals) or as min_stock (6 decimals); 0 = none
  foreach v_k in array array['min_sale_price', 'reorder_qty', 'weight_kg', 'volume_m3'] loop
    continue when not p_item ? v_k;
    v_num := null;
    if jsonb_typeof(p_item -> v_k) = 'number' then
      v_num := (p_item ->> v_k)::numeric;
      if v_num < 0 or v_num >= (case when v_k = 'min_sale_price' then 10000000000000000 else 100000000000000 end)
         or v_num <> round(v_num, case when v_k = 'min_sale_price' then 4 else 6 end) then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
      v_num := nullif(v_num, 0);
    elsif jsonb_typeof(p_item -> v_k) <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
    case v_k when 'min_sale_price' then v_minp := v_num; when 'reorder_qty' then v_reorder := v_num;
             when 'weight_kg' then v_wkg := v_num; else v_vol := v_num; end case;
  end loop;
  -- the texts: the description keeps its lines; the brand is one line; the HS code is kept as digits (8471.30 = 847130)
  foreach v_k in array array['description', 'brand', 'hs_code'] loop
    continue when not p_item ? v_k;
    v_txt := null;
    if jsonb_typeof(p_item -> v_k) = 'string' then
      v_txt := nullif(private.trim_ws(replace(p_item ->> v_k, E'\r\n', E'\n')), '');
      if v_k = 'hs_code' then
        v_txt := nullif(regexp_replace(translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789'), '[ .-]', '', 'g'), '');
      end if;
      if not coalesce(case v_k when 'description' then char_length(v_txt) <= 2000 and v_txt !~ '[\u0001-\u0008\u000b-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'
                               when 'brand' then char_length(v_txt) <= 100 and v_txt !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
                               else v_txt ~ '^[0-9]{6,12}$' end, true) then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> v_k) <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
    case v_k when 'description' then v_desc := v_txt; when 'brand' then v_brand := v_txt; else v_hs := v_txt; end case;
  end loop;
  -- the preferred supplier: one of the company's; a stopped one only stays where it already is
  if p_item ? 'preferred_supplier_id' then
    v_sup := null;
    if jsonb_typeof(p_item -> 'preferred_supplier_id') = 'string'
       and (p_item ->> 'preferred_supplier_id') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_sup := (p_item ->> 'preferred_supplier_id')::uuid;
      v_txt := (select case when s.is_active or s.id = v_cur.preferred_supplier_id then 'ok' else 'inactive' end
                  from public.suppliers s where s.company_id = p_company_id and s.id = v_sup);
      if v_txt is distinct from 'ok' then
        v_errors := v_errors || jsonb_build_object('field', 'preferred_supplier_id', 'code', coalesce(v_txt, 'not_found'));
      end if;
    elsif jsonb_typeof(p_item -> 'preferred_supplier_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'preferred_supplier_id', 'code', 'invalid');
    end if;
  end if;
  -- the image and its thumbnail: two objects of item-images named for THIS item, sent together; both null = no image
  if p_item ? 'image_path' or p_item ? 'thumb_path' then
    v_img := p_item ->> 'image_path'; v_thumb := p_item ->> 'thumb_path';
    v_txt := '^' || p_company_id::text || '/items/' || coalesce(v_id::text, '-') || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webp|jpg|png)$';
    if (v_img is null) <> (v_thumb is null) or v_img !~ v_txt or v_thumb !~ v_txt or v_img = v_thumb then
      v_errors := v_errors || jsonb_build_object('field', 'image_path', 'code', 'invalid');
    end if;
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- references: category, base unit, tax
  if p_item ? 'category_id' then
    v_category := null;
    if jsonb_typeof(p_item -> 'category_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'category_id')::uuid;
        if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp) then
          v_category := v_tmp;
          -- T003 Task 8 (R39 m-2): a NEW reference to an inactive category is refused; the row is locked FOR SHARE so that a deactivation
          -- (item_category_upsert takes it FOR UPDATE) waits for this transaction and then finds the item (IN_USE), or has committed and is seen here
          if v_tmp is distinct from v_cur.category_id then
            select c.is_active into v_ref_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'tax_id' then
    v_tax := null;
    if jsonb_typeof(p_item -> 'tax_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'tax_id')::uuid;
        if exists (select 1 from public.taxes t where t.company_id = p_company_id and t.id = v_tmp) then
          v_tax := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'tax_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'base_unit_id' then
    v_base := null;
    if jsonb_typeof(p_item -> 'base_unit_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'base_unit_id')::uuid;
        if exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
          v_base := v_tmp;
          -- T003 Task 8 (R39 m-2), as the category above (unit_upsert locks the row FOR UPDATE). A unit the item ALREADY holds in item_units is
          -- not a new reference (round 2): making it the base unit is allowed even when it has been deactivated since.
          if v_tmp is distinct from v_cur.base_unit_id
             and not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_cur.id and iu.unit_id = v_tmp) then
            select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
    end if;
  end if;

  -- cross-field rules (I-4: a scale code already refused as invalid / invalid_chars adds no 'required')
  if v_scale_bad then
    null;
  elsif v_weighed and v_scale is null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'required');
  elsif not v_weighed and v_scale is not null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'not_allowed');
  end if;
  if v_kind = 'service' and v_track then
    v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'not_allowed');
  end if;

  -- ---------------------------------------------------------------- units
  v_has_units := p_item ? 'units';
  if v_new and not v_has_units then
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  elsif v_has_units then
    v_units := p_item -> 'units';
    if jsonb_typeof(v_units) <> 'array' or jsonb_array_length(v_units) = 0 or jsonb_array_length(v_units) > 20 then
      v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_units) with ordinality e loop
        declare
          v_uid uuid;
          v_factor numeric;
          v_bcs jsonb := null;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          -- unit
          v_uid := null;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              if not exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'not_found');
              elsif v_tmp = any (v_unit_ids) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'duplicate');
              else
                v_uid := v_tmp;
                v_unit_ids := v_unit_ids || v_tmp;
                -- T003 Task 8 (R39 m-2): a unit the item does not have yet must be active (locked FOR SHARE, as above)
                if not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                  select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
                  if not v_ref_active then
                    v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'inactive');
                  end if;
                end if;
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- factor: > 0, numeric(20,6)
          if jsonb_typeof(v_e -> 'factor') = 'number' then
            v_num := (v_e ->> 'factor')::numeric;
            if v_num <= 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
            else
              v_factor := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
          end if;
          -- the base unit: factor exactly 1
          if v_uid is not null and v_uid is not distinct from v_base then
            if v_factor is not null and v_factor <> 1 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'base_factor');
            end if;
          -- T003 9c (R52): a factor that is not a whole number makes part of a base unit, so the base unit must take fractions (else a count in
          -- the base unit could not record the balance); the answer is to make the smallest unit the base. This also refuses moving the item to
          -- a whole-only base while it keeps such a factor (the payload's factors are relative to the new base). The base unit row is taken FOR
          -- SHARE, so unit_upsert (FOR UPDATE, then it looks for such factors) and this save never pass each other.
          elsif v_factor is not null and v_factor <> trunc(v_factor) and v_base is not null
                and not coalesce((select u.allows_fractions from public.units u where u.company_id = p_company_id and u.id = v_base for share), false) then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'fraction_base');
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                -- final fix wave (I-4): explicit code points, not the collation: a blank or a control inside (or a length outside 1..64) is
                -- invalid; any other character outside printable ASCII (Arabic-Indic digits, marks) is invalid_chars, as the import says
                if jsonb_typeof(v_b) = 'string' then v_txt := private.trim_ws(v_b #>> '{}'); end if;
                if v_txt is null or v_txt = '' or char_length(v_txt) > 64 or v_txt ~ '[\u0001-\u0020\u007f]' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt !~ '^[\u0021-\u007e]+$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid_chars');
                elsif v_txt = any (v_all_barcodes) then
                  -- the same barcode twice in one payload (two units or two items' worth of data)
                  raise exception using errcode = 'P0001', message = 'DUPLICATE',
                    detail = jsonb_build_object('field', 'barcode', 'barcode', v_txt)::text;
                else
                  v_all_barcodes := v_all_barcodes || v_txt;
                  v_bcs := v_bcs || to_jsonb(v_txt);
                end if;
              end loop;
            end if;
          end if;
          if v_uid is not null and v_factor is not null then
            v_pu := v_pu || jsonb_build_object('unit_id', v_uid, 'factor', v_factor, 'barcodes', v_bcs);
          end if;
        end;
      end loop;
      -- the unit list must carry the base unit (with factor 1)
      if v_base is not null and not (v_base = any (v_unit_ids)) then
        v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'base_unit_required');
      end if;
    end if;
  elsif p_item ? 'base_unit_id' and v_base is distinct from v_cur.base_unit_id then
    -- a new base unit needs the unit list that carries its factor 1
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  end if;

/*T9-B>*/  -- ---------------------------------------------------------------- the default units: units of this item. The base unit is kept as null (no
  -- default = the base unit), and a default whose unit leaves the item falls back to it.
  foreach v_k in array array['sale_unit_id', 'purchase_unit_id'] loop
    v_tmp := case v_k when 'sale_unit_id' then v_sale else v_purch end;
    if p_item ? v_k then
      v_tmp := null;
      if jsonb_typeof(p_item -> v_k) = 'string'
         and (p_item ->> v_k) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
        v_tmp := (p_item ->> v_k)::uuid;
        if not (case when v_has_units then v_tmp = any (v_unit_ids)
                     else exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) end) then
          v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'not_in_item');
        end if;
      elsif jsonb_typeof(p_item -> v_k) <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      end if;
    elsif v_has_units and not (v_tmp = any (v_unit_ids)) then
      v_tmp := null;
    end if;
    v_tmp := nullif(v_tmp, v_base);
    if v_k = 'sale_unit_id' then v_sale := v_tmp; else v_purch := v_tmp; end if;
  end loop;/*<T9-B*/
  -- ---------------------------------------------------------------- prices
  v_has_prices := p_item ? 'prices';
  if v_has_prices then
    v_prices := p_item -> 'prices';
    if jsonb_typeof(v_prices) <> 'array' or jsonb_array_length(v_prices) > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'prices', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_prices) with ordinality e loop
        declare
          v_pl uuid;
          v_unit_ref uuid;
          v_price numeric;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          if jsonb_typeof(v_e -> 'price_list_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'price_list_id')::uuid;
              if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_tmp) then
                v_pl := v_tmp;
              else
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'not_found');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
          end if;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              -- the price is of one of the item's units: the payload's unit list, else the stored one
              if v_has_units then
                if v_tmp = any (v_unit_ids) then v_unit_ref := v_tmp; end if;
              elsif not v_new and exists (select 1 from public.item_units iu
                                           where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                v_unit_ref := v_tmp;
              end if;
              if v_unit_ref is null then
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'not_in_item');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- numeric(20,4), not negative
          if jsonb_typeof(v_e -> 'price') = 'number' then
            v_num := (v_e ->> 'price')::numeric;
            if v_num < 0 or v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
            else
              v_price := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
          end if;
          if v_pl is not null and v_unit_ref is not null and v_price is not null then
            if exists (select 1 from jsonb_array_elements(v_pp) x
                        where (x ->> 'price_list_id')::uuid = v_pl and (x ->> 'unit_id')::uuid = v_unit_ref) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'duplicate');
            else
              v_pp := v_pp || jsonb_build_object('price_list_id', v_pl, 'unit_id', v_unit_ref, 'price', v_price);
            end if;
          end if;
        end;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- uniqueness with a clear message
  if exists (select 1 from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_code)
                and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  if v_scale is not null and exists (select 1 from public.items i where i.company_id = p_company_id
                                       and i.scale_code = v_scale and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'scale_code')::text;
  end if;
  if cardinality(v_all_barcodes) > 0 then
    select b.barcode into v_dup
      from public.item_barcodes b
     where b.company_id = p_company_id and b.barcode = any (v_all_barcodes) and b.item_id is distinct from v_id
     limit 1;
    if v_dup is not null then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'barcode', 'barcode', v_dup)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- prices through item_upsert need inventory.prices.manage
  if v_has_prices then
    if v_new then
      v_prices_change := jsonb_array_length(v_pp) > 0;
    else
      v_prices_change :=
        exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                 where not exists (select 1 from public.item_prices ip
                                     join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                                    where ip.company_id = p_company_id and ip.item_id = v_id
                                      and ip.price_list_id = x.price_list_id and iu.unit_id = x.unit_id and ip.price = x.price))
        or exists (select 1 from public.item_prices ip
                    join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                   where ip.company_id = p_company_id and ip.item_id = v_id
                     and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                                      where x.price_list_id = ip.price_list_id and x.unit_id = iu.unit_id));
    end if;
    if v_prices_change then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
    end if;
  end if;

/*T9-B>*/  -- the lowest sale price is a price: who may set prices sets it
  if v_minp is distinct from v_cur.min_sale_price then
    perform private.authorize(p_company_id, 'inventory.prices.manage');
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- dropping a unit that has prices needs inventory.prices.manage
  if not v_new and v_has_units then
    if exists (select 1 from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                  and (exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_unit_id = iu.id)
                       or exists (select 1 from public.branch_item_prices b where b.company_id = p_company_id and b.item_unit_id = iu.id))) then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      -- branch prices of the dropped units: every branch they sit in must be in the caller's scope (BRANCH_OUT_OF_SCOPE)
      for r in select distinct b.branch_id
                 from public.branch_item_prices b
                 join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by b.branch_id loop
        perform private.authorize(p_company_id, 'inventory.prices.manage', r.branch_id);
      end loop;
    end if;
  end if;

  -- ---------------------------------------------------------------- a currency change must not reinterpret stored prices
/*T9-B>*/  if not v_new and v_currency is distinct from v_cur.price_currency and v_cur.min_sale_price is not null and v_minp is not distinct from v_cur.min_sale_price then
    raise exception using errcode = 'P0001', message = 'IN_USE',
      detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_min_price')::text;
  end if;/*<T9-B*/
  if not v_new and v_currency is distinct from v_cur.price_currency then
    if exists (select 1 from public.branch_item_prices b join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_branch_prices')::text;
    end if;
    if exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_id = v_id) then
      -- the stored prices are in the old currency: only a holder of prices.manage may replace them, and every one must change
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      if not v_has_prices then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_prices')::text;
      end if;
      if exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                  join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                  join public.item_prices ip on ip.company_id = p_company_id and ip.item_unit_id = iu.id
                                            and ip.price_list_id = x.price_list_id
                 where ip.price = x.price and ip.price <> 0) then   -- 0 means the same in both currencies
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'prices_unchanged')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- items with stock moves keep their stock identity
  if not v_new then
    -- quantities are stored in base units, so the factor of a non-base unit may change; track_batches and the base unit may not
    -- (T003 Task 3 review I3: the kind may not leave 'stock' either, it would strand the item's stock and its ledger value)
    -- final fix wave (M-1): nor may is_weighed be cleared: a weighed item on a whole-only base legitimately holds up to 3 decimals
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') or (v_cur.is_weighed and not v_weighed) then
      v_field := case when v_track is distinct from v_cur.track_batches then 'track_batches'
                      when v_base is distinct from v_cur.base_unit_id then 'base_unit_id'
                      when v_cur.is_weighed and not v_weighed then 'is_weighed' else 'kind' end;
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
/*T12>*/      v_moves := coalesce(v_moves, false) or exists (select 1 from public.stock_reservation_moves m where m.company_id = p_company_id and m.item_id = v_id);/*<T12*/
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'has_moves')::text;
      end if;
      -- final fix wave (I-1): an OPEN document holds quantities of the item in its current base unit (a transfer draft or a sent transfer, a
      -- write-off draft, a count in progress or submitted, which holds its items in stock_count_open_items), so it holds the stock identity
      -- like a move: a new base would re-scale them, and the other three would change how they post. The item row is locked FOR UPDATE above
      -- (the item first, as everywhere); every document writer takes the item row FOR KEY SHARE when it reads the item (and the line insert
      -- references it), so a save either committed before this check (and is seen here) or waits for this answer and reads the new row.
      select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
        from (select distinct x.doc from (
                select t.number as doc
                  from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
                 where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.item_id = v_id
                union all
                select a.number
                  from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
                 where a.company_id = p_company_id and a.status = 'draft' and l.item_id = v_id
                union all
                select v.number                                                                                      -- SV-a
                  from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
                 where v.company_id = p_company_id and v.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8))                                         -- T004: a draft sales invoice
                  from public.sales_invoices si join public.sales_invoice_lines l on l.company_id = si.company_id and l.invoice_id = si.id
                 where si.company_id = p_company_id and si.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(pi.number, 'DRAFT-' || left(pi.id::text, 8))                                         -- T5-4: a draft purchase invoice
                  from public.purchase_invoices pi join public.purchase_invoice_lines l on l.company_id = pi.company_id and l.invoice_id = pi.id
                 where pi.company_id = p_company_id and pi.status = 'draft' and l.item_id = v_id
                union all
                select po.number                                                                                      -- T5-4: an open purchase order
                  from public.purchase_orders po join public.purchase_order_lines l on l.company_id = po.company_id and l.order_id = po.id
                 where po.company_id = p_company_id and po.status in ('draft', 'sent', 'partly_received') and l.item_id = v_id
                union all
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
      end if;
    end if;
  end if;

/*T9-B>*/  -- the lowest price, the reorder quantity, the weight and the volume are for ONE BASE UNIT: another base unit asks for each again, or null
  if not v_new and v_base is distinct from v_cur.base_unit_id then
    v_kept := (select coalesce(jsonb_agg(x.f order by x.n), '[]'::jsonb)
                 from (values (1, 'min_sale_price', v_cur.min_sale_price, v_minp), (2, 'reorder_qty', v_cur.reorder_qty, v_reorder),
                              (3, 'weight_kg', v_cur.weight_kg, v_wkg), (4, 'volume_m3', v_cur.volume_m3, v_vol)) x(n, f, was, now)
                where x.was is not null and x.now is not distinct from x.was);
    if v_kept <> '[]'::jsonb then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'base_unit_id', 'reason', 'has_unit_amounts', 'fields', v_kept)::text;
    end if;
  end if;/*<T9-B*/
  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active/*T9-B>*/, sale_unit_id, purchase_unit_id, is_sellable, is_purchasable,
                                min_sale_price, reorder_qty, preferred_supplier_id, description, brand, hs_code, weight_kg, volume_m3/*<T9-B*/,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active/*T9-B>*/, v_sale, v_purch, v_sellable, v_purchasable,
              v_minp, v_reorder, v_sup, v_desc, v_brand, v_hs, v_wkg, v_vol/*<T9-B*/, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min/*T9-B>*/,
             sale_unit_id = v_sale, purchase_unit_id = v_purch, is_sellable = v_sellable, is_purchasable = v_purchasable, min_sale_price = v_minp,
             reorder_qty = v_reorder, preferred_supplier_id = v_sup, description = v_desc, brand = v_brand, hs_code = v_hs, weight_kg = v_wkg,
             volume_m3 = v_vol, image_path = v_img, thumb_path = v_thumb/*<T9-B*/,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where i.company_id = p_company_id and i.id = v_id;
      if v_currency is distinct from v_cur.price_currency then
        perform private.audit_event(p_company_id, 'price_currency_change', 'items', v_id, v_code,
          jsonb_build_object('from', v_cur.price_currency, 'to', v_currency));
      end if;
    end if;

    if v_has_units then
      -- units that are no longer listed go, with their barcodes and prices; a unit a document still uses => IN_USE
      for r in select iu.id from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by iu.id loop
        begin
          delete from public.item_barcodes where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.branch_item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_units where company_id = p_company_id and id = r.id;
        exception when foreign_key_violation then
          raise exception using errcode = 'P0001', message = 'IN_USE',
            detail = jsonb_build_object('field', 'units', 'reason', 'referenced')::text;
        end;
      end loop;

      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, v_id, x.unit_id, x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric)
      on conflict (company_id, item_id, unit_id) do update
        set factor = excluded.factor, updated_at = now(), updated_by = auth.uid()
        where public.item_units.factor is distinct from excluded.factor;

      -- barcodes of the units that carry the key: drop what is no longer listed, add what is new
      delete from public.item_barcodes b
       using jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb),
             public.item_units iu
       where x.barcodes is not null and jsonb_typeof(x.barcodes) = 'array'
         and iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
         and b.company_id = p_company_id and b.item_unit_id = iu.id
         and not (b.barcode in (select jsonb_array_elements_text(x.barcodes)));
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      select p_company_id, v_id, iu.id, bc.barcode, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(x.barcodes) = 'array' then x.barcodes else '[]'::jsonb end) as bc(barcode)
       where not exists (select 1 from public.item_barcodes b
                          where b.company_id = p_company_id and b.item_unit_id = iu.id and b.barcode = bc.barcode);
    end if;

    if v_has_prices then
      delete from public.item_prices ip
       where ip.company_id = p_company_id and ip.item_id = v_id
         and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                           join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                          where x.price_list_id = ip.price_list_id and iu.id = ip.item_unit_id);
      insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
      select p_company_id, x.price_list_id, v_id, iu.id, x.price, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
      on conflict (company_id, price_list_id, item_unit_id) do update
        set price = excluded.price, updated_at = now(), updated_by = auth.uid()
        where public.item_prices.price is distinct from excluded.price;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  select jsonb_build_object(
           'id', v_id, 'code', v_code, 'created', v_new,
           'units', coalesce((select jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb))
                        order by iu.factor, iu.id)
                       from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id), '[]'::jsonb),
           'warnings', '[]'::jsonb)
    into v_result;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/v_result/*rq>*/, array['id', 'code', 'created'])/*<rq*/;
end $mz12_item_upsert$;

-- ================================================================ public.unit_upsert (latest earlier body: 20270122000007_create_request_id.sql)
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mz12_unit_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_frac boolean;                                   -- T003 9c (O22)
  v_docs jsonb;                                     -- T003 9c (O22)
  v_bal int;                                        -- T003 9c (O22)
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_unit is null or jsonb_typeof(p_unit) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'unit', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'unit_upsert', p_unit);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_unit := p_unit - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_unit -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_unit -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_unit ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- the row lock: an item_upsert that adds the unit waits for this answer
    select * into v_cur from public.units u where u.company_id = p_company_id and u.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;
  if v_new then
    v_active := true;
    v_frac := false;                                -- T003 9c (O22)
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
    v_frac := v_cur.allows_fractions;               -- T003 9c (O22)
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_unit ->> 'name_en'), '');
      if char_length(v_name_en) > 60 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_unit -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'is_active' then
    if jsonb_typeof(p_unit -> 'is_active') = 'boolean' then
      v_active := (p_unit ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- T003 9c (O22)
  if p_unit ? 'allows_fractions' then
    if jsonb_typeof(p_unit -> 'allows_fractions') = 'boolean' then
      v_frac := (p_unit ->> 'allows_fractions')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'allows_fractions', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and lower(private.trim_ws(u.name_ar)) = lower(v_name_ar) and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;
  -- T003 9c (O22): turning fractions off is refused while a fractional quantity of the unit is open: a line of an open document (transfer draft or
  -- sent, write-off draft, count in progress or submitted; a count is in the item's base unit) or a balance of an item whose base unit it is.
  -- The unit row is locked above (for update) and every quantity path reads the flags through private.qty_fraction_check, which takes the row
  -- for share before it accepts a fraction, so a save that is adding a fraction either committed before this check (and is seen) or waits
  -- and then sees the flag off. The O22/R54 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, GUARD T003-12 and here (the
  -- set-based ones cannot call the helper per row cheaply): a change to the rule is made in all four.
  if not v_new and v_cur.allows_fractions and not v_frac then
    with q as (
      select t.number as doc, l.item_id, l.unit_id, l.qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.unit_id = v_id

      union all
      select a.number, l.item_id, l.unit_id, l.qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
       where a.company_id = p_company_id and a.status = 'draft' and l.unit_id = v_id
      union all
      select v.number, l.item_id, l.unit_id, l.qty                                                                   -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
       where v.company_id = p_company_id and v.status = 'draft' and l.unit_id = v_id
      -- R54: the BASE quantity of open lines of items based on this unit, whatever unit the line was entered in
      union all
      select t.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select a.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where a.company_id = p_company_id and a.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select v.number, l.item_id, i.base_unit_id, l.base_qty                                                         -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where v.company_id = p_company_id and v.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select k.number, l.item_id, i.base_unit_id, l.counted_qty
        from public.stock_counts k join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and i.base_unit_id = v_id and l.counted_qty is not null
      union all
      select null, sb.item_id, i.base_unit_id, sb.qty
        from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
/*T12 was "       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0),"*/       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0
      union all
      select null, r.item_id, i.base_unit_id, r.reserved_qty
        from public.sales_line_reservations r join public.items i on i.company_id = r.company_id and i.id = r.item_id
       where r.company_id = p_company_id and i.base_unit_id = v_id and r.reserved_qty > 0),/*<T12*/
    f as (
      select q.* from q join public.items i on i.company_id = p_company_id and i.id = q.item_id
       where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
    select (select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) from (select distinct f.doc from f where f.doc is not null order by f.doc limit 20) d),
           (select count(distinct f.item_id)::int from f where f.doc is null)
      into v_docs, v_bal;
    if jsonb_array_length(v_docs) > 0 or v_bal > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'documents', v_docs, 'balances', v_bal)::text;
    end if;
    -- T003 9c (R52): nor while the unit is the base of an item with a non-integer factor (that item's balance in the unit may be fractional);
    -- item_upsert takes this row FOR SHARE before it accepts such a factor, so the two never pass each other
    select coalesce(jsonb_agg(x.code order by x.code), '[]'::jsonb) into v_docs
      from (select distinct i.code from public.items i
              join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
             where i.company_id = p_company_id and i.base_unit_id = v_id and iu.factor <> trunc(iu.factor)
             order by i.code limit 20) x;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractional_factors', 'items', v_docs)::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, allows_fractions, created_by, updated_by)   -- T003 9c (O22): allows_fractions
      values (p_company_id, v_name_ar, v_name_en, v_active, v_frac, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, allows_fractions = v_frac,   -- T003 9c (O22)
             updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'allows_fractions', v_frac,   -- T003 9c (O22)
                            'created', v_new)/*rq>*/)/*<rq*/;
end $mz12_unit_upsert$;

-- ================================================================ public.warehouse_upsert (latest earlier body: 20270123000005_branch_warehouse_place.sql)
create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
/*T9-A>*/  v_address text;/*<T9-A*/
  v_default boolean;
  v_active boolean;
  v_stopping boolean;
  v_docs jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_warehouse is null or jsonb_typeof(p_warehouse) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'warehouse', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'warehouse_upsert', p_warehouse, 'settings.manage', p_warehouse -> 'branch_id');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_warehouse := p_warehouse - 'request_id';
/*<rq*/

  if p_warehouse ? 'id' then
    begin
      if jsonb_typeof(p_warehouse -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_warehouse ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if p_warehouse ? 'branch_id' or v_id is null then
    begin
      if jsonb_typeof(p_warehouse -> 'branch_id') <> 'string' then raise exception 'x'; end if;
      v_branch := (p_warehouse ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  end if;

  if p_warehouse ? 'code' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'code') = 'string'
       and (p_warehouse ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_warehouse ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_warehouse ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_en' then
    if jsonb_typeof(p_warehouse -> 'name_en') = 'string' and char_length(p_warehouse ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_warehouse ->> 'name_en'), '');
    elsif jsonb_typeof(p_warehouse -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
/*T9-A>*/  if p_warehouse ? 'address' then
    v_address := case when jsonb_typeof(p_warehouse -> 'address') = 'string' then nullif(private.trim_ws(p_warehouse ->> 'address'), '') end;
    if jsonb_typeof(p_warehouse -> 'address') not in ('string', 'null') or char_length(v_address) > 300 or v_address ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;/*<T9-A*/
  if p_warehouse ? 'is_default_sales' then
    if jsonb_typeof(p_warehouse -> 'is_default_sales') = 'boolean' then
      v_default := (p_warehouse ->> 'is_default_sales')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default_sales', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_active' then
    if jsonb_typeof(p_warehouse -> 'is_active') = 'boolean' then
      v_active := (p_warehouse ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_cur from public.warehouses w where w.id = v_id and w.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.kind <> 'normal' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'kind', 'code', 'transit')))::text;
    end if;
    if v_branch is null and not (p_warehouse ? 'branch_id') then
      v_branch := v_cur.branch_id;
    end if;
    if v_branch is distinct from v_cur.branch_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_id', 'code', 'immutable')))::text;
    end if;
  end if;

  -- branch scope (BRANCH_OUT_OF_SCOPE also covers a branch of another company)
  perform private.authorize(p_company_id, 'settings.manage', v_branch);

  if v_code is not null
     and exists (select 1 from public.warehouses w
                  where w.company_id = p_company_id and w.code = v_code and w.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if coalesce(v_active, case when v_id is null then true else v_cur.is_active end) is false
     and coalesce(v_default, case when v_id is null then false else v_cur.is_default_sales end) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'inactive')))::text;
  end if;

  -- O30 (owner decision 2026-12-04): a branch never ends up without a default sales warehouse. One call edits one warehouse, so the default
  -- moves only by ticking another active warehouse of the branch (the block below clears the old one); un-ticking the current default is refused.
  if v_id is not null and v_cur.is_default_sales and v_default is false then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'required')))::text;
  end if;

  -- O29 (owner decision 2026-12-04; controller ruling S12 for the documents): a warehouse that still holds stock, or that an open stock document
  -- references, cannot be stopped. The row is locked FOR UPDATE above; a posting that wrote a move before that lock is seen by the checks below
  -- (the checks are separate statements, their snapshots are taken after the lock was granted), and a posting that comes after waits for this
  -- transaction on the move's foreign key to the warehouse and then meets private.apply_stock_move, which locks the row FOR KEY SHARE and refuses
  -- an inbound move into an inactive warehouse (so a stopped warehouse never receives stock).
  v_stopping := v_id is not null and v_cur.is_active and v_active is false;
  if v_stopping then
    if exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_id and sb.qty <> 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_stock')::text;
    end if;
/*T12>*/    if exists (select 1 from public.stock_reserved sr where sr.warehouse_id = v_id and sr.company_id = p_company_id and sr.qty > 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_undelivered')::text;
    end if;/*<T12*/
    select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
      from (select distinct x.doc from (
              select t.number as doc from public.stock_transfers t
               where t.company_id = p_company_id and t.status in ('draft', 'sent') and (t.source_warehouse_id = v_id or t.dest_warehouse_id = v_id)
              union all
              select a.number from public.stock_adjustments a
               where a.company_id = p_company_id and a.status = 'draft' and a.warehouse_id = v_id
              union all
              select k.number from public.stock_counts k
               where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and k.warehouse_id = v_id
              union all
              select sv.number from public.stock_vouchers sv
               where sv.company_id = p_company_id and sv.status = 'draft' and sv.warehouse_id = v_id
              union all
              select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8)) from public.sales_invoices si        -- T004: a draft sales invoice
/*T12 was "               where si.company_id = p_company_id and si.status = 'draft' and si.warehouse_id = v_id) x"*/               where si.company_id = p_company_id and si.status = 'draft'
                 and (si.warehouse_id = v_id or exists (select 1 from public.sales_invoice_lines sl where sl.company_id = si.company_id and sl.invoice_id = si.id and sl.warehouse_id = v_id))) x/*<T12*/
            order by x.doc limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', v_docs)::text;
    end if;
  end if;

  if v_default is true then
    update public.warehouses w
       set is_default_sales = false, updated_at = now(), updated_by = auth.uid()
     where w.company_id = p_company_id and w.branch_id = v_branch and w.is_default_sales
       and w.id is distinct from v_id;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.warehouses (id, company_id, branch_id, code, name_ar, name_en, kind,
                                   is_default_sales, is_active/*T9-A>*/, address/*<T9-A*/, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true)/*T9-A>*/, v_address/*<T9-A*/, auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
/*T9-A>*/           address = case when p_warehouse ? 'address' then v_address else w.address end,/*<T9-A*/
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.stock_voucher_post (latest earlier body: 20261219000001_inv_manual_vouchers.sql)
create or replace function public.stock_voucher_post(p_company_id uuid, p_voucher_id uuid, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_post$
declare
  v_uid uuid := auth.uid();
  v_cost boolean;
  v_pre public.stock_vouchers%rowtype;
  v_prev public.stock_vouchers%rowtype;
  v_doc public.stock_vouchers%rowtype;
  v_wh public.warehouses%rowtype;
  v_reason public.stock_voucher_reasons%rowtype;
  v_replay boolean := false;
  v_code text;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  v_today date;
  v_mat timestamptz;                -- the moves' timestamp (O32)
  v_derr jsonb;                     -- the per-line refusals of a back-dated document (O33)
  v_errors jsonb := '[]'::jsonb;
  r record;
  a record;
  v_bt public.batches%rowtype;
  v_bid uuid;
  v_mv jsonb;
  v_w jsonb;
  v_x numeric;
  v_line_total numeric;
  v_total numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_entry uuid;
  v_jl jsonb;
  v_desc text;
begin
  perform private.authorize(p_company_id, 'inventory.voucher.post');
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  select * into v_pre from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.voucher.post', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_voucher_post:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_vouchers v where v.company_id = p_company_id and v.post_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.voucher.post', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.id <> p_voucher_id then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row lock, then the state
    select * into v_doc from public.stock_vouchers v where v.company_id = p_company_id and v.id = p_voucher_id for update;
    -- the scope is judged again on the row as locked (a concurrent save may have moved the draft to another branch)
    if v_doc.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.voucher.post', v_doc.branch_id);
    end if;
    if v_doc.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
    end if;
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                   'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end, 'warehouse_id', v_wh.id)))::text;
    end if;
    -- the reason and its account (O26)
    select * into v_reason from public.stock_voucher_reasons x where x.company_id = p_company_id and x.id = v_doc.reason_id for share;
    if not v_reason.is_active then
      v_code := 'inactive';
    elsif v_reason.account_id is null then
      v_code := 'account_not_mapped';
    elsif private.stock_voucher_account_check(p_company_id, v_reason.account_id) is not null then
      v_code := 'account_invalid';
    end if;
    if v_code is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason_id', 'code', v_code)))::text;
    end if;

    -- -------------------------------------------------------------- the items ascending, the fiscal period, then the checks that need the locks
    select array_agg(distinct l.item_id) into v_items from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id;
    perform private.lock_items(v_items);
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_tz := coalesce(v_tz, 'Africa/Khartoum');
    v_today := (v_at at time zone v_tz)::date;
    -- O32: the document date (a draft without one = today). Everything below is dated with it: the moves (a past date: the END of that day in the company's
    -- time zone, so they sort by business date) and the entry. Cost, balances and FEFO are the CURRENT ones (the moving average is never recomputed backwards).
    v_date := coalesce(v_doc.doc_date, v_today);
    if v_date > v_today then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_date', 'code', 'future')))::text;
    end if;
    -- O33: a back-dated document is refused, per line, on or before the day of the latest posted count that covered the item in the warehouse
    -- (before_count) and before its opening-stock date (before_opening); a date with no fiscal period is doc_date/no_fiscal_period
    v_derr := private.stock_doc_date_errors(p_company_id, v_doc.warehouse_id, v_date,
                (select coalesce(jsonb_agg(jsonb_build_object('line', l.line_no, 'item_id', l.item_id) order by l.line_no), '[]'::jsonb)
                   from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id));
    if jsonb_array_length(v_derr) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_derr)::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    -- a back-dated move is stamped at the END of its day (minus a microsecond): it sorts after that day's real moves, ties fall back to the posting time
    v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;

    if v_doc.direction = 'receipt' then
      for r in select l.id, l.line_no, l.item_id, l.batch_no, l.expiry_date, k.unit_cost_base
                 from public.stock_voucher_lines l
                 left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
                where l.company_id = p_company_id and l.voucher_id = v_doc.id order by l.line_no loop
        -- O27: no explicit cost and no known cost (no item_costs row, or average 0 and no last cost) => the line cannot post, for anybody
        -- (an EARLIER line of the same item with an explicit cost makes the item known for the lines after it: lines post in line order)
        if r.unit_cost_base is null
           and not exists (select 1 from public.item_costs ic
                            where ic.company_id = p_company_id and ic.item_id = r.item_id and (ic.avg_cost_base > 0 or ic.last_cost_base is not null))
           and not exists (select 1 from public.stock_voucher_lines l2 join public.stock_voucher_line_costs k2 on k2.company_id = l2.company_id and k2.line_id = l2.id
                            where l2.company_id = p_company_id and l2.voucher_id = v_doc.id and l2.item_id = r.item_id and l2.line_no < r.line_no
                              and k2.unit_cost_base is not null) then
          v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'unit_cost', 'code', 'cost_required', 'item_id', r.item_id);
        end if;
        if r.batch_no is not null then
          select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
          if found and v_bt.expiry_date is distinct from r.expiry_date then
            v_errors := v_errors || jsonb_build_object('line', r.line_no, 'field', 'expiry_date', 'code', 'conflict');
          end if;
        end if;
      end loop;
      if jsonb_array_length(v_errors) > 0 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
      end if;
    end if;

    -- -------------------------------------------------------------- the moves; every amount is exactly what the engine returned
    for r in select l.*, k.unit_cost_base from public.stock_voucher_lines l
               left join public.stock_voucher_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.voucher_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_line_total := 0;
      if v_doc.direction = 'issue' then
        if r.batch_id is null then
          -- no batch named: an untracked item is one move without a batch; a tracked one is split FEFO (the earliest expiry first)
/*T12>*/          perform private.assert_available(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty);/*<T12*/
          for a in select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_doc.warehouse_id, r.item_id, r.base_qty, v_date) f loop
            v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, a.batch_id, - a.base_qty, null,
                      'manual_issue', 'stock_voucher', v_doc.id, r.id, v_mat);
            for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
              v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
            end loop;
            v_line_total := v_line_total - (v_mv ->> 'cost_amount')::numeric;
          end loop;
        else
          v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                    'manual_issue', 'stock_voucher', v_doc.id, r.id, v_mat);
          for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
            v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
          end loop;
          v_line_total := v_line_total - (v_mv ->> 'cost_amount')::numeric;
        end if;
      else
        v_bid := null;
        if r.batch_no is not null then
          -- an unknown batch number is created now (the item row is locked); a concurrent creator of the same number wins the insert, we read it
          insert into public.batches (company_id, item_id, batch_no, expiry_date, created_by, updated_by)
          values (p_company_id, r.item_id, r.batch_no, r.expiry_date, v_uid, v_uid)
          on conflict (company_id, item_id, batch_no) do nothing;
          select * into v_bt from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
          v_bid := v_bt.id;
          if v_bt.expiry_date is distinct from r.expiry_date then
            raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
              detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', r.line_no, 'field', 'expiry_date', 'code', 'conflict')))::text;
          end if;
        end if;
        v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, v_bid, r.base_qty, r.unit_cost_base,
                  'manual_receipt', 'stock_voucher', v_doc.id, r.id, v_mat);
        for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
        v_line_total := (v_mv ->> 'cost_amount')::numeric;
      end if;
      insert into public.stock_voucher_line_costs (company_id, voucher_id, line_id, cost_amount)
      values (p_company_id, v_doc.id, r.id, v_line_total)
      on conflict (company_id, line_id) do update set cost_amount = excluded.cost_amount;
      v_total := v_total + v_line_total;
    end loop;

    -- ONE entry: exactly the engine's cost_amounts, aggregated (two lines whatever the number of document lines)
    if v_total > 0 then
      v_desc := case v_doc.direction when 'issue' then 'إذن صرف مخزون ' else 'إذن إضافة مخزون ' end || v_doc.number;
      if v_doc.direction = 'issue' then
        v_jl := jsonb_build_array(
          jsonb_build_object('account_id', v_reason.account_id, 'branch_id', v_doc.branch_id, 'debit', v_total, 'memo', v_reason.name_ar),
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_total, 'memo', v_reason.name_ar));
      else
        v_jl := jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'debit', v_total, 'memo', v_reason.name_ar),
          jsonb_build_object('account_id', v_reason.account_id, 'branch_id', v_doc.branch_id, 'credit', v_total, 'memo', v_reason.name_ar));
      end if;
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_voucher', v_doc.id, v_desc, v_jl);
    end if;

    update public.stock_vouchers v
       set status = 'posted', doc_date = v_date, posted_at = v_at, posted_by = v_uid, post_request_id = p_request_id, updated_at = now()
     where v.company_id = p_company_id and v.id = v_doc.id and v.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_voucher_post', 'stock_vouchers', v_doc.id, v_doc.number,
      jsonb_build_object('direction', v_doc.direction, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'entry_id', v_entry,
                         'lines', (select count(*) from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id)));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_voucher' and e.source_id = v_doc.id;
    if v_cost then
      select coalesce(sum(k.cost_amount), 0) into v_total from public.stock_voucher_line_costs k where k.company_id = p_company_id and k.voucher_id = v_doc.id;
    end if;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'direction', v_doc.direction, 'warehouse_id', v_doc.warehouse_id,
    'branch_id', v_doc.branch_id, 'reason_id', v_doc.reason_id, 'doc_date', v_doc.doc_date, 'entry_id', v_entry, 'created', false,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', l.qty,
                                                           'base_qty', l.base_qty, 'batch_id', l.batch_id, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date)
                                        order by l.line_no), '[]'::jsonb)
                from public.stock_voucher_lines l where l.company_id = p_company_id and l.voucher_id = v_doc.id),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'batch_id', m.batch_id, 'base_qty', abs(m.qty)) order by l.line_no, m.created_at, m.id), '[]'::jsonb)
                  from public.stock_moves m join public.stock_voucher_lines l on l.company_id = m.company_id and l.id = m.source_line_id
                 where m.company_id = p_company_id and m.source_type = 'stock_voucher' and m.source_id = v_doc.id and m.batch_id is not null),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_cost then jsonb_build_object('total_cost', v_total) else '{}'::jsonb end
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mzsv_post$;

-- ================================================================ public.stock_count_post (latest earlier body: 20261218000009_inv_counts.sql)
create or replace function public.stock_count_post(p_company_id uuid, p_count_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_pre public.stock_counts%rowtype;
  v_doc public.stock_counts%rowtype;
  v_status text;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  r record;
  v_after numeric;
  v_diff numeric;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_out jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_amt numeric;
  v_gain numeric := 0;
  v_loss numeric := 0;
  v_total int := 0;
  v_counted int := 0;
  v_unchanged int := 0;
  v_adjusted int := 0;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.count.post');
  select * into v_pre from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count.post', v_pre.branch_id);

  -- the one atomic transition (the update takes the document lock first)
  update public.stock_counts k
     set status = 'posted', posted_at = now(), posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where k.company_id = p_company_id and k.id = p_count_id and k.status = 'submitted'
  returning * into v_doc;
  if not found then
    select k.status into v_status from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  if v_doc.branch_id <> v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.count.post', v_doc.branch_id);
  end if;

  -- the items of the counted lines, locked ascending before the first read of a move or a balance
  select array_agg(distinct l.item_id) into v_items from public.stock_count_lines l
   where l.company_id = p_company_id and l.count_id = v_doc.id and l.counted_qty is not null;
  perform private.lock_items(v_items);
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_date := (v_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
  perform private.assert_period_open(p_company_id, v_date);

  for r in select l.* from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = v_doc.id
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    v_total := v_total + 1;
    if r.counted_qty is null then
      continue;                                  -- not counted: no difference, no move (decision E)
    end if;
    v_counted := v_counted + 1;
    -- under the item lock: what moved after the start, in this warehouse, for this item and batch
    select coalesce(sum(m.qty), 0) into v_after from public.stock_moves m
     where m.company_id = p_company_id and m.item_id = r.item_id and m.warehouse_id = v_doc.warehouse_id
       and m.batch_id is not distinct from r.batch_id and m.created_at > v_doc.started_at;
    v_diff := r.counted_qty - (r.book_qty_at_start + v_after);
    update public.stock_count_lines l set moves_after_qty = v_after, diff_qty = v_diff where l.id = r.id;
    if v_diff = 0 then
      v_unchanged := v_unchanged + 1;
      continue;
    end if;
    v_adjusted := v_adjusted + 1;
    v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, v_diff, null,
              'count_adjust', 'stock_count', v_doc.id, r.id, v_at);
    for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
      v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
    end loop;
    v_amt := (v_mv ->> 'cost_amount')::numeric;
    if v_amt > 0 then
      v_gain := v_gain + v_amt;
    elsif v_amt < 0 then
      v_loss := v_loss - v_amt;
    end if;
  end loop;
/*T12>*/  select v_warn || coalesce(jsonb_agg(jsonb_build_object('code', 'BELOW_RESERVED', 'line', x.line_no,
           'detail', jsonb_build_object('item_id', x.item_id, 'warehouse_id', v_doc.warehouse_id, 'physical', trim_scale(x.physical), 'reserved', trim_scale(x.reserved))) order by x.line_no), '[]'::jsonb)
    into v_warn
    from (select sr.item_id, sr.qty as reserved, sr.qty + private.stock_available(p_company_id, v_doc.warehouse_id, sr.item_id) as physical,
                 (select min(l.line_no) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = v_doc.id and l.item_id = sr.item_id) as line_no
            from public.stock_reserved sr
           where sr.company_id = p_company_id and sr.warehouse_id = v_doc.warehouse_id and sr.item_id = any (v_items) and sr.qty > 0) x
   where x.physical < x.reserved;/*<T12*/
  -- the adjusted lines of the result (quantities only), in line order
  select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id, 'book_qty', l.book_qty_at_start,
                                               'moves_after_qty', l.moves_after_qty, 'counted_qty', l.counted_qty, 'diff_qty', l.diff_qty) order by l.line_no), '[]'::jsonb)
    into v_out from public.stock_count_lines l
   where l.company_id = p_company_id and l.count_id = v_doc.id and l.diff_qty is not null and l.diff_qty <> 0;
  -- the count no longer holds its items
  delete from public.stock_count_open_items o where o.company_id = p_company_id and o.count_id = v_doc.id;

  -- ONE entry, aggregated (ruling R35): a pair for the total of the gains and a pair for the total of the losses (the exact sums of the
  -- engine's cost_amounts); the per-item detail is in the stock moves and the count lines. At most four lines, whatever the number of differences.
  if v_gain > 0 then
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'debit', v_gain, 'memo', 'إجمالي زيادات الجرد'),
      jsonb_build_object('account_key', 'inventory_adjust', 'branch_id', v_doc.branch_id, 'credit', v_gain, 'memo', 'إجمالي زيادات الجرد'));
  end if;
  if v_loss > 0 then
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('account_key', 'inventory_adjust', 'branch_id', v_doc.branch_id, 'debit', v_loss, 'memo', 'إجمالي نقص الجرد'),
      jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_loss, 'memo', 'إجمالي نقص الجرد'));
  end if;
  if jsonb_array_length(v_lines) > 0 then
    v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_count', v_doc.id, 'تسوية جرد ' || v_doc.number, v_lines);
  end if;

  perform private.audit_event(p_company_id, 'stock_count_post', 'stock_counts', v_doc.id, v_doc.number,
    jsonb_build_object('lines', v_total, 'counted', v_counted, 'not_counted', v_total - v_counted, 'unchanged', v_unchanged, 'adjusted', v_adjusted,
                       'entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'posted', 'entry_id', v_entry,
    'lines_total', v_total, 'counted', v_counted, 'not_counted', v_total - v_counted, 'unchanged', v_unchanged, 'adjusted', v_adjusted,
    'lines', v_out, 'warnings', v_warn);
end $$;
