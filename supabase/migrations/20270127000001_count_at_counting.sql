-- T014-1: a stock count compares each line with the book at the moment THAT LINE was counted, not at the moment the count is posted.
-- Before: difference = counted - (book at start + every move up to the posting), so a sale made after a line was counted was put back into the stock and
-- booked as a gain (book 100, counted 98, 21 sold, posted: +19 and 98 instead of -2 and 77).
-- Decisions (owner, 25 and 26 Dec 2026):
--  A. difference = counted - (book at start + the moves of the item, batch and warehouse that arrived after the start and whose clock is at or before the
--     line's counted_at). The clock of a move: a till sale = the earlier of the device's sale time and its arrival (an offline sale made before the counting
--     and uploaded after it was seen by the counter; a device clock set ahead never moves a sale past its arrival); a document dated before the day it was
--     entered = its own date (the end of that day: its goods were on the shelf, or gone, when the line was counted; the reason of O33); anything else, a
--     delivery note and its reversal included = its creation. stock_count_lines.moves_after_qty holds that sum: book + moves + difference = counted, as before.
--  A2. (owner, 26 Dec) a cancellation or a reversal is a correction of the record: it takes the clock of the move it reverses, so the two are zero together in
--     the eyes of the count (cancelled invoices, reversed write-offs and delivery notes, cancelled transfers, an undone opening balance; NOT the return
--     documents, which are goods that moved). Its accepted cost: goods that really came back with no return document are missing from the count;
--     stock_count_review tells how many such corrections came after each line was counted (corrected_moves, corrected_qty).
--  B. counted_at is read AFTER the locks of a stock move on all the items of the call, so "before" and "after" are well ordered. A line saved again takes the
--     new moment; a replay of a request writes nothing. Lock order: count row -> the warehouse's claim -> items ascending -> period -> engine -> journal.
--  C. What the rule cannot know: a device clock ahead with an offline sale made before the counting, a device clock behind with a sale made after it, and
--     goods on the shelf whose document is entered after the counting and dated the same day. stock_count_review says what moved after each line was counted.
--  D. TILL_NOT_SYNCED: a till of the warehouse with an open shift that uploaded nothing since the last counted line. TILL_SALES_WAITING: sales of its tills the
--     server refused and nobody decided. Both before the post (stock_count_review) and in its result; neither refuses it.
--  E. SALE_BEFORE_COUNT: a till sale that arrives after the post of a count that counted its item later than the sale. The sale is always accepted; a review
--     issue (sync_issues, the existing board) keeps it, the bell tells the owner and who posted the count, and a new posted count of the items ends it.
--     A till whose clock is known to run behind (its own uploads show it) is measured by the corrected time, so a sale made after the counting is not told.
--     Closing it without a new count needs inventory.count.post, and is audited (sync_issue_resolve, action accept, with its warnings).
--  F. Counts already posted are not touched. A count in progress goes on: its lines carry the start of the request that saved them, which is after the counting
--     and before the write. No table, column, policy, permission or row changes here.
-- The date rules stay as they are (private.stock_doc_date_errors: a document dated on or before the day of a posted count would count twice).
-- Redefined, same signature, security and grants; what is added stands between the marks T14 (scripts/__tests__/t14-bodies.test.mjs): stock_count_record,
-- stock_count_post, private.pos_doc_apply, sync_issue_resolve, alerts_counts. New: stock_count_review, stock_count_late_sales, two private readers.
set local lock_timeout = '5s';

-- ================================================================ private.stock_count_figures (new): what the post and its review read, in one place
-- {lines:[{line_id, seen_qty, after_qty, corrected_qty, corrected_moves, diff_qty, balance_qty}] (counted lines only), warnings:[{code, line, detail}]}.
-- corrected_*: the cancellations and reversals made after the line was counted, of moves the counter had seen (they are part of seen_qty). Quantities only.
-- The caller has authorized the user. stock_count_post calls it under the item locks; the review screen without them (the post reads again).
create or replace function private.stock_count_figures(p_company uuid, p_count uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_k public.stock_counts%rowtype;
  v_tz text;
  v_last timestamptz;       -- the moment of the last counted line
  v_lines jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_x jsonb;
begin
  select * into v_k from public.stock_counts k where k.company_id = p_company and k.id = p_count;
  select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company;
  select max(l.counted_at) into v_last from public.stock_count_lines l where l.company_id = p_company and l.count_id = p_count and l.counted_qty is not null;

  -- the clock of a move (decision A); a cancellation or a reversal takes the clock of the move it reverses (decision A2), found by the link of its document: k is
  -- that link, o the move. Every move of a document has the document's clock, so its item, batch and warehouse are enough. A reversal is never reversed itself.
  -- "Not in the book at the start" is decided by the arrival alone (created_at > started_at)
  select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'seen_qty', x.seen, 'after_qty', x.aft, 'corrected_qty', x.cor, 'corrected_moves', x.n_cor, 'diff_qty', l.counted_qty - (l.book_qty_at_start + x.seen),
           'balance_qty', coalesce((select sum(sb.qty) from public.stock_balances sb where sb.company_id = p_company and sb.warehouse_id = v_k.warehouse_id and sb.item_id = l.item_id
                                                                                 and sb.batch_id is not distinct from l.batch_id), 0)) order by l.line_no), '[]'::jsonb)
    into v_lines
    from public.stock_count_lines l
    cross join lateral (
      select coalesce(sum(y.qty) filter (where y.at <= l.counted_at), 0) as seen, coalesce(sum(y.qty) filter (where y.at > l.counted_at), 0) as aft,
             coalesce(sum(y.qty) filter (where y.reverses and y.at <= l.counted_at and y.created_at > l.counted_at), 0) as cor,
             count(*) filter (where y.reverses and y.at <= l.counted_at and y.created_at > l.counted_at) as n_cor
        from (select m.qty, m.created_at, o.id is not null as reverses,
                     case when i.id is not null then least(i.client_created_at, e.created_at)                                   -- a till sale
                          when (e.move_date at time zone v_tz)::date < (e.created_at at time zone v_tz)::date then e.move_date    -- a document dated before the day it was entered
                          else e.created_at end as at
                from public.stock_moves m
                left join public.stock_adjustments v on m.move_type = 'write_off_reversal' and m.source_type = 'stock_adjustment_reversal' and v.company_id = m.company_id and v.id = m.source_id
                left join (values ('sale_return', 'sales_invoice', 'sale', 'sales_invoice'),                                  -- sales_invoice_cancel (a RETURN has the source sales_return)
                                  ('purchase_return', 'purchase_invoice', 'purchase_receipt', 'purchase_invoice'),            -- purchase_invoice_cancel (likewise)
                                  ('delivery_reversal', 'delivery_note', 'delivery', 'delivery_note'),                        -- delivery_note_reverse
                                  ('transfer_in', 'stock_transfer_cancel', 'transfer_out', 'stock_transfer'),                 -- stock_transfer_cancel, back in the warehouse it left
                                  ('write_off_reversal', 'stock_adjustment_reversal', 'write_off', 'stock_adjustment')        -- stock_adjustment_reverse
                          ) k(move_type, source_type, o_type, o_source) on k.move_type = m.move_type and k.source_type = m.source_type
                left join lateral (select p.id, p.move_type, p.source_type, p.source_id, p.move_date, p.created_at from public.stock_moves p
                                    where p.company_id = m.company_id and p.source_type = k.o_source and p.source_id = coalesce(v.reverses_id, m.source_id) and p.move_type = k.o_type
                                      and p.item_id = m.item_id and p.warehouse_id = m.warehouse_id and p.batch_id is not distinct from m.batch_id
                                   union all                                                                                    -- opening_stock_undo: the line of the reversal is the move
                                   select p.id, p.move_type, p.source_type, p.source_id, p.move_date, p.created_at from public.stock_moves p
                                    where m.move_type = 'opening_reversal' and p.company_id = m.company_id and p.id = m.source_line_id
                                   limit 1) o on true
                cross join lateral (select coalesce(o.move_type, m.move_type) as move_type, coalesce(o.source_type, m.source_type) as source_type, coalesce(o.source_id, m.source_id) as source_id,
                                           coalesce(o.move_date, m.move_date) as move_date, coalesce(o.created_at, m.created_at) as created_at) e
                left join public.sales_invoices i on e.move_type = 'sale' and e.source_type = 'sales_invoice' and i.company_id = m.company_id and i.id = e.source_id and i.origin = 'pos'
               where m.company_id = p_company and m.item_id = l.item_id and m.warehouse_id = v_k.warehouse_id
                 and m.batch_id is not distinct from l.batch_id and m.created_at > v_k.started_at) y) x
   where l.company_id = p_company and l.count_id = p_count and l.counted_qty is not null;

  -- the tills that sell from this warehouse (a till sells from its branch's sales warehouse only)
  if v_last is not null and exists (select 1 from public.warehouses w where w.company_id = p_company and w.id = v_k.warehouse_id and w.kind = 'normal' and w.is_default_sales and w.is_active) then
    select jsonb_agg(jsonb_build_object('id', t.id, 'code', t.code, 'name', t.name, 'last_sync_at', t.last_sync_at) order by t.code) into v_x
      from public.pos_terminals t
     where t.company_id = p_company and t.branch_id = v_k.branch_id and t.status = 'active'
       and (t.last_sync_at is null or t.last_sync_at < v_last)
       and exists (select 1 from public.pos_shifts s where s.company_id = p_company and s.terminal_id = t.id and s.status = 'open');
    if v_x is not null then
      v_warn := v_warn || jsonb_build_object('code', 'TILL_NOT_SYNCED', 'line', null, 'detail', jsonb_build_object('terminals', v_x));
    end if;
    -- sales a till uploaded and the server refused: when they are put right they leave the stock, though they were made before the counting
    select jsonb_build_object('count', count(*), 'numbers', coalesce(jsonb_agg(q.number order by q.number) filter (where q.n <= 10 and q.number is not null), '[]'::jsonb)) into v_x
      from (select s.payload ->> 'number' as number, row_number() over (order by s.created_at, s.id) as n
              from public.sync_issues s
             where s.company_id = p_company and s.branch_id = v_k.branch_id and s.status = 'open' and s.kind = 'rejected' and s.doc_type = 'invoice'
               and coalesce(least(private.pos_ts(s.payload -> 'client_created_at'), s.created_at) <= v_last, true)) q;
    if (v_x ->> 'count')::int > 0 then
      v_warn := v_warn || jsonb_build_object('code', 'TILL_SALES_WAITING', 'line', null, 'detail', v_x);
    end if;
  end if;
  return jsonb_build_object('lines', v_lines, 'warnings', v_warn);
end $$;
revoke execute on function private.stock_count_figures(uuid, uuid) from public, anon, authenticated;

-- ================================================================ private.stock_count_late (new): the late till sales that still wait for a correction
-- One row per open review (SALE_BEFORE_COUNT), count and item. A row is gone when the review is closed, or when another count covers the item: posted after the
-- sale arrived, with every line of the item (every batch) counted, and counted after the sale was made. Read by the bell, the counts screens and sync_issue_resolve.
create or replace function private.stock_count_late(p_company uuid)
returns table (issue_id uuid, branch_id uuid, warehouse_id uuid, count_id uuid, count_number text, posted_by uuid, sold_at timestamptz, item_id uuid, qty numeric)
language sql stable security definer set search_path = ''
as $$
  select s.id, k.branch_id, k.warehouse_id, k.id, k.number, k.posted_by, (w.e -> 'detail' ->> 'sold_at')::timestamptz, (it ->> 'item_id')::uuid, (it ->> 'qty')::numeric
    from public.sync_issues s
    cross join lateral jsonb_array_elements(s.error_detail -> 'warnings') w(e)
    cross join lateral jsonb_array_elements(w.e -> 'detail' -> 'counts') c
    cross join lateral jsonb_array_elements(c -> 'items') it
    join public.stock_counts k on k.company_id = s.company_id and k.id = (c ->> 'count_id')::uuid
   where s.company_id = p_company and s.status = 'open' and s.kind = 'review' and s.error_detail -> 'warnings' @> '[{"code": "SALE_BEFORE_COUNT"}]'::jsonb
     and w.e ->> 'code' = 'SALE_BEFORE_COUNT'
     and not exists (select 1 from public.stock_counts n
                      where n.company_id = p_company and n.warehouse_id = k.warehouse_id and n.status = 'posted' and n.id <> k.id and n.posted_at > s.created_at
                        and exists (select 1 from public.stock_count_lines l where l.company_id = p_company and l.count_id = n.id and l.item_id = (it ->> 'item_id')::uuid)
                        and not exists (select 1 from public.stock_count_lines l where l.company_id = p_company and l.count_id = n.id and l.item_id = (it ->> 'item_id')::uuid
                                           and (l.counted_at is null or l.counted_at < (w.e -> 'detail' ->> 'sold_at')::timestamptz)));
$$;
revoke execute on function private.stock_count_late(uuid) from public, anon, authenticated;

-- ================================================================ public.stock_count_review (new)
-- What the post of a SUBMITTED count will do, before it is asked: {id, status, lines:[{line_id, seen_qty, after_qty, corrected_qty, corrected_moves, diff_qty,
-- balance_qty, final_qty}],
-- warnings:[{code, line, detail}]}. Any other status: both lists empty (a count in progress stays blind). Any active member of the count's branch, as the lines
-- themselves; the warnings name tills and sales, so they are only for who may post. Quantities only. Errors: NOT_FOUND, BRANCH_OUT_OF_SCOPE.
create or replace function public.stock_count_review(p_company_id uuid, p_count_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_doc public.stock_counts%rowtype;
  v_fig jsonb := '{"lines": [], "warnings": []}'::jsonb;
begin
  perform private.authorize(p_company_id, null, null, false);
  select * into v_doc from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, null, v_doc.branch_id, false);
  if v_doc.status = 'submitted' then
    v_fig := private.stock_count_figures(p_company_id, p_count_id);
  end if;
  return jsonb_build_object('id', v_doc.id, 'status', v_doc.status,
    'lines', (select coalesce(jsonb_agg(l || jsonb_build_object('final_qty', (l ->> 'balance_qty')::numeric + (l ->> 'diff_qty')::numeric) order by n), '[]'::jsonb)
                from jsonb_array_elements(v_fig -> 'lines') with ordinality t(l, n)),
    'warnings', case when private.has_permission(p_company_id, 'inventory.count.post') then v_fig -> 'warnings' else '[]'::jsonb end);
end $$;
revoke execute on function public.stock_count_review(uuid, uuid) from public, anon;
grant execute on function public.stock_count_review(uuid, uuid) to authenticated;

-- ================================================================ public.stock_count_late_sales (new)
-- The posted counts that till sales made before the counting reached afterwards: {counts:[{count_id, number, warehouse_id, branch_id, sales, sold_from, sold_to,
-- items:[{item_id, qty}]}]}, newest count first. The owner sees all, a member the counts he posted himself, inside his branches; nobody else sees any.
create or replace function public.stock_count_late_sales(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_member uuid := private.authorize(p_company_id, null, null, false);
  v_owner boolean := exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_member and m.role = 'owner');
begin
  return jsonb_build_object('counts', (
    select coalesce(jsonb_agg(jsonb_build_object('count_id', g.count_id, 'number', g.count_number, 'warehouse_id', g.warehouse_id, 'branch_id', g.branch_id, 'sales', g.sales,
             'sold_from', g.sold_from, 'sold_to', g.sold_to, 'items', g.items) order by g.posted_at desc, g.count_id), '[]'::jsonb)
      from (select r.count_id, r.count_number, r.warehouse_id, r.branch_id, k.posted_at, (select count(distinct z.issue_id)::int from private.stock_count_late(p_company_id) z where z.count_id = r.count_id) as sales, min(r.sold_from) as sold_from, max(r.sold_to) as sold_to,
                   jsonb_agg(jsonb_build_object('item_id', r.item_id, 'qty', trim_scale(r.qty)) order by r.item_id) as items
              from (select x.count_id, x.count_number, x.warehouse_id, x.branch_id, x.item_id, sum(x.qty) as qty, min(x.sold_at) as sold_from, max(x.sold_at) as sold_to
                      from private.stock_count_late(p_company_id) x
                     where (v_owner or x.posted_by = auth.uid()) and private.can_access_branch(p_company_id, x.branch_id)
                     group by 1, 2, 3, 4, 5) r
              join public.stock_counts k on k.company_id = p_company_id and k.id = r.count_id
             group by r.count_id, r.count_number, r.warehouse_id, r.branch_id, k.posted_at) g));
end $$;
revoke execute on function public.stock_count_late_sales(uuid) from public, anon;
grant execute on function public.stock_count_late_sales(uuid) to authenticated;

-- ================================================================ public.stock_count_record (latest earlier body: 20261218000012_inv_ui_reads.sql)
create or replace function public.stock_count_record(p_company_id uuid, p_count_id uuid, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_count_record$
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
/*T14>*/  v_at timestamptz;     -- the moment of counting of the lines of this call/*<T14*/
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
      select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_el ->> 'item_id')::uuid
         for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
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
      -- T003 9c (O22): a count is entered in the item's base unit
      if v_itemf and private.qty_fraction_check(p_company_id, v_item.id, v_item.base_unit_id, (v_el ->> 'counted_qty')::numeric, 1) is not null then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'fraction_not_allowed');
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
      -- final fix wave (M-10 / Task 6 m-1): the ON CONFLICT above only skips this count's own claims; a claim that another count holds after
      -- the insert (a refactor that drops the warehouse claim lock of stock_count_start would let one slip in) fails loudly, never silently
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
/*T14 was "      perform private.lock_items(v_new);
    end if;"*/    end if;
    -- the locks of a stock move, on every item of the call at once and ascending, THEN the clock: a move of the item is either committed and before this
    -- moment, or created after it (the engine stamps a move under the same lock)
    perform private.lock_items((select array_agg(distinct (f.value ->> 'item_id')::uuid) from jsonb_each(v_final) f));
    v_at := clock_timestamp();/*<T14*/
    select coalesce(max(l.line_no), 0) into v_next from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id;
    for v_e in select f.value from jsonb_each(v_final) f
                order by (f.value ->> 'item_id'), (f.value ->> 'batch_id') nulls first loop
      select true into v_exists from public.stock_count_lines l
       where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (v_e ->> 'item_id')::uuid
         and l.batch_id is not distinct from (v_e ->> 'batch_id')::uuid;
      if v_exists is true then
        update public.stock_count_lines l set counted_qty = (v_e ->> 'qty')::numeric, counted_by = auth.uid(), /*T14 was "counted_at = now()"*/counted_at = v_at/*<T14*/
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
        values (p_company_id, p_count_id, v_next, (v_e ->> 'item_id')::uuid, (v_e ->> 'batch_id')::uuid, v_book, (v_e ->> 'qty')::numeric, /*T14 was "auth.uid(), now());"*/auth.uid(), v_at);/*<T14*/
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
end $mz12_count_record$;

