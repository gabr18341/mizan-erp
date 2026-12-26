-- T012 file 6 of 7: the delivery notes. Four RPCs: delivery_note_post, delivery_note_reverse, delivery_load, report_undelivered_sales; and the numbered paper of an
-- invoice that delivered at once (private.delivery_note_issue, called by file 7). No 'later' invoice can exist before file 7, so this file is safe alone.
-- Decisions:
--  A. Who delivers: inventory.delivery.post at the invoice's branch. Who only reads: that, or a reader of the branch's sales invoices. The storekeeper reads no
--     sales invoice today and still does not: delivery_load and the report carry no price, no total and no cost; the amount still owed is given only to a
--     member who may read the invoice, the others learn that something is unpaid.
--  B. A note is one warehouse, the one each line was sold from. Never more than what is left of the line, judged under the invoice row lock (two notes queue).
--  C. A batch is chosen here. None named: the earliest expiry first (private.allocate_fefo), as an invoice does; an expired one is judged on the note's date.
--  D. The entry: Dr inventory_undelivered (1143) / Cr inventory (1141) at the invoice's frozen cost, dated the note's date; the period of the invoice may be
--     closed. A note is dated today or earlier, never before its invoice, nor on or before a posted count of the item in the warehouse.
--  E. Reversing puts the goods back into the warehouse and into the reservation, dated today, at exactly what the note took. It is refused when a return already
--     took back goods of the note, and for an immediate note (its goods are the invoice's: cancel or return that).
--  F. Lock order, as the sales invoice: the invoice row, the items ascending, the period, the engine, the sequences: journal before dn, in file 7 too. The engine
--     may already hold the journal's sequence row (a rounding entry), so dn is always the last one asked for; a note takes the journal's row before its own number.
--  G. No note is dated before the day an earlier note of one of its lines was reversed (before_reversal): the reversal is dated the day it was made, so on the days
--     between the two both notes would count and 1143 would give out the same goods twice.
set local lock_timeout = '5s';

-- ================================================================ private.delivery_reader
create or replace function private.delivery_reader(p_company uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from unnest(array['inventory.delivery.post', 'sales.invoice.create', 'sales.invoice.post', 'sales.invoice.cancel', 'sales.receipt.post', 'pos.use',
                                            'reports.profit.view']) p where private.has_permission(p_company, p));
$$;

-- ================================================================ private.delivery_note_json: a note as the RPCs answer it
create or replace function private.delivery_note_json(p_company uuid, p_note uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', n.id, 'number', n.number, 'kind', n.kind, 'status', n.status, 'branch_id', n.branch_id, 'warehouse_id', n.warehouse_id, 'invoice_id', n.invoice_id,
           'note_date', n.note_date, 'reverse_date', n.reverse_date, 'delivery_status', (select d.status from public.sales_invoice_deliveries d where d.invoice_id = n.invoice_id),
           'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'invoice_line_id', l.invoice_line_id, 'item_id', l.item_id, 'batch_id', l.batch_id,
                              'qty', trim_scale(round(l.base_qty / l.factor, 6)), 'base_qty', trim_scale(l.base_qty), 'remaining', trim_scale(round(l.remaining_base / l.factor, 6))) order by l.line_no), '[]'::jsonb)
                       from public.delivery_note_lines l where l.company_id = n.company_id and l.note_id = n.id))
    from public.delivery_notes n where n.company_id = p_company and n.id = p_note;
$$;

-- ================================================================ private.delivery_note_issue
-- The papers of an invoice that delivered at once: a numbered note for each of its warehouses. No move, no entry: the invoice made them. The caller has
-- moved the goods (sales_invoice_line_batches is written) and holds the invoice row.
create or replace function private.delivery_note_issue(p_company uuid, p_invoice uuid, p_date date)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_i public.sales_invoices%rowtype;
  v_wh uuid;
  v_id uuid;
