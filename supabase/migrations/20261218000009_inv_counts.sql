-- T003 Task 6: stock counts (physical inventory): PRD 03 §11, TRD 03 §5, rulings R17 / R19, owner decisions of the Task 6 brief.
-- New: tables stock_counts, stock_count_lines, stock_count_record_requests, stock_count_open_items; RPCs stock_count_start, stock_count_record, stock_count_submit,
-- stock_count_post, stock_count_cancel (the brief lists the first four; cancel is needed because a cancelled count must free its items).
-- No earlier function is redefined and no onboarding data changes: the permissions inventory.count and inventory.count.post exist since
-- T001 (owner, branch_manager: both; storekeeper: inventory.count), so there is no BACKFILL block; the db-upgrade job asserts the grants
-- and that no count exists after an upgrade.
-- Decisions:
--  A. States: in_progress -> submitted -> posted, and cancelled (from in_progress or submitted). EVERY transition is ONE status-conditional
--     UPDATE (update ... where status = <expected> returning); zero rows => DOCUMENT_NOT_DRAFT {status}. The update locks the document row
--     first. The lock order of every function here: document row -> (start and record only: the warehouse's claim advisory lock) ->
--     lock_items ascending -> (post) the fiscal period, FOR SHARE, taken by assert_period_open BEFORE the engine -> engine (item_costs,
--     balances) -> journal. No other function locks a count row and nothing that holds a period lock waits for an item lock, so no cycle
--     exists with sales, transfers or the opening-stock undo. A double post never posts twice. The count's quantities are base-unit quantities (the item's base unit: no unit key is accepted).
--  B. "Moves after started_at" = the stock_moves of the SAME warehouse, item and batch whose created_at (the engine's clock_timestamp,
--     taken under the item lock) is after the count's started_at: creation order, NOT the move date (a back-dated document created after the
--     start still counts, a document dated after but created before does not), transit moves and moves of other warehouses are another
--     key and never count. started_at is read AFTER the start has locked the items it snapshots (private.lock_items), so every move is
--     either committed before the snapshot (inside book_qty_at_start) or created after started_at (inside "moves after"); nothing falls
--     between. The snapshot reads ONLY the items it locked (an item that got its first balance row between the candidate read and the lock
--     is not on the sheet: the lazy line of stock_count_record, computed under the item lock, handles it; M-1 of the review). Difference = counted - (book_qty_at_start + moves after), computed INSIDE the posting transaction after lock_items
--     (never from a value read before the lock); the result is that the balance after the post is exactly the counted quantity.
--  C. The snapshot (start): one line per (item, batch) with a NON-ZERO balance in the warehouse within the scope: all stock items (kind
--     'all'), the items of a category and its sub-categories ('category'), or named items ('items': a named untracked item with no
--     stock is on the sheet with book 0, a named tracked item gets a line per batch with stock). A sheet is at most 2000 lines. An item
--     (or a batch) that is in scope but not on the sheet (it had no stock at the start, or the batch never existed in the book) can still
--     be counted: stock_count_record creates its line with book 0 computed under the item lock as balance now - moves after the start,
--     so a receipt that was in flight when the count started is inside the book, one after it is inside the moves after. An item outside
--     the scope is refused (item_id/out_of_scope). Batch-tracked items are counted per batch; a batch not in the book is a found stock
--     (a gain); expired batches are counted like any other (the expiry rule is for sales and transfers, the engine does not warn here).
--  D. (ruling R35) No (warehouse, item) may be on two OPEN counts (in_progress or submitted): a start whose sheet would hold an item that
--     is already on another open count of the warehouse is refused with VALIDATION_FAILED {field:'scope', code:'item_in_open_count',
--     item_id} (the lowest offending item id, so the answer is deterministic); stock_count_record refuses the same for a line created on
--     the fly ({line, field:'item_id', code:'item_in_open_count', item_id}). The database guarantee is the primary key of
--     stock_count_open_items (company_id, warehouse_id, item_id), which a count fills at start (its sheet's items) and at record (the
--     items of lines created on the fly) and empties at post and cancel; an advisory lock per warehouse makes the answer race-free (two
--     starts on overlapping scopes: exactly one wins, the other waits and is refused). Counts of one warehouse with disjoint items run in
--     parallel (a large warehouse is counted by several scoped counts); the formula stays correct because every line's difference is
--     computed against ITS OWN (warehouse, item, batch) key under the item lock, and no other count can move that key.
--     A sheet is at most 2000 lines: a start that would exceed it is refused first (too_many_lines {max: 2000}), before any lock or write.
--  E. A line left unrecorded means NOT COUNTED: no difference, no move. The counted quantity 0 is a count of zero. submit refuses a sheet with
--     nothing counted (lines/nothing_counted); post says how many lines were skipped (not_counted) and how many were unchanged / adjusted.
--  F. Money (R17 / R19). The engine's count_adjust move carries a NULL cost: a gain enters at the current average (at 0 with the ZERO_COST
--     warning when the item has no cost; the warning goes to the result), a loss leaves at the average. The document posts EXACTLY the
--     cost_amount the engine returns for each move: Dr inventory / Cr inventory_adjust for a gain, Dr inventory_adjust / Cr inventory for
--     a loss, ONE entry per count (source_type 'stock_count'), on the warehouse's branch, AGGREGATED (ruling R35): at most one Dr/Cr pair
--     for the total of the gains and one for the total of the losses, each amount the exact sum of the engine's cost_amounts of those
--     moves (so a count of 2000 valued differences posts: post_journal accepts 1000 lines); the per-item detail stays in the stock
--     moves (source_line_id) and the count lines. A count is on ONE warehouse and a warehouse belongs to ONE branch, so a count never
--     spans branches (two branches = two counts = two entries). A count with no value posts no entry (entry_id null). The engine posts its own stock_cost_diff / stock_rounding entries where its rules require them.
--     count_adjust is exempt from allow_negative_stock = false (engine rule, Task EN) because the difference is computed under the item
--     lock. A closed fiscal period refuses the post (PERIOD_CLOSED, the engine's code, checked before any write, also for a count
--     without differences); a cancel posts nothing and is allowed in a closed period.
--  G. Cost confidentiality: nothing in the count tables, results, errors or audit carries a cost figure (quantities, ids, counts only);
--     the cost lives where the engine put it (stock_move_costs, behind inventory.cost.view) and the entry is restricted automatically
--     (Task CC: it has an inventory_adjust / inventory line). A storekeeper without inventory.cost.view counts, records and submits by
--     quantity; a poster without it posts without seeing a value.
--  H. Scope (permission on every RPC; the warehouse's branch on every RPC): start, record, submit, cancel need inventory.count; post needs
--     inventory.count.post. No approval is required by the plan, so none is added. Reading: the warehouse's branch (the policies follow
--     can_access_branch).
--  I. request_id (T002-D): start takes it in the scope object (creation), record in the object form {request_id?, lines}. The replay lookup
--     follows authorization and the shape checks and precedes every state-dependent check; the caller's branch scope over the stored
--     document is checked before DUPLICATE (another user) and request_id/conflict (another payload). A replay writes nothing; a replay of
--     start after the count was posted or cancelled returns the stored count with its current status (it opens nothing). record is
--     idempotent by value (the last value wins) and its request log makes a retry after a NEWER value was recorded harmless.
--  J. Cancel: nothing was posted before the post, so a cancel moves nothing and posts nothing; the lines stay as a record; the reason
--     (optional, <= 400) is kept; a posted count cannot be cancelled (a mistaken post is corrected by a new count).
--  K. Limits: 2000 lines per sheet, 500 lines per record call, 2000 named items.
--  L. Cancel (M-4): in_progress needs inventory.count; a SUBMITTED count (waiting for the poster's review) needs inventory.count.post.

-- ================================================================ stock_counts
create table public.stock_counts (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  number            text not null,
  warehouse_id      uuid not null,
  branch_id         uuid not null,                       -- the warehouse's branch when the count started
  scope             jsonb not null check (jsonb_typeof(scope) = 'object'),   -- {kind:'all'} | {kind:'category', category_id} | {kind:'items', item_ids:[...]}
  status            text not null default 'in_progress' check (status in ('in_progress', 'submitted', 'posted', 'cancelled')),
  note              text check (note is null or char_length(note) <= 400),
  started_at        timestamptz not null,                -- clock_timestamp() after the snapshot's item locks: the instant "moves after" counts from
  started_by        uuid,
  client_request_id uuid,
  request_hash      text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  created_at        timestamptz not null default now(),
  created_by        uuid,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  submitted_at      timestamptz,
  submitted_by      uuid,
  posted_at         timestamptz,
  posted_by         uuid,
  cancelled_at      timestamptz,
  cancelled_by      uuid,
  cancel_reason     text check (cancel_reason is null or char_length(cancel_reason) <= 400),
  unique (company_id, id),
  unique (company_id, number),
  check (status <> 'in_progress' or (submitted_at is null and posted_at is null and cancelled_at is null)),
  check (status not in ('submitted', 'posted') or submitted_at is not null),
  check ((status = 'posted') = (posted_at is not null)),
  check ((status = 'cancelled') = (cancelled_at is not null)),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index stock_counts_warehouse_idx on public.stock_counts (company_id, warehouse_id, status);
create index stock_counts_branch_idx on public.stock_counts (company_id, branch_id, status);
create unique index stock_counts_request_uq on public.stock_counts (company_id, client_request_id) where client_request_id is not null;

-- ================================================================ stock_count_lines (quantities only)
create table public.stock_count_lines (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  count_id           uuid not null,
  line_no            int not null check (line_no >= 1),
  item_id            uuid not null,
  batch_id           uuid,
  book_qty_at_start  numeric(20, 6) not null,            -- base unit; may be negative (D2)
  counted_qty        numeric(20, 6) check (counted_qty is null or counted_qty >= 0),   -- null = not counted
  counted_by         uuid,
  counted_at         timestamptz,
  moves_after_qty    numeric(20, 6),                     -- set at the post: the moves of the key after started_at
  diff_qty           numeric(20, 6),                     -- set at the post: counted - (book + moves after); null = not counted
  unique (company_id, id),
  unique (company_id, count_id, line_no),
  unique nulls not distinct (company_id, count_id, item_id, batch_id),
  check ((counted_qty is null) = (counted_at is null)),
  foreign key (company_id, count_id) references public.stock_counts (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict
);
create index stock_count_lines_item_batch_idx on public.stock_count_lines (company_id, item_id, batch_id);

-- ================================================================ stock_count_record_requests (the replay log of stock_count_record)
create table public.stock_count_record_requests (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  count_id     uuid not null,
  request_id   uuid not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  recorded     int not null check (recorded >= 1),
  created_at   timestamptz not null default now(),
  created_by   uuid,
  unique (company_id, request_id),
  foreign key (company_id, count_id) references public.stock_counts (company_id, id) on delete restrict
);
create index stock_count_record_requests_count_idx on public.stock_count_record_requests (company_id, count_id);

-- ================================================================ stock_count_open_items (decision D: the database guarantee)
-- The items an OPEN count holds, one row per (warehouse, item): the primary key makes "an item on two open counts" impossible. Filled by
-- stock_count_start (the sheet's items) and stock_count_record (lines created on the fly), emptied by stock_count_post and stock_count_cancel.
create table public.stock_count_open_items (
  company_id   uuid not null references public.companies (id) on delete restrict,
  warehouse_id uuid not null,
  item_id      uuid not null,
  count_id     uuid not null,
  primary key (company_id, warehouse_id, item_id),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, count_id) references public.stock_counts (company_id, id) on delete restrict
);
create index stock_count_open_items_count_idx on public.stock_count_open_items (company_id, count_id);
create index stock_count_open_items_item_idx on public.stock_count_open_items (company_id, item_id);

-- ================================================================ RLS, grants, audit
do $$
declare t text;
begin
  foreach t in array array['stock_counts', 'stock_count_lines', 'stock_count_record_requests', 'stock_count_open_items'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()',
                   'audit_' || t, t);
  end loop;
end $$;

create policy stock_counts_select on public.stock_counts for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)));
-- lines and the request log follow the parent's visibility (the subquery runs under the caller's own RLS)
create policy stock_count_lines_select on public.stock_count_lines for select to authenticated
  using (exists (select 1 from public.stock_counts k where k.company_id = stock_count_lines.company_id and k.id = stock_count_lines.count_id));
