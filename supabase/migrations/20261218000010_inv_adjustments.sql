-- T003 Task 7: stock write-offs (damage, expiry, loss): PRD 03 §12, TRD 03 §5, rulings R17 / R19, owner decisions O15 / O16.
-- New: tables stock_adjustments, stock_adjustment_lines, stock_adjustment_line_costs (the cost-bearing table); RPCs stock_adjustment_save_draft,
-- stock_adjustment_cancel, stock_adjustment_post (the approval), stock_adjustment_reverse. Earlier files touched in place (all unapplied): the
-- stock engine gains ONE inbound move type, write_off_reversal (migration 04), and stock_transfer_receive the owner exception (migration 07).
-- No onboarding data changes: the permissions inventory.transfer (drafting) and inventory.adjust (approving) exist since T001 / Task 5, so there
-- is no BACKFILL block; the db-upgrade job asserts the grants and that no write-off exists after an upgrade.
-- Decisions:
--  A. Lifecycle (owner O15): draft -> posted -> reversed; a draft can be cancelled (draft -> cancelled). save_draft creates or (with id) replaces
--     a draft; post is the approval and the only step that moves stock; reverse makes a SEPARATE reversal document (kind 'reversal',
--     reverses_id -> the original, the original gets reversed_by_id and the status 'reversed'). Every transition is a status-conditional
--     UPDATE ... WHERE status = <expected> RETURNING under the document's row lock; zero rows => DOCUMENT_NOT_DRAFT {status}.
--  B. Drafting permission: inventory.transfer, the permission of stock_transfer_save_draft (owner, branch_manager, storekeeper), plus
--     branch access to the warehouse; it also guards cancel, post and reverse as the entry permission, so a storekeeper drafts and
--     cancels. Approving needs inventory.adjust (owner, branch_manager), see E. No new permission, no backfill.
--  C. Payload {id?, request_id?, warehouse_id, reason ('expired'|'damaged'|'lost'|'other'), note?, lines:[{item_id, unit_id?, qty, batch_id?,
--     reason?, note?}]}. The reason is mandatory; a line may override it; the EFFECTIVE reason is stored on each line; a note (line or
--     document) is required when the effective reason is 'other'. unit_id is optional: the item's base unit. At most 200 lines
--     (too_many_lines {max}) before any work. Quantities have at most 6 decimals; the server converts to the base unit (base_qty = qty x
--     factor) and stores unit, factor, qty and base_qty. A batch-tracked item names its batch (BATCH_REQUIRED); no FEFO. The same (item,
--     batch) may repeat on several lines. UUIDs are checked with a regular expression: no per-line exception block (no subtransactions).
--  D. Stock is judged at POST time, never at draft time: the engine's rules are unchanged (a write-off is NOT exempt from
--     allow_negative_stock = false: INSUFFICIENT_STOCK passes through and everything is undone; otherwise NEGATIVE_STOCK warning). The
--     engine applies EXPIRED_BATCH to sale and transfer_out only, so an expired batch leaves by a write-off under both policies.
--     An inactive item with stock can be written off; a service item, the transit warehouse and an inactive warehouse cannot.
--  E. Approval (maker-checker, O15 / O16) for post and for reverse. The approver holds inventory.adjust, covers the warehouse's branch and
--     is not a maker. Makers: for POST every member who created or edited the draft (makers uuid[], created_by never changes, updated_by
--     is the last editor); for REVERSE everyone involved in the original, see E3. Two ways: (a) no token: the caller is the approver
--     (inventory.adjust, branch, not a maker); (b) p_approval {token}: a token of approval_request_v2 issued by such an approver, bound to
--     {"type":"stock_write_off","id":"<the document>","reason":"post-v<n>"|"reverse"} (post-v<n>: see E2; for a reverse the id is the ORIGINAL document), verified
--     with private.verify_approval(..., p_context). No valid approval, a maker's own token or a maker calling alone => APPROVAL_REQUIRED
--     {reason:'write_off' | 'write_off_reversal'}; the approver not covering the branch => INVALID_APPROVER {reason:'approver_branch'};
--     an unknown / used / expired / unauthorised / wrongly bound token => INVALID_APPROVER (no detail).
--     OWNER EXCEPTION (O16): a caller whose company role is `owner` may post a draft he made with no other approver, and approve a
--     reversal whatever his involvement (E3); the audit event records self_approved: true when he was involved. Only the role owner; a
--     branch_manager never self-approves. The exception applies only to the owner's OWN SESSION (no token supplied, m-3).
--  E2. An approval covers the content the approver saw (R37 I-1, R38 I-2). stock_adjustments.version (starts at 1) goes up by one on every save
--     that CHANGES content (warehouse, reason, note or lines; compared through a normalised md5 content_hash, so an IDENTICAL save changes
--     nothing: no version, no new maker, no audit row). POST: (a) with a token, the token carries the version the approver saw: it must be
--     bound to {"type":"stock_write_off","id":"<document>","reason":"post-v<n>"} where n is the draft's CURRENT version, read under the
--     document row lock; the RPC builds that context itself (the caller does not choose the version) and verifies and consumes the token
--     FIRST, recording it as the approval (the owner exception applies only when NO token is given). A token for any other version, or
--     with the old reason 'post', does not match: bare INVALID_APPROVER, the call rolls back, the token is not consumed and nothing is
--     written. No clock is involved. Client contract: the PIN dialog requests the token with the version it DISPLAYS; a refused post never
--     retries the same token with another version: the user re-opens the draft, sees the new content and the approver enters his PIN again.
--     (b) without a token (own session, the owner's self-approval included) p_approval = {"version": n} is required, n a JSON number that is
--     a positive integer (a string such as "2" or "02" does not count) equal to the current version, otherwise VALIDATION_FAILED
--     {field:'version', code:'stale'} with nothing written. The version is exposed by the save and post results. REVERSE needs no
--     version and keeps the context reason 'reverse': a posted document is immutable. Edit and post lock the same row, so one of them
--     goes first and the other sees it.
--  E3. REVERSE independence (R37 m-2): the approver of a reversal was not involved in the original in ANY role: not a maker (makers),
--     not posted_by, not its approver (approved_by). The OWNER (role owner) may approve a reversal whatever his involvement (maker, poster
--     or approver; fix round 1b, no dead end) FROM HIS OWN SESSION: self_approved true when he was involved, an ordinary approval when not.
--     A supplied token is always verified first (m-3) and the token's approver is then judged like anyone else: an owner's own TOKEN for a
--     reversal he was involved in is refused (APPROVAL_REQUIRED) while his own session is accepted (the simpler rule; no dead end).
--  F. Money (R17). A post makes one write_off move per line and posts EXACTLY the cost_amount the engine returns: ONE entry (source_type
--     'stock_adjustment', the warehouse's branch), Dr inventory_loss (5113) / Cr inventory (1141), aggregated (two lines whatever the
--     number of document lines); no value => no entry (entry_id null). The cost of every line is kept in stock_adjustment_line_costs.
--     A reverse makes, per original line, one write_off_reversal move (inbound, engine type added in migration 04) into the same
--     warehouse and the SAME batch (even expired) with p_cost_amount = that line's exact stored cost, and ONE mirror entry
--     (source_type 'stock_adjustment_reversal', the reversal document's id), Dr inventory / Cr inventory_loss, aggregated, dated the
--     day of the reversal. Every original line must have its cost row and every line must make its move, otherwise INTERNAL_ERROR
--     and nothing is written (R37 m-1; the engine also REQUIRES p_cost_amount for write_off_reversal). It is allowed regardless of later moves (the stock re-enters the average like a receipt at a given
--     amount; the engine posts its own stock_cost_diff / rounding entries where its rules require). A closed period => PERIOD_CLOSED
--     (nothing is written, no number is used); a cancel posts nothing and has no period check.
--  G. Numbering: drafts ADJ-<branch code>-<n>; reversals ADR-<branch code>-<n> (their own sequence, so the two never interleave).
--  H. Cost confidentiality: no cost in stock_adjustments / stock_adjustment_lines, in any result, error or audit event (quantities, ids,
--     counts only); the costs live in stock_adjustment_line_costs (RLS: inventory.cost.view and the parent visible; audit_strip drops
--     cost_amount) and stock_move_costs; the entries are restricted automatically (Task CC: 5113 / 1141). A member without
--     inventory.cost.view drafts, approves and reverses by quantity and reason.
--  I. Scope: reading follows can_access_branch; every RPC checks the warehouse's branch (and the stored document's branch).
--  J. request_id (T002-D). save_draft: in the payload, creation only. post / reverse: p_request_id (post_request_id on the original,
--     reverse_request_id on the reversal). The replay lookup follows authorization, the shape checks and the branch scope and precedes
--     every state-dependent check; another user => DUPLICATE {field:'request_id'}, another payload (or document / reason) =>
--     request_id/conflict. A replay writes nothing and returns the stored document with replayed: true; the warnings of the first call are
--     not stored, so a replayed post / reverse carries `warnings: null` (null is "not available", [] would claim "none").
--  K. Lock order (every RPC, no exception): request advisory lock -> the document row (FOR UPDATE) -> the number sequence row
--     (next_number: draft / reversal only) -> private.lock_items (item locks ascending) -> the fiscal period (assert_period_open, FOR
--     SHARE) -> the engine (item_costs, balances) -> the journal. Two writers of the same items therefore never take them in opposite orders.

-- ================================================================ stock_adjustments
create table public.stock_adjustments (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  number             text not null,
  kind               text not null default 'write_off' check (kind in ('write_off', 'reversal')),
  status             text not null default 'draft' check (status in ('draft', 'posted', 'cancelled', 'reversed')),
  warehouse_id       uuid not null,
  branch_id          uuid not null,                       -- the warehouse's branch
  reason             text not null check (reason in ('expired', 'damaged', 'lost', 'other')),
  note               text check (note is null or char_length(note) <= 400),     -- a reversal's note is its reason
  makers             uuid[] not null default '{}',        -- user ids that created or edited the draft's content (maker-checker)
  version            int not null default 1 check (version >= 1),     -- +1 on every save that changes content (E2)
  content_hash       text check (content_hash is null or content_hash ~ '^[0-9a-f]{32}$'),   -- md5 of the normalised content (warehouse, reason, note, lines)
  client_request_id  uuid,                                -- save_draft creation
  request_hash       text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  post_request_id    uuid,                                -- the post of a write-off
  reverse_request_id uuid,                                -- the reverse that created this reversal document
  posted_at          timestamptz,
  posted_by          uuid,
  approved_by        uuid,                                -- company_members.id of the approver (post, or reverse for a reversal)
  self_approved      boolean not null default false,
  cancelled_at       timestamptz,
  cancelled_by       uuid,
  cancel_reason      text check (cancel_reason is null or char_length(cancel_reason) <= 400),
  reverses_id        uuid,                                -- reversal -> original
  reversed_by_id     uuid,                                -- original -> reversal
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, id),
  unique (company_id, number),
  check ((kind = 'reversal') = (reverses_id is not null)),
  foreign key (company_id, warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, reverses_id) references public.stock_adjustments (company_id, id) on delete restrict,
  foreign key (company_id, reversed_by_id) references public.stock_adjustments (company_id, id) on delete restrict
);
create index stock_adjustments_warehouse_idx on public.stock_adjustments (company_id, warehouse_id);
create index stock_adjustments_branch_idx on public.stock_adjustments (company_id, branch_id);
create index stock_adjustments_reverses_idx on public.stock_adjustments (company_id, reverses_id);
create index stock_adjustments_reversed_by_idx on public.stock_adjustments (company_id, reversed_by_id);
create unique index stock_adjustments_request_uq on public.stock_adjustments (company_id, client_request_id) where client_request_id is not null;
create unique index stock_adjustments_post_request_uq on public.stock_adjustments (company_id, post_request_id) where post_request_id is not null;
create unique index stock_adjustments_reverse_request_uq on public.stock_adjustments (company_id, reverse_request_id) where reverse_request_id is not null;
create unique index stock_adjustments_reverses_uq on public.stock_adjustments (company_id, reverses_id) where reverses_id is not null;   -- at most one reversal per document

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