begin
  select * into strict v_i from public.sales_invoices i where i.company_id = p_company and i.id = p_invoice;
  for v_wh in select distinct coalesce(l.warehouse_id, v_i.warehouse_id) from public.sales_invoice_lines l join public.items it on it.company_id = l.company_id and it.id = l.item_id
               where l.company_id = p_company and l.invoice_id = p_invoice and it.kind = 'stock' order by 1 loop
    insert into public.delivery_notes (company_id, branch_id, number, kind, invoice_id, warehouse_id, customer_id, note_date, created_by)
    values (p_company, v_i.branch_id, private.next_number(p_company, v_i.branch_id, 'dn'), 'immediate', p_invoice, v_wh, v_i.customer_id, p_date, auth.uid())
    returning id into v_id;
    insert into public.delivery_note_lines (company_id, note_id, line_no, invoice_line_id, item_id, batch_id, factor, base_qty, remaining_base)
    select p_company, v_id, row_number() over (order by l.line_no, bt.expiry_date nulls last, bt.batch_no), l.id, l.item_id, b.batch_id, l.factor, coalesce(b.base_qty, l.base_qty), 0
      from public.sales_invoice_lines l
      join public.items it on it.company_id = l.company_id and it.id = l.item_id and it.kind = 'stock'
      left join public.sales_invoice_line_batches b on b.company_id = l.company_id and b.line_id = l.id
      left join public.batches bt on bt.company_id = b.company_id and bt.id = b.batch_id
     where l.company_id = p_company and l.invoice_id = p_invoice and coalesce(l.warehouse_id, v_i.warehouse_id) = v_wh;
  end loop;
end $$;