-- ================================================================ public.stock_count_post (latest earlier body: 20270126000004_delivery_guards.sql)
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
/*T14>*/  v_fig jsonb;          -- private.stock_count_figures, read under the item locks/*<T14*/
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

/*T14>*/  v_fig := private.stock_count_figures(p_company_id, v_doc.id);
  v_warn := v_warn || (v_fig -> 'warnings');/*<T14*/
/*T14 was "  for r in select l.* from public.stock_count_lines l where l.company_id"*/  for r in select l.*, f.seen_qty from public.stock_count_lines l left join jsonb_to_recordset(v_fig -> 'lines') as f(line_id uuid, seen_qty numeric) on f.line_id = l.id
           where l.company_id/*<T14*/ = p_company_id and l.count_id = v_doc.id
            order by l.item_id, l.batch_id nulls first, l.line_no loop
    v_total := v_total + 1;
    if r.counted_qty is null then
      continue;                                  -- not counted: no difference, no move (decision E)
    end if;
    v_counted := v_counted + 1;
/*T14 was "    -- under the item lock: what moved after the start, in this warehouse, for this item and batch
    select coalesce(sum(m.qty), 0) into v_after from public.stock_moves m
     where m.company_id = p_company_id and m.item_id = r.item_id and m.warehouse_id = v_doc.warehouse_id
       and m.batch_id is not distinct from r.batch_id and m.created_at > v_doc.started_at;"*/    -- what moved from the start to the moment THIS line was counted; what moved later stays as it is
    v_after := r.seen_qty;/*<T14*/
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

