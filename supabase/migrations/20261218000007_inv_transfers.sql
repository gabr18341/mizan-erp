-- T003 Task 5: stock transfers between warehouses and branches through the transit warehouse (PRD 03, TRD 03 §5, rulings R17 / R19,
-- owner decisions O6 and the 2026-12-01 transfer decisions).
-- New: tables stock_transfers, stock_transfer_lines, stock_transfer_line_costs (the cost-bearing table); RPCs stock_transfer_save_draft,
-- stock_transfer_send, stock_transfer_receive, stock_transfer_cancel. No earlier function is redefined here (the engine's transit carry
-- was edited in place in 20261218000004, which no remote project has applied). Nothing is created for existing companies: every
-- company has had its transit warehouse since T001 onboarding (unique index warehouses_one_transit_per_company), so there is no
-- BACKFILL block; the db-upgrade job asserts the transit warehouse of the seeded company.
-- Decisions:
--  A. States: draft -> sent -> received, and cancelled (from draft or from sent). EVERY transition is ONE status-conditional UPDATE
--     (`update ... where status = <expected> returning`); zero rows => DOCUMENT_NOT_DRAFT {status}; the update locks the document row first
--     (lock order: document row -> lock_items ascending -> engine -> journal). A double click can never post twice.
--  B. Receipt is ONE final event: stock_transfer_receive lists EVERY line with qty_received (0 <= q <= qty sent); what was not received
--     is the shortage of that line, written off at once; there are no several partial receipts. A second receive is DOCUMENT_NOT_DRAFT
--     (Review Focus 5). The transfer cannot be cancelled after the receipt (the receipt is final): cancel => DOCUMENT_NOT_DRAFT.
--  C. Money (R19). X = the cost_amount the engine returns for the transfer_out of the source (cost data, stored per line in
--     stock_transfer_line_costs). SEND (staged): transfer_out (source, plain issue) + transfer_in (transit, quantity only); entry
--     Dr goods_in_transit / Cr inventory X on the SOURCE branch. RECEIVE of q of s sent: transfer_out (transit) + transfer_in (destination,
--     p_cost_amount = part) + write_off of s - q from transit (quantity only); part = X when q = s, 0 when q = 0, else round(X x q / s, 2)
--     (so the shortage always takes the REMAINDER X - part and goods_in_transit nets to exactly 0 per line). Entry Dr inventory
--     (DESTINATION branch) / Cr goods_in_transit (SOURCE branch) part (post_journal adds the 1155 lines), and the shortage entry Dr
--     inventory_loss / Cr goods_in_transit on the SOURCE branch (the source bears it). Every entry carries exactly the amounts the engine
--     returned. Line memos 'سطر <line_no>' make the per-line balance of goods_in_transit checkable.
--  D. Same branch (source and destination warehouse of one branch): by default send RECEIVES AT ONCE in the same transaction
--     (transfer_out + transfer_in with p_cost_amount = X, no transit leg, NO journal entry: nothing changes in the ledger); the document
--     ends 'received' with sent_at = received_at. `staged: true` in the draft keeps it in two steps (then the goods_in_transit entries
--     post, R19). Different branches are always staged.
--  E. Cancel of a SENT transfer: transfer_out of transit (quantity) + transfer_in to the SOURCE warehouse with p_cost_amount = X, so
--     the value comes back exactly; entry Dr inventory / Cr goods_in_transit X on the source branch (source_type stock_transfer_cancel,
--     dated the day of the cancel: the entry of the send stays, the books show both). Cancelled by the SOURCE branch (permission +
--     scope), as the send.
--  F. Batches: a batch-tracked item names its batch on the line (batch_id); the same batch id goes out of the source, through transit
--     and into the destination, so identity and expiry never change; EXPIRED_BATCH (warn / block, the company policy) comes from the
--     engine on the source leg. One (item, batch) once per transfer.
--  G. Scope (permission inventory.transfer on every RPC): save_draft: the SOURCE warehouse's branch (and the stored one when editing);
--     send and cancel: the source branch; receive: the DESTINATION branch. Reading: the source branch always, the destination branch once
--     the transfer is sent (a draft is the sender's).
--  H. Shortage approval (O6): a short line needs a note and an approval token of a member holding inventory.adjust who is NOT the
--     receiver, verified with private.verify_approval; none => APPROVAL_REQUIRED {reason:'transfer_shortage'}; the receiver's own token
--     => the same (a token the receiver obtained from himself is refused); an unknown / expired / used / unauthorised token =>
--     INVALID_APPROVER. The approver is kept on the transfer (shortage_approved_by) and on the audit event (approved_by).
--     (Task AP) The token must be BOUND to this transfer: issued by approval_request_v2 with the context
--     {"type":"stock_transfer","id":"<transfer id>","reason":"transfer_shortage"}; a token with another context, or none, is refused
--     INVALID_APPROVER (no detail, like an unknown token) and is not consumed, so a token obtained for one transfer cannot be spent
--     on another.
--  H1. (Task 7 round 2, owner decision O16) OWNER EXCEPTION: when the receiver's company role is `owner`, a shortage needs no approval from
--     another member (the note per short line is still mandatory): shortage_approved_by stays null and the audit event of the receipt
--     records self_approved: true. Only the role owner: a branch_manager (even one holding inventory.adjust) never self-approves, and
--     for every other receiver H and H2 apply unchanged.
--  H2. (R32) The approver must also cover the SOURCE branch (the one that bears the loss): all_branches or a member_branches row for
--     it; otherwise INVALID_APPROVER with the detail {reason:'approver_branch'} (the PIN was right and the token valid; only the branch
--     is wrong, so the UI can say so instead of "wrong PIN"); nothing is written and the token stays unused (the raise rolls back).
--  C2. Transit legs are logged under the SOURCE branch for the whole in-transit life (send in, receive out, shortage write-off), so
--     the transit warehouse nets to zero within the source branch; the destination in-move stays on the destination branch.
--  I. Cost confidentiality: X lives only in stock_transfer_line_costs (RLS: inventory.cost.view and the parent transfer visible, no
--     write grant; its column cost_amount is stripped from audit rows by audit_strip). stock_transfers and stock_transfer_lines carry
--     quantities only. The RPCs read X internally under definer rights, so a storekeeper without the permission drafts, sends and
--     receives by quantity; no RPC result, error or audit event carries a cost figure; the journal entries are restricted entries.
--  J. request_id (T002-D): save_draft takes it in the payload (creation only), receive in the object form {request_id?, lines}; the
--     replay lookup follows authorization and the shape checks and precedes the state-dependent checks; the caller's branch scope over
--     the stored document is checked before DUPLICATE (other user) and request_id/conflict (other payload). A replay writes nothing.
--  K. Limits: at most 200 lines per transfer.

-- ================================================================ stock_transfers
create table public.stock_transfers (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete restrict,
  number              text not null,
  status              text not null default 'draft' check (status in ('draft', 'sent', 'received', 'cancelled')),
  source_warehouse_id uuid not null,
  dest_warehouse_id   uuid not null,
  source_branch_id    uuid not null,
  dest_branch_id      uuid not null,
  note                text check (note is null or char_length(note) <= 400),
  auto_receive        boolean not null,                -- same branch, not staged: send receives at once, in one transaction
  client_request_id   uuid,
  request_hash        text check (request_hash is null or request_hash ~ '^[0-9a-f]{32}$'),
  receive_request_id  uuid,
  receive_hash        text check (receive_hash is null or receive_hash ~ '^[0-9a-f]{32}$'),
  shortage_approved_by uuid,                           -- the member who approved the shortage (O6)
  created_at          timestamptz not null default now(),
  created_by          uuid,
  updated_at          timestamptz not null default now(),
  updated_by          uuid,
  sent_at             timestamptz,
  sent_by             uuid,
  received_at         timestamptz,
  received_by         uuid,
  cancelled_at        timestamptz,
  cancelled_by        uuid,
  cancel_reason       text check (cancel_reason is null or char_length(cancel_reason) <= 400),
  unique (company_id, id),
  unique (company_id, number),
  check (source_warehouse_id <> dest_warehouse_id),
  check (status <> 'draft' or sent_at is null),
  check (status not in ('sent', 'received') or sent_at is not null),
  check ((status = 'received') = (received_at is not null)),
  check ((status = 'cancelled') = (cancelled_at is not null)),
  foreign key (company_id, source_warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, dest_warehouse_id) references public.warehouses (company_id, id) on delete restrict,
  foreign key (company_id, source_branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, dest_branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, shortage_approved_by) references public.company_members (company_id, id) on delete restrict
);
create index stock_transfers_source_wh_idx on public.stock_transfers (company_id, source_warehouse_id);
create index stock_transfers_dest_wh_idx on public.stock_transfers (company_id, dest_warehouse_id);
create index stock_transfers_source_branch_idx on public.stock_transfers (company_id, source_branch_id, status);
create index stock_transfers_dest_branch_idx on public.stock_transfers (company_id, dest_branch_id, status);
create index stock_transfers_approver_idx on public.stock_transfers (company_id, shortage_approved_by);
create unique index stock_transfers_request_uq on public.stock_transfers (company_id, client_request_id) where client_request_id is not null;
create unique index stock_transfers_receive_request_uq on public.stock_transfers (company_id, receive_request_id) where receive_request_id is not null;

-- ================================================================ stock_transfer_lines (quantities only)
create table public.stock_transfer_lines (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  transfer_id        uuid not null,
  line_no            int not null check (line_no >= 1),
  item_id            uuid not null,
  batch_id           uuid,
  unit_id            uuid not null,
  factor             numeric(20, 6) not null check (factor > 0),         -- the unit's factor when the line was saved
  qty                numeric(20, 6) not null check (qty > 0),            -- in the line's unit
  base_qty           numeric(20, 6) not null check (base_qty > 0),       -- qty x factor, the base unit
  note               text check (note is null or char_length(note) <= 400),
  qty_received       numeric(20, 6) check (qty_received is null or (qty_received >= 0 and qty_received <= qty)),
  received_base_qty  numeric(20, 6) check (received_base_qty is null or (received_base_qty >= 0 and received_base_qty <= base_qty)),
  receive_note       text check (receive_note is null or char_length(receive_note) <= 400),
  unique (company_id, id),
  unique (company_id, transfer_id, line_no),
  unique nulls not distinct (company_id, transfer_id, item_id, batch_id),
  check ((qty_received is null) = (received_base_qty is null)),
  foreign key (company_id, transfer_id) references public.stock_transfers (company_id, id) on delete restrict,
  foreign key (company_id, item_id) references public.items (company_id, id) on delete restrict,
  foreign key (company_id, item_id, batch_id) references public.batches (company_id, item_id, id) on delete restrict,
  foreign key (company_id, item_id, unit_id) references public.item_units (company_id, item_id, unit_id) on delete restrict
);
create index stock_transfer_lines_item_batch_idx on public.stock_transfer_lines (company_id, item_id, batch_id);
create index stock_transfer_lines_item_unit_idx on public.stock_transfer_lines (company_id, item_id, unit_id);

-- ================================================================ stock_transfer_line_costs (X, protected)
create table public.stock_transfer_line_costs (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete restrict,
  transfer_id uuid not null,
  line_id     uuid not null,
  cost_amount numeric(20, 2) not null check (cost_amount >= 0),     -- X: what was taken out of the source's inventory for the line
  unique (company_id, line_id),
  foreign key (company_id, transfer_id) references public.stock_transfers (company_id, id) on delete restrict,
  foreign key (company_id, line_id) references public.stock_transfer_lines (company_id, id) on delete restrict
);
create index stock_transfer_line_costs_transfer_idx on public.stock_transfer_line_costs (company_id, transfer_id);

-- ================================================================ RLS, grants, audit
do $$
declare t text;
begin
  foreach t in array array['stock_transfers', 'stock_transfer_lines', 'stock_transfer_line_costs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function private.audit_trigger()',
                   'audit_' || t, t);
  end loop;
end $$;

-- the source branch always; the destination branch from the moment the transfer was sent (a draft is the sender's)
create policy stock_transfers_select on public.stock_transfers for select to authenticated
  using ((select private.can_access_branch(company_id, source_branch_id))
         or (sent_at is not null and (select private.can_access_branch(company_id, dest_branch_id))));
-- lines and costs follow the parent's visibility (the subquery runs under the caller's own RLS); the costs need the permission too
create policy stock_transfer_lines_select on public.stock_transfer_lines for select to authenticated
  using (exists (select 1 from public.stock_transfers t where t.company_id = stock_transfer_lines.company_id and t.id = stock_transfer_lines.transfer_id));
create policy stock_transfer_line_costs_select on public.stock_transfer_line_costs for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))
         and exists (select 1 from public.stock_transfers t where t.company_id = stock_transfer_line_costs.company_id and t.id = stock_transfer_line_costs.transfer_id));