-- ================================================================ delivery_note_post
-- p_note {request_id (required), invoice_id, warehouse_id, note_date?, receiver_name?, notes?, lines: [{invoice_line_id, qty (the line's unit), batches?: [{batch_id, qty}]}]}
-- Result: private.delivery_note_json + warnings [NEGATIVE_STOCK, EXPIRED_BATCH, INVOICE_UNPAID {amount?, currency?}], + replayed on a repeat of the same request.
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, NOT_FOUND (the invoice), DUPLICATE {request_id} (another user's request), VALIDATION_FAILED {errors}: request_id
-- (required | invalid | conflict), invoice_id (required | invalid | not_posted {status} | not_later), warehouse_id (required | invalid | not_in_invoice), note_date (invalid | future |
-- before_invoice | before_reversal {reverse_date} | before_count | before_opening | no_fiscal_period), lines (invalid | too_many_lines), per line invoice_line_id (invalid | not_found | duplicate | other_warehouse),
-- qty (invalid | fractions | exceeds_remaining {sold, delivered, cancelled, remaining}), batches (invalid | duplicate | not_found | not_tracked | sum_mismatch); INSUFFICIENT_STOCK,
-- EXPIRED_BATCH, PERIOD_CLOSED.
create or replace function public.delivery_note_post(p_company_id uuid, p_note jsonb)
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
  v_prev public.delivery_notes%rowtype;
  v_pre public.sales_invoices%rowtype;
  v_inv public.sales_invoices%rowtype;
  v_wh uuid;
  v_receiver text;
  v_notes text;
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_dok boolean;
  v_rd date;                   -- the last day a note of these lines was reversed
  v_mat timestamptz;
  v_line jsonb;
  v_x jsonb;
  v_i int := 0;
  v_seen uuid[] := '{}';
  v_l record;
  v_qty numeric;
  v_base numeric;
  v_fx jsonb;
  v_bq jsonb;
  v_rows jsonb := '[]'::jsonb;
  r record;
  a record;
  v_mv jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_id uuid := gen_random_uuid();
  v_lid uuid;
  v_n int := 0;
  v_out jsonb := '[]'::jsonb;
  v_total numeric := 0;
  v_number text;
  v_entry uuid;
  v_open numeric;
begin
  perform private.authorize(p_company_id, 'inventory.delivery.post');
  -- ---------------------------------------------------------------- shape
  if p_note is null or jsonb_typeof(p_note) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'note', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_note) k loop
    if v_k not in ('request_id', 'invoice_id', 'warehouse_id', 'note_date', 'receiver_name', 'notes', 'lines') then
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
  foreach v_k in array array['receiver_name', 'notes'] loop
    if coalesce(jsonb_typeof(p_note -> v_k), 'null') not in ('null', 'string') or char_length(btrim(p_note ->> v_k)) > (case v_k when 'notes' then 400 else 120 end) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  if jsonb_typeof(p_note -> 'lines') is distinct from 'array' or jsonb_array_length(p_note -> 'lines') = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(p_note -> 'lines') > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_req := (p_note ->> 'request_id')::uuid;
  v_wh := (p_note ->> 'warehouse_id')::uuid;
  v_receiver := nullif(btrim(p_note ->> 'receiver_name'), '');
  v_notes := nullif(btrim(p_note ->> 'notes'), '');

  -- ---------------------------------------------------------------- the invoice's branch, then the replay of an earlier call of the same request
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = (p_note ->> 'invoice_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.delivery.post', v_pre.branch_id);
  v_hash := md5((p_note - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('delivery_note_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.delivery_notes n where n.company_id = p_company_id and n.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'inventory.delivery.post', v_prev.branch_id);
    if v_prev.created_by is distinct from auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    return private.delivery_note_json(p_company_id, v_prev.id) || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;

  -- ---------------------------------------------------------------- the invoice row (the first lock), its state, the date
  select * into v_inv from public.sales_invoices i where i.company_id = p_company_id and i.id = v_pre.id for update;
  if v_inv.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.delivery.post', v_inv.branch_id);
  end if;
  if v_inv.status <> 'posted' or v_inv.delivery_mode <> 'later' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(
      case when v_inv.status <> 'posted' then jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)
           else jsonb_build_object('field', 'invoice_id', 'code', 'not_later') end))::text;
  end if;
  if not exists (select 1 from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_inv.id and s.warehouse_id = v_wh) then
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
    v_qty := null; v_bq := null; v_l := null;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_line) k loop
      if v_k not in ('invoice_line_id', 'qty', 'batches') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if jsonb_typeof(v_line -> 'invoice_line_id') is distinct from 'string' or (v_line ->> 'invoice_line_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'invalid');
      continue;
    end if;
    select s.*, l.factor, iu.unit_id, it.track_batches into v_l
      from public.sales_line_reservations s
      join public.sales_invoice_lines l on l.company_id = s.company_id and l.id = s.line_id
      join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
      join public.items it on it.company_id = l.company_id and it.id = l.item_id
     where s.company_id = p_company_id and s.invoice_id = v_inv.id and s.line_id = (v_line ->> 'invoice_line_id')::uuid;
    if not found then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'not_found');
      continue;
    elsif v_l.line_id = any (v_seen) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'duplicate');
      continue;
    elsif v_l.warehouse_id <> v_wh then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'other_warehouse', 'warehouse_id', v_l.warehouse_id);
      continue;
    end if;
    v_seen := v_seen || v_l.line_id;
    v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
    if v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      continue;
    end if;
    v_qty := v_txt::numeric;
    v_base := v_qty * v_l.factor;
    if v_base <> round(v_base, 6) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      continue;
    end if;
    v_fx := private.qty_fraction_check(p_company_id, v_l.item_id, v_l.unit_id, v_qty, v_l.factor);
    if v_fx is not null then
      v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
    end if;
    if v_base > v_l.reserved_qty then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_remaining', 'sold', trim_scale(round(v_l.sold_qty / v_l.factor, 6)),
        'delivered', trim_scale(round(v_l.delivered_qty / v_l.factor, 6)), 'cancelled', trim_scale(round(v_l.cancelled_qty / v_l.factor, 6)),
        'remaining', trim_scale(round(v_l.reserved_qty / v_l.factor, 6)));
    end if;
    if coalesce(jsonb_typeof(v_line -> 'batches'), 'null') <> 'null' then
      if not v_l.track_batches then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'not_tracked');
      elsif jsonb_typeof(v_line -> 'batches') <> 'array' or jsonb_array_length(v_line -> 'batches') not between 1 and 50 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
      else
        v_bq := '[]'::jsonb;
        for v_x in select e from jsonb_array_elements(v_line -> 'batches') e loop
          v_txt := case when jsonb_typeof(v_x) = 'object' and jsonb_typeof(v_x -> 'qty') in ('number', 'string') then v_x ->> 'qty' end;
          if v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 or v_txt::numeric * v_l.factor <> round(v_txt::numeric * v_l.factor, 6)
             or jsonb_typeof(v_x -> 'batch_id') is distinct from 'string' or (v_x ->> 'batch_id') !~* c_uuid
             or exists (select 1 from jsonb_object_keys(v_x) k where k not in ('batch_id', 'qty')) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'invalid');
            exit;
          elsif exists (select 1 from jsonb_array_elements(v_bq) y where (y ->> 'batch_id')::uuid = (v_x ->> 'batch_id')::uuid) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'duplicate');
            exit;
          elsif not exists (select 1 from public.batches b where b.company_id = p_company_id and b.item_id = v_l.item_id and b.id = (v_x ->> 'batch_id')::uuid) then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'not_found', 'batch_id', v_x -> 'batch_id');
            exit;
          end if;
          v_bq := v_bq || jsonb_build_object('batch_id', v_x ->> 'batch_id', 'base_qty', v_txt::numeric * v_l.factor);
        end loop;
        if jsonb_array_length(v_errors) = v_n0 and (select sum((y ->> 'base_qty')::numeric) from jsonb_array_elements(v_bq) y) <> v_base then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batches', 'code', 'sum_mismatch', 'qty', trim_scale(v_qty));
        end if;
      end if;
    end if;
    v_rows := v_rows || jsonb_build_object('n', v_i, 'line_id', v_l.line_id, 'item_id', v_l.item_id, 'factor', v_l.factor, 'base_qty', v_base, 'batches', v_bq);
  end loop;

  -- ---------------------------------------------------------------- the items (ascending), the dates of the warehouse, the period
  perform private.lock_items((select array_agg(distinct (x ->> 'item_id')::uuid) from jsonb_array_elements(v_rows) x));
  v_dok := not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'note_date');       -- a date already refused is not looked up
  if v_dok and v_date < v_today then
    select max(n.reverse_date) into v_rd from public.delivery_notes n join public.delivery_note_lines l on l.company_id = n.company_id and l.note_id = n.id
     where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.status = 'reversed' and l.invoice_line_id = any (v_seen);
    if v_date < v_rd then
      v_errors := v_errors || jsonb_build_object('field', 'note_date', 'code', 'before_reversal', 'reverse_date', v_rd);
    end if;
    select v_errors || coalesce(jsonb_agg((e - 'field') || jsonb_build_object('field', 'note_date')), '[]'::jsonb) into v_errors
      from jsonb_array_elements(private.stock_doc_date_errors(p_company_id, v_wh, v_date,
             (select coalesce(jsonb_agg(jsonb_build_object('line', (x ->> 'n')::int, 'item_id', x -> 'item_id')), '[]'::jsonb) from jsonb_array_elements(v_rows) x))) e;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  perform private.assert_period_open(p_company_id, v_date);
  v_mat := case when v_date < v_today then ((v_date + 1)::timestamp at time zone v_tz) - interval '1 microsecond' else v_at end;

  -- ---------------------------------------------------------------- the goods
  for r in select (x ->> 'n')::int as n, (x ->> 'line_id')::uuid as line_id, (x ->> 'item_id')::uuid as item_id, (x ->> 'factor')::numeric as factor, (x ->> 'base_qty')::numeric as base_qty, x -> 'batches' as batches
             from jsonb_array_elements(v_rows) x order by (x ->> 'item_id')::uuid, (x ->> 'n')::int loop
    for a in select (y ->> 'batch_id')::uuid as batch_id, (y ->> 'base_qty')::numeric as base_qty from jsonb_array_elements(case when jsonb_typeof(r.batches) = 'array' then r.batches else '[]'::jsonb end) y
             union all
             select f.batch_id, f.base_qty from private.allocate_fefo(p_company_id, v_wh, r.item_id, r.base_qty, v_date) f where jsonb_typeof(r.batches) is distinct from 'array' loop
      v_lid := gen_random_uuid();
      v_mv := private.reservation_move(p_company_id, r.line_id, 'deliver', a.base_qty, 'delivery_note', v_id, v_lid, v_mat, a.batch_id);
      v_total := v_total + (v_mv ->> 'reserved_value')::numeric;
      v_warn := v_warn || (select coalesce(jsonb_agg(w || jsonb_build_object('line', r.n)), '[]'::jsonb) from jsonb_array_elements(v_mv -> 'warnings') w where w ->> 'code' <> 'ZERO_COST');
      v_n := v_n + 1;
      v_out := v_out || jsonb_build_object('id', v_lid, 'n', r.n, 'k', v_n, 'line_id', r.line_id, 'item_id', r.item_id, 'batch_id', a.batch_id, 'factor', r.factor, 'base_qty', a.base_qty,
                                           'stock_move_id', v_mv -> 'stock_move_id');
    end loop;
  end loop;

  -- ---------------------------------------------------------------- the number, the entry, the note
  if v_total > 0 then              -- the journal's sequence row first (decision F); an invoice posted in this branch has made it
    perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_inv.branch_id and s.doc_type = 'journal' for update;
  end if;
  v_number := private.next_number(p_company_id, v_inv.branch_id, 'dn');
  if v_total > 0 then
    v_entry := private.post_journal(p_company_id, v_inv.branch_id, v_date, 'delivery_note', v_id, 'إذن تسليم ' || v_number || ' - فاتورة ' || v_inv.number,
      jsonb_build_array(jsonb_build_object('account_key', 'inventory_undelivered', 'branch_id', v_inv.branch_id, 'debit', v_total, 'memo', 'إذن تسليم ' || v_number),
                        jsonb_build_object('account_key', 'inventory', 'branch_id', v_inv.branch_id, 'credit', v_total, 'memo', 'إذن تسليم ' || v_number)));
  end if;
  insert into public.delivery_notes (id, company_id, branch_id, number, kind, invoice_id, warehouse_id, customer_id, note_date, receiver_name, notes, client_request_id, request_hash,
                                     journal_entry_id, created_by)
  values (v_id, p_company_id, v_inv.branch_id, v_number, 'later', v_inv.id, v_wh, v_inv.customer_id, v_date, v_receiver, v_notes, v_req, v_hash, v_entry, auth.uid());
  insert into public.delivery_note_lines (id, company_id, note_id, line_no, invoice_line_id, item_id, batch_id, factor, base_qty, remaining_base, stock_move_id)
  select (x ->> 'id')::uuid, p_company_id, v_id, row_number() over (order by (x ->> 'n')::int, (x ->> 'k')::int), (x ->> 'line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid,
         (x ->> 'factor')::numeric, (x ->> 'base_qty')::numeric, s.reserved_qty, (x ->> 'stock_move_id')::uuid
    from jsonb_array_elements(v_out) x join public.sales_line_reservations s on s.company_id = p_company_id and s.line_id = (x ->> 'line_id')::uuid;
  perform private.delivery_state_refresh(p_company_id, v_inv.id);
  -- delivering before the customer has paid is allowed, and said (owner decision, spec 9.2)
  v_open := v_inv.balance_due - private.document_allocated(p_company_id, 'sales_invoice', v_inv.id);
  if v_open > 0 then
    v_warn := v_warn || jsonb_build_object('code', 'INVOICE_UNPAID', 'detail',
      case when private.has_permission(p_company_id, 'sales.invoice.create') or private.has_permission(p_company_id, 'sales.invoice.post') or private.has_permission(p_company_id, 'sales.receipt.post')
           then jsonb_build_object('amount', v_open, 'currency', v_inv.currency) else '{}'::jsonb end);
  end if;
  perform private.audit_event(p_company_id, 'delivery_note_post', 'delivery_notes', v_id, v_number,
    jsonb_build_object('invoice_id', v_inv.id, 'invoice_number', v_inv.number, 'warehouse_id', v_wh, 'lines', v_n, 'entry_id', v_entry, 'unpaid', v_open > 0));
  return private.delivery_note_json(p_company_id, v_id) || jsonb_build_object('warnings', v_warn);
end $$;

-- ================================================================ delivery_note_reverse
-- Result: private.delivery_note_json, + replayed when this request reversed it already. Errors: NOT_FOUND, DOCUMENT_NOT_DRAFT {status} (reversed by another request),
-- IN_USE {reason: has_returns}, VALIDATION_FAILED: request_id (required), reason (required | invalid), note_id (immediate); PERIOD_CLOSED (today's).
create or replace function public.delivery_note_reverse(p_company_id uuid, p_note_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_errors jsonb := '[]'::jsonb;
  v_pre public.delivery_notes%rowtype;
  v_n public.delivery_notes%rowtype;
  v_at timestamptz := now();
  v_today date;
  v_rev uuid;
  r record;
begin
  perform private.authorize(p_company_id, 'inventory.delivery.post');
  select * into v_pre from public.delivery_notes n where n.company_id = p_company_id and n.id = p_note_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.delivery.post', v_pre.branch_id);
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'invalid' end);
  end if;
  if v_pre.kind = 'immediate' then
    v_errors := v_errors || jsonb_build_object('field', 'note_id', 'code', 'immediate');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  perform 1 from public.sales_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;     -- the invoice row first, as every writer of its delivery
  select * into v_n from public.delivery_notes n where n.company_id = p_company_id and n.id = p_note_id for update;
  if v_n.status = 'reversed' then
    if v_n.reverse_request_id = p_request_id and v_n.reversed_by is not distinct from auth.uid() then
      return private.delivery_note_json(p_company_id, v_n.id) || jsonb_build_object('replayed', true);
    end if;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_n.status)::text;
  end if;
  -- what came back by a return was delivered by some note: without this one, the others must still cover it (line and batch)
  if exists (
    select 1 from (select l.invoice_line_id, l.batch_id from public.delivery_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id group by 1, 2) k
     where (select coalesce(sum(l.base_qty), 0) from public.delivery_note_lines l join public.delivery_notes n on n.company_id = l.company_id and n.id = l.note_id
             where l.company_id = p_company_id and l.invoice_line_id = k.invoice_line_id and l.batch_id is not distinct from k.batch_id and n.status = 'posted' and n.id <> v_n.id)
         < (select coalesce(sum(m.qty), 0) from public.stock_moves m join public.sales_return_lines x on x.company_id = m.company_id and x.id = m.source_line_id
             where m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = x.return_id and x.original_line_id = k.invoice_line_id
               and m.batch_id is not distinct from k.batch_id)) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
  end if;
  select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  perform private.lock_items((select array_agg(distinct l.item_id) from public.delivery_note_lines l where l.company_id = p_company_id and l.note_id = v_n.id));
  perform private.assert_period_open(p_company_id, v_today);
  for r in select l.id, l.invoice_line_id, l.batch_id, l.base_qty, - k.cost_amount as amt
             from public.delivery_note_lines l join public.stock_move_costs k on k.company_id = l.company_id and k.move_id = l.stock_move_id
            where l.company_id = p_company_id and l.note_id = v_n.id order by l.item_id, l.line_no loop
    perform private.reservation_move(p_company_id, r.invoice_line_id, 'undeliver', r.base_qty, 'delivery_note', v_n.id, r.id, v_at, r.batch_id, r.amt);
  end loop;
  if v_n.journal_entry_id is not null then
    v_rev := private.reverse_journal(p_company_id, v_n.journal_entry_id, v_today, v_reason);
  end if;
  update public.delivery_notes n set status = 'reversed', reversed_at = v_at, reversed_by = auth.uid(), reverse_date = v_today, reverse_reason = v_reason, reverse_request_id = p_request_id,
         reversal_entry_id = v_rev
   where n.company_id = p_company_id and n.id = v_n.id;
  perform private.delivery_state_refresh(p_company_id, v_n.invoice_id);
  perform private.audit_event(p_company_id, 'delivery_note_reverse', 'delivery_notes', v_n.id, v_n.number, jsonb_build_object('reason', v_reason, 'invoice_id', v_n.invoice_id, 'reversal_entry_id', v_rev));
  return private.delivery_note_json(p_company_id, v_n.id);
end $$;

-- ================================================================ delivery_load: what is left of an invoice, by warehouse, for the delivery form
create or replace function public.delivery_load(p_company_id uuid, p_invoice_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_i public.sales_invoices%rowtype;
  v_open numeric;
begin
  perform private.authorize(p_company_id, null, null, false);
  if not private.delivery_reader(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.delivery.post')::text;
  end if;
  select * into v_i from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id and i.status <> 'draft';
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, null, v_i.branch_id, false);
  v_open := case when v_i.status = 'posted' then v_i.balance_due - private.document_allocated(p_company_id, 'sales_invoice', v_i.id) else 0 end;
  return jsonb_build_object('invoice_id', v_i.id, 'number', v_i.number, 'invoice_date', v_i.invoice_date, 'status', v_i.status, 'delivery_mode', v_i.delivery_mode, 'branch_id', v_i.branch_id,
    'customer', coalesce(v_i.party_snapshot ->> 'name', (select c.name from public.customers c where c.company_id = p_company_id and c.id = v_i.customer_id)),
    'delivery_status', (select d.status from public.sales_invoice_deliveries d where d.company_id = p_company_id and d.invoice_id = v_i.id), 'unpaid', v_open > 0,
    'warehouses', (
      select coalesce(jsonb_agg(jsonb_build_object('warehouse_id', w.id, 'name_ar', w.name_ar, 'name_en', w.name_en, 'lines', x.lines) order by w.code), '[]'::jsonb)
        from (select s.warehouse_id,
                     jsonb_agg(jsonb_build_object('invoice_line_id', s.line_id, 'line_no', l.line_no, 'item_id', it.id, 'code', it.code, 'name_ar', it.name_ar, 'name_en', it.name_en,
                       'unit_ar', u.name_ar, 'unit_en', u.name_en, 'factor', trim_scale(l.factor), 'sold', trim_scale(round(s.sold_qty / l.factor, 6)),
                       'delivered', trim_scale(round(s.delivered_qty / l.factor, 6)), 'cancelled', trim_scale(round(s.cancelled_qty / l.factor, 6)),
                       'remaining', trim_scale(round(s.reserved_qty / l.factor, 6)), 'track_batches', it.track_batches,
                       'on_hand', trim_scale(coalesce((select sum(sb.qty) from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = s.warehouse_id and sb.item_id = s.item_id), 0)),
                       'batches', case when it.track_batches then (
                          select coalesce(jsonb_agg(jsonb_build_object('batch_id', b.id, 'batch_no', b.batch_no, 'expiry_date', b.expiry_date, 'on_hand', trim_scale(sb.qty))
                                                    order by b.expiry_date nulls last, b.created_at, b.id), '[]'::jsonb)
                            from public.stock_balances sb join public.batches b on b.company_id = sb.company_id and b.id = sb.batch_id
                           where sb.company_id = p_company_id and sb.warehouse_id = s.warehouse_id and sb.item_id = s.item_id and sb.qty > 0) end) order by l.line_no) as lines
                from public.sales_line_reservations s
                join public.sales_invoice_lines l on l.company_id = s.company_id and l.id = s.line_id
                join public.items it on it.company_id = s.company_id and it.id = s.item_id
                join public.item_units iu on iu.company_id = l.company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
                join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
               where s.company_id = p_company_id and s.invoice_id = v_i.id and s.reserved_qty > 0
               group by s.warehouse_id) x
        join public.warehouses w on w.company_id = p_company_id and w.id = x.warehouse_id));
end $$;

-- ================================================================ report_undelivered_sales «مبيعات لم تُسلَّم»
-- p_filters {branch_ids, warehouse_ids, item_id, customer_id, min_days, limit (1..500, 100), after {date, line_id}}: a row for each invoice line with something left, the
-- oldest first. {rows: [{invoice_id, invoice_number, invoice_date, days, customer_id, customer, line_id, item_id, code, name_ar, name_en, warehouse_id, warehouse_name, warehouse_name_en,
-- unit_ar, unit_en, sold, delivered, cancelled, remaining}], totals {lines, invoices}, truncated, next}. No amount.
create or replace function public.report_undelivered_sales(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errs jsonb := '[]'::jsonb;
  v_member uuid;
  v_a record;
  v_k text;
  v_customer uuid;
  v_days int := 0;
  v_limit int := 100;
  v_ad date;
  v_al uuid;
  v_rows jsonb;
  v_n int;
  v_next jsonb;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if not private.delivery_reader(p_company_id) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.delivery.post')::text;
  end if;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k loop
    if v_k not in ('branch_ids', 'warehouse_ids', 'item_id', 'customer_id', 'min_days', 'limit', 'after') then
      v_errs := v_errs || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  v_f := jsonb_strip_nulls(v_f);
  if v_f ? 'customer_id' then
    if jsonb_typeof(v_f -> 'customer_id') = 'string' and (v_f ->> 'customer_id') ~* c_uuid then v_customer := (v_f ->> 'customer_id')::uuid;
    else v_errs := v_errs || jsonb_build_object('field', 'customer_id', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'min_days' then
    if jsonb_typeof(v_f -> 'min_days') = 'number' and (v_f ->> 'min_days') ~ '^[0-9]{1,4}$' then v_days := (v_f ->> 'min_days')::int;
    else v_errs := v_errs || jsonb_build_object('field', 'min_days', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'limit' then
    if jsonb_typeof(v_f -> 'limit') = 'number' and (v_f ->> 'limit') ~ '^[0-9]{1,3}$' and (v_f ->> 'limit')::int between 1 and 500 then v_limit := (v_f ->> 'limit')::int;
    else v_errs := v_errs || jsonb_build_object('field', 'limit', 'code', 'invalid'); end if;
  end if;
  if v_f ? 'after' then
    begin
      v_ad := (v_f #>> '{after,date}')::date; v_al := (v_f #>> '{after,line_id}')::uuid;
      if v_ad is null or v_al is null then raise exception 'x'; end if;
    exception when others then
      v_errs := v_errs || jsonb_build_object('field', 'after', 'code', 'invalid');
    end;
  end if;
  if jsonb_array_length(v_errs) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errs)::text;
  end if;
  select * into v_a from private.inv_report_args(p_company_id, v_member,
    (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(v_f) e where e.key in ('branch_ids', 'warehouse_ids', 'item_id')), 'cnt');

  with o as (
    select s.*, i.number, i.invoice_date, i.customer_id, i.party_snapshot, v_a.o_today - i.invoice_date as days
      from public.sales_line_reservations s join public.sales_invoices i on i.company_id = s.company_id and i.id = s.invoice_id
     where s.company_id = p_company_id and s.reserved_qty > 0 and s.branch_id = any (v_a.o_branches) and s.warehouse_id = any (v_a.o_wh)
       and (v_a.o_item is null or s.item_id = v_a.o_item) and (v_customer is null or i.customer_id = v_customer) and v_a.o_today - i.invoice_date >= v_days),
  p as (select o.* from o where v_ad is null or (o.invoice_date, o.line_id) > (v_ad, v_al) order by o.invoice_date, o.line_id limit v_limit + 1),
  n as (select p.*, row_number() over (order by p.invoice_date, p.line_id) as rn from p)
  select coalesce(jsonb_agg(jsonb_build_object('invoice_id', n.invoice_id, 'invoice_number', n.number, 'invoice_date', n.invoice_date, 'days', n.days, 'customer_id', n.customer_id,
             'customer', coalesce(n.party_snapshot ->> 'name', c.name), 'line_id', n.line_id, 'item_id', n.item_id, 'code', it.code, 'name_ar', it.name_ar, 'name_en', it.name_en,
             'warehouse_id', n.warehouse_id, 'warehouse_name', w.name_ar, 'warehouse_name_en', w.name_en, 'unit_ar', u.name_ar, 'unit_en', u.name_en,
             'sold', trim_scale(round(n.sold_qty / l.factor, 6)), 'delivered', trim_scale(round(n.delivered_qty / l.factor, 6)), 'cancelled', trim_scale(round(n.cancelled_qty / l.factor, 6)),
             'remaining', trim_scale(round(n.reserved_qty / l.factor, 6))) order by n.rn) filter (where n.rn <= v_limit), '[]'::jsonb),
         count(*), (array_agg(jsonb_build_object('date', n.invoice_date, 'line_id', n.line_id)) filter (where n.rn = v_limit))[1],
         (select jsonb_build_object('lines', count(*), 'invoices', count(distinct o.invoice_id)) from o)
    into v_rows, v_n, v_next, v_totals
    from n
    join public.sales_invoice_lines l on l.company_id = p_company_id and l.id = n.line_id
    join public.items it on it.company_id = p_company_id and it.id = n.item_id
    join public.item_units iu on iu.company_id = p_company_id and iu.item_id = l.item_id and iu.id = l.item_unit_id
    join public.units u on u.company_id = p_company_id and u.id = iu.unit_id
    join public.warehouses w on w.company_id = p_company_id and w.id = n.warehouse_id
    join public.customers c on c.company_id = p_company_id and c.id = n.customer_id;
  return jsonb_build_object('rows', v_rows, 'totals', v_totals, 'truncated', v_n > v_limit, 'next', case when v_n > v_limit then v_next end);
end $$;

revoke execute on function private.delivery_reader(uuid), private.delivery_note_json(uuid, uuid), private.delivery_note_issue(uuid, uuid, date) from public, anon, authenticated;
revoke execute on function public.delivery_note_post(uuid, jsonb), public.delivery_note_reverse(uuid, uuid, text, uuid), public.delivery_load(uuid, uuid), public.report_undelivered_sales(uuid, jsonb)
  from public, anon;
grant execute on function public.delivery_note_post(uuid, jsonb), public.delivery_note_reverse(uuid, uuid, text, uuid), public.delivery_load(uuid, uuid), public.report_undelivered_sales(uuid, jsonb)
  to authenticated;
