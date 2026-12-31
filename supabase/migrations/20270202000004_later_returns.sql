-- T013 file 4 of PR 3: goods returned, and prices credited, of a purchase received later; the two reports that count an accepted claim; the account 1156 once more.
-- An IMMEDIATE purchase, and a return without an invoice, post exactly what they posted (scripts/db-purchase-compare.sql, with 180 chains of credits and returns).
-- Decisions:
--  A. purchase_return_post: FIVE texts are replaced and no other: the refusal of every later invoice goes, and four conditions now begin with «not received later» (`is distinct
--     from`: a return without an invoice has none). All else of `later` is added beside the old code, which goes on for the others word for word; where the shared code went on to
--     misread a later return, what it reckoned is reckoned again.
--  B. Received later: returnable = came in by standing notes less returned, by batch; the batch is the note's, a line may stand once for each batch. The money is
--     private.purchase_currency_share; the room is the invoice less its returns, its price credits and the claims that stand. Dated not before the last note that stands.
--  C. What the units sent back carried of the line's goods and extra costs leaves its figures, which stand for held units alone; the line's version does not rise.
--  D. A price credit is shared by the net of the units held or awaited: off 1144, off stock (private.purchase_value_spread, sign -1), the rest off the cost of sales. The stored
--     cost_allocation keeps its shape and says `transit`.
--  E. New refusals speak the one word an older page knows, lines / stale, and say in `reason` what they are: exceeds_received, before_receipt, before_cost_change, batch_not_received.
--  F. report_tax: the credit note of an accepted claim lowers the base of its lines' taxes on its day, and its cancel raises it on the cancel's; no status filter, so the earlier
--     month does not move. A refusal changes neither tax nor base. report_purchases_summary: standing credits only, goods without freight, no quantity.
-- Redefined, same signatures, security, settings and grants; what is added stands between the marks T13-3 (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ public.purchase_return_post (latest earlier body: 20270131000004_later_purchase.sql)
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
/*T13-1>*/  v_whs uuid[];                -- the warehouses the lines of this return went into/*<T13-1*/
/*T13-3>*/  -- of a purchase received later alone
  v_seenb text[] := '{}';      -- line and batch of the entries
  v_note record;               -- its last receipt note that stands
  v_in numeric;
  v_back numeric;
  v_sp jsonb;
  v_transit numeric := 0;      -- what a price credit takes off the goods on the way/*<T13-3*/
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
/*T13-2>*//*T13-3 was "      -- a purchase received later: its returns and credit notes come with the next part of T013
      if v_inv.receipt_mode = 'later' then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'later_invoice')))::text;
      end if;"*//*<T13-3*//*<T13-2*/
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
/*T13-1 was "      v_wh_id := coalesce((p_return ->> 'warehouse_id')::uuid, v_inv.warehouse_id);
"*/      v_wh_id := (p_return ->> 'warehouse_id')::uuid;
      if v_wh_id is null then
        -- not sent (so there is an invoice): where the goods of these lines went in
        select array_agg(distinct coalesce(l.warehouse_id, v_inv.warehouse_id)) into v_whs from public.purchase_invoice_lines l
         where l.company_id = p_company_id and l.invoice_id = v_inv.id and l.id in (select (e ->> 'original_line_id')::uuid from jsonb_array_elements(v_lines) e);
        if cardinality(v_whs) > 1 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', v_errors || jsonb_build_object('field', 'lines', 'code', 'stale'))::text;
        end if;
        v_wh_id := coalesce(v_whs[1], v_inv.warehouse_id);
      end if;
/*<T13-1*/      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_wh_id for key share;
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
/*T13-3>*/    -- received later: a return or a price credit moves the cost of goods that must be there already
    if v_inv.receipt_mode = 'later' and v_date <= v_today then
      select n.note_date, n.number into v_note from public.receipt_notes n
       where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.kind = 'later' and n.status = 'posted' order by n.note_date desc, n.number desc limit 1;
      if v_date < v_note.note_date then
        v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'before_receipt', 'note_date', v_note.note_date, 'number', v_note.number);
      end if;