-- ================================================================ stock_adjustment_line_costs (protected)
create table public.stock_adjustment_line_costs (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  adjustment_id uuid not null,
  line_id       uuid not null,
  cost_amount   numeric(20, 2) not null check (cost_amount >= 0),     -- what the write-off of the line took out of inventory (exactly the engine's amount)
  unique (company_id, line_id),
  foreign key (company_id, adjustment_id) references public.stock_adjustments (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.stock_adjustment_lines (company_id, id) on delete restrict
);
create index stock_adjustment_line_costs_adjustment_idx on public.stock_adjustment_line_costs (company_id, adjustment_id);

-- ================================================================ RLS, grants, audit
do $$
declare t text;
begin
  foreach t in array array['stock_adjustments', 'stock_adjustment_lines', 'stock_adjustment_line_costs'] loop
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
create policy stock_adjustment_line_costs_select on public.stock_adjustment_line_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.stock_adjustments a where a.company_id = stock_adjustment_line_costs.company_id and a.id = stock_adjustment_line_costs.adjustment_id));

-- ================================================================ stock_adjustment_save_draft
-- p_adjustment = {id?, request_id?, warehouse_id, reason, note?, lines:[{item_id, unit_id?, qty, batch_id?, reason?, note?}]}. Creates a draft
-- (number ADJ-<branch code>-<n>) or, with id, replaces the header and the lines of a draft (the editor becomes a maker; created_by never changes).
-- Nothing moves and nothing is posted: the stock is judged at post time. Permission inventory.transfer + the warehouse's branch (and the stored one).
-- Result {id, number, status:'draft', kind, warehouse_id, reason, created, lines:[{line_id, line_no, item_id, batch_id, unit_id, qty, base_qty, reason}],
-- warnings:[]} (+ replayed:true); no cost figure.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {permission}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND (id),
-- DOCUMENT_NOT_DRAFT {status}, DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: adjustment (invalid), unknown
-- keys (unknown), lines (invalid | too_many_lines {max}), id (invalid), warehouse_id (required | invalid | not_found | transit | inactive), reason
-- (required | invalid), note (invalid), request_id (invalid | conflict), per line {line, field}: item_id (required | invalid | not_found |
-- not_stock), unit_id (invalid | not_found), qty (invalid), batch_id (BATCH_REQUIRED | not_tracked | not_found | invalid), reason (invalid), note
-- (invalid | required: effective reason other), line (invalid).
create or replace function public.stock_adjustment_save_draft(p_company_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_note text;
  v_reason text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_pre public.stock_adjustments%rowtype;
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
  v_chash text;
  v_same boolean := false;
  v_replay boolean := false;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('id', 'request_id', 'warehouse_id', 'reason', 'note', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'request_id') = 'string' and (p_adjustment ->> 'request_id') ~* c_uuid then
      v_req := (p_adjustment ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'id') = 'string' and (p_adjustment ->> 'id') ~* c_uuid then
      v_id := (p_adjustment ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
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

  -- ---------------------------------------------------------------- the stored draft's branch, the new warehouse's branch
  if v_id is not null then
    select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id and a.kind = 'write_off';
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);
  end if;
  if jsonb_typeof(p_adjustment -> 'warehouse_id') = 'string' and (p_adjustment ->> 'warehouse_id') ~* c_uuid then
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_adjustment ->> 'warehouse_id')::uuid;
    v_whf := found;
  end if;
  if v_whf then
    perform private.authorize(p_company_id, 'inventory.transfer', v_wh.branch_id);
  end if;
  v_hash := md5((p_adjustment - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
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
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;

    -- -------------------------------------------------------------- the header
    if v_whf then
      if v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_adjustment -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'warehouse_id') <> 'string' or (p_adjustment ->> 'warehouse_id') !~* c_uuid then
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
      elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      else
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid;
        v_itemf := found;
        if not v_itemf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
        elsif v_item.kind <> 'stock' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
          v_itemf := false;
        end if;
      end if;
      -- unit: one of the item's units, or (absent) its base unit
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        if v_itemf then
          v_unit := v_item.base_unit_id;
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          v_factor := coalesce(v_factor, 1);
        end if;
      elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
      elsif v_itemf then
        v_unit := (v_line ->> 'unit_id')::uuid;
        select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
        if v_factor is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
        end if;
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
        elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
        else
          select b.id into v_batch from public.batches b
           where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
          if v_batch is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
        end if;
      end if;
      -- the line's own reason (optional override) and note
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
      if v_lreason = 'other' and v_lnote is null and v_note is null
         and not exists (select 1 from jsonb_array_elements(v_errors) e where (e ->> 'line')::int = v_i and e ->> 'field' = 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', trim_scale(v_factor),
                                               'qty', trim_scale(v_qty), 'base_qty', trim_scale(v_base), 'reason', v_lreason, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- the normalised content (E2): what an approver sees; scale-trimmed numbers, so 2 and 2.0 are the same content
    v_chash := md5(jsonb_build_object('warehouse_id', v_wh.id, 'reason', v_reason, 'note', v_note, 'lines', v_rows)::text);

    -- -------------------------------------------------------------- the document (its row is the first lock), then the number's sequence row
    if v_id is null then
      insert into public.stock_adjustments (company_id, number, kind, status, warehouse_id, branch_id, reason, note, makers, client_request_id, request_hash,
                                            content_hash, created_by, updated_by)
      values (p_company_id, private.next_number(p_company_id, v_wh.branch_id, 'adj'), 'write_off', 'draft', v_wh.id, v_wh.branch_id, v_reason, v_note,
              array[v_uid], v_req, v_hash, v_chash, v_uid, v_uid)
      returning * into v_doc;
    else
      select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_doc.content_hash is not distinct from v_chash then
        v_same := true;                                  -- E2: an identical save changes nothing (no version, no maker, no audit row)
      else
        update public.stock_adjustments a
           set warehouse_id = v_wh.id, branch_id = v_wh.branch_id, reason = v_reason, note = v_note,
               makers = case when v_uid = any (a.makers) then a.makers else array_append(a.makers, v_uid) end,
               version = a.version + 1, content_hash = v_chash,
               updated_at = now(), updated_by = v_uid
         where a.company_id = p_company_id and a.id = v_id and a.status = 'draft'
         returning * into v_doc;
        delete from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
      end if;
    end if;
    if not v_same then
      insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
             (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'reason', x ->> 'note'
        from jsonb_array_elements(v_rows) x;
      perform private.audit_event(p_company_id, 'stock_adjustment_save_draft', 'stock_adjustments', v_doc.id, v_doc.number,
        jsonb_build_object('reason', v_doc.reason, 'lines', jsonb_array_length(v_rows), 'created', v_id is null, 'version', v_doc.version));
    end if;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'warehouse_id', v_doc.warehouse_id,
    'reason', v_doc.reason, 'version', v_doc.version, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_adjustment_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.stock_adjustment_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ stock_adjustment_cancel
-- A draft only (posted => DOCUMENT_NOT_DRAFT {status}: a posted write-off is corrected by stock_adjustment_reverse). No stock effect, no
-- entry, no period check. p_reason optional, at most 400 characters. Result {id, number, status:'cancelled'}.
-- Errors: INSUFFICIENT_PERMISSION {inventory.transfer}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- VALIDATION_FAILED {reason/invalid}.
create or replace function public.stock_adjustment_cancel(p_company_id uuid, p_adjustment_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_reason text := nullif(btrim(p_reason), '');
  v_pre public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id and a.kind = 'write_off';
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);
  select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id for update;
  -- final fix wave (I-2): the scope is judged again on the row as locked (a concurrent save may have moved the draft to another branch)
  if v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'inventory.transfer', v_doc.branch_id);
  end if;
  update public.stock_adjustments a
     set status = 'cancelled', cancelled_at = now(), cancelled_by = v_uid, cancel_reason = v_reason, updated_at = now()
   where a.company_id = p_company_id and a.id = p_adjustment_id and a.status = 'draft'
   returning * into v_doc;
  if not found then
    select a.status into v_pre.status from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
  end if;
  perform private.audit_event(p_company_id, 'stock_adjustment_cancel', 'stock_adjustments', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'cancelled');
end $$;
revoke execute on function public.stock_adjustment_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.stock_adjustment_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ stock_adjustment_post
-- The approval step: draft -> posted, the only step that moves stock. p_approval per decisions E / E2: {token} bound to reason post-v<current version>,
-- or (no token: the caller is the approver) {version: n}, n the current version as a JSON number;
-- p_request_id per J. Everything is judged now: warehouse still usable, stock (INSUFFICIENT_STOCK with allow_negative_stock = false, else the
-- NEGATIVE_STOCK warning), the fiscal period of today (PERIOD_CLOSED), nothing written on any error.
-- Result {id, number, status:'posted', kind, warehouse_id, reason, version, entry_id (null when nothing has a value), created: false,
-- lines:[{line_id, line_no, item_id, batch_id, unit_id, qty, base_qty, reason}], warnings:[{code, line, detail}]} (+ replayed:true with
-- warnings: null); no cost figure.
-- Errors: NOT_AUTHENTICATED, NOT_A_MEMBER, INSUFFICIENT_PERMISSION {permission}, BRANCH_OUT_OF_SCOPE, SUBSCRIPTION_READ_ONLY, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status}, DUPLICATE {field:'request_id'}, APPROVAL_REQUIRED {reason:'write_off'}, INVALID_APPROVER (generic, or
-- {reason:'approver_branch'}), VALIDATION_FAILED {errors}: request_id (conflict), version (stale), warehouse_id (transit | inactive); and what the engine raises:
-- INSUFFICIENT_STOCK, PERIOD_CLOSED {date}.
create or replace function public.stock_adjustment_post(p_company_id uuid, p_adjustment_id uuid, p_approval jsonb default null, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
  v_wh public.warehouses%rowtype;
  v_replay boolean := false;
  v_approver uuid;
  v_self boolean := false;
  v_au uuid;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_x numeric;
  v_warn jsonb := '[]'::jsonb;
  v_loss numeric := 0;
  v_entry uuid;
  v_jl jsonb;
begin
  v_member := private.authorize(p_company_id, 'inventory.transfer');
  select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id and a.kind = 'write_off';
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_post:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.post_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.id <> p_adjustment_id then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row lock, then the state
    select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id for update;
    -- final fix wave (I-2): the scope is judged again on the row as locked (a concurrent save may have moved the draft to another
    -- branch); the own-session approval below relies on it
    if v_doc.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.transfer', v_doc.branch_id);
    end if;
    if v_doc.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
    end if;
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = v_doc.warehouse_id;
    if v_wh.kind = 'transit' or not v_wh.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id',
                   'code', case when v_wh.kind = 'transit' then 'transit' else 'inactive' end)))::text;
    end if;

    -- -------------------------------------------------------------- the approval (E): an approver who holds inventory.adjust, covers the branch, is no maker
    -- a supplied token is ALWAYS verified, consumed and recorded first; the owner exception applies only when no token is given (R37 m-3)
    select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
    if p_approval is not null and jsonb_typeof(p_approval) = 'object' and coalesce(p_approval ->> 'token', '') <> '' then
      -- E2 / R38: the context is built HERE from the version read under the row lock: a token issued for another version simply does not match
      v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                      jsonb_build_object('type', 'stock_write_off', 'id', v_doc.id, 'reason', 'post-v' || v_doc.version));
      select m.user_id into v_au from public.company_members m where m.company_id = p_company_id and m.id = v_approver;
      if v_au = any (v_doc.makers) then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off')::text;
      end if;
      if not exists (select 1 from public.company_members m
                      where m.company_id = p_company_id and m.id = v_approver
                        and (m.all_branches or exists (select 1 from public.member_branches mb
                                                        where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_doc.branch_id))) then
        raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
      end if;
    else
      if v_role = 'owner' and v_uid = any (v_doc.makers) then
        v_self := true;                                    -- O16: the owner approves the draft he made
      elsif v_uid = any (v_doc.makers) or not private.has_permission(p_company_id, 'inventory.adjust') then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off')::text;
      end if;
      v_approver := v_member;                              -- the caller's own scope over the branch was checked above, on the locked row
      -- E2: the own session approves the version it saw
      if p_approval is null or jsonb_typeof(p_approval) <> 'object'
         or jsonb_typeof(p_approval -> 'version') is distinct from 'number'
         or (p_approval -> 'version')::text !~ '^[1-9][0-9]{0,8}$' or (p_approval -> 'version')::text::int <> v_doc.version then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'version', 'code', 'stale')))::text;
      end if;
    end if;
    perform set_config('mizan.approver_id', v_approver::text, true);

    -- -------------------------------------------------------------- the items ascending, the fiscal period, then the engine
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
      v_x := - (v_mv ->> 'cost_amount')::numeric;          -- exactly what the engine returned
      insert into public.stock_adjustment_line_costs (company_id, adjustment_id, line_id, cost_amount) values (p_company_id, v_doc.id, r.id, v_x);
      v_loss := v_loss + v_x;
    end loop;

    -- ONE entry: exactly the engine's cost_amounts, aggregated (two lines whatever the number of document lines)
    if v_loss > 0 then
      v_jl := jsonb_build_array(
        jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.branch_id, 'debit', v_loss, 'memo', 'إتلاف وهالك مخزون'),
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'credit', v_loss, 'memo', 'إتلاف وهالك مخزون'));
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_adjustment', v_doc.id, 'إتلاف مخزون ' || v_doc.number, v_jl);
    end if;

    update public.stock_adjustments a
       set status = 'posted', posted_at = v_at, posted_by = v_uid, approved_by = v_approver, self_approved = v_self,
           post_request_id = p_request_id, updated_at = now()
     where a.company_id = p_company_id and a.id = v_doc.id and a.status = 'draft'
     returning * into v_doc;
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'posted')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_adjustment_post', 'stock_adjustments', v_doc.id, v_doc.number,
      jsonb_build_object('reason', v_doc.reason, 'lines', (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
                         'entry_id', v_entry, 'approved_by_member', v_approver, 'self_approved', v_self, 'made_by_users', to_jsonb(v_doc.makers),
                         'version', v_doc.version));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_adjustment' and e.source_id = v_doc.id;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'warehouse_id', v_doc.warehouse_id,
    'reason', v_doc.reason, 'version', v_doc.version, 'entry_id', v_entry, 'created', false,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_adjustment_post(uuid, uuid, jsonb, uuid) from public, anon;