-- ================================================================ private.pos_doc_apply (latest earlier body: 20270113000012_pos_cashier_is_uploader.sql)
create or replace function private.pos_doc_apply(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid, p_uploader uuid,
                                                 p_resolver uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_r jsonb;
  v_neg jsonb;
  v_w jsonb;
  v_id uuid;
  v_issue uuid;
  v_named uuid;
  v_sid uuid;
  v_owner uuid;
/*T14>*/  v_late jsonb;         -- the posted counts this sale was made before
  v_lag interval;       -- how far the till's clock is known to run behind/*<T14*/
begin
  -- N6 (owner O41): the cashier of every device document is the member whose session uploads it (on a resolver retry: the ORIGINAL uploader, so a
  -- retry cannot change it). The cashier an invoice or a shift names, and the cashier of the known shift a sale, a drawer movement or a close
  -- belongs to, must be p_uploader; otherwise the document is refused whole (CASHIER_NOT_UPLOADER, a rejected issue), never posted under the
  -- named member. A malformed id is left to the document's own validation.
  if p_type in ('invoice', 'shift') then
    v_named := private.pos_uuid(p_doc -> 'cashier_member_id');
    if v_named is not null and v_named is distinct from p_uploader then
      raise exception using errcode = 'P0001', message = 'CASHIER_NOT_UPLOADER',
        detail = jsonb_build_object('field', 'cashier_member_id', 'member_id', v_named, 'uploader_member_id', p_uploader)::text;
    end if;
  end if;
  if p_type in ('invoice', 'cash_movement', 'shift_close') then
    v_sid := private.pos_uuid(p_doc -> 'shift_client_uuid');
    if v_sid is not null then
      select s.cashier_member_id into v_owner from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id;
      if v_owner is null then
        -- (G) not known yet: wait for any shift being opened on this terminal (pos_shift_apply holds this row lock) and read again
        perform 1 from public.pos_terminals t where t.company_id = p_company and t.id = p_term.id for update;
        select s.cashier_member_id into v_owner from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id;
      end if;
      if v_owner is not null and v_owner is distinct from p_uploader then
        raise exception using errcode = 'P0001', message = 'CASHIER_NOT_UPLOADER',
          detail = jsonb_build_object('field', 'shift_client_uuid', 'member_id', v_owner, 'uploader_member_id', p_uploader)::text;
      end if;
    end if;
  end if;
  if p_type = 'invoice' then
    perform set_config('mizan.pos_sale_override', coalesce(private.pos_uuid(p_doc -> 'client_uuid')::text, ''), true);
    v_r := private.pos_invoice_apply(p_company, p_term, p_doc, p_batch, p_uploader, p_resolver);
    perform set_config('mizan.pos_sale_override', '', true);
    if exists (select 1 from public.companies c where c.id = p_company and c.settings -> 'allow_negative_stock' = 'false'::jsonb) then
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('line', w -> 'line', 'item_id', w -> 'detail' -> 'item_id',
                                                            'warehouse_id', w -> 'detail' -> 'warehouse_id', 'batch_id', w -> 'detail' -> 'batch_id',
                                                            'balance', w -> 'detail' -> 'balance')) order by n)
        into v_neg
        from jsonb_array_elements(coalesce(v_r -> 'warnings', '[]'::jsonb)) with ordinality x(w, n)
       where w ->> 'code' = 'NEGATIVE_STOCK';
      if v_neg is not null then
        v_w := jsonb_build_object('code', 'NEGATIVE_STOCK_SOLD', 'detail', jsonb_build_object('lines', v_neg));
        v_id := (v_r ->> 'id')::uuid;
        v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', 'NEGATIVE_STOCK_SOLD',
                                          jsonb_build_object('warnings', jsonb_build_array(v_w)), p_doc, v_id, p_uploader);
        -- the document's review issue already opened for another code: the warning joins it
        update public.sync_issues i
           set error_detail = jsonb_set(coalesce(i.error_detail, '{}'::jsonb), '{warnings}',
                                        coalesce(i.error_detail -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w))
         where i.company_id = p_company and i.id = v_issue
           and not (coalesce(i.error_detail -> 'warnings', '[]'::jsonb) @> '[{"code": "NEGATIVE_STOCK_SOLD"}]'::jsonb);
        v_r := v_r || jsonb_build_object('warnings', coalesce(v_r -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w), 'issue_id', v_issue);
      end if;
    end if;
