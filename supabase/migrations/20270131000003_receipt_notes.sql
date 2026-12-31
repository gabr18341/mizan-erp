-- T013 file 3 of PR 2: the receipt note of a purchase that is received later: posted, reversed, and what is left to receive.
-- Decisions:
--  A. receipt_note_post brings part of the goods into ONE warehouse and their share of 1144 into 1141; only then does the average change. Right: inventory.receipt.post at
--     the invoice's branch. The invoice row is locked first (two notes queue on it, and the second is judged on what is left), then the warehouse, the items in the order of
--     their ids, the orders, the lines, the period; then the engine; the journal's sequence row, and the note's own number last.
--  B. The share of d of the open o: round(transit x d / o) for goods and for extra costs apart; the last units take all that is left, so 1144 ends at 0 for the line.
--  C. An entry may be in any unit of the item, and one invoice line may be entered several times with another unit or batch; the same line, unit and batch twice is refused.
--     The batch is written here, not on the invoice. An expired batch comes in with a warning.
--  D. The note is not dated in the future, before the invoice, before the last day something gave value back to its lines (before_cost_change), before a posted count or an
--     opening of the warehouse, nor in a closed period. Each is said once for the note.
--  E. receipt_note_reverse is dated today. Refused when goods of it went back to the supplier (has_returns), or when they are no longer all there (consumed: the batch, the
--     company's pool, the warehouse's available), whatever the company says of negative stock. What the goods carry NOW goes back to 1144: the entry is reversed, and what
--     differs from it is an entry of its own (receipt_note_adjust). A shortfall of the item's value is the engine's cost difference, as in the cancel of a purchase.
--  F. A request id is one document: the same person with the same content gets the stored answer (replayed); another person DUPLICATE; other content request_id / conflict.
--  G. No price, amount or cost is in an answer, an error or an audit event; price_suggestions is there only for who may see cost.
set local lock_timeout = '5s';

-- ================================================================ private.receipt_note_json
create or replace function private.receipt_note_json(p_company uuid, p_note uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', n.id, 'number', n.number, 'kind', n.kind, 'status', n.status, 'invoice_id', n.invoice_id, 'warehouse_id', n.warehouse_id, 'note_date', n.note_date,
           'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company and x.invoice_id = n.invoice_id),
           'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'invoice_line_id', l.invoice_line_id, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', trim_scale(l.qty),
                              'base_qty', trim_scale(l.base_qty), 'batch_id', l.batch_id, 'remaining', trim_scale(round(l.remaining_base / l.factor, 6))) order by l.line_no), '[]'::jsonb)
                       from public.receipt_note_lines l where l.company_id = p_company and l.note_id = n.id))
    from public.receipt_notes n where n.company_id = p_company and n.id = p_note;
$$;
revoke execute on function private.receipt_note_json(uuid, uuid) from public, anon, authenticated;