grant execute on function public.stock_adjustment_post(uuid, uuid, jsonb, uuid) to authenticated;

-- ================================================================ stock_adjustment_reverse
-- posted -> reversed by a SEPARATE reversal document (full reversal; at most one per document; a reversal cannot be reversed). p_reason is
-- mandatory (1 to 400 characters) and becomes the reversal's note. Approval per E / E3: nobody involved in the original (the owner from his own session excepted); token context
-- {"type":"stock_write_off","id":"<the ORIGINAL document id>","reason":"reverse"}; reason of APPROVAL_REQUIRED: 'write_off_reversal'.
-- Result: like stock_adjustment_post for the reversal document (kind 'reversal', reverses_id, entry_id of the mirror entry).
-- Errors: as stock_adjustment_post, plus VALIDATION_FAILED {reason: required | invalid; adjustment_id: not_reversible (a reversal document)}.
create or replace function public.stock_adjustment_reverse(p_company_id uuid, p_adjustment_id uuid, p_reason text, p_approval jsonb default null, p_request_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_member uuid;
  v_role text;
  v_reason text := btrim(p_reason);
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_orig public.stock_adjustments%rowtype;
  v_inv uuid[];
  v_n int := 0;
  v_doc public.stock_adjustments%rowtype;
  v_replay boolean := false;
  v_approver uuid;
  v_self boolean := false;
  v_au uuid;
  v_items uuid[];
  v_tz text;
  v_at timestamptz := now();
  v_date date;
  r record;
  v_mv jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_amt numeric := 0;
  v_entry uuid;
  v_jl jsonb;
begin
  v_member := private.authorize(p_company_id, 'inventory.transfer');
  if v_reason is null or v_reason = '' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
  elsif char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_reverse:' || p_company_id::text || ':' || p_request_id::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.reverse_request_id = p_request_id;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.posted_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.reverses_id <> p_adjustment_id or v_prev.note is distinct from v_reason then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the original's row lock, then the state
    select * into v_orig from public.stock_adjustments a where a.company_id = p_company_id and a.id = p_adjustment_id for update;
    if v_orig.kind <> 'write_off' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment_id', 'code', 'not_reversible')))::text;
    end if;
    if v_orig.status <> 'posted' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_orig.status)::text;
    end if;

    -- -------------------------------------------------------------- the approval (E3): nobody involved in the original (the owner from his own session excepted)
    -- everyone involved in the original, in any role (E3): its makers, who posted it and its approver (a user id each)
    v_inv := v_orig.makers || array[v_orig.posted_by]
             || coalesce((select array_agg(m.user_id) from public.company_members m where m.company_id = p_company_id and m.id = v_orig.approved_by), '{}');
    select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
    if p_approval is not null and jsonb_typeof(p_approval) = 'object' and coalesce(p_approval ->> 'token', '') <> '' then
      v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                      jsonb_build_object('type', 'stock_write_off', 'id', v_orig.id, 'reason', 'reverse'));
      select m.user_id into v_au from public.company_members m where m.company_id = p_company_id and m.id = v_approver;
      if v_au = any (v_inv) then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off_reversal')::text;
      end if;
      if not exists (select 1 from public.company_members m
                      where m.company_id = p_company_id and m.id = v_approver
                        and (m.all_branches or exists (select 1 from public.member_branches mb
                                                        where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_orig.branch_id))) then
        raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
      end if;
    else
      if v_role = 'owner' then
        v_self := v_uid = any (v_inv);                     -- O16 / R37 1b: the owner approves whatever his involvement; self_approved only if he was involved
      elsif v_uid = any (v_inv) or not private.has_permission(p_company_id, 'inventory.adjust') then
        raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'write_off_reversal')::text;
      end if;
      v_approver := v_member;
    end if;
    perform set_config('mizan.approver_id', v_approver::text, true);

    -- -------------------------------------------------------------- the reversal document (the number's sequence row), its lines, the items ascending
    insert into public.stock_adjustments (company_id, number, kind, status, warehouse_id, branch_id, reason, note, makers, reverse_request_id, reverses_id,
                                          posted_at, posted_by, approved_by, self_approved, created_by, updated_by)
    values (p_company_id, private.next_number(p_company_id, v_orig.branch_id, 'adr'), 'reversal', 'posted', v_orig.warehouse_id, v_orig.branch_id, v_orig.reason,
            v_reason, array[v_uid], p_request_id, v_orig.id, v_at, v_uid, v_approver, v_self, v_uid, v_uid)
    returning * into v_doc;
    insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
    select l.company_id, v_doc.id, l.line_no, l.item_id, l.batch_id, l.unit_id, l.factor, l.qty, l.base_qty, l.reason, l.note
      from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_orig.id;

    select array_agg(distinct l.item_id) into v_items from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
    perform private.lock_items(v_items);
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone coalesce(v_tz, 'Africa/Khartoum'))::date;
    perform private.assert_period_open(p_company_id, v_date);

    for r in select l.*, k.cost_amount as x
               from public.stock_adjustment_lines l
               join public.stock_adjustment_lines ol on ol.company_id = l.company_id and ol.adjustment_id = v_orig.id and ol.line_no = l.line_no
               left join public.stock_adjustment_line_costs k on k.company_id = ol.company_id and k.line_id = ol.id
              where l.company_id = p_company_id and l.adjustment_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      if r.x is null then                                  -- R37 m-1: a line without its cost row cannot be reversed at an exact amount
        raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'stock_adjustment_reverse', 'what', 'cost_row')::text;
      end if;
      v_n := v_n + 1;
      v_mv := private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'write_off_reversal', 'stock_adjustment_reversal', v_doc.id, r.id, v_at, r.x);
      for v_w in select w from jsonb_array_elements(v_mv -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_amt := v_amt + (v_mv ->> 'cost_amount')::numeric;
    end loop;
    if v_n <> (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_orig.id) then
      raise exception using errcode = 'P0001', message = 'INTERNAL_ERROR', detail = jsonb_build_object('where', 'stock_adjustment_reverse', 'what', 'move_count')::text;
    end if;

    if v_amt > 0 then
      v_jl := jsonb_build_array(
        jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.branch_id, 'debit', v_amt, 'memo', 'عكس إتلاف مخزون'),
        jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.branch_id, 'credit', v_amt, 'memo', 'عكس إتلاف مخزون'));
      v_entry := private.post_journal(p_company_id, v_doc.branch_id, v_date, 'stock_adjustment_reversal', v_doc.id,
                   'عكس إتلاف مخزون ' || v_orig.number, v_jl);
    end if;

    update public.stock_adjustments a
       set status = 'reversed', reversed_by_id = v_doc.id, updated_at = now()
     where a.company_id = p_company_id and a.id = v_orig.id and a.status = 'posted';
    if not found then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'reversed')::text;
    end if;
    perform private.audit_event(p_company_id, 'stock_adjustment_reverse', 'stock_adjustments', v_doc.id, v_doc.number,
      jsonb_build_object('reverses_id', v_orig.id, 'lines', (select count(*) from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
                         'entry_id', v_entry, 'approved_by_member', v_approver, 'self_approved', v_self, 'posted_by_user', v_orig.posted_by));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_adjustment_reversal' and e.source_id = v_doc.id;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'reverses_id', v_doc.reverses_id,
    'warehouse_id', v_doc.warehouse_id, 'reason', v_doc.reason, 'entry_id', v_entry, 'created', not v_replay,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', case when v_replay then 'null'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_adjustment_reverse(uuid, uuid, text, jsonb, uuid) from public, anon;
grant execute on function public.stock_adjustment_reverse(uuid, uuid, text, jsonb, uuid) to authenticated;