/*T14>*/    -- a sale made before a posted count of its item was counted: that count took the goods as missing, and now they left again. The sale stands; the owner and
    -- who posted the count are told (the bell, private.stock_count_late). By item, not by batch: the upload picks the batch, which may be another than the one sold.
    -- The item locks are held, so a count posting at this moment is either seen here or has not read its moves yet
    v_id := (v_r ->> 'id')::uuid;
    -- the till's clock may run behind (the till sells up to 30 minutes behind the last server time it heard), and a sale made after the counting would look
    -- made before it. What its uploads before this one show: no sale can reach the server sooner than the clock is behind, and one made online arrives in
    -- seconds; so when the quickest of its last 20 uploads and two more took the same time within a minute, that time is the clock's. Anything less sure is 0:
    -- the alert stays, for a real late sale must be told. Read only when a posted count is in question: almost no sale
    v_lag := null;
    if exists (select 1 from public.stock_moves m join public.stock_count_lines cl on cl.company_id = m.company_id and cl.item_id = m.item_id
                 join public.stock_counts kk on kk.company_id = cl.company_id and kk.id = cl.count_id and kk.warehouse_id = m.warehouse_id and kk.status = 'posted'
                where m.company_id = p_company and m.source_type = 'sales_invoice' and m.source_id = v_id and m.move_type = 'sale'
                  and cl.counted_at >= least(m.created_at, private.pos_ts(p_doc -> 'client_created_at'))) then
    select min(d.took) into v_lag
      from (select u.took, min(u.took) over () as best
              from (select i.created_at - max(i.client_created_at) as took from public.sales_invoices i
                     where i.company_id = p_company and i.terminal_id = p_term.id and i.origin = 'pos' and i.created_at < now() and i.created_at > now() - interval '7 days'
                     group by i.created_at order by i.created_at desc limit 20) u) d
     where d.took <= d.best + interval '1 minute'
    having count(*) >= 3 and min(d.took) between interval '0' and interval '30 minutes';
    end if;
    v_lag := coalesce(v_lag, interval '0');
    select jsonb_build_object('sold_at', min(g.at), 'warehouse_id', (array_agg(g.warehouse_id))[1],
             'counts', jsonb_agg(jsonb_build_object('count_id', g.count_id, 'number', g.number, 'items', g.items) order by g.number))
      into v_late
      from (select k.id as count_id, k.number, s.warehouse_id, min(s.at) as at, jsonb_agg(jsonb_build_object('item_id', s.item_id, 'qty', trim_scale(s.qty)) order by s.item_id) as items
              from (select m.item_id, m.warehouse_id, - sum(m.qty) as qty, least(min(m.created_at), min(i.client_created_at)) as at
                      from public.stock_moves m join public.sales_invoices i on i.company_id = m.company_id and i.id = m.source_id
                     where m.company_id = p_company and m.source_type = 'sales_invoice' and m.source_id = v_id and m.move_type = 'sale'
                     group by m.item_id, m.warehouse_id) s
              cross join lateral (select kk.id, kk.number
                                    from public.stock_count_lines cl join public.stock_counts kk on kk.company_id = cl.company_id and kk.id = cl.count_id
                                   where cl.company_id = p_company and cl.item_id = s.item_id and cl.counted_at >= s.at and cl.counted_at >= s.at + v_lag and kk.warehouse_id = s.warehouse_id and kk.status = 'posted'
                                   order by kk.posted_at desc, kk.id desc limit 1) k
             group by k.id, k.number, s.warehouse_id) g;
    if v_late -> 'counts' is not null and jsonb_typeof(v_late -> 'counts') = 'array' then
      v_w := jsonb_build_object('code', 'SALE_BEFORE_COUNT', 'detail', v_late);
      v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', 'SALE_BEFORE_COUNT',
                                        jsonb_build_object('warnings', jsonb_build_array(v_w)), p_doc, v_id, p_uploader);
      -- the document's review issue already opened for another code: the warning joins it
      update public.sync_issues i
         set error_detail = jsonb_set(coalesce(i.error_detail, '{}'::jsonb), '{warnings}', coalesce(i.error_detail -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w))
       where i.company_id = p_company and i.id = v_issue
         and not (coalesce(i.error_detail -> 'warnings', '[]'::jsonb) @> '[{"code": "SALE_BEFORE_COUNT"}]'::jsonb);
      v_r := v_r || jsonb_build_object('warnings', coalesce(v_r -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w), 'issue_id', v_issue);
    end if;/*<T14*/
    return v_r;
  elsif p_type = 'shift' then
    return private.pos_shift_apply(p_company, p_term, p_doc, p_uploader, p_resolver);
  elsif p_type = 'cash_movement' then
    return private.pos_cash_move_apply(p_company, p_term, p_doc, p_uploader, p_batch, p_resolver);
  elsif p_type = 'shift_close' then
    return private.pos_shift_close_sync(p_company, p_term, p_doc, p_uploader, p_resolver);
  end if;
  raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED';