/*DATE FLOOR>*/      -- (the accountant is asked; without the rule this block goes, and nothing else) goods whose receipt or claim was cancelled were not on the way until the day of the cancel: a
      -- credit dated before it would come off 1144 on days when they were not there. The invoice's own floor, whatever the line; the same days as a receipt's and a claim's
      declare v_floor record; begin
        select e.event_date, e.what into v_floor from private.purchase_last_value_event(p_company_id, (select array_agg(l.id) from public.purchase_invoice_lines l where l.company_id = p_company_id and l.invoice_id = v_inv.id)) e
         order by e.event_date desc, e.what limit 1;
        if v_date < v_floor.event_date and v_floor.event_date >= coalesce(v_note.note_date, v_floor.event_date) then      -- the later of the two days is the one said
          v_errors := (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(v_errors) e where e ->> 'reason' is distinct from 'before_receipt')
                      || jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'before_cost_change', 'date', v_floor.event_date, 'what', v_floor.what);
        end if;
      end;
/*<DATE FLOOR*/
    end if;/*<T13-3*/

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
          /*T13-3 was "if v_ol.id = any (v_seen) then"*/if v_inv.receipt_mode is distinct from 'later' and v_ol.id = any (v_seen) then/*<T13-3*/
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
            continue;
          end if;
          v_seen := v_seen || v_ol.id;
          /*T13-3 was "if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' and (v_line ->> 'batch_id')::uuid is distinct from v_ol.batch_id then"*/if v_inv.receipt_mode is distinct from 'later' and coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') <> 'null' and (v_line ->> 'batch_id')::uuid is distinct from v_ol.batch_id then/*<T13-3*/
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_original');
          end if;
/*T13-3>*/          -- received later: the batch is the one that came in, a line once for each of its batches
          if v_inv.receipt_mode = 'later' then
            v_batch := (v_line ->> 'batch_id')::uuid;
            if v_ol.track_batches and v_batch is null then
              raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED', detail = jsonb_build_object('line', v_i, 'item_id', v_ol.item_id, 'field', 'batch_id')::text;
            elsif not v_ol.track_batches and v_batch is not null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
              continue;
            elsif v_batch is not null and not exists (select 1 from public.receipt_note_lines nl join public.receipt_notes n on n.company_id = nl.company_id and n.id = nl.note_id
                                                       where nl.company_id = p_company_id and nl.invoice_line_id = v_ol.id and nl.batch_id = v_batch and n.status = 'posted') then
              v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'batch_not_received', 'line', v_i, 'batch_id', v_batch);
              continue;
            end if;
            if v_ol.id::text || ':' || coalesce(v_batch::text, '') = any (v_seenb) then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'original_line_id', 'code', 'duplicate');
              continue;
            end if;
            v_seenb := v_seenb || (v_ol.id::text || ':' || coalesce(v_batch::text, ''));
          end if;/*<T13-3*/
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
          /*T13-3 was "if v_prior.q + v_base > v_ol.base_qty then"*/if v_inv.receipt_mode is distinct from 'later' and v_prior.q + v_base > v_ol.base_qty then/*<T13-3*/
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_invoiced',
                                                       'received', trim_scale(v_ol.qty), 'returned', trim_scale(round(v_prior.q / v_ol.factor, 6)),
                                                       'returnable', trim_scale(greatest(round((v_ol.base_qty - v_prior.q) / v_ol.factor, 6), 0)));
            continue;
          end if;