create policy stock_count_open_items_select on public.stock_count_open_items for select to authenticated
  using (exists (select 1 from public.stock_counts k where k.company_id = stock_count_open_items.company_id and k.id = stock_count_open_items.count_id));
create policy stock_count_record_requests_select on public.stock_count_record_requests for select to authenticated
  using (exists (select 1 from public.stock_counts k where k.company_id = stock_count_record_requests.company_id and k.id = stock_count_record_requests.count_id));

-- ================================================================ stock_count_start
-- p_scope = {request_id?, note?, category_id? | item_ids?}: no scope key = all the stock of the warehouse. Takes the snapshot (decision C)
-- under the item locks. Result {id, number, status:'in_progress', warehouse_id, scope, started_at, lines, created, warnings:[]} (+ replayed:true).
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND (warehouse), DUPLICATE {field:'request_id'},
-- VALIDATION_FAILED {errors:[{field, code}]}: scope (invalid | conflict), scope.<key> (unknown), request_id (invalid | conflict), note,
-- category_id (invalid | not_found), item_ids (invalid | too_many_lines {max}), item_ids[i] (invalid | not_found | not_stock),
-- warehouse_id (transit | inactive), scope (too_many_lines {max}: the sheet would have more than 2000 lines, refused before any lock;
-- item_in_open_count {item_id}: the sheet holds an item that is on another open count of the warehouse, the lowest such item).
create or replace function public.stock_count_start(p_company_id uuid, p_warehouse_id uuid, p_scope jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_s jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_note text;
  v_cat uuid;
  v_ids uuid[];
  v_kind text := 'all';
  v_scope jsonb;
  v_el jsonb;
  v_i int := 0;
  v_wh public.warehouses%rowtype;
  v_prev public.stock_counts%rowtype;
  v_hash text;
  v_cats uuid[];
  v_cand uuid[];
  v_rows jsonb;
  v_n int;
  v_id uuid := gen_random_uuid();
  v_number text;
  v_started timestamptz;
  v_busy uuid;
begin
  perform private.authorize(p_company_id, 'inventory.count');

  -- ---------------------------------------------------------------- shape
  v_s := coalesce(p_scope, '{}'::jsonb);
  if jsonb_typeof(v_s) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_s) k loop
    if v_k not in ('request_id', 'note', 'category_id', 'item_ids') then
      v_errors := v_errors || jsonb_build_object('field', 'scope.' || v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_s -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(v_s -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (v_s ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(v_s -> 'note'), 'null') <> 'null' then
    if jsonb_typeof(v_s -> 'note') = 'string' and char_length(btrim(v_s ->> 'note')) <= 400 then
      v_note := nullif(btrim(v_s ->> 'note'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(v_s -> 'category_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(v_s -> 'category_id') <> 'string' then raise exception 'x'; end if;
      v_cat := (v_s ->> 'category_id')::uuid;
      v_kind := 'category';
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(v_s -> 'item_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_s -> 'item_ids') <> 'array' or jsonb_array_length(v_s -> 'item_ids') = 0 then
      v_errors := v_errors || jsonb_build_object('field', 'item_ids', 'code', 'invalid');
    elsif jsonb_array_length(v_s -> 'item_ids') > 2000 then
      v_errors := v_errors || jsonb_build_object('field', 'item_ids', 'code', 'too_many_lines', 'max', 2000);
    else
      v_ids := '{}';
      for v_el in select e from jsonb_array_elements(v_s -> 'item_ids') e loop
        begin
          if jsonb_typeof(v_el) <> 'string' then raise exception 'x'; end if;
          if not ((v_el #>> '{}')::uuid = any (v_ids)) then
            v_ids := v_ids || (v_el #>> '{}')::uuid;
          end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'item_ids[' || v_i || ']', 'code', 'invalid');
        end;
        v_i := v_i + 1;
      end loop;
      if v_kind = 'category' then
        v_errors := v_errors || jsonb_build_object('field', 'scope', 'code', 'conflict');
      else
        v_kind := 'items';
      end if;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the warehouse and its branch's scope
  select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = p_warehouse_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count', v_wh.branch_id);
  v_scope := case v_kind when 'category' then jsonb_build_object('kind', 'category', 'category_id', v_cat)
                         when 'items' then jsonb_build_object('kind', 'items', 'item_ids', (select jsonb_agg(u order by u) from unnest(v_ids) u))
                         else jsonb_build_object('kind', 'all') end;
  v_hash := md5(p_warehouse_id::text || (v_scope || jsonb_build_object('note', v_note))::text);

  -- ---------------------------------------------------------------- the replay, after the scope
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_count_start:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_counts k where k.company_id = p_company_id and k.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.count', v_prev.branch_id);
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_prev.id, 'number', v_prev.number, 'status', v_prev.status, 'warehouse_id', v_prev.warehouse_id,
        'scope', v_prev.scope, 'started_at', v_prev.started_at, 'created', false, 'replayed', true, 'warnings', '[]'::jsonb,
        'lines', (select count(*) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = v_prev.id));
    end if;
  end if;

  -- ---------------------------------------------------------------- what must hold now
  if v_wh.kind = 'transit' then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
  elsif not v_wh.is_active then
    v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
  end if;
  if v_kind = 'category' then
    if not exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_cat) then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
    end if;
  elsif v_kind = 'items' then
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_s -> 'item_ids') e loop
      select case when i.id is null then 'not_found' when i.kind <> 'stock' then 'not_stock' end into v_k
        from (select 1) q left join public.items i on i.company_id = p_company_id and i.id = (v_el #>> '{}')::uuid;
      if v_k is not null then
        v_errors := v_errors || jsonb_build_object('field', 'item_ids[' || v_i || ']', 'code', v_k);
      end if;
      v_i := v_i + 1;
    end loop;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the size of the sheet, refused before any lock or write (an unlocked estimate)
  if v_kind = 'category' then
    with recursive cat as (
      select c.id from public.item_categories c where c.company_id = p_company_id and c.id = v_cat
      union
      select c.id from public.item_categories c join cat on c.parent_id = cat.id where c.company_id = p_company_id)
    select array_agg(cat.id) into v_cats from cat;
  end if;
  select count(*) into v_n from (
    select 1 from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
     where sb.company_id = p_company_id and sb.warehouse_id = p_warehouse_id and sb.qty <> 0
       and (v_kind = 'all' or (v_kind = 'category' and i.category_id = any (v_cats)) or (v_kind = 'items' and i.id = any (v_ids)))
    union all
    select 1 from public.items i
     where v_kind = 'items' and i.company_id = p_company_id and i.id = any (v_ids) and not i.track_batches
       and not exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = p_warehouse_id
                                                                and sb.item_id = i.id and sb.qty <> 0)) q;
  if v_n > 2000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'too_many_lines', 'max', 2000)))::text;
  end if;

  -- ---------------------------------------------------------------- the warehouse's claim lock (starts and lines created on the fly queue on it)
  perform pg_advisory_xact_lock(hashtextextended('stock_count_open:' || p_company_id::text || ':' || p_warehouse_id::text, 0));

  -- ---------------------------------------------------------------- the snapshot: lock the candidate items (ascending), THEN read the clock and the balances
  -- of those items only (an item that is not in v_cand, e.g. one that got its first balance row meanwhile, is not on the sheet)
  select array_agg(distinct x.item_id) into v_cand from (
    select sb.item_id from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
     where sb.company_id = p_company_id and sb.warehouse_id = p_warehouse_id and sb.qty <> 0
       and (v_kind = 'all' or (v_kind = 'category' and i.category_id = any (v_cats)) or (v_kind = 'items' and i.id = any (v_ids)))
    union all
    select u from unnest(case when v_kind = 'items' then v_ids else '{}'::uuid[] end) u) x;
  perform private.lock_items(v_cand);
  v_started := clock_timestamp();

  select coalesce(jsonb_agg(jsonb_build_object('item_id', q.item_id, 'batch_id', q.batch_id, 'qty', q.qty) order by q.item_id, q.batch_id nulls first), '[]'::jsonb) into v_rows from (
    select sb.item_id, sb.batch_id, sb.qty from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
     where sb.company_id = p_company_id and sb.warehouse_id = p_warehouse_id and sb.qty <> 0 and sb.item_id = any (v_cand)
       and (v_kind = 'all' or (v_kind = 'category' and i.category_id = any (v_cats)) or (v_kind = 'items' and i.id = any (v_ids)))
    union all
    select i.id, null::uuid, 0::numeric from public.items i
     where v_kind = 'items' and i.company_id = p_company_id and i.id = any (v_ids) and not i.track_batches
       and not exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = p_warehouse_id
                                                                and sb.item_id = i.id and sb.qty <> 0)) q;
  v_n := jsonb_array_length(v_rows);
  if v_n > 2000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'too_many_lines', 'max', 2000)))::text;
  end if;

  -- ---------------------------------------------------------------- no item of the sheet may be on another open count (the lowest offending item)
  select o.item_id into v_busy from public.stock_count_open_items o
   where o.company_id = p_company_id and o.warehouse_id = p_warehouse_id
     and o.item_id in (select (x ->> 'item_id')::uuid from jsonb_array_elements(v_rows) x)
   order by o.item_id limit 1;
  if v_busy is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'scope', 'code', 'item_in_open_count', 'item_id', v_busy)))::text;
  end if;

  v_number := private.next_number(p_company_id, v_wh.branch_id, 'cnt');
  insert into public.stock_counts (id, company_id, number, warehouse_id, branch_id, scope, status, note, started_at, started_by, client_request_id,
                                   request_hash, created_by, updated_by)
  values (v_id, p_company_id, v_number, p_warehouse_id, v_wh.branch_id, v_scope, 'in_progress', v_note, v_started, auth.uid(), v_req, v_hash,
          auth.uid(), auth.uid());
  insert into public.stock_count_lines (company_id, count_id, line_no, item_id, batch_id, book_qty_at_start)
  select p_company_id, v_id, row_number() over (order by ord)::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'qty')::numeric
    from jsonb_array_elements(v_rows) with ordinality t(x, ord);
  insert into public.stock_count_open_items (company_id, warehouse_id, item_id, count_id)
  select distinct p_company_id, p_warehouse_id, (x ->> 'item_id')::uuid, v_id from jsonb_array_elements(v_rows) x;
  perform private.audit_event(p_company_id, 'stock_count_start', 'stock_counts', v_id, v_number,
    jsonb_build_object('warehouse_id', p_warehouse_id, 'scope', v_scope, 'lines', v_n));

  return jsonb_build_object('id', v_id, 'number', v_number, 'status', 'in_progress', 'warehouse_id', p_warehouse_id, 'scope', v_scope,
                            'started_at', v_started, 'created', true, 'lines', v_n, 'warnings', '[]'::jsonb);