end $$;

-- ================================================================ public.sync_issue_resolve (latest earlier body: 20270123000014_sales_item_rules.sql)
create or replace function public.sync_issue_resolve(p_company_id uuid, p_issue_id uuid, p_action text, p_payload jsonb default null, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_i public.sync_issues%rowtype;
  v_t public.pos_terminals%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_r jsonb;
  v_inv uuid;
  v_reason text := nullif(btrim(p_reason), '');
  v_upl uuid;
  v_items uuid[];
begin
  v_member := private.authorize(p_company_id, 'pos.sync.resolve');
  select * into v_i from public.sync_issues i where i.company_id = p_company_id and i.id = p_issue_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.sync.resolve', v_i.branch_id);
  if p_action is null or p_action not in ('retry', 'discard', 'accept') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_discardable');
  elsif p_action = 'accept' and v_i.kind <> 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_applicable');
  end if;
  if v_i.status <> 'open' then
    v_errors := v_errors || jsonb_build_object('field', 'issue_id', 'code', 'not_open');
  end if;
  -- N6 (O41): a CASHIER_NOT_UPLOADER document is judged as its original uploader whoever retries it and its cashier cannot be edited: not retryable
  if p_action = 'retry' and (v_i.kind = 'review' or v_i.error_code in ('CLIENT_UUID_CONFLICT', 'CASHIER_NOT_UPLOADER')) then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_retryable');
  end if;
  if v_reason is not null and char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'rejected' and (v_i.doc_type = 'invoice' or v_i.error_code = 'CASHIER_NOT_UPLOADER') and v_reason is null then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
  end if;
  if p_payload is not null then
    if p_action is distinct from 'retry' or jsonb_typeof(p_payload) <> 'object'
       or private.pos_uuid(case when v_i.doc_type = 'shift_close' then p_payload -> 'shift_client_uuid' else p_payload -> 'client_uuid' end) is distinct from v_i.client_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'invalid');
    elsif v_i.doc_type <> 'invoice'
       or (p_payload - array['customer_id', 'number', 'lines']) is distinct from (v_i.device_payload - array['customer_id', 'number', 'lines'])
       or jsonb_typeof(p_payload -> 'lines') is distinct from jsonb_typeof(v_i.device_payload -> 'lines')
       or (jsonb_typeof(p_payload -> 'lines') = 'array'
           and exists (select 1
                         from jsonb_array_elements(v_i.device_payload -> 'lines') with ordinality o(e, n)
                         full join jsonb_array_elements(p_payload -> 'lines') with ordinality q(e, n) on q.n = o.n
                        where case when jsonb_typeof(o.e) = 'object' then o.e - array['item_id', 'item_unit_id', 'batch_id'] else o.e end
                              is distinct from case when jsonb_typeof(q.e) = 'object' then q.e - array['item_id', 'item_unit_id', 'batch_id'] else q.e end))
       or (jsonb_typeof(p_payload -> 'lines') is distinct from 'array' and p_payload -> 'lines' is distinct from v_i.device_payload -> 'lines') then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'edit_not_allowed');
    end if;
  end if;
  perform private.pos_fail(v_errors);

  if p_action = 'retry' then
    v_doc := coalesce(p_payload, v_i.payload);
    -- the locks in pos_sync's order (round 1, m5): the credit customer, then the items, then the document's advisory lock
    if v_i.doc_type = 'invoice' then
      perform 1 from public.customers c
       where c.company_id = p_company_id
         and c.id = case when (v_doc ->> 'customer_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (v_doc ->> 'customer_id')::uuid end
         and jsonb_typeof(v_doc -> 'payments') = 'array'
         and exists (select 1 from jsonb_array_elements(v_doc -> 'payments') p where jsonb_typeof(p) = 'object' and p ->> 'method' = 'credit')
       for no key update;
      select array_agg(i.id order by i.id) into v_items from public.items i
       where i.company_id = p_company_id
         and i.id in (select case when jsonb_typeof(l) = 'object' and (l ->> 'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                  then (l ->> 'item_id')::uuid end
                        from jsonb_array_elements(case when jsonb_typeof(v_doc -> 'lines') = 'array' then v_doc -> 'lines' else '[]'::jsonb end) l);
      perform private.lock_items(v_items);
    end if;
    perform pg_advisory_xact_lock(hashtextextended('pos:' || p_company_id::text || ':' || v_i.client_uuid::text, 0));   -- as pos_doc_sync (E2-I1)
    select * into v_t from public.pos_terminals t where t.company_id = p_company_id and t.id = v_i.terminal_id;
    v_upl := v_i.uploader_member_id;                                            -- not null (round 2, r-m3)
    v_r := private.pos_doc_apply(p_company_id, v_t, v_i.doc_type, v_doc, v_i.batch_id, v_upl, v_member);
    v_inv := case when v_i.doc_type = 'invoice' then (v_r ->> 'id')::uuid end;
    update public.sync_issues i
       set status = 'resolved', resolution = 'retry', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, invoice_id = v_inv,
           payload = v_doc, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'retry', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'uploader_member_id', v_upl,
                         'resolver_member_id', v_member, 'review_issue_id', v_r -> 'issue_id', 'review', v_r -> 'warnings', 'reason', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'retry', 'invoice_id', v_inv, 'invoice_number', v_r ->> 'number',
                              'warnings', coalesce(v_r -> 'warnings', '[]'::jsonb))
           || case when v_r ? 'issue_id' then jsonb_build_object('review_issue_id', v_r -> 'issue_id') else '{}'::jsonb end;
  end if;
  -- round 2 (R-3): accepting a review of a discount / credit / price needs the matching approval right at the branch, besides pos.sync.resolve
  if p_action = 'accept' then
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'DISCOUNT\_%'/*T9-B>*/ or w ->> 'code' like 'MIN\_PRICE\_%'/*<T9-B*/) then
      perform private.authorize(p_company_id, 'sales.discount.approve', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'CREDIT\_%') then
      perform private.authorize(p_company_id, 'sales.credit.override', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'PRICE_OVERRIDE_UNAPPROVED') then
      perform private.authorize(p_company_id, 'pos.price.override', v_i.branch_id);
    end if;
    -- N5: a device sale that took the stock below zero in a company that does not allow it is accepted by who may adjust stock at the branch
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'NEGATIVE_STOCK_SOLD') then
      perform private.authorize(p_company_id, 'inventory.adjust', v_i.branch_id);
    end if;
