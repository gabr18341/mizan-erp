-- T003 Task 7: stock write-offs (damage, expiry, loss): PRD 03 §12, TRD 03 §5, rulings R17 / R19.
-- New: tables stock_adjustments, stock_adjustment_lines; RPC stock_adjustment_post. No earlier function is redefined and no onboarding data
-- changes: the permission inventory.adjust exists since T001 (owner, branch_manager), so there is no BACKFILL block; the db-upgrade job
-- asserts the grants and that no write-off exists after an upgrade.
-- Decisions:
--  A. Lifecycle: the plan lists ONE RPC, stock_adjustment_post, so a write-off is a document posted AT ONCE (status 'posted', the only value
--     the check admits). There is no draft and NO cancel / reversal: the plan does not ask for either, so none is built (a mistaken
--     write-off is corrected by a stock count or a receipt). There is therefore no status transition to race; the double-submit guard is request_id.
--  B. Payload {request_id?, warehouse_id, reason ('expired'|'damaged'|'lost'|'other'), note?, lines:[{item_id, unit_id, qty, batch_id?,
--     reason?, note?}]}. The reason is mandatory: the document reason applies to every line and a line may override it with its own; the
--     EFFECTIVE reason of every line is stored on the line. At most 200 lines (too_many_lines {max}) refused before any work. The same
--     (item, batch) may appear on several lines (separate reasons); lines are processed in (item, batch, line_no) order.
--  C. Units: unit_id is one of the item's units and qty is in it; the server converts (base_qty = qty x factor, as transfers do) and
--     stores unit, factor, qty and base_qty. Quantities have at most 6 decimals.
--  D. Batches: a batch-tracked item names its batch (BATCH_REQUIRED otherwise); the batch written off is the batch named (no FEFO). The
--     engine applies EXPIRED_BATCH to sale and transfer_out only, so an expired batch leaves by a write-off under both
--     expired_batch_policy values with no warning: a write-off is exactly how expired stock leaves.
--  E. Stock rules are the engine's, unchanged: a write-off is NOT exempt from allow_negative_stock = false (INSUFFICIENT_STOCK passes
--     through, everything undone); otherwise it may go below zero with the NEGATIVE_STOCK warning. An inactive item with stock can be
--     written off; a service item, the transit warehouse and an inactive warehouse cannot.
--  F. Money (R17). Every line is a write_off move; the document posts EXACTLY the cost_amount the engine returns: ONE entry (source_type
--     'stock_adjustment') on the warehouse's branch, Dr inventory_loss (5113) / Cr inventory (1141), the aggregated total (two lines
--     whatever the number of document lines). No value (an item without a cost) => no entry (entry_id null). The engine posts its own
--     stock_rounding / stock_cost_diff entries where its rules require. Lock order: document row -> lock_items ascending -> fiscal period
--     (assert_period_open, FOR SHARE) -> engine (item_costs, balances) -> journal. A closed period => PERIOD_CLOSED, nothing written.
--  G. Cost confidentiality: no cost figure in the tables, results, errors or audit (quantities, ids, counts only); the cost lives in
--     stock_move_costs (inventory.cost.view) and the entry is restricted automatically (Task CC: 5113 / 1141 lines). A member without
--     inventory.cost.view posts by quantity and reason.
--  H. Scope: inventory.adjust, and the warehouse's branch. Reading follows can_access_branch. NO approval is required by the plan, so none is added.
--  I. request_id (T002-D): in the payload; the replay lookup follows authorization, the shape checks and the branch scope and precedes every
--     state-dependent check; another user => DUPLICATE {field:'request_id'}, another payload => request_id/conflict. A replay writes nothing
--     and returns the stored document (warnings are not stored: replayed results carry none).