end $$;
revoke execute on function public.stock_count_start(uuid, uuid, jsonb) from public, anon;
grant execute on function public.stock_count_start(uuid, uuid, jsonb) to authenticated;

-- ================================================================ stock_count_record
-- p_lines = [{item_id, batch_id?, counted_qty}] or {request_id?, lines:[...]}: cumulative, the last value wins (also inside one call).
-- counted_qty is in the item's BASE unit (0 <= q, at most 6 decimals); 0 is a count of zero. An item or batch in scope that is not on the
-- sheet gets its line here (decision C). Result {id, number, status:'in_progress', recorded, lines_counted, lines_total, warnings:[]}
-- (+ replayed:true). Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: lines (invalid | too_many_lines {max}), request_id
-- (invalid | conflict), count (too_many_lines {max}), unknown keys, and per line {line, field}: item_id (required | invalid | not_found |
-- not_stock | out_of_scope | item_in_open_count {item_id}: another open count of the warehouse holds the item), batch_id (BATCH_REQUIRED |
-- not_tracked | not_found | invalid), counted_qty (required | invalid).
create or replace function public.stock_count_record(p_company_id uuid, p_count_id uuid, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_arr jsonb;
  v_el jsonb;
  v_i int := 0;
  v_txt text;
  v_md5 text;
  v_pre public.stock_counts%rowtype;
  v_cur public.stock_counts%rowtype;
  v_prevreq public.stock_count_record_requests%rowtype;
  v_replay boolean := false;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_batch uuid;
  v_cats uuid[];
  v_final jsonb := '{}'::jsonb;        -- 'item:batch' -> {item_id, batch_id, qty}
  v_key text;
  v_e jsonb;
  v_new uuid[];
  v_book numeric;
  v_next int;
  v_exists boolean;
  v_n int := 0;
  v_recorded int;
  v_n0 int;
begin
  perform private.authorize(p_company_id, 'inventory.count');

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_lines) = 'array' then
    v_arr := p_lines;
  elsif jsonb_typeof(p_lines) = 'object' and (p_lines ? 'lines' or p_lines ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_lines) k loop
      if v_k not in ('lines', 'request_id') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_lines -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_lines -> 'request_id') <> 'string' then raise exception 'x'; end if;
        v_req := (p_lines ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_arr := p_lines -> 'lines';
  end if;
  if jsonb_typeof(v_arr) is distinct from 'array' or jsonb_array_length(v_arr) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_arr) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 500)))::text;
  end if;
  for v_el in select e from jsonb_array_elements(v_arr) e loop
    v_i := v_i + 1;
    if jsonb_typeof(v_el) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_el) k loop
      if v_k not in ('item_id', 'batch_id', 'counted_qty') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_el -> 'item_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(v_el -> 'item_id') <> 'string' then raise exception 'x'; end if;
        perform (v_el ->> 'item_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(v_el -> 'batch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_el -> 'batch_id') <> 'string' then raise exception 'x'; end if;
        perform (v_el ->> 'batch_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
      end;
    end if;
    v_txt := case when jsonb_typeof(v_el -> 'counted_qty') in ('number', 'string') then v_el ->> 'counted_qty' end;
    if coalesce(jsonb_typeof(v_el -> 'counted_qty'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'required');
    elsif v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'invalid');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_md5 := md5(p_count_id::text || v_arr::text);

  select * into v_pre from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope, before any state-dependent check
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_count_record:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prevreq from public.stock_count_record_requests q where q.company_id = p_company_id and q.request_id = v_req;
    if found then
      -- the stored request's count may belong to another branch: the caller's scope over it comes first
      perform private.authorize(p_company_id, 'inventory.count', (select k.branch_id from public.stock_counts k where k.company_id = p_company_id and k.id = v_prevreq.count_id));
      if v_prevreq.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prevreq.count_id <> p_count_id or v_prevreq.request_hash is distinct from v_md5 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_recorded := v_prevreq.recorded;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row first (record, submit, post and cancel queue on it)
    select * into v_cur from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id for update;
    if v_cur.status <> 'in_progress' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_cur.branch_id <> v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.count', v_cur.branch_id);
    end if;
    if v_cur.scope ->> 'kind' = 'category' then
      with recursive cat as (
        select c.id from public.item_categories c where c.company_id = p_company_id and c.id = (v_cur.scope ->> 'category_id')::uuid
        union
        select c.id from public.item_categories c join cat on c.parent_id = cat.id where c.company_id = p_company_id)
      select array_agg(cat.id) into v_cats from cat;
    end if;

    -- -------------------------------------------------------------- the lines against the items, the scope and the batches
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_arr) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_batch := null;
      select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_el ->> 'item_id')::uuid;
      v_itemf := found;
      if not v_itemf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
      elsif v_item.kind <> 'stock' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
        v_itemf := false;
      elsif not (v_cur.scope ->> 'kind' = 'all'
                 or (v_cur.scope ->> 'kind' = 'category' and v_item.category_id = any (v_cats))
                 or (v_cur.scope ->> 'kind' = 'items' and (v_cur.scope -> 'item_ids') ? v_item.id::text)) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'out_of_scope');
        v_itemf := false;
      end if;
      if v_itemf then
        if coalesce(jsonb_typeof(v_el -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        else
          select b.id into v_batch from public.batches b
           where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_el ->> 'batch_id')::uuid;
          if v_batch is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
        end if;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        -- the last value wins, also inside one call
        v_final := v_final || jsonb_build_object(v_item.id::text || ':' || coalesce(v_batch::text, ''),
                     jsonb_build_object('item_id', v_item.id, 'batch_id', v_batch, 'qty', (v_el ->> 'counted_qty')::numeric, 'line', v_i));
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- lines that are not on the sheet: lock their items (ascending), then book = balance now - moves after the start
    select array_agg(distinct (f.value ->> 'item_id')::uuid) into v_new from jsonb_each(v_final) f
     where not exists (select 1 from public.stock_count_lines l
                        where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (f.value ->> 'item_id')::uuid
                          and l.batch_id is not distinct from (f.value ->> 'batch_id')::uuid);
    if v_new is not null then
      -- (decision D) an item that gets its first line here is held by this count: the warehouse's claim lock, refuse the items another open
      -- count holds (each on its line), then hold them; only then the item locks
      perform pg_advisory_xact_lock(hashtextextended('stock_count_open:' || p_company_id::text || ':' || v_cur.warehouse_id::text, 0));
      for v_e in select f.value from jsonb_each(v_final) f
                  where exists (select 1 from public.stock_count_open_items o
                                 where o.company_id = p_company_id and o.warehouse_id = v_cur.warehouse_id
                                   and o.item_id = (f.value ->> 'item_id')::uuid and o.count_id <> p_count_id)
                  order by (f.value ->> 'line')::int loop
        v_errors := v_errors || jsonb_build_object('line', (v_e ->> 'line')::int, 'field', 'item_id', 'code', 'item_in_open_count', 'item_id', v_e ->> 'item_id');
      end loop;
      if jsonb_array_length(v_errors) > 0 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
      end if;
      insert into public.stock_count_open_items (company_id, warehouse_id, item_id, count_id)
      select p_company_id, v_cur.warehouse_id, u, p_count_id from unnest(v_new) u
      on conflict (company_id, warehouse_id, item_id) do nothing;
      perform private.lock_items(v_new);
    end if;
    select coalesce(max(l.line_no), 0) into v_next from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id;
    for v_e in select f.value from jsonb_each(v_final) f
                order by (f.value ->> 'item_id'), (f.value ->> 'batch_id') nulls first loop
      select true into v_exists from public.stock_count_lines l
       where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (v_e ->> 'item_id')::uuid
         and l.batch_id is not distinct from (v_e ->> 'batch_id')::uuid;
      if v_exists is true then
        update public.stock_count_lines l set counted_qty = (v_e ->> 'qty')::numeric, counted_by = auth.uid(), counted_at = now()
         where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (v_e ->> 'item_id')::uuid
           and l.batch_id is not distinct from (v_e ->> 'batch_id')::uuid;
      else
        if v_next >= 2000 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'count', 'code', 'too_many_lines', 'max', 2000)))::text;
        end if;
        select coalesce((select sum(sb.qty) from public.stock_balances sb
                          where sb.company_id = p_company_id and sb.warehouse_id = v_cur.warehouse_id and sb.item_id = (v_e ->> 'item_id')::uuid
                            and sb.batch_id is not distinct from (v_e ->> 'batch_id')::uuid), 0)
             - coalesce((select sum(m.qty) from public.stock_moves m
                          where m.company_id = p_company_id and m.warehouse_id = v_cur.warehouse_id and m.item_id = (v_e ->> 'item_id')::uuid
                            and m.batch_id is not distinct from (v_e ->> 'batch_id')::uuid and m.created_at > v_cur.started_at), 0)
          into v_book;
        v_next := v_next + 1;
        insert into public.stock_count_lines (company_id, count_id, line_no, item_id, batch_id, book_qty_at_start, counted_qty, counted_by, counted_at)
        values (p_company_id, p_count_id, v_next, (v_e ->> 'item_id')::uuid, (v_e ->> 'batch_id')::uuid, v_book, (v_e ->> 'qty')::numeric, auth.uid(), now());
      end if;
      v_exists := null;
      v_n := v_n + 1;
    end loop;
    v_recorded := v_n;
    if v_req is not null then
      insert into public.stock_count_record_requests (company_id, count_id, request_id, request_hash, recorded, created_by)
      values (p_company_id, p_count_id, v_req, v_md5, v_recorded, auth.uid());
    end if;
    perform private.audit_event(p_company_id, 'stock_count_record', 'stock_counts', p_count_id, v_cur.number,
      jsonb_build_object('recorded', v_recorded, 'request_id', v_req));
  else
    select * into v_cur from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  end if;

  return jsonb_build_object('id', p_count_id, 'number', v_cur.number, 'status', v_cur.status, 'recorded', v_recorded,
    'lines_counted', (select count(*) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id and l.counted_qty is not null),
    'lines_total', (select count(*) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_count_record(uuid, uuid, jsonb) from public, anon;
grant execute on function public.stock_count_record(uuid, uuid, jsonb) to authenticated;

-- ================================================================ stock_count_submit
-- in_progress -> submitted; the sheet needs at least one counted line. Result {id, number, status:'submitted', lines_total, counted, not_counted}.
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- VALIDATION_FAILED {errors:[{field:'lines', code:'nothing_counted'}]}.
create or replace function public.stock_count_submit(p_company_id uuid, p_count_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_pre public.stock_counts%rowtype;
  v_doc public.stock_counts%rowtype;
  v_status text;
  v_total int;
  v_counted int;
begin
  perform private.authorize(p_company_id, 'inventory.count');
  select * into v_pre from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count', v_pre.branch_id);

  update public.stock_counts k
     set status = 'submitted', submitted_at = now(), submitted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where k.company_id = p_company_id and k.id = p_count_id and k.status = 'in_progress'
  returning * into v_doc;
  if not found then
    select k.status into v_status from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  if v_doc.branch_id <> v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.count', v_doc.branch_id);
  end if;
  select count(*), count(l.counted_qty) into v_total, v_counted from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = v_doc.id;
  if v_counted = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'nothing_counted')))::text;
  end if;
  perform private.audit_event(p_company_id, 'stock_count_submit', 'stock_counts', v_doc.id, v_doc.number,
    jsonb_build_object('lines', v_total, 'counted', v_counted));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'submitted', 'lines_total', v_total, 'counted', v_counted,
                            'not_counted', v_total - v_counted);