/*T13-3>*/          -- received later: only what came in by a note that stands, of that batch, and did not go back
          if v_inv.receipt_mode = 'later' then
            select coalesce(sum(nl.base_qty), 0) into v_in from public.receipt_note_lines nl join public.receipt_notes n on n.company_id = nl.company_id and n.id = nl.note_id
             where nl.company_id = p_company_id and nl.invoice_line_id = v_ol.id and nl.batch_id is not distinct from v_batch and n.status = 'posted';
            select coalesce(sum(rl.base_qty), 0) into v_back from public.purchase_return_lines rl
             where rl.company_id = p_company_id and rl.original_line_id = v_ol.id and rl.batch_id is not distinct from v_batch;
            if v_base > v_in - v_back then
              v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'exceeds_received', 'line', v_i, 'received', trim_scale(round(v_in / v_ol.factor, 6)),
                                                         'returned', trim_scale(round(v_back / v_ol.factor, 6)), 'returnable', trim_scale(greatest(round((v_in - v_back) / v_ol.factor, 6), 0)));
              continue;
            end if;
          end if;/*<T13-3*/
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
            'net', v_net, 'tax_amount', v_tamt, /*T13-3 was "'batch_id', v_ol.batch_id,"*/'batch_id', case when v_inv.receipt_mode = 'later' then (v_line ->> 'batch_id')::uuid else v_ol.batch_id end,/*<T13-3*/ 'track', v_ol.track_batches, 'note', v_line ->> 'note');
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
/*T13-3>*/      -- received later: its money anew, the claims that stand counted among what was taken before; one call for all the lines
      if v_inv.receipt_mode = 'later' and jsonb_array_length(v_errors) = 0 then
        select jsonb_agg(a.y || jsonb_build_object('gross', b.y -> 'gross', 'discount_amount', b.y -> 'discount', 'net', b.y -> 'net', 'tax_amount', b.y -> 'tax') order by a.n) into v_rows
          from jsonb_array_elements(v_rows) with ordinality a(y, n)
          join jsonb_array_elements(private.purchase_currency_share(p_company_id, v_inv.id, (select jsonb_agg(jsonb_build_object('line_id', x.y -> 'original_line_id', 'base_qty', x.y -> 'base_qty') order by x.n)
                                                                                               from jsonb_array_elements(v_rows) with ordinality x(y, n)))) with ordinality b(y, n) on b.n = a.n;
        select coalesce(sum((y ->> 'gross')::numeric), 0), coalesce(sum((y ->> 'discount_amount')::numeric), 0), coalesce(sum((y ->> 'tax_amount')::numeric), 0),
               coalesce(sum((y ->> 'net')::numeric + (y ->> 'tax_amount')::numeric), 0) into v_sub, v_dt, v_tt, v_total from jsonb_array_elements(v_rows) y;
      end if;/*<T13-3*/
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
/*T13-3>*/      -- received later: less the claims that stand; an accepted one is in them, its credit note is not counted again
      if v_inv.receipt_mode = 'later' then
        select v_inv.total - coalesce(sum(x.total) filter (where x.kind in ('goods', 'price_credit')), 0)
               - (select coalesce(sum(c.goods_amount + c.tax_amount), 0) from public.purchase_claims c where c.company_id = p_company_id and c.invoice_id = v_inv.id and c.status <> 'cancelled') into v_left
          from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id;
      end if;/*<T13-3*/
      if v_total > v_left then
        v_errors := v_errors || jsonb_build_object('field', 'total', 'code', 'exceeds_invoice', 'max', greatest(v_left, 0));
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    perform private.lock_items(v_items);
/*T13-3>*/    if v_inv.receipt_mode = 'later' then
      perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id order by x.line_id for update;
      perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
         and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by k.line_id for update;
    end if;/*<T13-3*/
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
/*T13-3>*/      -- received later: the line's figures stand for held units alone, so what these units carried leaves them; its version does not rise (the rest is worth what it was)
      if v_inv.receipt_mode = 'later' then
        for r in select x from jsonb_array_elements(v_rows) x order by (x ->> 'line_no')::int loop
          select q.received_qty - (select coalesce(sum(rl.base_qty), 0) from public.purchase_return_lines rl where rl.company_id = p_company_id and rl.original_line_id = q.line_id)
                 - (select coalesce(sum((y ->> 'base_qty')::numeric), 0) from jsonb_array_elements(v_rows) y where y ->> 'original_line_id' = r.x ->> 'original_line_id' and (y ->> 'line_no')::int < (r.x ->> 'line_no')::int) into v_in
            from public.purchase_line_receipts q where q.company_id = p_company_id and q.line_id = (r.x ->> 'original_line_id')::uuid;
          v_base := (r.x ->> 'base_qty')::numeric;
          update public.purchase_line_costs k
             set goods_total = k.goods_total - case when v_base = v_in then k.goods_total - k.goods_transit else private.round_money((k.goods_total - k.goods_transit) * v_base / v_in) end,
                 expense_total = k.expense_total - case when v_base = v_in then k.expense_total - k.expense_transit else private.round_money((k.expense_total - k.expense_transit) * v_base / v_in) end,
                 updated_at = now()
           where k.company_id = p_company_id and k.line_id = (r.x ->> 'original_line_id')::uuid;
        end loop;
      end if;
    elsif v_kind = 'price_credit' and v_inv.receipt_mode = 'later' then
      -- received later: by the net of the units still held or awaited; the awaited part off 1144, the rest as an immediate purchase's, item by item
      v_nbase := private.round_money(v_net * v_rate);
      select jsonb_agg(jsonb_build_object('line_id', z.line_id, 'item_id', z.item_id, 'amount', round(z.f + case when z.rn <= round((v_nbase - z.sf) * 100) then 0.01 else 0 end, 2)) order by z.line_no) into v_alloc
        from (select g.*, row_number() over (order by g.ex - g.f desc, g.line_no) as rn, sum(g.f) over () as sf
                from (select h.*, v_nbase * h.w / sum(h.w) over () as ex, floor(v_nbase * h.w / sum(h.w) over () * 100) / 100 as f
                        from (select x.line_id, x.item_id, l.line_no, l.net * (x.open_qty + x.received_qty - (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b
                                                                                                              where b.company_id = p_company_id and b.original_line_id = x.line_id)) / x.ordered_qty as w
                                from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
                               where x.company_id = p_company_id and x.invoice_id = v_inv.id) h where h.w > 0) g) z;
      v_alloc := coalesce(v_alloc, '[]'::jsonb);
      v_sp := private.purchase_value_spread(p_company_id, v_inv.id, 'purchase_return', v_id, (select coalesce(jsonb_agg(a - 'item_id'), '[]'::jsonb) from jsonb_array_elements(v_alloc) a), 'goods', -1, v_date);
      v_inv_amt := (v_sp ->> 'inventory')::numeric;
      v_transit := (v_sp ->> 'transit')::numeric;
      select coalesce(jsonb_agg(jsonb_build_object('item_id', q.item_id, 'share', q.share, 'transit', q.tr, 'inventory', q.iv, 'cogs', q.share - q.tr - q.iv) order by q.item_id), '[]'::jsonb) into v_alloc
        from (select z.item_id, z.share, z.tr, coalesce((select - h.inventory_amount from public.item_value_shifts h where h.company_id = p_company_id and h.source_type = 'purchase_return' and h.source_id = v_id
                                                                                                                      and h.item_id = z.item_id), 0) as iv
                from (select (a ->> 'item_id')::uuid as item_id, sum((a ->> 'amount')::numeric) as share, sum(coalesce((s ->> 'transit')::numeric, 0)) as tr
                        from jsonb_array_elements(v_alloc) a left join jsonb_array_elements(v_sp -> 'lines') s on s ->> 'line_id' = a ->> 'line_id' group by 1) z) q;