-- ================================================================ public.receipt_note_post
create or replace function public.receipt_note_post(p_company_id uuid, p_note jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_n0 int;
  v_req uuid;
  v_hash text;
  v_prev public.receipt_notes%rowtype;
  v_pre public.purchase_invoices%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_wh uuid;
  v_by text;
  v_notes text;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_dok boolean;
  v_ev record;
  v_mat timestamptz;
  v_line jsonb;
  v_i int := 0;
  v_seen text[] := '{}';        -- line, unit and batch of the entries
  v_over uuid[] := '{}';        -- the invoice lines already said to be exceeded
  v_new jsonb := '{}'::jsonb;   -- the batches of this note: item and number -> expiry date
  v_l record;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_sum numeric;
  v_bno text;
  v_exp date;
  v_was date;
  v_known boolean;
  v_fx jsonb;
  v_rows jsonb := '[]'::jsonb;
  r record;
  v_o numeric;
  v_c public.purchase_line_costs%rowtype;
  v_g numeric;
  v_e numeric;
  v_batch uuid;
  v_mv jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_id uuid := gen_random_uuid();
  v_lid uuid;
  v_n int := 0;
  v_out jsonb := '[]'::jsonb;
  v_total numeric := 0;
  v_number text;
  v_entry uuid;
  v_usd numeric;
begin
  perform private.authorize(p_company_id, 'inventory.receipt.post');
  -- ---------------------------------------------------------------- shape
  if p_note is null or jsonb_typeof(p_note) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'note', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_note) k loop
    if v_k not in ('request_id', 'invoice_id', 'warehouse_id', 'note_date', 'delivered_by', 'notes', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  foreach v_k in array array['request_id', 'invoice_id', 'warehouse_id'] loop
    if coalesce(jsonb_typeof(p_note -> v_k), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'required');
    elsif jsonb_typeof(p_note -> v_k) <> 'string' or (p_note ->> v_k) !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  foreach v_k in array array['delivered_by', 'notes'] loop
    if coalesce(jsonb_typeof(p_note -> v_k), 'null') not in ('null', 'string') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif char_length(btrim(p_note ->> v_k)) > (case v_k when 'notes' then 400 else 120 end) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'too_long', 'max', case v_k when 'notes' then 400 else 120 end);
    end if;
  end loop;
  if jsonb_typeof(p_note -> 'lines') is distinct from 'array' or jsonb_array_length(p_note -> 'lines') = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'required');
  elsif jsonb_array_length(p_note -> 'lines') > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_req := (p_note ->> 'request_id')::uuid;
  v_wh := (p_note ->> 'warehouse_id')::uuid;
  v_by := nullif(btrim(p_note ->> 'delivered_by'), '');
  v_notes := nullif(btrim(p_note ->> 'notes'), '');

  -- ---------------------------------------------------------------- the invoice's branch, then the replay of an earlier call of the same request
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = (p_note ->> 'invoice_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.receipt.post', v_pre.branch_id);
  v_hash := md5((p_note - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('receipt_note_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.receipt_notes n where n.company_id = p_company_id and n.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'inventory.receipt.post', v_prev.branch_id);
    if v_prev.created_by is distinct from auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    return private.receipt_note_json(p_company_id, v_prev.id) || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;

  -- ---------------------------------------------------------------- the invoice row (the first lock), its state, the date
  select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.id for update;
  if v_inv.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.receipt.post', v_inv.branch_id);
  end if;
  if v_inv.status <> 'posted' or v_inv.receipt_mode <> 'later' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(
      case when v_inv.status <> 'posted' then jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)
           else jsonb_build_object('field', 'invoice_id', 'code', 'not_later') end))::text;
  end if;
  if not exists (select 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id and x.warehouse_id = v_wh) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'not_in_invoice')))::text;
  end if;
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
  v_today := (v_at at time zone v_tz)::date;
  v_date := v_today;
  if coalesce(jsonb_typeof(p_note -> 'note_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_note -> 'note_date') <> 'string' or (p_note ->> 'note_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_date := (p_note ->> 'note_date')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'note_date', 'code', 'invalid');
    end;
    if v_date > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'note_date', 'code', 'future');
    elsif v_date < v_inv.invoice_date then
      v_errors := v_errors || jsonb_build_object('field', 'note_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
    end if;
  end if;

  -- ---------------------------------------------------------------- the lines
  for v_line in select e from jsonb_array_elements(p_note -> 'lines') e loop
    v_i := v_i + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_bno := null; v_exp := null; v_factor := null;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_line) k loop
      if v_k not in ('invoice_line_id', 'unit_id', 'qty', 'batch_no', 'expiry_date') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if jsonb_typeof(v_line -> 'invoice_line_id') is distinct from 'string' or (v_line ->> 'invoice_line_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'invalid');
      continue;
    end if;
    select x.*, l.unit_id, l.factor, it.track_batches into v_l
      from public.purchase_line_receipts x
      join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
      join public.items it on it.company_id = x.company_id and it.id = x.item_id
     where x.company_id = p_company_id and x.invoice_id = v_inv.id and x.line_id = (v_line ->> 'invoice_line_id')::uuid;
    if not found then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'not_found');
      continue;
    elsif v_l.warehouse_id <> v_wh then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'other_warehouse', 'warehouse_id', v_l.warehouse_id);
      continue;
    end if;
    -- the unit: the invoice line's, with the factor it was bought at, or another unit of the item
    if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
      v_unit := v_l.unit_id;
    elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
      continue;
    else
      v_unit := (v_line ->> 'unit_id')::uuid;
    end if;
    if v_unit = v_l.unit_id then
      v_factor := v_l.factor;
    else
      select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_l.item_id and iu.unit_id = v_unit;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
        continue;
      end if;
    end if;
    -- the batch
    if coalesce(jsonb_typeof(v_line -> 'batch_no'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'batch_no') = 'string' and char_length(btrim(v_line ->> 'batch_no')) between 1 and 60 then
        v_bno := btrim(v_line ->> 'batch_no');
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_no', 'code', 'invalid');
        continue;
      end if;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'expiry_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'expiry_date') <> 'string' or (v_line ->> 'expiry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_exp := (v_line ->> 'expiry_date')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'invalid');
        continue;
      end;
    end if;
    if v_l.track_batches and (v_bno is null or v_exp is null) then
      raise exception using errcode = 'P0001', message = 'BATCH_REQUIRED',
        detail = jsonb_build_object('line', v_i, 'item_id', v_l.item_id, 'field', case when v_bno is null then 'batch_no' else 'expiry_date' end)::text;
    elsif not v_l.track_batches and (v_bno is not null or v_exp is not null) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', case when v_bno is not null then 'batch_no' else 'expiry_date' end, 'code', 'not_tracked');
    elsif v_l.track_batches then
      -- a batch the item has keeps its expiry date; so does a new one that this note names twice
      v_k := v_l.item_id::text || ':' || v_bno;
      select b.expiry_date into v_was from public.batches b where b.company_id = p_company_id and b.item_id = v_l.item_id and b.batch_no = v_bno;
      v_known := found;
      if not v_known and v_new ? v_k then
        v_was := (v_new ->> v_k)::date;
        v_known := true;
      end if;
      if v_known and v_was is distinct from v_exp then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'expiry_date', 'code', 'batch_expiry_mismatch', 'existing', v_was);
      end if;
      v_new := v_new || jsonb_build_object(v_k, coalesce(v_was, v_exp));
    end if;
    v_k := v_l.line_id::text || ':' || v_unit::text || ':' || coalesce(v_bno, '');
    if v_k = any (v_seen) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'duplicate');
      continue;
    end if;
    v_seen := v_seen || v_k;
    -- the quantity
    v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
    if v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      continue;
    end if;
    v_qty := v_txt::numeric;
    v_base := v_qty * v_factor;
    if v_base <> round(v_base, 6) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      continue;
    end if;
    v_fx := private.qty_fraction_check(p_company_id, v_l.item_id, v_unit, v_qty, v_factor);
    if v_fx is not null then
      v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
    end if;
    -- never above what is open of the invoice line, all its entries together
    select v_base + coalesce(sum((x ->> 'base_qty')::numeric), 0) into v_sum from jsonb_array_elements(v_rows) x where (x ->> 'line_id')::uuid = v_l.line_id;
    if v_sum > v_l.open_qty and v_l.line_id <> all (v_over) then
      v_over := v_over || v_l.line_id;
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_remaining', 'ordered', trim_scale(round(v_l.ordered_qty / v_l.factor, 6)),
        'received', trim_scale(round(v_l.received_qty / v_l.factor, 6)), 'short', trim_scale(round(v_l.short_qty / v_l.factor, 6)),
        'remaining', trim_scale(round(v_l.open_qty / v_l.factor, 6)));
    end if;
    v_rows := v_rows || jsonb_build_object('n', v_i, 'line_id', v_l.line_id, 'item_id', v_l.item_id, 'unit_id', v_unit, 'factor', v_factor, 'qty', v_qty, 'base_qty', v_base,
                                           'batch_no', v_bno, 'expiry_date', v_exp);
  end loop;

  -- ---------------------------------------------------------------- the warehouse, the items (ascending), the orders; the dates and the period
  perform 1 from public.warehouses w where w.company_id = p_company_id and w.id = v_wh for key share;
  perform private.lock_items((select array_agg(distinct (x ->> 'item_id')::uuid) from jsonb_array_elements(v_rows) x));
  perform 1 from public.purchase_orders o
   where o.company_id = p_company_id
     and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                   where l.company_id = p_company_id and l.invoice_id = v_inv.id)
   order by o.id for update;
  v_dok := not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'note_date');       -- a date already refused is not looked up
  if v_dok and v_date < v_today then
    select e.event_date, e.what into v_ev from private.purchase_last_value_event(p_company_id, (select array_agg(distinct (x ->> 'line_id')::uuid) from jsonb_array_elements(v_rows) x)) e
     order by e.event_date desc, e.what limit 1;
    if v_date < v_ev.event_date then
      v_errors := v_errors || jsonb_build_object('field', 'note_date', 'code', 'before_cost_change', 'date', v_ev.event_date, 'what', v_ev.what);
    end if;
    select v_errors || coalesce(jsonb_agg(q.e order by q.e ->> 'code'), '[]'::jsonb) into v_errors
      from (select distinct on (e ->> 'code') (e - 'field' - 'line') || jsonb_build_object('field', 'note_date') as e
              from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh, v_date,
                     (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'n')::int, 'item_id', x -> 'item_id')), '[]'::jsonb) from jsonb_array_elements(v_rows) x))) e
             order by e ->> 'code', coalesce(e ->> 'count_date', e ->> 'opening_date') desc) q;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id order by x.line_id for update;
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;

  -- ---------------------------------------------------------------- the goods, each entry with its share of 1144
  for r in select (x ->> 'n')::int as n, (x ->> 'line_id')::uuid as line_id, (x ->> 'item_id')::uuid as item_id, (x ->> 'unit_id')::uuid as unit_id, (x ->> 'factor')::numeric as factor,
                  (x ->> 'qty')::numeric as qty, (x ->> 'base_qty')::numeric as base_qty, x ->> 'batch_no' as batch_no, (x ->> 'expiry_date')::date as expiry_date
             from jsonb_array_elements(v_rows) x order by (x ->> 'item_id')::uuid, (x ->> 'n')::int loop
    select x.open_qty into v_o from public.purchase_line_receipts x where x.company_id = p_company_id and x.line_id = r.line_id;
    select * into v_c from public.purchase_line_costs c where c.company_id = p_company_id and c.line_id = r.line_id for update;
    v_g := case when r.base_qty = v_o then v_c.goods_transit else private.round_money(v_c.goods_transit * r.base_qty / v_o) end;
    v_e := case when r.base_qty = v_o then v_c.expense_transit else private.round_money(v_c.expense_transit * r.base_qty / v_o) end;
    v_batch := null;
    if r.batch_no is not null then
      insert into public.batches (company_id, item_id, batch_no, expiry_date, created_by, updated_by)
      values (p_company_id, r.item_id, r.batch_no, r.expiry_date, auth.uid(), auth.uid())
      on conflict (company_id, item_id, batch_no) do nothing;
      select b.id into v_batch from public.batches b where b.company_id = p_company_id and b.item_id = r.item_id and b.batch_no = r.batch_no;
      if r.expiry_date < v_date then
        v_warn := v_warn || jsonb_build_object('code', 'EXPIRED_ON_ARRIVAL', 'line', r.n, 'detail', jsonb_build_object('line', r.n, 'item_id', r.item_id, 'expiry_date', r.expiry_date));
      end if;
    end if;
    v_lid := gen_random_uuid();
    v_mv := private.apply_stock_move(p_company_id, v_inv.branch_id, v_wh, r.item_id, v_batch, r.base_qty, null, 'purchase_receipt', 'receipt_note', v_id, v_lid, v_mat, v_g + v_e);
    v_warn := v_warn || (select coalesce(jsonb_agg(jsonb_build_object('code', w ->> 'code', 'line', r.n, 'detail', w -> 'detail')), '[]'::jsonb) from jsonb_array_elements(v_mv -> 'warnings') w);
    update public.purchase_line_receipts x set received_qty = x.received_qty + r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.line_id;
    update public.purchase_line_costs c set goods_transit = c.goods_transit - v_g, expense_transit = c.expense_transit - v_e, updated_at = now() where c.company_id = p_company_id and c.line_id = r.line_id;
    v_total := v_total + v_g + v_e;
    v_out := v_out || jsonb_build_object('id', v_lid, 'n', r.n, 'line_id', r.line_id, 'item_id', r.item_id, 'unit_id', r.unit_id, 'qty', r.qty, 'factor', r.factor, 'base_qty', r.base_qty,
                                         'batch_id', v_batch, 'remaining', v_o - r.base_qty, 'move_id', v_mv -> 'move_id', 'g', v_g, 'e', v_e, 'v', v_c.cost_version);
    v_n := v_n + 1;
  end loop;

  -- ---------------------------------------------------------------- the journal's sequence row, the number, the entry, the note
  if v_total > 0 then              -- the journal's first (an invoice posted in this branch has made it), the note's own number last
    perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_inv.branch_id and s.doc_type = 'journal' for update;
  end if;
  v_number := private.next_number(p_company_id, v_inv.branch_id, 'grn');
  if v_total > 0 then
    v_entry := private.post_journal(p_company_id, v_inv.branch_id, v_date, 'receipt_note', v_id, 'إذن استلام ' || v_number || ' - فاتورة ' || v_inv.number,
      jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'branch_id', v_inv.branch_id, 'currency', 'SDG', 'debit', v_total, 'memo', 'إذن استلام ' || v_number),
                        jsonb_build_object('account_id', v_inv.transit_account_id, 'branch_id', v_inv.branch_id, 'currency', 'SDG', 'credit', v_total, 'memo', 'إذن استلام ' || v_number)));
  end if;
  insert into public.receipt_notes (id, company_id, branch_id, number, kind, invoice_id, warehouse_id, supplier_id, note_date, delivered_by, notes, client_request_id, request_hash,
                                    journal_entry_id, created_by)
  values (v_id, p_company_id, v_inv.branch_id, v_number, 'later', v_inv.id, v_wh, v_inv.supplier_id, v_date, v_by, v_notes, v_req, v_hash, v_entry, auth.uid());
  insert into public.receipt_note_lines (id, company_id, note_id, line_no, invoice_line_id, item_id, unit_id, qty, factor, base_qty, batch_id, remaining_base, stock_move_id)
  select (x ->> 'id')::uuid, p_company_id, v_id, (x ->> 'n')::int, (x ->> 'line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
         (x ->> 'base_qty')::numeric, (x ->> 'batch_id')::uuid, (x ->> 'remaining')::numeric, (x ->> 'move_id')::uuid
    from jsonb_array_elements(v_out) x;
  insert into public.receipt_note_line_costs (note_line_id, company_id, goods_amount, expense_amount, cost_version, created_by)
  select (x ->> 'id')::uuid, p_company_id, (x ->> 'g')::numeric, (x ->> 'e')::numeric, (x ->> 'v')::int, auth.uid() from jsonb_array_elements(v_out) x;
  perform private.order_line_refresh(p_company_id, v_inv.id);
  perform private.purchase_receipt_refresh(p_company_id, v_inv.id);
  perform private.audit_event(p_company_id, 'receipt_note_post', 'receipt_notes', v_id, v_number,
    jsonb_build_object('invoice_id', v_inv.id, 'invoice_number', v_inv.number, 'warehouse_id', v_wh, 'lines', v_n));

  -- ---------------------------------------------------------------- the answer; the price suggestions are cost
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    return private.receipt_note_json(p_company_id, v_id) || jsonb_build_object('warnings', v_warn);
  end if;
  select x.rate into v_usd from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= now()
   order by x.effective_at desc, x.created_at desc, x.id desc limit 1;
  return private.receipt_note_json(p_company_id, v_id) || jsonb_build_object('warnings', v_warn, 'price_suggestions', (
      select coalesce(jsonb_agg(jsonb_build_object('item_id', s.item_id, 'unit_id', s.unit_id, 'old_cost', s.old_cost, 'new_cost', s.new_cost, 'current_price', s.price, 'price_currency', s.price_currency,
                                                   'margin_pct', case when s.price_sdg > 0 then round((s.price_sdg - s.new_cost) * 100 / s.price_sdg, 2) end) order by s.first_line), '[]'::jsonb)
        from (select g.item_id, g.unit_id, g.first_line, it.price_currency, round(coalesce(k.avg_cost_before, 0) * iu.factor, 4) as old_cost, round(ic.avg_cost_base * iu.factor, 4) as new_cost,
                     ip.price, ip.price * case when it.price_currency = 'USD' then v_usd else 1 end as price_sdg
                from (select l.item_id, l.unit_id, min(l.line_no) as first_line from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_id group by l.item_id, l.unit_id) g
                join public.items it on it.company_id = p_company_id and it.id = g.item_id
                join public.item_units iu on iu.company_id = p_company_id and iu.item_id = g.item_id and iu.unit_id = g.unit_id
                join public.item_costs ic on ic.company_id = p_company_id and ic.item_id = g.item_id
                left join lateral (select c.avg_cost_before from public.stock_moves m join public.stock_move_costs c on c.company_id = m.company_id and c.move_id = m.id
                                    where m.company_id = p_company_id and m.source_type = 'receipt_note' and m.source_id = v_id and m.item_id = g.item_id order by m.created_at, m.id limit 1) k on true
                left join lateral (select p.price from public.item_prices p join public.price_lists pl on pl.company_id = p.company_id and pl.id = p.price_list_id
                                    where p.company_id = p_company_id and p.item_unit_id = iu.id and pl.is_default limit 1) ip on true) s
       where s.old_cost is distinct from s.new_cost));
end $$;

-- ================================================================ public.receipt_note_reverse
create or replace function public.receipt_note_reverse(p_company_id uuid, p_note_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_errors jsonb := '[]'::jsonb;
  v_pre public.receipt_notes%rowtype;
  v_n public.receipt_notes%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_at timestamptz := now();
  v_today date;
  r record;
  v_q public.purchase_line_receipts%rowtype;
  v_c public.purchase_line_costs%rowtype;
  v_back numeric;              -- of the line, returned to the supplier
  v_held numeric;              -- the units the line still stands for: awaited, or received and not returned
  v_g numeric;
  v_e numeric;
  v_diff numeric := 0;         -- what the goods carry now less what the note's entry took off 1144
  v_rev uuid;
  v_adj uuid;
begin
  perform private.authorize(p_company_id, 'inventory.receipt.post');
  select * into v_pre from public.receipt_notes n where n.company_id = p_company_id and n.id = p_note_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.receipt.post', v_pre.branch_id);
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'too_long' end);
  end if;
  if jsonb_array_length(v_errors) = 0 and v_pre.kind = 'immediate' then
    v_errors := v_errors || jsonb_build_object('field', 'note_id', 'code', 'immediate');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;     -- the invoice row first, as every writer of its receipts
  select * into v_n from public.receipt_notes n where n.company_id = p_company_id and n.id = p_note_id for update;
  if v_n.status = 'reversed' then
    if v_n.reverse_request_id = p_request_id and v_n.reversed_by is not distinct from auth.uid() then
      return private.receipt_note_json(p_company_id, v_n.id) || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
    end if;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_n.status)::text;
  end if;
  perform 1 from public.warehouses w where w.company_id = p_company_id and w.id = v_n.warehouse_id for key share;
  perform private.lock_items((select array_agg(distinct l.item_id) from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id));
  perform 1 from public.purchase_orders o
   where o.company_id = p_company_id
     and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                   where l.company_id = p_company_id and l.invoice_id = v_n.invoice_id)
   order by o.id for update;
  perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_n.invoice_id order by x.line_id for update;

  -- 1. what went back to the supplier came in by some note: without this one the others must still cover it (line and batch)
  if exists (
    select 1 from (select l.invoice_line_id, l.batch_id from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by 1, 2) k
     where (select coalesce(sum(l.base_qty), 0) from public.receipt_note_lines l join public.receipt_notes n on n.company_id = l.company_id and n.id = l.note_id
             where l.company_id = p_company_id and l.invoice_line_id = k.invoice_line_id and l.batch_id is not distinct from k.batch_id and n.status = 'posted' and n.id <> v_n.id)
         < (select coalesce(sum(x.base_qty), 0) from public.purchase_return_lines x where x.company_id = p_company_id and x.original_line_id = k.invoice_line_id and x.batch_id is not distinct from k.batch_id)) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
  end if;
  -- 2. the goods are still all there, item by item: the warehouse's balance of the batch, the company's pool, the warehouse's available
  for r in select 1 as k, min(l.line_no) as line_no, l.item_id, l.batch_id, sum(l.base_qty) as q,
                  coalesce((select sum(sb.qty) from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_n.warehouse_id and sb.item_id = l.item_id
                                                                               and sb.batch_id is not distinct from l.batch_id), 0) as av
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id, l.batch_id
           union all
           select 2, min(l.line_no), l.item_id, null, sum(l.base_qty),
                  coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                             where sb.company_id = p_company_id and sb.item_id = l.item_id and w.kind <> 'transit'), 0)
                  - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = l.item_id)
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id
           union all
           select 3, min(l.line_no), l.item_id, null, sum(l.base_qty), private.stock_available(p_company_id, v_n.warehouse_id, l.item_id)
             from public.receipt_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by l.item_id
           order by 1, 2 loop
    if r.av < r.q then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id, 'received', trim_scale(r.q),
                                                      'available', trim_scale(greatest(r.av, 0))))::text;
    end if;
  end loop;
  -- 3. the period of today
  select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  perform private.assert_period_open(p_company_id, v_today);

  for r in select l.*, k.goods_amount, k.expense_amount, k.cost_version as note_version
             from public.receipt_note_lines l join public.receipt_note_line_costs k on k.company_id = l.company_id and k.note_line_id = l.id
            where l.company_id = p_company_id and l.note_id = v_n.id order by l.item_id, l.line_no loop
    select * into v_q from public.purchase_line_receipts x where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    select * into v_c from public.purchase_line_costs c where c.company_id = p_company_id and c.line_id = r.invoice_line_id for update;
    select coalesce(sum(x.base_qty), 0) into v_back from public.purchase_return_lines x where x.company_id = p_company_id and x.original_line_id = r.invoice_line_id;
    v_held := v_q.open_qty + v_q.received_qty - v_back;
    -- what these units carry now: the last received ones all that is received; at the note's own cost its own amount; else their share of the line's cost of today
    if r.base_qty = v_q.received_qty - v_back then
      v_g := v_c.goods_total - v_c.goods_transit;
      v_e := v_c.expense_total - v_c.expense_transit;
    elsif v_c.cost_version = r.note_version then
      v_g := least(r.goods_amount, v_c.goods_total - v_c.goods_transit);
      v_e := least(r.expense_amount, v_c.expense_total - v_c.expense_transit);
    else
      v_g := greatest(private.round_money(v_c.goods_total * (v_q.open_qty + r.base_qty) / v_held) - v_c.goods_transit, 0);
      v_e := greatest(private.round_money(v_c.expense_total * (v_q.open_qty + r.base_qty) / v_held) - v_c.expense_transit, 0);
    end if;
    perform private.apply_stock_move(p_company_id, v_n.branch_id, v_n.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null, 'purchase_return', 'receipt_note', v_n.id, r.id, v_at, v_g + v_e);
    update public.purchase_line_receipts x set received_qty = x.received_qty - r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    update public.purchase_line_costs c set goods_transit = c.goods_transit + v_g, expense_transit = c.expense_transit + v_e, updated_at = now()
     where c.company_id = p_company_id and c.line_id = r.invoice_line_id;
    v_diff := v_diff + v_g + v_e - r.goods_amount - r.expense_amount;
  end loop;
  if v_n.journal_entry_id is not null then
    v_rev := private.reverse_journal(p_company_id, v_n.journal_entry_id, v_today, v_reason);
  end if;
  if v_diff <> 0 then
    v_adj := private.post_journal(p_company_id, v_n.branch_id, v_today, 'receipt_note_adjust', v_n.id, 'فرق تكلفة إلغاء إذن استلام ' || v_n.number,
      jsonb_build_array(jsonb_build_object('account_id', v_inv.transit_account_id, 'branch_id', v_n.branch_id, 'currency', 'SDG', case when v_diff > 0 then 'debit' else 'credit' end, abs(v_diff)),
                        jsonb_build_object('account_key', 'inventory', 'branch_id', v_n.branch_id, 'currency', 'SDG', case when v_diff > 0 then 'credit' else 'debit' end, abs(v_diff))));
  end if;
  update public.receipt_notes n set status = 'reversed', updated_at = now(), reversed_at = v_at, reversed_by = auth.uid(), reverse_date = v_today, reverse_reason = v_reason,
         reverse_request_id = p_request_id, reversal_entry_id = v_rev, adjust_entry_id = v_adj
   where n.company_id = p_company_id and n.id = v_n.id;
  perform private.order_line_refresh(p_company_id, v_n.invoice_id);
  perform private.purchase_receipt_refresh(p_company_id, v_n.invoice_id);
  perform private.audit_event(p_company_id, 'receipt_note_reverse', 'receipt_notes', v_n.id, v_n.number,
    jsonb_build_object('reason', v_reason, 'invoice_id', v_n.invoice_id, 'invoice_number', v_inv.number, 'warehouse_id', v_n.warehouse_id));
  return private.receipt_note_json(p_company_id, v_n.id) || jsonb_build_object('warnings', '[]'::jsonb);