end $$;
revoke execute on function public.stock_count_submit(uuid, uuid) from public, anon;
grant execute on function public.stock_count_submit(uuid, uuid) to authenticated;

-- ================================================================ stock_count_post
-- submitted -> posted (inventory.count.post). Per counted line, under the item locks: difference = counted - (book + moves after started_at)
-- (decision B); a non-zero difference is a count_adjust move (null cost: the engine's average) and the document posts EXACTLY the engine's
-- cost_amount, aggregated: ONE entry for the count with at most one Dr inventory / Cr inventory_adjust pair for the gains' total and one
-- Dr inventory_adjust / Cr inventory pair for the losses' total (decision F, ruling R35). A line not counted
-- is skipped. Result {id, number, status:'posted', entry_id, lines_total, counted, not_counted, unchanged, adjusted,
-- lines:[{line_id, line_no, item_id, batch_id, book_qty, moves_after_qty, counted_qty, diff_qty}] (adjusted lines only), warnings:[{code, line, detail}]};
-- quantities only, no cost figure. Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status}, PERIOD_CLOSED {date}, and what the engine raises (VALIDATION_FAILED from a changed item, ...): everything undone.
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
revoke execute on function public.stock_count_post(uuid, uuid) from public, anon;
grant execute on function public.stock_count_post(uuid, uuid) to authenticated;