-- ================================================================ stock_transfer_save_draft
-- p_transfer = {id?, request_id?, source_warehouse_id, dest_warehouse_id, note?, staged?, lines:[{item_id, unit_id, qty, batch_id?, note?}]}.
-- Creates a draft (a number TRF-<source branch code>-<n>) or, with id, replaces the header and the lines of a draft. unit_id is the units.id
-- of one of the item's units; qty is in that unit. staged (boolean, default false) keeps a same-branch transfer in two steps.
-- Result {id, number, status:'draft', auto_receive, created, lines:[{line_id, line_no, item_id, qty}], warnings:[]} (+ replayed:true).
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE (the source warehouse's branch, and the stored one), SUBSCRIPTION_READ_ONLY, NOT_FOUND,
-- DOCUMENT_NOT_DRAFT {status}, DUPLICATE {field:'request_id'}, VALIDATION_FAILED {errors:[{field, code, line?}]}: source_warehouse_id /
-- dest_warehouse_id (required | invalid | not_found | transit | inactive | same), note, staged, request_id (invalid | conflict), id,
-- lines (invalid | too_many_lines {max}), and per line {line, field}: item_id (required | invalid | not_found | not_stock | inactive |
-- duplicate), unit_id (required | invalid | not_found), qty (invalid), batch_id (BATCH_REQUIRED | not_tracked | not_found | invalid), note.
create or replace function public.stock_transfer_save_draft(p_company_id uuid, p_transfer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_staged boolean := false;
  v_note text;
  v_cur public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_sw public.warehouses%rowtype;
  v_dw public.warehouses%rowtype;
  v_swf boolean := false;
  v_dwf boolean := false;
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
  v_bt boolean;
  v_lnote text;
  v_seen text[] := '{}';
  v_key text;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_replay boolean := false;
  v_created boolean := false;
  v_number text;
  v_auto boolean;
  v_n0 int;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape (header only)
  if p_transfer is null or jsonb_typeof(p_transfer) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'transfer', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_transfer) k loop
    if v_k not in ('id', 'request_id', 'source_warehouse_id', 'dest_warehouse_id', 'note', 'staged', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_transfer -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_transfer ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_transfer ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'staged'), 'null') <> 'null' then
    if jsonb_typeof(p_transfer -> 'staged') = 'boolean' then
      v_staged := (p_transfer ->> 'staged')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'staged', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_transfer -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the warehouses named, their branches' scope, the stored draft
  if jsonb_typeof(p_transfer -> 'source_warehouse_id') = 'string' then
    begin
      select * into v_sw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'source_warehouse_id')::uuid;
      v_swf := found;
    exception when others then
      v_swf := false;
    end;
  end if;
  if jsonb_typeof(p_transfer -> 'dest_warehouse_id') = 'string' then
    begin
      select * into v_dw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'dest_warehouse_id')::uuid;
      v_dwf := found;
    exception when others then
      v_dwf := false;
    end;
  end if;
  if v_swf and v_sw.branch_id is not null then
    perform private.authorize(p_company_id, 'inventory.transfer', v_sw.branch_id);
  end if;
  if v_id is not null then
    select * into v_cur from public.stock_transfers t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_cur.source_branch_id);
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
  end if;
  v_hash := md5((p_transfer - 'request_id')::text);

  -- ---------------------------------------------------------------- the replay (a new document only), after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.source_branch_id);
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_id := v_prev.id;
      v_cur := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the header, state-dependent
    if v_swf then
      if v_sw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'transit');
      elsif not v_sw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'source_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'source_warehouse_id') <> 'string' or (p_transfer ->> 'source_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'not_found');
    end if;
    if v_dwf then
      if v_dw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'transit');
      elsif not v_dw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'inactive');
      elsif v_swf and v_sw.id = v_dw.id then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'same');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'dest_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'dest_warehouse_id') <> 'string' or (p_transfer ->> 'dest_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_transfer -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_transfer -> 'note') = 'string' and char_length(btrim(p_transfer ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_transfer ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_bt := false; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'note') then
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
          elsif not v_item.is_active then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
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
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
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
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      -- one (item, batch) once
      if v_itemf and jsonb_array_length(v_errors) = v_n0 then
        v_key := v_item.id::text || ':' || coalesce(v_batch::text, '');
        if v_key = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_key;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', v_factor,
                                               'qty', v_qty, 'base_qty', v_base, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- write
    v_auto := v_sw.branch_id = v_dw.branch_id and not v_staged;
    if v_id is null then
      v_created := true;
      v_id := gen_random_uuid();
      v_number := private.next_number(p_company_id, v_sw.branch_id, 'trf');
      insert into public.stock_transfers (id, company_id, number, status, source_warehouse_id, dest_warehouse_id, source_branch_id, dest_branch_id,
                                          note, auto_receive, client_request_id, request_hash, created_by, updated_by)
      values (v_id, p_company_id, v_number, 'draft', v_sw.id, v_dw.id, v_sw.branch_id, v_dw.branch_id, v_note, v_auto, v_req, v_hash,
              auth.uid(), auth.uid());
    else
      v_number := v_cur.number;
      update public.stock_transfers t
         set source_warehouse_id = v_sw.id, dest_warehouse_id = v_dw.id, source_branch_id = v_sw.branch_id, dest_branch_id = v_dw.branch_id,
             note = v_note, auto_receive = v_auto, request_hash = v_hash, updated_at = now(), updated_by = auth.uid()
       where t.company_id = p_company_id and t.id = v_id;
      delete from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id;
    end if;
    insert into public.stock_transfer_lines (company_id, transfer_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, note)
    select p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
           (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'note'
      from jsonb_array_elements(v_rows) x;
    perform private.audit_event(p_company_id, 'stock_transfer_save_draft', 'stock_transfers', v_id, v_number,
      jsonb_build_object('created', v_created, 'lines', jsonb_array_length(v_rows), 'auto_receive', v_auto));
  else
    v_number := v_cur.number;
    v_auto := v_cur.auto_receive;
  end if;

  return jsonb_build_object('id', v_id, 'number', v_number, 'status', 'draft', 'auto_receive', v_auto, 'created', v_created,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_transfer_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.stock_transfer_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ stock_transfer_send
-- Result {id, number, status ('sent' | 'received' for a same-branch transfer that receives at once), auto_received, entry_id (null when
-- nothing is posted), warnings:[{code, line, detail}]}. No cost figure. Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE (source branch),
-- SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status}, VALIDATION_FAILED {line, field:'item_id', code:'inactive' | 'not_stock'} /
-- {field:'source_warehouse_id' | 'dest_warehouse_id', code:'inactive'}, INSUFFICIENT_STOCK / EXPIRED_BATCH (engine, unchanged), PERIOD_CLOSED.
create or replace function public.stock_transfer_send(p_company_id uuid, p_transfer_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_pre public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_errors jsonb;
  v_tz text;
  v_date date;
  v_at timestamptz := now();
  v_transit uuid;
  v_items uuid[];
  r record;
  v_out jsonb;
  v_in jsonb;
  v_x numeric;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_costs jsonb := '{}'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');
  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.source_branch_id);

  -- the one atomic transition (the update takes the document lock first)
  update public.stock_transfers t
     set status = case when t.auto_receive then 'received' else 'sent' end,
         sent_at = now(), sent_by = auth.uid(),
         received_at = case when t.auto_receive then now() end, received_by = case when t.auto_receive then auth.uid() end,
         updated_at = now(), updated_by = auth.uid()
   where t.company_id = p_company_id and t.id = p_transfer_id and t.status = 'draft'
  returning * into v_doc;
  if not found then
    select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  if v_doc.source_branch_id <> v_pre.source_branch_id then
    perform private.authorize(p_company_id, 'inventory.transfer', v_doc.source_branch_id);
  end if;

  -- what the draft named must still be usable
  select coalesce(jsonb_agg(e order by (e ->> 'line')::int nulls first), '[]'::jsonb) into v_errors from (
    select jsonb_build_object('line', l.line_no, 'field', 'item_id', 'code', case when i.kind <> 'stock' then 'not_stock' else 'inactive' end) e
      from public.stock_transfer_lines l join public.items i on i.company_id = l.company_id and i.id = l.item_id
     where l.company_id = p_company_id and l.transfer_id = v_doc.id and (i.kind <> 'stock' or not i.is_active)
    union all
    select jsonb_build_object('field', 'source_warehouse_id', 'code', 'inactive') from public.warehouses w
     where w.company_id = p_company_id and w.id = v_doc.source_warehouse_id and not w.is_active
    union all
    select jsonb_build_object('field', 'dest_warehouse_id', 'code', 'inactive') from public.warehouses w
     where w.company_id = p_company_id and w.id = v_doc.dest_warehouse_id and not w.is_active) q;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
  perform private.lock_items(v_items);
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_date := (v_at at time zone v_tz)::date;
  select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
  if v_transit is null and not v_doc.auto_receive then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'transit_warehouse', 'code', 'not_found')))::text;
  end if;

  for r in select l.* from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_doc.source_warehouse_id, r.item_id, r.batch_id, - r.base_qty, null,
               'transfer_out', 'stock_transfer', v_doc.id, r.id, v_at);
    v_x := - (v_out ->> 'cost_amount')::numeric;
    for v_w in select w from jsonb_array_elements(v_out -> 'warnings') w loop
      v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
    end loop;
    if v_doc.auto_receive then
      -- out and in in one transaction: the destination takes exactly what left the source; nothing is posted
      v_in := private.apply_stock_move(p_company_id, v_doc.dest_branch_id, v_doc.dest_warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer', v_doc.id, r.id, v_at, v_x);
      for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
    else
      v_in := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer', v_doc.id, r.id, v_at);
      insert into public.stock_transfer_line_costs (company_id, transfer_id, line_id, cost_amount) values (p_company_id, v_doc.id, r.id, v_x);
      v_costs := v_costs || jsonb_build_object(r.line_no::text, v_x);
    end if;
  end loop;

  if v_doc.auto_receive then
    update public.stock_transfer_lines l set qty_received = l.qty, received_base_qty = l.base_qty
     where l.company_id = p_company_id and l.transfer_id = v_doc.id;
  else
    -- one pair per line, in line order
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_x := (v_costs ->> r.line_no::text)::numeric;
      if v_x > 0 then
        v_lines := v_lines || jsonb_build_array(
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'debit', v_x, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.source_branch_id, 'credit', v_x, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_lines) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_send', v_doc.id,
                   'تحويل مخزني — إرسال ' || v_doc.number, v_lines);
    end if;
  end if;

  perform private.audit_event(p_company_id, 'stock_transfer_send', 'stock_transfers', v_doc.id, v_doc.number,
    jsonb_build_object('lines', (select count(*) from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id),
                       'auto_received', v_doc.auto_receive, 'entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'auto_received', v_doc.auto_receive,
                            'entry_id', v_entry, 'warnings', v_warn);
end $$;
revoke execute on function public.stock_transfer_send(uuid, uuid) from public, anon;
grant execute on function public.stock_transfer_send(uuid, uuid) to authenticated;

-- ================================================================ stock_transfer_receive
-- p_lines = [{line_id, qty_received, note?}] or {request_id?, lines:[...]}; EVERY line of the transfer exactly once; qty_received in the
-- line's unit, 0 <= q <= qty sent; a short line needs a non-empty note and p_approval {token} of a member holding inventory.adjust who is
-- not the caller, whose approval covers the SOURCE branch (the one that bears the loss), and whose token was issued by
-- approval_request_v2 bound to this transfer ({"type":"stock_transfer","id":<this transfer>,"reason":"transfer_shortage"}); EXCEPT that a receiver whose
-- company role is owner needs no approver (O16: self_approved in the audit event). The receipt is final. Result {id, number, status:'received', shortage, entry_id, shortage_entry_id,
-- lines:[{line_id, line_no, qty_sent, qty_received, qty_short}], warnings} (+ replayed:true); no cost figure.
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE (destination branch), SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- DUPLICATE {field:'request_id'}, APPROVAL_REQUIRED {reason:'transfer_shortage'}, INVALID_APPROVER (generic: unknown, expired, used,
-- unauthorised or not bound to this transfer; {reason:'approver_branch'}: the approver does not cover the source branch), VALIDATION_FAILED {errors:[{field, code,
-- line?}]}: lines (invalid | too_many_lines | incomplete), request_id (invalid | conflict), per element {line}: line_id (required | invalid |
-- duplicate | not_found), qty_received (required | invalid | exceeds_sent), note (invalid | required), PERIOD_CLOSED.
create or replace function public.stock_transfer_receive(p_company_id uuid, p_transfer_id uuid, p_lines jsonb, p_approval jsonb default null)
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
  v_pre public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_pass int;
  v_replay boolean := false;
  v_seen uuid[] := '{}';
  v_lid uuid;
  v_ln public.stock_transfer_lines%rowtype;
  v_q numeric;
  v_qbase numeric;
  v_note text;
  v_short boolean := false;
  v_plan jsonb := '[]'::jsonb;        -- {line_id, q, base, note} per payload element
  v_covered int := 0;
  v_approver uuid;
  v_role text;                        -- the receiver's company role (the owner exception)
  v_self boolean := false;            -- an owner receiving a shortage approves it himself
  v_items uuid[];
  v_transit uuid;
  v_tz text;
  v_date date;
  v_at timestamptz := now();
  r record;
  v_x numeric;
  v_part numeric;
  v_loss numeric;
  v_out jsonb;
  v_in jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_res jsonb := '{}'::jsonb;         -- line_no -> {part, loss}
  v_rl jsonb := '[]'::jsonb;
  v_sl jsonb := '[]'::jsonb;
  v_entry uuid;
  v_sentry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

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
  elsif jsonb_array_length(v_arr) > 200 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200)))::text;
  end if;
  for v_el in select e from jsonb_array_elements(v_arr) e loop
    v_i := v_i + 1;
    v_lid := null;
    if jsonb_typeof(v_el) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_el) k loop
      if v_k not in ('line_id', 'qty_received', 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_el -> 'line_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(v_el -> 'line_id') <> 'string' then raise exception 'x'; end if;
        v_lid := (v_el ->> 'line_id')::uuid;
        if v_lid = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_lid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'invalid');
      end;
    end if;
    v_txt := case when jsonb_typeof(v_el -> 'qty_received') in ('number', 'string') then v_el ->> 'qty_received' end;
    if coalesce(jsonb_typeof(v_el -> 'qty_received'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'required');
    elsif v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(v_el -> 'note'), 'null') <> 'null'
       and (jsonb_typeof(v_el -> 'note') <> 'string' or char_length(btrim(v_el ->> 'note')) > 400) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_md5 := md5(v_arr::text);

  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.dest_branch_id);

  -- ---------------------------------------------------------------- the replay, then the one atomic transition (a second pass finds the
  -- winner of a race that carried the same request_id)
  -- one request_id is serialised per company: a second transfer using it waits, then finds the first and answers request_id/conflict
  -- (never a raw unique violation of stock_transfers_receive_request_uq)
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_receive:' || p_company_id::text || ':' || v_req::text, 0));
  end if;
  for v_pass in 1..2 loop
    if v_req is not null then
      select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.receive_request_id = v_req;
      if found then
        perform private.authorize(p_company_id, 'inventory.transfer', v_prev.dest_branch_id);
        if v_prev.received_by is distinct from auth.uid() then
          raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
        end if;
        if v_prev.id <> p_transfer_id or v_prev.receive_hash is distinct from v_md5 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
        end if;
        v_replay := true;
        v_doc := v_prev;
        exit;
      end if;
    end if;
    if v_pass = 2 then
      select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
    end if;
    update public.stock_transfers t
       set status = 'received', received_at = now(), received_by = auth.uid(), receive_request_id = v_req, receive_hash = v_md5,
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = p_transfer_id and t.status = 'sent'
    returning * into v_doc;
    exit when found;
  end loop;

  if not v_replay then
    if v_doc.dest_branch_id <> v_pre.dest_branch_id then
      perform private.authorize(p_company_id, 'inventory.transfer', v_doc.dest_branch_id);
    end if;

    -- -------------------------------------------------------------- the lines against the stored ones
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_arr) e loop
      v_i := v_i + 1;
      select * into v_ln from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (v_el ->> 'line_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'not_found');
        continue;
      end if;
      v_covered := v_covered + 1;
      v_q := (v_el ->> 'qty_received')::numeric;
      v_note := nullif(btrim(v_el ->> 'note'), '');
      v_qbase := v_q * v_ln.factor;
      if v_q > v_ln.qty then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'exceeds_sent');
        continue;
      elsif v_qbase <> round(v_qbase, 6) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
        continue;
      end if;
      if v_q < v_ln.qty then
        v_short := true;
        if v_note is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
        end if;
      end if;
      v_plan := v_plan || jsonb_build_object('line_id', v_ln.id, 'q', v_q, 'base', v_qbase, 'note', v_note);
    end loop;
    if v_covered < (select count(*) from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id)
       and not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'line_id') then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'incomplete');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the approval of a shortage (O6): another member holding inventory.adjust
    perform set_config('mizan.approver_id', '', true);
    if v_short then
      select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.user_id = auth.uid() and m.status = 'active';
      if v_role = 'owner' and (p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '') then
        v_self := true;                                  -- O16: the owner approves his own shortage; no approver is recorded (only when NO token is supplied: R37 m-3,
                                                         -- a supplied token is always verified, consumed and recorded, by the branch below)
      else
        if p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '' then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                        jsonb_build_object('type', 'stock_transfer', 'id', v_doc.id, 'reason', 'transfer_shortage'));
        if exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_approver and m.user_id = auth.uid()) then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        -- R32: the loss is charged to the SOURCE branch, so the approver must cover it (all_branches or a member_branches row)
        if not exists (select 1 from public.company_members m
                        where m.company_id = p_company_id and m.id = v_approver
                          and (m.all_branches or exists (select 1 from public.member_branches mb
                                                          where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_doc.source_branch_id))) then
          raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
        end if;
        update public.stock_transfers t set shortage_approved_by = v_approver where t.company_id = p_company_id and t.id = v_doc.id;
      end if;
    end if;

    -- -------------------------------------------------------------- the moves (items locked ascending first)
    select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
    perform private.lock_items(v_items);
    select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone v_tz)::date;

    for r in select l.*, k.cost_amount as x from public.stock_transfer_lines l
               left join public.stock_transfer_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.transfer_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_x := coalesce(r.x, 0);
      select (e ->> 'base')::numeric, e ->> 'note' into v_qbase, v_note from jsonb_array_elements(v_plan) e where (e ->> 'line_id')::uuid = r.id;
      v_part := case when v_qbase = r.base_qty then v_x when v_qbase = 0 then 0 else round(v_x * v_qbase / r.base_qty, 2) end;
      if v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - v_qbase, null,
                   'transfer_out', 'stock_transfer', v_doc.id, r.id, v_at);
        v_in := private.apply_stock_move(p_company_id, v_doc.dest_branch_id, v_doc.dest_warehouse_id, r.item_id, r.batch_id, v_qbase, null,
                  'transfer_in', 'stock_transfer', v_doc.id, r.id, v_at, v_part);
        v_part := (v_in ->> 'cost_amount')::numeric;           -- exactly what the engine returned
        for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
      end if;
      if r.base_qty - v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - (r.base_qty - v_qbase), null,
                   'write_off', 'stock_transfer', v_doc.id, r.id, v_at);
      end if;
      v_res := v_res || jsonb_build_object(r.line_no::text, jsonb_build_object('part', v_part, 'loss', v_x - v_part));
    end loop;

    -- -------------------------------------------------------------- the entries, one pair per line in line order
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_part := (v_res -> r.line_no::text ->> 'part')::numeric;
      v_loss := (v_res -> r.line_no::text ->> 'loss')::numeric;
      if v_part > 0 then
        v_rl := v_rl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.dest_branch_id, 'debit', v_part, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_part, 'memo', 'سطر ' || r.line_no));
      end if;
      if v_loss > 0 then
        v_sl := v_sl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.source_branch_id, 'debit', v_loss, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_loss, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_rl) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.dest_branch_id, v_date, 'stock_transfer_receive', v_doc.id,
                   'تحويل مخزني — استلام ' || v_doc.number, v_rl);
    end if;
    if jsonb_array_length(v_sl) > 0 then
      v_sentry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_shortage', v_doc.id,
                    'تحويل مخزني — نقص عند الاستلام ' || v_doc.number, v_sl);
    end if;

    update public.stock_transfer_lines l
       set qty_received = (p ->> 'q')::numeric, received_base_qty = (p ->> 'base')::numeric, receive_note = p ->> 'note'
      from jsonb_array_elements(v_plan) p
     where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (p ->> 'line_id')::uuid;

    perform private.audit_event(p_company_id, 'stock_transfer_receive', 'stock_transfers', v_doc.id, v_doc.number,
      jsonb_build_object('lines', jsonb_array_length(v_plan), 'shortage', v_short, 'entry_id', v_entry, 'shortage_entry_id', v_sentry,
                         'self_approved', v_self));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_receive' and e.source_id = v_doc.id;
    select e.id into v_sentry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_shortage' and e.source_id = v_doc.id;
    v_short := exists (select 1 from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.qty_received < l.qty);
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'received', 'shortage', v_short,
    'entry_id', v_entry, 'shortage_entry_id', v_sentry,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'qty_sent', l.qty, 'qty_received', l.qty_received,
                                                           'qty_short', l.qty - l.qty_received) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id),
    'warnings', case when v_replay then '[]'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke execute on function public.stock_transfer_receive(uuid, uuid, jsonb, jsonb) from public, anon;