/*<T13-3*/    elsif v_has_inv then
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
/*T13-3>*/    if v_transit > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_inv.transit_account_id, 'credit', v_transit, 'currency', 'SDG', 'branch_id', v_branch, 'memo', v_desc);
    end if;/*<T13-3*/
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
/*T13-3>*/    v_cogs := v_cogs - v_transit;/*<T13-3*/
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

-- ================================================================ public.report_tax (latest earlier body: 20270121000001_acc_tax_kind.sql)
create or replace function public.report_tax(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
  v_sup jsonb;      -- M1
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tax');

  with tx as (
    select a.id as account_id, 'output'::text as kind from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_output'
    union
    select m.account_id, 'output' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_output'
    union
    select t.account_out, 'output' from public.taxes t
     where t.company_id = p_company_id and t.account_out is not null
    union
    select a.id, 'input' from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_input'
    union
    select m.account_id, 'input' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_input'
    union
    select t.account_in, 'input' from public.taxes t
     where t.company_id = p_company_id and t.account_in is not null),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from tx x), null, false, false)),
  r as (
    select x.kind, a.id, a.code, a.name_ar, a.name_en, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.kind = 'output' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as net
      from tx x
      join public.accounts a on a.company_id = p_company_id and a.id = x.account_id
      left join led l on l.a_id = x.account_id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en, 'kind', r.kind,
               'debit', r.dr, 'credit', r.cr, 'net', r.net) order by (r.kind = 'input'), r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'output', coalesce(sum(r.net) filter (where r.kind = 'output'), 0),
               'input', coalesce(sum(r.net) filter (where r.kind = 'input'), 0),
               'net_payable', coalesce(sum(r.net) filter (where r.kind = 'output'), 0)
                              - coalesce(sum(r.net) filter (where r.kind = 'input'), 0)))
    into v_res from r;
  -- CC (R20 rule 5, ruling R24): the tax of a stock purchase is a fixed share of its cost, and a filing from a silently incomplete
  -- tax report is worse than none: when private.report_ledger would leave out a line of a restricted entry (the rows' accounts are
  -- the accounts it scans), the report is refused for a caller without inventory.cost.view.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  -- M1 (decision C): the taxable value of the window per side and tax kind, in SDG. ev = one row per document and entry that counts in the
  -- window (sgn +1 the posting entry, -1 a cancellation or a return), dated by its entry like the ledger the rows come from.
  with ev as (
    select 'sales'::text as side, 'si'::text as src, i.id as doc, i.exchange_rate as rate, x.sgn
      from public.sales_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'sales', 'sr', r.id, r.exchange_rate, -1
      from public.sales_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pi', i.id, coalesce(i.exchange_rate, 1), x.sgn
      from public.purchase_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pr', r.id, r.exchange_rate, -1
      from public.purchase_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to/*T13-3>*/
    union all       -- the credit note of an accepted claim, cancelled: it counts back on the day of its reversal, and the month it was in does not move
    select 'purchases', 'pr', r.id, r.exchange_rate, 1
      from public.purchase_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.reversal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to/*<T13-3*/),
  -- the taxed lines of those documents: (doc, src, net, frozen rate, tax); a credit note is one line, its subtotal under its own tax (it
  -- freezes no rate: a credit note that carried tax counts as taxed above 0, else the tax's rate today, which is 0 for every non-standard kind)
  ln as (
    select 'si'::text as src, l.invoice_id as doc, l.net, l.tax_rate, l.tax_id from public.sales_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'si')
    union all
    select 'sr', l.return_id, l.net, l.tax_rate, l.tax_id from public.sales_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'sr')
    union all
    select 'pi', l.invoice_id, l.net, l.tax_rate, l.tax_id from public.purchase_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'pi')
    union all
    select 'pr', l.return_id, l.net, l.tax_rate, l.tax_id from public.purchase_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'pr')
    union all
    select 'pr', r.id, r.subtotal, case when r.tax_total > 0 then 1 else t.rate end, r.tax_id
      from public.purchase_returns r join public.taxes t on t.company_id = r.company_id and t.id = r.tax_id
     where r.company_id = p_company_id and r.kind = 'price_credit' and r.id in (select v.doc from ev v where v.src = 'pr')/*T13-3>*/
    union all       -- an accepted claim: each of its lines, by what of it this settlement took, under the tax and the frozen rate of its invoice line
    select 'pr', r.id, (y ->> 'net')::numeric, il.tax_rate, il.tax_id
      from public.purchase_returns r
      join public.purchase_claim_settlements s on s.company_id = r.company_id and s.id = r.claim_settlement_id
     cross join lateral jsonb_array_elements(s.line_shares) y
      join public.purchase_claim_lines cl on cl.company_id = r.company_id and cl.id = (y ->> 'claim_line_id')::uuid
      join public.purchase_invoice_lines il on il.company_id = cl.company_id and il.id = cl.invoice_line_id
     where r.company_id = p_company_id and r.kind = 'claim_credit' and il.tax_id is not null and r.id in (select v.doc from ev v where v.src = 'pr')/*<T13-3*/),
  -- per document and kind: round_money(sum(net) x rate); a line taxed above 0 is always standard
  fig as (
    select v.side, case when l.tax_rate > 0 then 'standard' else t.kind end as kind,
           v.sgn * private.round_money(sum(l.net) * v.rate) as amt
      from ev v
      join ln l on l.src = v.src and l.doc = v.doc
      join public.taxes t on t.company_id = p_company_id and t.id = l.tax_id
     group by v.side, v.src, v.doc, v.sgn, v.rate, case when l.tax_rate > 0 then 'standard' else t.kind end)
  select jsonb_build_object(
           'sales', jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'exempt'), 0)),
           'purchases', case when private.has_permission(p_company_id, 'inventory.cost.view') then jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'exempt'), 0)) end)
    into v_sup from fig f;
  return v_res || jsonb_build_object('supplies', v_sup);