-- ================================================================ stock_adjustments
create table public.stock_adjustments (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  number            text not null,
  warehouse_id      uuid not null,
  branch_id         uuid not null,                       -- the warehouse's branch
  reason            text not null check (reason in ('expired', 'damaged', 'lost', 'other')),
  status            text not null default 'posted' check (status = 'posted'),
  note              text check (note is null or char_length(note) <= 400),
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  posted_at         timestamptz not null default now(),
  created_at        timestamptz not null default now(),
  created_by        uuid,
  unique (company_id, id),
  unique (company_id, number),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index stock_adjustments_warehouse_idx on public.stock_adjustments (company_id, warehouse_id);
create index stock_adjustments_branch_idx on public.stock_adjustments (company_id, branch_id);
create unique index stock_adjustments_request_uq on public.stock_adjustments (company_id, client_request_id) where client_request_id is not null;

-- ================================================================ stock_adjustment_lines (quantities only)
create table public.stock_adjustment_lines (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  adjustment_id uuid not null,
  line_no       int not null check (line_no >= 1),
  item_id       uuid not null,
  batch_id      uuid,
  unit_id       uuid not null,
  factor        numeric(20, 6) not null check (factor > 0),
  qty           numeric(20, 6) not null check (qty > 0),
  base_qty      numeric(20, 6) not null check (base_qty > 0),
  reason        text not null check (reason in ('expired', 'damaged', 'lost', 'other')),
  note          text check (note is null or char_length(note) <= 400),
  unique (company_id, id),
  unique (company_id, adjustment_id, line_no),
  foreign key (company_id, adjustment_id) references public.stock_adjustments (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict,
  foreign key (company_id, item_id, unit_id) references public.item_units (company_id, item_id, unit_id) on delete restrict
);
create index stock_adjustment_lines_item_batch_idx on public.stock_adjustment_lines (company_id, item_id, batch_id);
create index stock_adjustment_lines_item_unit_idx on public.stock_adjustment_lines (company_id, item_id, unit_id);

-- ================================================================ RLS, grants, audit
do $$
declare t text;
begin
  foreach t in array array['stock_adjustments', 'stock_adjustment_lines'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()',
                   'audit_' || t, t);
  end loop;
end $$;

create policy stock_adjustments_select on public.stock_adjustments for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)));
create policy stock_adjustment_lines_select on public.stock_adjustment_lines for select to authenticated
  using (exists (select 1 from public.stock_adjustments a where a.company_id = stock_adjustment_lines.company_id and a.id = stock_adjustment_lines.adjustment_id));