/*T14>*/    -- a till sale made before a posted count: closed without a new count only by who may post one (once a new count covers its items, by who may close any review)
    if exists (select 1 from private.stock_count_late(p_company_id) x where x.issue_id = v_i.id) then
      perform private.authorize(p_company_id, 'inventory.count.post', v_i.branch_id);
    end if;/*<T14*/
  end if;
  if p_action = 'accept' then
    update public.sync_issues i
       set status = 'resolved', resolution = 'reviewed', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'accept', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                         'warnings', v_i.error_detail -> 'warnings', 'resolver_member_id', v_member, 'note', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'reviewed', 'invoice_id', v_i.invoice_id);
  end if;
  update public.sync_issues i
     set status = 'discarded', resolution = 'discard', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
   where i.company_id = p_company_id and i.id = v_i.id;
  perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
    jsonb_build_object('action', 'discard', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                       'resolver_member_id', v_member, 'reason', v_reason));
  return jsonb_build_object('id', v_i.id, 'status', 'discarded', 'resolution', 'discard');
end $$;

-- ================================================================ public.alerts_counts (latest earlier body: 20270126000005_delivery_reports.sql)
create or replace function public.alerts_counts(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '10s'
as $mzalerts$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_role text;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_inv boolean;
  v_ar boolean;
  v_ap boolean;
  v_scope uuid[];
  v_nall int;
  v_arg uuid[];
  v_today date;
  v_a record;
  v_n int;
  v_out jsonb := jsonb_build_object('as_of', now());
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- D. the filters
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k <> 'branch_ids' then
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- B. the rights: the caller's effective permissions (my_effective_permissions' source) and the reports' own tests
  select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_inv := exists (select 1
                     from (select rp.permission from public.role_permissions rp where rp.role_code = v_role
                           union
                           select o.permission from public.company_role_overrides o where o.company_id = p_company_id and o.role_code = v_role) p
                    where (p.permission like 'inventory.%' or p.permission = 'pos.use')
                      and private.role_grants(p_company_id, v_role, p.permission));
  v_ar := private.has_permission(p_company_id, 'sales.customers.view');
  v_ap := (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage'))
          and private.has_permission(p_company_id, 'inventory.cost.view');

  -- low_stock, expiry: the inventory reports' scope (their own helper) and their statements, counted (stop at 1000, decision E)
  if v_inv then
    select * into v_a from private.inv_report_args(p_company_id, v_member,
      case when v_req is null then '{}'::jsonb else jsonb_build_object('branch_ids', to_jsonb(v_req)) end, 'low');

    select count(*)::int into v_n from (
      select 1
        from public.items i
        left join public.stock_balances sb on sb.company_id = i.company_id and sb.item_id = i.id and sb.warehouse_id = any (v_a.o_wh)
       where v_a.o_whole and i.company_id = p_company_id and i.is_active and i.kind = 'stock' and i.min_stock > 0
       group by i.id
      /*T12 was "having coalesce(sum(sb.qty), 0) < i.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = any (v_a.o_wh)) < i.min_stock/*<T12*/
      union all
      select 1
        from public.item_warehouse_settings s
        join public.items i on i.company_id = s.company_id and i.id = s.item_id
        join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
        left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
       where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
       group by i.id, w.id, s.min_stock
      /*T12 was "having coalesce(sum(sb.qty), 0) < s.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = w.id) < s.min_stock/*<T12*/
       limit 1000) x;
    v_out := v_out || jsonb_build_object('low_stock', v_n);

    select count(*)::int into v_n from (
      select 1
        from public.batches b
        join public.items i on i.company_id = b.company_id and i.id = b.item_id
        join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
       where b.company_id = p_company_id and b.expiry_date is not null
         and b.expiry_date <= v_a.o_today + i.expiry_alert_days
         and sb.warehouse_id = any (v_a.o_wh) and sb.qty > 0
       limit 1000) x;
    v_out := v_out || jsonb_build_object('expiry', v_n);
  end if;

/*T14>*/  -- count_late_sales: the posted counts that till sales made before the counting reached afterwards. The owner: all; a member: those he posted himself, in his branches.
  -- The key is there only when there are some; nobody else learns that there are any
  select count(distinct x.count_id)::int into v_n from private.stock_count_late(p_company_id) x
   where (v_role = 'owner' or x.posted_by = auth.uid()) and private.can_access_branch(p_company_id, x.branch_id)
     and (v_req is null or cardinality(v_req) = 0 or x.branch_id = any (v_req));
  if v_n > 0 then
    v_out := v_out || jsonb_build_object('count_late_sales', v_n);
  end if;
/*<T14*/
  if not (v_ar or v_ap) then
    return v_out;
  end if;

  -- C. the agings' scope: the caller's branches of this company, then the requested ones inside them; null = every branch
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;
  v_arg := case when cardinality(v_scope) = v_nall then null else v_scope end;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;

  -- ar_overdue: report_ar_aging's customers (all branches, or one of the scope) with an overdue item
  if v_ar then
    select count(*)::int into v_n
      from (select o.customer_id
              from private.customer_open_items(p_company_id, null, v_arg) o
             where o.kind <> 'credit' and o.owed > 0
               and not (o.kind = 'debit' and o.due_date is null)              -- O38: never overdue
               and v_today - coalesce(o.due_date, o.doc_date) >= 1
             group by o.customer_id) x
      join public.customers c on c.company_id = p_company_id and c.id = x.customer_id
     where c.all_branches or exists (select 1 from public.customer_branches cb
                                      where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope));
    v_out := v_out || jsonb_build_object('ar_overdue', v_n);
  end if;

  -- ap_overdue: report_ap_aging's suppliers (company-wide) with an overdue item
  if v_ap then
    select count(*)::int into v_n
      from (select o.supplier_id
              from private.supplier_open_items(p_company_id, null, v_arg) o/*T9-C>*/
              left join public.purchase_invoices ki on o.kind = 'invoice' and ki.company_id = p_company_id and ki.id = o.doc_id/*<T9-C*/
             where o.kind <> 'advance' and o.owed > 0
               and not (o.kind = 'credit' and o.due_date is null)             -- a credit line without a due date never falls due
               and v_today - coalesce(/*T9-C>*/ki.known_due_date, /*<T9-C*/o.due_date, o.doc_date) >= 1
             group by o.supplier_id) x
      join public.suppliers s on s.company_id = p_company_id and s.id = x.supplier_id;
    v_out := v_out || jsonb_build_object('ap_overdue', v_n);
  end if;

  return v_out;
end $mzalerts$;