end $$;

-- ================================================================ public.report_purchases_summary (latest earlier body: 20270123000009_party_report_filters.sql)
create or replace function public.report_purchases_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzpsum$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_group text := 'day';
  v_sup uuid;
/*T9-A>*/  v_skind text; v_country text; v_cat uuid;/*<T9-A*/
  v_a record;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  -- every figure of a purchase document is cost (q8): inventory.cost.view, read-only
  v_member := private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string' or (v_f ->> 'group_by') not in ('supplier', 'item', 'day') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'supplier_id') <> 'string' or (v_f ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup := (v_f ->> 'supplier_id')::uuid;
    end if;
  end if;
/*T9-A>*/  if coalesce(jsonb_typeof(v_f -> 'category_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'category_id') <> 'string' or (v_f ->> 'category_id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    else
      v_cat := (v_f ->> 'category_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_kind'), 'null') <> 'null' then
    if (v_f -> 'supplier_kind') not in ('"local"'::jsonb, '"imported"'::jsonb) then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_kind', 'code', 'invalid');
    else
      v_skind := v_f ->> 'supplier_kind';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'country'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'country') <> 'string' or (v_f ->> 'country') !~ '^[A-Z]{2}$' then
      v_errors := v_errors || jsonb_build_object('field', 'country', 'code', 'invalid');
    else
      v_country := v_f ->> 'country';
    end if;
  end if;/*<T9-A*/
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- the other keys (branch_ids, from, to, limit; an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'group_by' - 'supplier_id'/*T9-A>*/ - 'supplier_kind' - 'country' - 'category_id'/*<T9-A*/, 'purchases');

  with inv as (
    select i.id, i.branch_id, i.supplier_id, i.invoice_date as d, i.total_base as amt, i.exchange_rate as rate
      from public.purchase_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to and (v_sup is null or i.supplier_id = v_sup)/*T9-A>*/
       and ((v_skind is null and v_country is null and v_cat is null)
            or exists (select 1 from public.suppliers su where su.company_id = p_company_id and su.id = i.supplier_id
                          and (v_skind is null or su.supplier_kind = v_skind) and (v_country is null or su.country = v_country)
                          and (v_cat is null or su.category_id = v_cat)))/*<T9-A*/),
  ret as (
    select r.id, r.branch_id, r.supplier_id, r.return_date as d, r.total_base/*T13-3>*/ - private.round_money(r.freight_amount * r.exchange_rate)/*<T13-3*/ as amt, r.exchange_rate as rate
      from public.purchase_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)/*T13-3>*/ and r.status = 'posted'/*<T13-3*/
       and r.return_date between v_a.o_from and v_a.o_to and (v_sup is null or r.supplier_id = v_sup)/*T9-A>*/
       and ((v_skind is null and v_country is null and v_cat is null)
            or exists (select 1 from public.suppliers su where su.company_id = p_company_id and su.id = r.supplier_id
                          and (v_skind is null or su.supplier_kind = v_skind) and (v_country is null or su.country = v_country)
                          and (v_cat is null or su.category_id = v_cat)))/*<T9-A*/),
  -- one row per document (day / supplier) or per line (item: goods lines, line_total x the document's rate rounded per line, base quantity)
  src as (
    select case v_group when 'day' then x.d::text else x.supplier_id::text end as key, x.id as inv_id, x.amt as pur, 0::numeric as ret, null::numeric as qty
      from inv x where v_group <> 'item'
    union all
    select case v_group when 'day' then y.d::text else y.supplier_id::text end, null, 0, y.amt, null
      from ret y where v_group <> 'item'
    union all
    select l.item_id::text, x.id, private.round_money(l.line_total * x.rate), 0, l.base_qty
      from inv x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.invoice_id = x.id
     where v_group = 'item'
    union all
    select l.item_id::text, null, 0, private.round_money(l.line_total * y.rate), -l.base_qty
      from ret y join public.purchase_return_lines l on l.company_id = p_company_id and l.return_id = y.id
     where v_group = 'item'/*T13-3>*/
    union all       -- an accepted claim: its goods never arrived, so it takes money back and no quantity
    select cl.item_id::text, null, 0, private.round_money(((z ->> 'net')::numeric + (z ->> 'tax')::numeric) * y.rate), 0
      from ret y join public.purchase_claim_settlements cs on cs.company_id = p_company_id and cs.purchase_return_id = y.id
     cross join lateral jsonb_array_elements(cs.line_shares) z
      join public.purchase_claim_lines cl on cl.company_id = p_company_id and cl.id = (z ->> 'claim_line_id')::uuid
     where v_group = 'item'/*<T13-3*/),
  g as (
    select s.key, count(distinct s.inv_id) as invoices, sum(s.pur) as pur, sum(s.ret) as ret, sum(s.qty) as qty
      from src s group by s.key),
  lab as (
    select g.*,
           case v_group when 'day' then g.key
                        when 'supplier' then (select su.name from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        else (select it.name_ar from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as label,
           case v_group when 'supplier' then (select su.code from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        when 'item' then (select it.code from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as code
      from g),
  fin as (
    select lab.*, row_number() over (order by case when v_group = 'day' then lab.key end,
                                              lab.pur - lab.ret desc, lab.label collate "C", lab.key) as rn
      from lab)
  select (select coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'invoices', f.invoices, 'purchases', f.pur,
                                                       'returns', f.ret, 'net', f.pur - f.ret)
                                    || case when v_group = 'supplier' then jsonb_build_object('code', f.code)
                                            when v_group = 'item' then jsonb_build_object('code', f.code, 'qty', f.qty) else '{}'::jsonb end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from fin),
         -- the totals are the DOCUMENTS' (total_base) whatever the grouping: item rows count goods lines only (a price credit note has no line)
         jsonb_build_object('invoices', (select count(*) from inv), 'purchases', (select coalesce(sum(amt), 0) from inv),
                            'returns', (select coalesce(sum(amt), 0) from ret),
                            'net', (select coalesce(sum(amt), 0) from inv) - (select coalesce(sum(amt), 0) from ret))
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'group_by', v_group, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzpsum$;

-- ================================================================ companies made while the release was being applied
-- ==== BEGIN BACKFILL T13-1156 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'supplier_claims'
            where g.code = '115' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'supplier_claims' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1156', '1157', '1158', '1159']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1156 to 1159 for the claims on suppliers', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'supplier_claims'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'supplier_claims', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1156 ====