-- ================================================================ stock_count_cancel
-- in_progress or submitted -> cancelled; moves and posts nothing (decision J); releases the count's items. In_progress needs inventory.count,
-- a submitted count inventory.count.post (decision L). p_reason optional, at most 400 characters.
-- Result {id, number, status:'cancelled'}. Errors: INSUFFICIENT_PERMISSION (also a submitted count without inventory.count.post), BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status}, VALIDATION_FAILED {field:'reason', code:'invalid'}.
create or replace function public.stock_count_cancel(p_company_id uuid, p_count_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text;
  v_pre public.stock_counts%rowtype;
  v_doc public.stock_counts%rowtype;
  v_status text;
begin
  perform private.authorize(p_company_id, 'inventory.count');
  v_reason := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:] ]+|[[:space:] ]+$', '', 'g'), '');
  if char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count', v_pre.branch_id);

  update public.stock_counts k
     set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason, updated_at = now(), updated_by = auth.uid()
   where k.company_id = p_company_id and k.id = p_count_id and k.status in ('in_progress', 'submitted')
  returning * into v_doc;
  if not found then
    select k.status into v_status from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  if v_doc.branch_id <> v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.count', v_doc.branch_id);
  end if;
  -- (decision L) a count that was submitted (waiting for the poster's review) is cancelled by a poster only; refused => the update is undone
  if v_doc.submitted_at is not null then
    perform private.authorize(p_company_id, 'inventory.count.post', v_doc.branch_id);
  end if;
  delete from public.stock_count_open_items o where o.company_id = p_company_id and o.count_id = v_doc.id;
  perform private.audit_event(p_company_id, 'stock_count_cancel', 'stock_counts', v_doc.id, v_doc.number,
    jsonb_build_object('was_submitted', v_doc.submitted_at is not null, 'reason', v_reason));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'cancelled');
end $$;
revoke execute on function public.stock_count_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.stock_count_cancel(uuid, uuid, text) to authenticated;