grant execute on function public.stock_transfer_receive(uuid, uuid, jsonb, jsonb) to authenticated;

-- ================================================================ stock_transfer_cancel
-- A draft, or a sent transfer before its receipt (a received transfer is final: DOCUMENT_NOT_DRAFT). A sent transfer's goods come back
-- from transit to the SOURCE warehouse with the exact amount X, and an opposite entry is posted (Dr inventory / Cr goods_in_transit X,
-- source_type stock_transfer_cancel, dated the day of the cancel; the entry of the send stays).
-- p_reason is optional, at most 400 characters. Result {id, number, status:'cancelled', was_sent, entry_id, warnings}; no cost figure.
-- Errors: INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE (source branch), SUBSCRIPTION_READ_ONLY, NOT_FOUND, DOCUMENT_NOT_DRAFT {status},
-- VALIDATION_FAILED {field:'reason', code:'invalid'}, PERIOD_CLOSED.
create or replace function public.stock_transfer_cancel(p_company_id uuid, p_transfer_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text;
  v_pre public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_was_sent boolean;
  v_items uuid[];
  v_transit uuid;
  v_tz text;
  v_date date;
  v_at timestamptz := now();
  r record;
  v_in jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_back jsonb := '{}'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_amt numeric;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');
  v_reason := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:] ]+|[[:space:] ]+$', '', 'g'), '');
  if char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.source_branch_id);

  update public.stock_transfers t
     set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason, updated_at = now(), updated_by = auth.uid()
   where t.company_id = p_company_id and t.id = p_transfer_id and t.status in ('draft', 'sent')
  returning * into v_doc;
  if not found then
    select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
  end if;
  -- final fix wave (I-2): the scope is judged again on the row as updated (locked): a concurrent save may have moved the draft's source
  -- to another branch; a refusal rolls the update back
  if v_doc.source_branch_id <> v_pre.source_branch_id then
    perform private.authorize(p_company_id, 'inventory.transfer', v_doc.source_branch_id);
  end if;
  v_was_sent := v_doc.sent_at is not null;

  if v_was_sent then
    select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
    perform private.lock_items(v_items);
    select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone v_tz)::date;
    for r in select l.*, k.cost_amount as x from public.stock_transfer_lines l
               left join public.stock_transfer_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.transfer_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      perform private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - r.base_qty, null,
                'transfer_out', 'stock_transfer_cancel', v_doc.id, r.id, v_at);
      v_in := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_doc.source_warehouse_id, r.item_id, r.batch_id, r.base_qty, null,
                'transfer_in', 'stock_transfer_cancel', v_doc.id, r.id, v_at, coalesce(r.x, 0));
      for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
        v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
      end loop;
      v_back := v_back || jsonb_build_object(r.line_no::text, (v_in ->> 'cost_amount')::numeric);
    end loop;
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_amt := (v_back ->> r.line_no::text)::numeric;
      if v_amt > 0 then
        v_lines := v_lines || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.source_branch_id, 'debit', v_amt, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_amt, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_lines) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_cancel', v_doc.id,
                   'تحويل مخزني — إلغاء ' || v_doc.number, v_lines);
    end if;
  end if;

  perform private.audit_event(p_company_id, 'stock_transfer_cancel', 'stock_transfers', v_doc.id, v_doc.number,
    jsonb_build_object('was_sent', v_was_sent, 'reason', v_reason, 'entry_id', v_entry));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'cancelled', 'was_sent', v_was_sent, 'entry_id', v_entry,
                            'warnings', v_warn);
end $$;
revoke execute on function public.stock_transfer_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.stock_transfer_cancel(uuid, uuid, text) to authenticated;