-- ================================================================ stock_adjustment_post
-- Result {id, number, status:'posted', warehouse_id, reason, entry_id (null when nothing has a value), created,
-- lines:[{line_id, line_no, item_id, batch_id, unit_id, qty, base_qty, reason}], warnings:[{code, line, detail}]} (+ replayed:true); no cost figure.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {permission}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY,
-- DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: adjustment (invalid), unknown keys (unknown), lines (invalid |
-- too_many_lines {max}), warehouse_id (required | invalid | not_found | transit | inactive), reason (required | invalid), note (invalid),
-- request_id (invalid | conflict), per line {line, field}: item_id (required | invalid | not_found | not_stock), unit_id (required | invalid |
-- not_found), qty (invalid), batch_id (BATCH_REQUIRED | not_tracked | not_found | invalid), reason (invalid), note (invalid), line (invalid);
-- and what the engine raises: INSUFFICIENT_STOCK, PERIOD_CLOSED {date}.
create or replace function public.stock_adjustment_post(p_company_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_note text;
  v_reason text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_prev public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_lreason text;
  v_lnote text;
  v_n0 int;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_replay boolean := false;
  v_number text;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_loss numeric := 0;
  v_entry uuid;
  v_jl jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.adjust');

  -- ---------------------------------------------------------------- shape
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('request_id', 'warehouse_id', 'reason', 'note', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_adjustment -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_adjustment ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  v_lines := p_adjustment -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the warehouse and its branch's scope
  if jsonb_typeof(p_adjustment -> 'warehouse_id') = 'string' then
    begin
      select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_adjustment ->> 'warehouse_id')::uuid;
      v_whf := found;
    exception when others then
      v_whf := false;
    end;
  end if;
  if v_whf then
    perform private.authorize(p_company_id, 'inventory.adjust', v_wh.branch_id);
  end if;
  v_hash := md5((p_adjustment - 'request_id')::text);

  -- ---------------------------------------------------------------- the replay, after the scope
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_post:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.adjust', v_prev.branch_id);
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the header
    if v_whf then
      if v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_adjustment -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'warehouse_id') <> 'string' or (p_adjustment ->> 'warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'reason'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'reason') = 'string' and (p_adjustment ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
      v_reason := p_adjustment ->> 'reason';
    else
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_adjustment -> 'note') = 'string' and char_length(btrim(p_adjustment ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_adjustment ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_lreason := v_reason; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'reason', 'note') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'item_id') <> 'string' then raise exception 'x'; end if;
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid;
          v_itemf := found;
          if not v_itemf then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            v_itemf := false;
          end if;
        exception when others then
          v_itemf := false;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
        end;
      end if;
      -- unit (one of the item's units)
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'unit_id') <> 'string' then raise exception 'x'; end if;
          v_unit := (v_line ->> 'unit_id')::uuid;
          if v_itemf then
            select iu.factor into v_factor from public.item_units iu
             where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
            if v_factor is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
            end if;
          end if;
        exception when others then
          v_unit := null;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
        end;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- batch
      if v_itemf then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        else
          begin
            if jsonb_typeof(v_line -> 'batch_id') <> 'string' then raise exception 'x'; end if;
            select b.id into v_batch from public.batches b
             where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
            if v_batch is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
            end if;
          exception when others then
            v_batch := null;
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          end;
        end if;
      end if;
      -- the line's own reason (optional override)
      if coalesce(jsonb_typeof(v_line -> 'reason'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'reason') = 'string' and (v_line ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
          v_lreason := v_line ->> 'reason';
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reason', 'code', 'invalid');
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', v_factor,
                                               'qty', v_qty, 'base_qty', v_base, 'reason', v_lreason, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the document (its row is the first lock), then the items ascending
    v_number := private.next_number(p_company_id, v_wh.branch_id, 'adj');
    insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, note, client_request_id, request_hash, posted_at, created_by)
    values (p_company_id, v_number, v_wh.id, v_wh.branch_id, v_reason, v_note, v_req, v_hash, v_at, auth.uid())
    returning * into v_doc;
    insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
    select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
           (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'reason', x ->> 'note'
      from jsonb_array_elements(v_rows) x;

    select array_agg(distinct l.item_id) into v_items from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
    perform private.lock_items(v_items);
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
    perform private.assert_period_open(p_company_id, v_date);

    for r in select l.* from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
                'write_off', 'stock_adjustment', v_doc.id, r.id, v_at);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_loss := v_loss - (v_mv ->> 'cost_amount')::numeric;
    end loop;

    -- ONE entry: exactly the engine's cost_amounts, aggregated (two lines whatever the number of document lines)
    if v_loss > 0 then
      v_jl := jsonb_build_array(
        jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.branch_id, 'debit', v_loss, 'memo', 'إتلاف وهالك مخزون'),
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_loss, 'memo', 'إتلاف وهالك مخزون'));
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_adjustment', v_doc.id, 'إتلاف مخزون ' || v_doc.number, v_jl);
    end if;
    perform private.audit_event(p_company_id, 'stock_adjustment_post', 'stock_adjustments', v_doc.id, v_doc.number,
      jsonb_build_object('reason', v_doc.reason, 'lines', jsonb_array_length(v_rows), 'entry_id', v_entry));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_adjustment' and e.source_id = v_doc.id;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'posted', 'warehouse_id', v_doc.warehouse_id, 'reason', v_doc.reason,
    'entry_id', v_entry, 'created', not v_replay,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', v_warn)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_adjustment_post(uuid, jsonb) from public, anon;
grant execute on function public.stock_adjustment_post(uuid, jsonb) to authenticated;
