-- T013 PR 5a, file 1: a claim on an import may also ask the supplier for the freight and expenses distributed on the lost goods (includes_expenses). Before the app is updated nobody sends
-- the key, and without it a claim is, to the letter, what it was: safe alone.
-- Decisions:
--  A. includes_expenses: true, false, null or absent; the last three are one. An import only. The freight's amount is never sent: every other key stays unknown.
--  B. The freight = what the lost units carry of distributed expenses (SDG) at the INVOICE's rate, in its currency, rounded once. All of it is asked: none goes to the goods kept or to 5113.
--  C. 1156 = (goods + freight) in the invoice's currency at its rate, one rounding; the cents against 1144 go to 5515, and the bound grows by half a cent at that rate.
--  D. What the claim asks for = goods + freight: open, settled, the credit note's number, the settlement in the same call. So the freight of free goods alone is an open claim.
--  E. The freight is outside the invoice's total: its room does not count it.
--  F. Nothing else changes: the settlement, both cancels, the purchases summary and the tax report know freight_amount since 20270202000003 and 20270202000004.
-- Redefined, same signature, security, settings and grants; what is added stands between the marks T13-5a (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ public.purchase_claim_post (latest earlier body: 20270202000003_claims.sql)
create or replace function public.purchase_claim_post(p_company_id uuid, p_claim jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_n0 int;
  v_req uuid;
  v_hash text;
  v_outcome text;
  v_ref text;
  v_notes text;
  v_c public.purchase_claims%rowtype;
  v_replay boolean := false;
  v_pre public.purchase_invoices%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_rate numeric;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_ev record;
  v_line jsonb;
  v_i int := 0;
  v_seen text[] := '{}';
  v_over uuid[] := '{}';
  v_l record;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_sum numeric;
  v_fx jsonb;
  v_rows jsonb := '[]'::jsonb;
  r record;
  v_kc public.purchase_line_costs%rowtype;
  v_g numeric;
  v_e numeric;
  v_o numeric;
  v_net numeric := 0;            -- the invoice's currency
  v_tax numeric := 0;
  v_goods numeric := 0;          -- SDG off 1144
  v_exp numeric := 0;
  v_room numeric;
  v_worth numeric;               -- SDG on 1156
  v_credited boolean;
  v_diff numeric;
  v_bound numeric;
  v_lost jsonb := '{}'::jsonb;   -- line -> the extra costs its lost units carried
  v_take jsonb;
  v_loss numeric := 0;/*T13-5a>*/
  v_with boolean;                -- his answer includes_expenses: the freight and expenses of the lost goods are asked of the supplier too
  v_ask numeric := 0;            -- of v_exp, what is asked of him (SDG): all of it, or 0
  v_frt numeric := 0;            -- the same in the invoice's currency/*<T13-5a*/
  v_sp jsonb := '{"transit": 0, "inventory": 0, "cogs": 0}';
  v_acc uuid;
  v_id uuid := gen_random_uuid();
  v_prt text;
  v_number text;
  v_memo text;
  v_jl jsonb := '[]'::jsonb;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  -- ---------------------------------------------------------------- shape
  if p_claim is null or jsonb_typeof(p_claim) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'claim', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_claim) k order by k collate "C" loop
    if v_k not in ('request_id', 'invoice_id', 'claim_date', 'notes', 'lines', 'outcome', /*T13-5a was "'supplier_ref') then      -- includes_expenses comes with imports, a later part of T013"*/'supplier_ref', 'includes_expenses') then/*<T13-5a*/
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  foreach v_k in array array['request_id', 'invoice_id'] loop
    if coalesce(jsonb_typeof(p_claim -> v_k), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'required');
    elsif jsonb_typeof(p_claim -> v_k) <> 'string' or (p_claim ->> v_k) !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  foreach v_k in array array['notes', 'supplier_ref'] loop
    if coalesce(jsonb_typeof(p_claim -> v_k), 'null') not in ('null', 'string') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif char_length(btrim(p_claim ->> v_k)) > (case v_k when 'notes' then 400 else 60 end) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'too_long', 'max', case v_k when 'notes' then 400 else 60 end);
    end if;
  end loop;
  v_outcome := case when coalesce(jsonb_typeof(p_claim -> 'outcome'), 'null') = 'null' then 'open' else p_claim ->> 'outcome' end;
  if v_outcome not in ('open', 'accepted', 'rejected') then
    v_errors := v_errors || jsonb_build_object('field', 'outcome', 'code', 'invalid');
  elsif v_outcome = 'open' and jsonb_typeof(p_claim -> 'supplier_ref') = 'string' and btrim(p_claim ->> 'supplier_ref') <> '' then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'not_allowed');       -- the reference is of his answer
  end if;/*T13-5a>*/
  if coalesce(jsonb_typeof(p_claim -> 'includes_expenses'), 'null') not in ('null', 'boolean') then
    v_errors := v_errors || jsonb_build_object('field', 'includes_expenses', 'code', 'invalid');
  end if;/*<T13-5a*/
  if jsonb_typeof(p_claim -> 'lines') is distinct from 'array' or jsonb_array_length(p_claim -> 'lines') = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(p_claim -> 'lines') > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_req := (p_claim ->> 'request_id')::uuid;
  v_ref := nullif(btrim(p_claim ->> 'supplier_ref'), '');
  v_notes := nullif(btrim(p_claim ->> 'notes'), '');/*T13-5a>*/
  v_with := coalesce((p_claim ->> 'includes_expenses')::boolean, false);/*<T13-5a*/

  -- ---------------------------------------------------------------- the invoice's branch, then the replay of an earlier call of the same request
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = (p_claim ->> 'invoice_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_pre.branch_id);
  perform private.authorize(p_company_id, 'inventory.cost.view', v_pre.branch_id);
  v_hash := md5((p_claim - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('purchase_claim_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'purchases.return.post', v_c.branch_id);
    if v_c.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_c.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
  elsif exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.client_request_id = v_req)
        or exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.request_id = v_req) then       -- the id of another document
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the supplier when his account moves (an invoice's supplier never changes once posted), then the invoice
    if v_outcome = 'accepted' then
      perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
    end if;
    select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.id for update;
    if v_inv.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'purchases.return.post', v_inv.branch_id);
      perform private.authorize(p_company_id, 'inventory.cost.view', v_inv.branch_id);
    end if;
    if v_inv.status <> 'posted' or v_inv.receipt_mode <> 'later' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(
        case when v_inv.status <> 'posted' then jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)
             else jsonb_build_object('field', 'invoice_id', 'code', 'not_later') end))::text;
    end if;/*T13-5a>*/
    if v_with and not v_inv.is_import then            -- only an import has terms of delivery, and it has no line tax
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'includes_expenses', 'code', 'import_only')))::text;
    end if;/*<T13-5a*/
    v_rate := coalesce(v_inv.exchange_rate, 1);
    select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_date := v_today;
    if coalesce(jsonb_typeof(p_claim -> 'claim_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_claim -> 'claim_date') <> 'string' or (p_claim ->> 'claim_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_date := (p_claim ->> 'claim_date')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'invalid');
      end;
      -- the freight of what is lost goes onto goods that must be there already: not before the last receipt that stands
      select n.note_date, n.number into v_ev from public.receipt_notes n
       where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.kind = 'later' and n.status = 'posted' order by n.note_date desc, n.number desc limit 1;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'future');
      elsif v_date < v_inv.invoice_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
      elsif v_date < v_ev.note_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_receipt', 'note_date', v_ev.note_date, 'number', v_ev.number);
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(p_claim -> 'lines') e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k order by k collate "C" loop
        if v_k not in ('invoice_line_id', 'unit_id', 'qty', 'reason') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      if coalesce(v_line ->> 'reason', '') not in ('missing', 'damaged') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reason', 'code', 'invalid');
      end if;
      if jsonb_typeof(v_line -> 'invoice_line_id') is distinct from 'string' or (v_line ->> 'invoice_line_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'invalid');
        continue;
      end if;
      select x.*, l.unit_id, l.factor, it.base_unit_id into v_l
        from public.purchase_line_receipts x
        join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
        join public.items it on it.company_id = x.company_id and it.id = x.item_id
       where x.company_id = p_company_id and x.invoice_id = v_inv.id and x.line_id = (v_line ->> 'invoice_line_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'not_found');
        continue;
      end if;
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
      v_k := v_l.line_id::text || ':' || v_unit::text || ':' || coalesce(v_line ->> 'reason', '');
      if v_k = any (v_seen) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'lines', 'code', 'duplicate');
        continue;
      end if;
      v_seen := v_seen || v_k;
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 or v_txt::numeric * v_factor <> round(v_txt::numeric * v_factor, 6) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
        continue;
      end if;
      v_qty := v_txt::numeric;
      v_base := v_qty * v_factor;
      v_fx := private.qty_fraction_check(p_company_id, v_l.item_id, v_unit, v_qty, v_factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
      end if;
      -- never above what is awaited of the invoice line, all its entries together
      select v_base + coalesce(sum((x ->> 'base_qty')::numeric), 0) into v_sum from jsonb_array_elements(v_rows) x where (x ->> 'line_id')::uuid = v_l.line_id;
      if v_sum > v_l.open_qty and v_l.line_id <> all (v_over) then
        v_over := v_over || v_l.line_id;
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_remaining', 'ordered', trim_scale(round(v_l.ordered_qty / v_l.factor, 6)),
          'received', trim_scale(round(v_l.received_qty / v_l.factor, 6)), 'short', trim_scale(round(v_l.short_qty / v_l.factor, 6)), 'remaining', trim_scale(round(v_l.open_qty / v_l.factor, 6)));
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'line_id', v_l.line_id, 'item_id', v_l.item_id, 'unit_id', v_unit, 'base_unit_id', v_l.base_unit_id, 'factor', v_factor, 'qty', v_qty,
                                               'base_qty', v_base, 'reason', v_line ->> 'reason');
      end if;
    end loop;

    -- -------------------------------------------------------------- the warehouses, ALL the invoice's items (the freight of what is lost goes onto the others), the orders, the lines
    perform 1 from public.warehouses w where w.company_id = p_company_id
       and w.id in (select x.warehouse_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by w.id for key share;
    perform private.lock_items((select array_agg(distinct x.item_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id));
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_inv.id)
     order by o.id for update;
    if v_date < v_today and not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'claim_date') then
      select e.event_date, e.what into v_ev from private.purchase_last_value_event(p_company_id, (select array_agg(distinct (x ->> 'line_id')::uuid) from jsonb_array_elements(v_rows) x)) e
       order by e.event_date desc, e.what limit 1;
      if v_date < v_ev.event_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_cost_change', 'date', v_ev.event_date, 'what', v_ev.what);
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id order by x.line_id for update;
    perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
       and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by k.line_id for update;
    perform private.assert_period_open(p_company_id, v_date);

    -- -------------------------------------------------------------- what the supplier is asked for, in the invoice's currency; never above what is left of the invoice
    v_rows := private.purchase_currency_share(p_company_id, v_inv.id, v_rows);
    select coalesce(sum((x ->> 'net')::numeric), 0), coalesce(sum((x ->> 'tax')::numeric), 0) into v_net, v_tax from jsonb_array_elements(v_rows) x;
    select exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind = 'price_credit') into v_credited;
    v_room := v_inv.total - (select coalesce(sum(x.total), 0) from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind in ('goods', 'price_credit'))
              - (select coalesce(sum(c.goods_amount + c.tax_amount), 0) from public.purchase_claims c where c.company_id = p_company_id and c.invoice_id = v_inv.id and c.status <> 'cancelled');
    if v_net + v_tax > v_room then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'total', 'code', 'exceeds_invoice', 'max', greatest(v_room, 0))))::text;
    end if;

    -- -------------------------------------------------------------- all the claimed units leave first, each entry with its share of 1144
    for r in select (x ->> 'line_no')::int as n, (x ->> 'line_id')::uuid as line_id, (x ->> 'base_qty')::numeric as base_qty from jsonb_array_elements(v_rows) x order by 1 loop
      select x.open_qty into v_o from public.purchase_line_receipts x where x.company_id = p_company_id and x.line_id = r.line_id;
      select * into v_kc from public.purchase_line_costs k where k.company_id = p_company_id and k.line_id = r.line_id;
      v_g := case when r.base_qty = v_o then v_kc.goods_transit else private.round_money(v_kc.goods_transit * r.base_qty / v_o) end;
      v_e := case when r.base_qty = v_o then v_kc.expense_transit else private.round_money(v_kc.expense_transit * r.base_qty / v_o) end;
      update public.purchase_line_receipts x set short_qty = x.short_qty + r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.line_id;
      update public.purchase_line_costs k set goods_total = k.goods_total - v_g, goods_transit = k.goods_transit - v_g, expense_total = k.expense_total - v_e, expense_transit = k.expense_transit - v_e,
             cost_version = k.cost_version + 1, updated_at = now() where k.company_id = p_company_id and k.line_id = r.line_id;
      v_goods := v_goods + v_g;
      v_exp := v_exp + v_e;
      v_lost := v_lost || jsonb_build_object(r.line_id::text, coalesce((v_lost ->> r.line_id::text)::numeric, 0) + v_e);
      v_rows := (select jsonb_agg(case when (y ->> 'line_no')::int = r.n then y || jsonb_build_object('g', v_g, 'e', v_e) else y end) from jsonb_array_elements(v_rows) y);
    end loop;/*T13-5a>*/
    if v_with then                                    -- all of it is asked of him, at the invoice's rate: nothing of it goes to the goods we keep, nor is it a loss
      v_ask := v_exp;
      v_frt := private.round_money(v_ask / v_rate);
      v_lost := '{}'::jsonb;
    end if;/*<T13-5a*/
    -- their extra costs stay with the goods we keep: the line's own when some of it is kept or awaited; else the other lines by the value of what is live of them, by its
    -- quantity when only free goods are; else a loss. What each line takes is added up and spread by ONE call
    with live as (
      select x.line_id, l.line_no, x.ordered_qty, u.u, l.net * u.u / x.ordered_qty as val
        from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
       cross join lateral (select x.open_qty + x.received_qty - (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b where b.company_id = p_company_id and b.original_line_id = x.line_id) as u) u
       where x.company_id = p_company_id and x.invoice_id = v_inv.id),
    lost as (select q.k::uuid as line_id, q.v::numeric as e from jsonb_each_text(v_lost) q(k, v) where q.v::numeric > 0),
    w as (select v.line_id, v.line_no, case when sum(v.val) over () > 0 then v.val else v.u end as w from live v where v.u > 0),
    given as (
      select o.line_id as src, o.line_id, o.e as amount from lost o join live v on v.line_id = o.line_id where v.u > 0
      union all
      select a.src, a.line_id, a.f + case when a.rn <= round((a.e - a.sf) * 100) then 0.01 else 0 end
        from (select b.*, row_number() over (partition by b.src order by b.ex - b.f desc, b.line_no) as rn, sum(b.f) over (partition by b.src) as sf
                from (select o.line_id as src, o.e, w.line_id, w.line_no, o.e * w.w / sum(w.w) over (partition by o.line_id) as ex, floor(o.e * w.w / sum(w.w) over (partition by o.line_id) * 100) / 100 as f
                        from lost o join live v on v.line_id = o.line_id and v.u = 0 cross join w) b) a)
    select coalesce(jsonb_agg(jsonb_build_object('line_id', g.line_id, 'amount', g.amount)), '[]'::jsonb), /*T13-5a was "v_exp - coalesce(sum(g.amount), 0)"*/v_exp - v_ask - coalesce(sum(g.amount), 0)/*<T13-5a*/ into v_take, v_loss
      from (select z.line_id, sum(z.amount) as amount from given z group by z.line_id having sum(z.amount) > 0) g;
    if jsonb_array_length(v_take) > 0 then
      v_sp := private.purchase_value_spread(p_company_id, v_inv.id, 'purchase_claim', v_id, v_take, 'expense', 1, v_date);
    end if;

    -- -------------------------------------------------------------- 1156, and the cents between the currency's share and the stock's
    v_worth := private.round_money(/*T13-5a was "v_net * v_rate"*/(v_net + v_frt) * v_rate/*<T13-5a*/);
    v_diff := /*T13-5a was "v_worth - v_goods"*/v_worth - v_goods - v_ask/*<T13-5a*/;
    v_bound := ceil((jsonb_array_length(v_rows) * ((case when v_credited then 0.02 else 0.01 end) * v_rate + 0.02) + 0.02/*T13-5a>*/ + case when v_with then 0.005 * v_rate else 0 end/*<T13-5a*/) * 100) / 100;
    if abs(v_diff) > v_bound and not v_credited then
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY', detail = jsonb_build_object('debit', v_worth, /*T13-5a was "'credit', v_goods,"*/'credit', v_goods + v_ask,/*<T13-5a*/ 'difference', v_diff, 'bound', v_bound)::text;
    end if;
    v_acc := private.mapped_account(p_company_id, v_inv.branch_id, 'supplier_claims');

    -- -------------------------------------------------------------- the numbers, one order everywhere: PRT (as purchase_return_post, before any entry), the journal's row, CLM last
    if v_outcome = 'accepted' and /*T13-5a was "v_net > 0"*/v_net + v_frt > 0/*<T13-5a*/ then
      insert into public.document_sequences (company_id, branch_id, doc_type, prefix) values (p_company_id, v_inv.branch_id, 'purchase_return', 'PRT') on conflict (company_id, branch_id, doc_type) do nothing;
      v_prt := private.next_number(p_company_id, v_inv.branch_id, 'purchase_return');
    end if;
    if v_worth > 0 or v_diff <> 0 or v_loss > 0 or (v_sp ->> 'inventory')::numeric > 0 or (v_sp ->> 'cogs')::numeric > 0 then
      perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_inv.branch_id and s.doc_type = 'journal' for update;
      v_number := private.next_number(p_company_id, v_inv.branch_id, 'clm');
      v_memo := 'مطالبة ' || v_number || ' - فاتورة ' || v_inv.number;
      select jsonb_agg(x.l || jsonb_build_object('currency', 'SDG', 'branch_id', v_inv.branch_id, 'memo', v_memo, case when x.dr > 0 then 'debit' else 'credit' end, abs(x.dr)) order by x.dr < 0, x.n) into v_jl
        from (values (1, jsonb_build_object('account_id', v_acc), v_worth), (2, jsonb_build_object('account_id', v_inv.transit_account_id), (v_sp ->> 'transit')::numeric),
                     (3, jsonb_build_object('account_key', 'inventory'), (v_sp ->> 'inventory')::numeric), (4, jsonb_build_object('account_key', 'cogs'), (v_sp ->> 'cogs')::numeric),
                     (5, jsonb_build_object('account_key', 'inventory_loss'), v_loss), (6, jsonb_build_object('account_id', v_inv.transit_account_id), - (v_goods + v_exp)),
                     (7, jsonb_build_object('account_key', case when abs(v_diff) > v_bound then 'cogs' else 'rounding' end), - v_diff)) x(n, l, dr) where x.dr <> 0;
      v_entry := private.post_journal(p_company_id, v_inv.branch_id, v_date, 'purchase_claim', v_id, v_memo, v_jl);
    else
      v_number := private.next_number(p_company_id, v_inv.branch_id, 'clm');
    end if;
    insert into public.purchase_claims (id, company_id, branch_id, invoice_id, supplier_id, number, claim_date, currency, exchange_rate, goods_amount, tax_amount, amount_base, open_amount, open_tax, open_base, status, notes,
                                        claims_account_id, client_request_id, request_hash, journal_entry_id, party_snapshot, created_at, created_by/*T13-5a>*/, includes_expenses, freight_amount, open_freight/*<T13-5a*/)
    values (v_id, p_company_id, v_inv.branch_id, v_inv.id, v_inv.supplier_id, v_number, v_date, v_inv.currency, v_rate, v_net, v_tax, v_worth, /*T13-5a was "v_net, case when v_net > 0 then v_tax else 0 end,
            case when v_net > 0 then v_worth else 0 end, case when v_net > 0 then 'open' else 'settled' end,"*/v_net + v_frt, case when v_net + v_frt > 0 then v_tax else 0 end,
            case when v_net + v_frt > 0 then v_worth else 0 end, case when v_net + v_frt > 0 then 'open' else 'settled' end,/*<T13-5a*/ v_notes, v_acc, v_req, v_hash, v_entry,
            (select private.supplier_party_snapshot(s) from public.suppliers s where s.company_id = p_company_id and s.id = v_inv.supplier_id), clock_timestamp(), v_uid/*T13-5a>*/, v_with, v_frt, v_frt/*<T13-5a*/);
    insert into public.purchase_claim_lines (company_id, claim_id, line_no, invoice_line_id, item_id, unit_id, base_unit_id, qty, factor, base_qty, reason, goods_base, expense_base, net, tax_amount)
    select p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'base_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
           (x ->> 'base_qty')::numeric, x ->> 'reason', (x ->> 'g')::numeric, (x ->> 'e')::numeric, (x ->> 'net')::numeric, (x ->> 'tax')::numeric
      from jsonb_array_elements(v_rows) x;
    perform private.order_line_refresh(p_company_id, v_inv.id);
    perform private.purchase_receipt_refresh(p_company_id, v_inv.id);
    perform private.audit_event(p_company_id, 'purchase_claim_post', 'purchase_claims', v_id, v_number,
      jsonb_build_object('invoice_id', v_inv.id, 'invoice_number', v_inv.number, 'lines', jsonb_array_length(v_rows), 'amount', /*T13-5a was "v_net, 'currency', v_inv.currency)"*/v_net + v_frt, 'currency', v_inv.currency) || case when v_with then jsonb_build_object('freight_amount', v_frt) else '{}'::jsonb end/*<T13-5a*/);
    if v_outcome <> 'open' and /*T13-5a was "v_net > 0"*/v_net + v_frt > 0/*<T13-5a*/ then
      perform private.purchase_claim_settlement_issue(p_company_id, v_id, v_outcome, /*T13-5a was "v_net,"*/v_net + v_frt,/*<T13-5a*/ v_date, v_ref, v_req, v_hash, v_prt);
    end if;
    select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = v_id;
  end if;

  -- ---------------------------------------------------------------- the answer (the replay's too)
  return jsonb_build_object('id', v_c.id, 'number', v_c.number, 'status', v_c.status, 'branch_id', v_c.branch_id, 'invoice_id', v_c.invoice_id, 'claim_date', v_c.claim_date, 'currency', v_c.currency,
      'exchange_rate', v_c.exchange_rate, 'amount', v_c.goods_amount + v_c.freight_amount, /*T13-5a>*/'includes_expenses', v_c.includes_expenses, /*<T13-5a*/'freight_amount', v_c.freight_amount, 'tax_amount', v_c.tax_amount, 'amount_base', v_c.amount_base,
      'open_amount', v_c.open_amount, 'open_tax', v_c.open_tax, 'entry_id', v_c.journal_entry_id,
      'lines', (select jsonb_agg(jsonb_build_object('line_no', l.line_no, 'invoice_line_id', l.invoice_line_id, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', trim_scale(l.qty), 'base_qty', trim_scale(l.base_qty),
                                                    'reason', l.reason, 'net', l.net, 'tax_amount', l.tax_amount) order by l.line_no)
                  from public.purchase_claim_lines l where l.company_id = p_company_id and l.claim_id = v_c.id),
      'split', (select jsonb_build_object('claimed', v_c.amount_base, 'to_transit', q.tr, 'to_inventory', q.iv, 'to_cogs', q.rc - q.iv,
                         'to_loss', (select sum(l.expense_base) from public.purchase_claim_lines l where l.company_id = p_company_id and l.claim_id = v_c.id)/*T13-5a>*/ * case when v_c.includes_expenses then 0 else 1 end/*<T13-5a*/ - q.tr - q.rc)
                  from (select coalesce(sum(s.transit_amount), 0) as tr, coalesce(sum(s.received_amount), 0) as rc,
                               coalesce((select sum(h.inventory_amount) from public.item_value_shifts h where h.company_id = p_company_id and h.source_type = 'purchase_claim' and h.source_id = v_c.id and not h.undo), 0) as iv
                          from public.purchase_cost_spreads s where s.company_id = p_company_id and s.source_type = 'purchase_claim' and s.source_id = v_c.id and not s.undo) q),
      'settlement', (select jsonb_build_object('id', s.id, 'line_no', s.line_no, 'outcome', s.outcome, 'status', s.status, 'amount', s.amount, 'purchase_return_id', s.purchase_return_id)
                       from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = v_c.id and s.client_request_id = v_c.client_request_id),
      'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id),
      -- the order awaits the lost goods again until someone closes it
      'warnings', (select coalesce(jsonb_agg(jsonb_build_object('code', 'ORDER_STILL_OPEN', 'line', null, 'detail', jsonb_build_object('order_id', o.id, 'number', o.number)) order by o.number), '[]'::jsonb)
                     from public.purchase_orders o
                    where o.company_id = p_company_id and o.status in ('draft', 'sent', 'partly_received') and v_c.status <> 'cancelled'
                      and o.id in (select ol.order_id from public.purchase_claim_lines l join public.purchase_invoice_lines il on il.company_id = l.company_id and il.id = l.invoice_line_id
                                     join public.purchase_order_lines ol on ol.company_id = il.company_id and ol.id = il.order_line_id
                                    where l.company_id = p_company_id and l.claim_id = v_c.id and ol.qty > ol.received_qty + ol.in_transit_qty)))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