end $$;

-- ================================================================ public.receipt_load
-- What is left to receive of one purchase, warehouse by warehouse, and its notes. Quantities only, for everyone.
create or replace function public.receipt_load(p_company_id uuid, p_invoice_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_i public.purchase_invoices%rowtype;
begin
  perform private.authorize(p_company_id, null, null, false);
  if not private.receipt_reader(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.receipt.post')::text;
  end if;
  select * into v_i from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id and i.number is not null;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, null, v_i.branch_id, false);
  return jsonb_build_object(
    'invoice', jsonb_build_object('id', v_i.id, 'number', v_i.number, 'status', v_i.status, 'receipt_mode', v_i.receipt_mode, 'invoice_date', v_i.invoice_date,
      'supplier_name', coalesce(v_i.party_snapshot ->> 'name', (select s.name from public.suppliers s where s.company_id = p_company_id and s.id = v_i.supplier_id)),
      'expected_arrival_date', v_i.expected_arrival_date, 'branch_id', v_i.branch_id,
      'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_i.id)),
    'warehouses', (
      select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name_ar, 'name_en', w.name_en, 'earliest_date', q.earliest, 'lines', q.lines) order by w.code), '[]'::jsonb)
        from (select r.warehouse_id, greatest(v_i.invoice_date, max(ev.event_date)) as earliest,
                     jsonb_agg(jsonb_build_object('invoice_line_id', r.line_id, 'line_no', l.line_no, 'item_id', it.id, 'code', it.code, 'name', it.name_ar, 'name_en', it.name_en, 'unit_id', l.unit_id,
                       'units', (select jsonb_agg(jsonb_build_object('unit_id', u.id, 'name', u.name_ar, 'name_en', u.name_en, 'factor', trim_scale(case when u.id = l.unit_id then l.factor else iu.factor end),
                                                                     'allows_fractions', u.allows_fractions) order by u.id = l.unit_id desc, iu.factor desc, u.name_ar)
                                   from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id where iu.company_id = p_company_id and iu.item_id = it.id),
                       'ordered', trim_scale(round(r.ordered_qty / l.factor, 6)), 'received', trim_scale(round(r.received_qty / l.factor, 6)), 'short', trim_scale(round(r.short_qty / l.factor, 6)),
                       'remaining', trim_scale(round(r.open_qty / l.factor, 6)), 'remaining_base', trim_scale(r.open_qty), 'track_batches', it.track_batches, 'is_weighed', it.is_weighed) order by l.line_no) as lines
                from public.purchase_line_receipts r
                join public.purchase_invoice_lines l on l.company_id = r.company_id and l.id = r.line_id
                join public.items it on it.company_id = r.company_id and it.id = r.item_id
                left join private.purchase_last_value_event(p_company_id, (select array_agg(x.line_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_i.id)) ev on ev.line_id = r.line_id
               where r.company_id = p_company_id and r.invoice_id = v_i.id and r.open_qty > 0
               group by r.warehouse_id) q
        join public.warehouses w on w.company_id = p_company_id and w.id = q.warehouse_id),
    'notes', (
      select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'number', n.number, 'kind', n.kind, 'date', n.note_date, 'status', n.status, 'warehouse', w.name_ar, 'warehouse_en', w.name_en)
                                order by n.created_at desc, n.number desc), '[]'::jsonb)
        from public.receipt_notes n join public.warehouses w on w.company_id = n.company_id and w.id = n.warehouse_id
       where n.company_id = p_company_id and n.invoice_id = v_i.id));
end $$;
revoke execute on function public.receipt_note_post(uuid, jsonb) from public, anon;
grant execute on function public.receipt_note_post(uuid, jsonb) to authenticated;
revoke execute on function public.receipt_note_reverse(uuid, uuid, text, uuid) from public, anon;
grant execute on function public.receipt_note_reverse(uuid, uuid, text, uuid) to authenticated;
revoke execute on function public.receipt_load(uuid, uuid) from public, anon;
grant execute on function public.receipt_load(uuid, uuid) to authenticated;
