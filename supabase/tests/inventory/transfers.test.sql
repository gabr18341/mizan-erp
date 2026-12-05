-- T003 Task 5: stock transfers between warehouses and branches through the transit warehouse (migration 20261218000007):
-- stock_transfer_save_draft / stock_transfer_send / stock_transfer_receive / stock_transfer_cancel. draft -> sent -> received, cancel from
-- draft or sent, a shortage at receipt (approved by a member holding inventory.adjust who is NOT the receiver, owner decision O6).
-- Uses tests.stk_* (stock_engine.test.sql: stk_new, stk_item, stk_batch, stk_doc, stk_ledger, stk_value, stk_git_ledger, stk_qty, stk_avg,
-- stk_neg_off), tests.inv_err / inv_verrs / inv_item (catalog.test.sql), tests.ib_lines (interbranch.test.sql), tests.make_approver
-- (authz.test.sql) and tests.jv_today; every helper is created before any test runs. The helpers here are plpgsql so the file loads
-- before the tables exist (RED run).
--
-- Numbers (non round on purpose). Item A1 in the main warehouse: 7 x 12.3456 (86.42) then 5.5 x 20.1234 (110.68): Q 12.5, V 197.10,
-- A 15.768. Sending 10 costs round(10 x 15.768, 2) = 157.68 (X); receiving 9 prorates round(157.68 x 9 / 10, 2) = 141.91 and the
-- shortage takes the remainder 15.77. Item B1 (carton = 12): 30 x 2.0333 (61.00) and 18.5 x 2.7777 (51.39): Q 48.5, V 112.39,
-- A 2.3173195876; two cartons (24) cost 55.62 and come back whole.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a company: owner (all branches), branches MAIN and B, warehouses W (MAIN), W2 (MAIN), WB (B), the transit warehouse, items A1, B1
-- (piece + carton of 12), C1, T1 (batches), members: storekeeper of MAIN (km), storekeeper of B (kb), two branch managers (mgr pin 4321,
-- mgr2 pin 8765: hold inventory.adjust and inventory.cost.view), a cashier (no inventory.transfer).
create or replace function tests.tr_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.stk_new(p_email);
  c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_main uuid := (r ->> 'branch')::uuid; v_b uuid; v_w2 uuid; v_wb uuid; v_carton uuid; v_a uuid; v_bi uuid; v_ci uuid; v_t uuid;
  v_ku uuid; v_kbu uuid; v_mu uuid; v_m2u uuid; v_cu uuid; v_km uuid; v_kbm uuid; v_mm uuid; v_m2m uuid; v_mc text;
begin
  perform tests.set_claims(u);
  v_b := (public.branch_upsert(c, '{"code":"B","name_ar":"فرع ب"}'::jsonb) ->> 'id')::uuid;
  v_w2 := (public.warehouse_upsert(c, jsonb_build_object('branch_id', v_main, 'code', 'W2', 'name_ar', 'مخزن 2')) ->> 'id')::uuid;
  v_wb := (public.warehouse_upsert(c, jsonb_build_object('branch_id', v_b, 'code', 'WB', 'name_ar', 'مخزن ب')) ->> 'id')::uuid;
  select id into v_carton from public.units where company_id = c and name_ar = 'كرتونة';
  v_a := tests.stk_item(c, u, p, 'A1');
  v_bi := (public.item_upsert(c, tests.inv_item('B1', p, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb),
            jsonb_build_object('unit_id', v_carton, 'factor', 12, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  v_ci := tests.stk_item(c, u, p, 'C1');
  v_t := tests.stk_item(c, u, p, 'T1', true);
  perform tests.as_postgres();
  select code into v_mc from public.branches where id = v_main;
  v_ku := tests.create_user('km.' || p_email); v_km := tests.add_member(c, v_ku, 'storekeeper', array[v_mc]);
  v_kbu := tests.create_user('kb.' || p_email); v_kbm := tests.add_member(c, v_kbu, 'storekeeper', array['B']);
  v_mm := tests.make_approver(c, 'mg.' || p_email, 'branch_manager', '4321');
  v_m2m := tests.make_approver(c, 'm2.' || p_email, 'branch_manager', '8765');
  select user_id into v_mu from public.company_members where id = v_mm;
  select user_id into v_m2u from public.company_members where id = v_m2m;
  v_cu := tests.create_user('cs.' || p_email); perform tests.add_member(c, v_cu, 'cashier', null);
  return r || jsonb_build_object('b', v_b, 'w', r -> 'wh', 'w2', v_w2, 'wb', v_wb, 'carton', v_carton, 'a', v_a, 'bi', v_bi, 'ci', v_ci,
    't', v_t, 'main', v_main, 'km_u', v_ku, 'km_m', v_km, 'kb_u', v_kbu, 'kb_m', v_kbm, 'mgr_u', v_mu, 'mgr_m', v_mm,
    'mgr2_u', v_m2u, 'mgr2_m', v_m2m, 'cash_u', v_cu);
end $$;

create or replace function tests.tr_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- a stock receipt through the simulated document (posts Dr inventory / Cr opening_balance); the branch is the warehouse's
create or replace function tests.tr_stock(r jsonb, p_wh text, p_item text, p_q numeric, p_cost numeric, p_batch uuid default null)
returns void language plpgsql as $$
begin
  perform tests.stk_doc(tests.tr_k(r, 'company'), (select branch_id from public.warehouses where id = tests.tr_k(r, p_wh)),
                        tests.tr_k(r, p_wh), tests.tr_k(r, p_item), p_q, p_cost, p_batch);
end $$;

-- the standard stock of A1 in W: Q 12.5, V 197.10, A 15.768
create or replace function tests.tr_stock_a(r jsonb)
returns void language plpgsql as $$
begin
  perform tests.tr_stock(r, 'w', 'a', 7, 12.3456);
  perform tests.tr_stock(r, 'w', 'a', 5.5, 20.1234);
end $$;

-- a draft line
create or replace function tests.tr_line(p_item uuid, p_unit uuid, p_qty numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'unit_id', p_unit, 'qty', p_qty) || coalesce(p_extra, '{}'::jsonb) $$;

-- a draft payload from warehouse keys
create or replace function tests.tr_pl(r jsonb, p_src text, p_dst text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('source_warehouse_id', r ->> p_src, 'dest_warehouse_id', r ->> p_dst, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

-- save a draft as a user (stays that user); returns the transfer id
create or replace function tests.tr_draft(r jsonb, p_user text, p_src text, p_dst text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return (public.stock_transfer_save_draft(tests.tr_k(r, 'company'), tests.tr_pl(r, p_src, p_dst, p_lines, p_extra)) ->> 'id')::uuid;
end $$;

-- the id of line n of a transfer
create or replace function tests.tr_lid(p_transfer uuid, p_n int)
returns uuid language plpgsql as $$
declare v uuid;
begin
  select l.id into v from public.stock_transfer_lines l where l.transfer_id = p_transfer and l.line_no = p_n;
  return v;
end $$;

-- a receive line {line_id, qty_received, note?}
create or replace function tests.tr_rl(p_transfer uuid, p_n int, p_qty numeric, p_note text default null)
returns jsonb language plpgsql as $$
begin
  return jsonb_build_object('line_id', tests.tr_lid(p_transfer, p_n), 'qty_received', p_qty)
         || case when p_note is null then '{}'::jsonb else jsonb_build_object('note', p_note) end;
end $$;

-- an approval token for inventory.adjust: requested by p_requester (a user), issued by an approver member with his PIN.
-- With p_transfer it is BOUND to that transfer (approval_request_v2, Task AP): {"type":"stock_transfer","id":p_transfer,"reason":p_reason};
-- without it, the legacy context-less token (approval_request).
create or replace function tests.tr_token(p_company uuid, p_requester uuid, p_approver_member uuid, p_pin text default '4321',
                                          p_transfer uuid default null, p_reason text default 'transfer_shortage')
returns text language plpgsql as $$
begin
  perform tests.as_user(p_requester);
  if p_transfer is null then
    return public.approval_request(p_company, p_approver_member, p_pin, 'inventory.adjust') ->> 'approval_token';
  end if;
  return public.approval_request_v2(p_company, p_approver_member, p_pin, 'inventory.adjust',
           jsonb_build_object('type', 'stock_transfer', 'id', p_transfer, 'reason', p_reason)) ->> 'approval_token';
end $$;

-- the id of the journal entry of a source
create or replace function tests.tr_entry(p_company uuid, p_source text, p_id uuid)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  select e.id into v from public.journal_entries e where e.company_id = p_company and e.source_type = p_source and e.source_id = p_id;
  return v;
end $$;

-- the number of journal entries of the transfer sources
create or replace function tests.tr_entries(p_company uuid)
returns int language plpgsql as $$
declare v int;
begin
  perform tests.as_postgres();
  select count(*)::int into v from public.journal_entries e where e.company_id = p_company and e.source_type like 'stock_transfer%';
  return v;
end $$;

-- everything the RPCs write: moves, balances, entries, audit events
create or replace function tests.tr_written(p_company uuid)
returns text language plpgsql as $$
declare v text; v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform tests.as_postgres();
  select (select count(*) from public.stock_moves where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_balances where company_id = p_company)::text || '/'
      || (select count(*) from public.journal_entries where company_id = p_company)::text || '/'
      || (select count(*) from audit.log where company_id = p_company)::text into v;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform set_config('role', v_role, true);
  return v;
end $$;

create or replace function tests.tr_bal(p_company uuid, p_wh uuid, p_item uuid, p_batch uuid default null)
returns numeric language plpgsql as $$
declare v numeric;
begin
  perform tests.as_postgres();
  select coalesce(sum(sb.qty), 0) into v from public.stock_balances sb
   where sb.company_id = p_company and sb.warehouse_id = p_wh and sb.item_id = p_item and sb.batch_id is not distinct from p_batch;
  return v;
end $$;

create or replace function tests.tr_status(p_transfer uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select status into v from public.stock_transfers where id = p_transfer;
  return v;
end $$;

-- what is open in transit: the amounts of the lines of the transfers that are sent and not yet received or cancelled
create or replace function tests.tr_open(p_company uuid)
returns numeric language plpgsql as $$
declare v numeric;
begin
  perform tests.as_postgres();
  select coalesce(sum(k.cost_amount), 0) into v from public.stock_transfer_line_costs k
    join public.stock_transfers t on t.company_id = k.company_id and t.id = k.transfer_id
   where k.company_id = p_company and t.status = 'sent';
  return v;
end $$;

-- the goods_in_transit balance of one line of a transfer (the lines of the transfer's entries carry the memo 'سطر <line_no>')
create or replace function tests.tr_git_line(p_company uuid, p_transfer uuid, p_n int)
returns numeric language plpgsql as $$
declare v numeric;
begin
  perform tests.as_postgres();
  select coalesce(sum(l.debit - l.credit), 0) into v
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_id = p_transfer and e.source_type like 'stock_transfer%'
     and a.system_key = 'goods_in_transit' and l.memo = 'سطر ' || p_n;
  return v;
end $$;

-- the invariants after a step, with the open in-transit amount of the RPC-made transfers
create or replace function tests.tr_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is(tests.stk_ledger(p_company), tests.stk_value(p_company), p_label || 'ledger(inventory) = sum(stock_value_base) exactly');
  return next is((select count(*)::int from public.item_costs ic
                   where ic.company_id = p_company and tests.stk_qty(p_company, ic.item_id) >= 0
                     and abs(ic.stock_value_base - tests.stk_qty(p_company, ic.item_id) * ic.avg_cost_base) > 0.01), 0,
    p_label || '|value - Q x A| <= 0.01 for Q >= 0');
  return next is((select count(*)::int from public.item_costs ic
                   where ic.company_id = p_company and tests.stk_qty(p_company, ic.item_id) = 0 and ic.stock_value_base <> 0), 0,
    p_label || 'Q = 0 => value = 0');
  return next is(tests.stk_git_ledger(p_company), tests.tr_open(p_company), p_label || 'goods_in_transit = the open in-transit amounts');
  return next is(tests.stk_rnd_ledger(p_company), tests.stk_rnd_sum(p_company), p_label || 'rounding entries = residuals');
end $$;

-- ------------------------------------------------------------------ 01 drafts: shape, validation, numbering, edits
create or replace function tests.test_tr_01_draft()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr01@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece');
  a uuid := tests.tr_k(r, 'a'); v_carton uuid := tests.tr_k(r, 'carton'); v_bi uuid := tests.tr_k(r, 'bi'); v_t uuid := tests.tr_k(r, 't');
  v_res jsonb; v_id uuid; v_svc uuid; v_off uuid; v_unit uuid; e jsonb; v_lines jsonb; v_w_off uuid; v_other uuid; v_tb uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_svc := (public.item_upsert(c, tests.inv_item('SVC1', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  v_off := (public.item_upsert(c, tests.inv_item('OFF1', p, '{"is_active":false}'::jsonb)) ->> 'id')::uuid;
  v_other := tests.stk_item(c, tests.tr_k(r, 'user'), p, 'A2');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_w_off := (public.warehouse_upsert(c, jsonb_build_object('branch_id', r ->> 'b', 'code', 'WX', 'name_ar', 'مخزن م', 'is_active', false)) ->> 'id')::uuid;

  -- a good draft by the storekeeper of MAIN: number, status, lines in the unit given (2 cartons = 24 pieces)
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v_res := public.stock_transfer_save_draft(c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(
             tests.tr_line(a, p, 10), tests.tr_line(v_bi, v_carton, 2, '{"note":"من الرف الأول"}'::jsonb)), '{"note":"تحويل أول"}'::jsonb));
  v_id := (v_res ->> 'id')::uuid;
  return next is(v_res ->> 'number', 'TRF-MAIN-000001', 'the number is TRF-<source branch>-<n>');
  return next is(v_res ->> 'status', 'draft', 'status draft');
  return next is((v_res ->> 'auto_receive')::boolean, false, 'a transfer to another branch is staged (no auto receive)');
  return next is(jsonb_array_length(v_res -> 'lines'), 2, 'two lines');
  return next is((v_res ->> 'created')::boolean, true, 'created: true');
  return next is(v_res -> 'warnings', '[]'::jsonb, 'no warnings');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_transfers where company_id = c), 1, 'one document');
  return next is((select string_agg(base_qty::text, ',' order by line_no) from public.stock_transfer_lines where transfer_id = v_id), '10.000000,24.000000',
                 'the base quantity is qty x factor (2 cartons = 24)');
  return next is((select string_agg(qty::text, ',' order by line_no) from public.stock_transfer_lines where transfer_id = v_id), '10.000000,2.000000', '... and the unit quantity is kept');
  return next is((select source_branch_id from public.stock_transfers where id = v_id), tests.tr_k(r, 'main'), 'source branch = the branch of the source warehouse');
  return next is((select dest_branch_id from public.stock_transfers where id = v_id), tests.tr_k(r, 'b'), 'dest branch = the branch of the destination warehouse');
  return next is((select created_by from public.stock_transfers where id = v_id), tests.tr_k(r, 'km_u'), 'created_by = the caller');
  return next is((select count(*)::int from public.stock_transfer_line_costs where company_id = c), 0, 'a draft has no cost row (no cost is known yet)');
  -- no stock moved, nothing posted
  return next is((select count(*)::int from public.stock_moves where company_id = c), 0, 'a draft moves nothing');
  return next is(tests.tr_entries(c), 0, '... and posts nothing');

  -- the second number
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(public.stock_transfer_save_draft(c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 1)))) ->> 'number', 'TRF-MAIN-000002', 'the next number');

  -- edit: the id replaces the header and the lines (by any member with the permission and the scope)
  v_res := public.stock_transfer_save_draft(c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('id', v_id)));
  return next is((v_res ->> 'id')::uuid, v_id, 'an edit keeps the id');
  return next is((v_res ->> 'number'), 'TRF-MAIN-000001', '... and the number');
  return next is((v_res ->> 'created')::boolean, false, '... created: false');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_transfer_lines where transfer_id = v_id), 1, 'the edit replaced the lines');
  return next is((select count(*)::int from public.stock_transfer_lines where company_id = c), 2, '... and left no stray line');
  return next is((select note from public.stock_transfers where id = v_id), null, '... a missing note is cleared');

  -- permissions and scope
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot draft a transfer');
  return next is(e -> 'detail' ->> 'permission', 'inventory.transfer', '... the permission is named');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a storekeeper of B cannot draft a transfer out of MAIN''s warehouse');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'wb', 'w', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', v_id))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'and cannot edit another branch''s draft');
  return next is(public.stock_transfer_save_draft(c, tests.tr_pl(r, 'wb', 'w', jsonb_build_array(tests.tr_line(a, p, 1)))) ->> 'number', 'TRF-B-000001',
                 'but drafts a transfer out of B''s own warehouse (the number follows the source branch)');
  perform tests.as_user(gen_random_uuid());
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)))));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger is refused');
  perform tests.as_user(tests.tr_k(r, 'km_u'));

  -- validation
  v_lines := jsonb_build_array(tests.tr_line(a, p, 1));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w', v_lines)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"dest_warehouse_id","code":"same"}]'::jsonb, 'the same warehouse twice');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'transit', v_lines)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"dest_warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse is not a destination');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'transit', 'wb', v_lines)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"source_warehouse_id","code":"transit"}]'::jsonb, 'nor a source');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, jsonb_set(%L::jsonb, '{dest_warehouse_id}', to_jsonb(%L::text)))$q$,
         c, tests.tr_pl(r, 'w', 'wb', v_lines), gen_random_uuid()));
  return next is(e -> 'detail' -> 'errors', '[{"field":"dest_warehouse_id","code":"not_found"}]'::jsonb, 'an unknown warehouse');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', v_lines) - 'dest_warehouse_id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"dest_warehouse_id","code":"required"}]'::jsonb, 'the destination is required');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, jsonb_set(%L::jsonb, '{dest_warehouse_id}', to_jsonb(%L::text)))$q$,
         c, tests.tr_pl(r, 'w', 'wb', v_lines), v_w_off));
  return next is(e -> 'detail' -> 'errors', '[{"field":"dest_warehouse_id","code":"inactive"}]'::jsonb, 'an inactive warehouse');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', '[]'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'at least one line');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', v_lines, '{"bogus":1}'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"bogus","code":"unknown"}]'::jsonb, 'an unknown key');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', v_lines, '{"staged":"yes"}'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"staged","code":"invalid"}]'::jsonb, 'staged is a boolean');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', v_lines, '{"request_id":"nope"}'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, 'request_id is a uuid');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c,
         tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(v_svc, p, 1), tests.tr_line(v_off, p, 1), tests.tr_line(gen_random_uuid(), p, 1),
                                                     tests.tr_line(a, v_carton, 1), tests.tr_line(a, p, 0), tests.tr_line(a, p, -2),
                                                     tests.tr_line(a, p, 1.0000001), tests.tr_line(v_bi, v_carton, 0.0833333),
                                                     tests.tr_line(v_t, p, 1)))));
  return next is(e -> 'detail' -> 'errors',
    '[{"line":1,"field":"item_id","code":"not_stock"},{"line":2,"field":"item_id","code":"inactive"},{"line":3,"field":"item_id","code":"not_found"},'
    '{"line":4,"field":"unit_id","code":"not_found"},{"line":5,"field":"qty","code":"invalid"},{"line":6,"field":"qty","code":"invalid"},'
    '{"line":7,"field":"qty","code":"invalid"},{"line":8,"field":"qty","code":"invalid"},{"line":9,"field":"batch_id","code":"BATCH_REQUIRED"}]'::jsonb,
    'line errors: not_stock, inactive, not_found, unit of another item, quantity zero / negative / 7 decimals / base quantity beyond 6 decimals, batch required');
  v_tb := tests.stk_batch(c, v_other, 'X-1');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c,
         tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1, jsonb_build_object('batch_id', v_tb)), tests.tr_line(v_t, p, 1, jsonb_build_object('batch_id', v_tb))))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"},{"line":2,"field":"batch_id","code":"not_found"}]'::jsonb,
                 'a batch on an untracked item, and a batch of another item');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c,
         tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1), tests.tr_line(a, p, 2)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"field":"item_id","code":"duplicate"}]'::jsonb, 'the same (item, batch) twice is refused');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c,
         tests.tr_pl(r, 'w', 'wb', (select jsonb_agg(tests.tr_line(a, p, 1, jsonb_build_object('note', g))) from generate_series(1, 201) g))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"too_many_lines","max":200}]'::jsonb, 'at most 200 lines');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_transfers where company_id = c), 3, 'the refused drafts wrote nothing: only the three good ones exist');
end $$;

-- ------------------------------------------------------------------ 02 send, receive with a shortage, the second receive (Review Focus 5)
create or replace function tests.test_tr_02_send_receive_shortage()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr02@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece');
  a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); t uuid := tests.tr_k(r, 'transit');
  x uuid; res jsonb; e jsonb; v_e uuid; tok text; v_sent jsonb;
begin
  perform tests.tr_stock_a(r);
  return next is(tests.stk_avg(a), 15.768::numeric, 'setup: the average is 15.768');
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));

  -- send (storekeeper of MAIN, no cost permission)
  res := public.stock_transfer_send(c, x);
  v_sent := res;
  return next is(res ->> 'status', 'sent', 'send: status sent');
  return next is((res ->> 'auto_received')::boolean, false, '... staged');
  return next is(tests.tr_bal(c, w, a), 2.5::numeric, 'the source lost 10 (12.5 -> 2.5)');
  return next is(tests.tr_bal(c, t, a), 10::numeric, 'transit holds 10');
  return next is(tests.tr_bal(c, wb, a), 0::numeric, 'the destination has none yet');
  return next is((select stock_value_base from public.item_costs where item_id = a), 39.42::numeric, 'item value fell by X = 157.68 (197.10 - 157.68)');
  return next is(tests.stk_git_ledger(c), 157.68::numeric, 'goods_in_transit holds X');
  v_e := tests.tr_entry(c, 'stock_transfer_send', x);
  return next is(tests.ib_lines(v_e), '1142:D:157.68:MAIN 1141:C:157.68:MAIN', 'send: Dr goods_in_transit / Cr inventory on the SOURCE branch');
  return next is((res ->> 'entry_id')::uuid, v_e, '... the result names the entry');
  return next is((select k.cost_amount from public.stock_transfer_line_costs k where k.transfer_id = x), 157.68::numeric, 'X is stored on the line (cost table)');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_type = 'stock_transfer' and source_id = x), 2,
                 'two moves: transfer_out of the source, transfer_in to transit');
  return query select * from tests.tr_ties(c, 'sent: ');

  -- a second send (double click): atomic, nothing posts twice
  perform tests.as_postgres(); perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'the second send: DOCUMENT_NOT_DRAFT');
  return next is(e -> 'detail' ->> 'status', 'sent', '... with the status');
  return next is(tests.tr_bal(c, t, a), 10::numeric, '... transit still 10');
  return next is(tests.tr_entries(c), 1, '... one entry');

  -- the receiving storekeeper: 9 of 10. A shortage needs a note, then an approval
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 9))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"note","code":"required"}]'::jsonb, 'a short line needs a reason (note)');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 9, '   '))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"note","code":"required"}]'::jsonb, '... a blank note is no reason');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 11, 'x'))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty_received","code":"exceeds_sent"}]'::jsonb, 'qty_received > qty_sent: exceeds_sent');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 9, 'نقص واحدة'))));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a shortage without an approval: APPROVAL_REQUIRED');
  return next is(e -> 'detail' ->> 'reason', 'transfer_shortage', '... reason transfer_shortage');
  return next is(tests.tr_status(x), 'sent', '... the transfer is still sent');
  return next is(tests.tr_bal(c, t, a), 10::numeric, '... nothing moved');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 9, 'نقص واحدة')),
         '{"token":"garbage"}'));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token that is not valid: INVALID_APPROVER');

  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x);
  return next ok(tok is not null, 'the manager''s approval token (inventory.adjust) is issued to the receiver');
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 9, 'نقص واحدة')), jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'received', 'received');
  return next is((res ->> 'shortage')::boolean, true, '... with a shortage');
  return next is(res -> 'lines' -> 0 ->> 'qty_received', '9.000000', '... the line result: received 9');
  return next is(res -> 'lines' -> 0 ->> 'qty_short', '1.000000', '... short 1');
  return next is(tests.tr_bal(c, t, a), 0::numeric, 'transit is empty');
  return next is(tests.tr_bal(c, wb, a), 9::numeric, 'the destination holds 9');
  return next is(tests.tr_bal(c, w, a), 2.5::numeric, 'the source is as after the send');
  perform tests.as_postgres();
  return next is((select string_agg(m.move_type || ':' || w2.code || ':' || m.qty::text, ' ' order by w2.code collate "C", m.move_type collate "C")
                    from public.stock_moves m join public.warehouses w2 on w2.id = m.warehouse_id
                   where m.source_type = 'stock_transfer' and m.source_id = x),
                 'transfer_out:MAIN:-10.000000 transfer_in:TRANSIT:10.000000 transfer_out:TRANSIT:-9.000000 write_off:TRANSIT:-1.000000 transfer_in:WB:9.000000',
                 'the moves: out of the source and into transit (send); out of transit, in to WB, the shortage written off from transit (receive)');
  v_e := tests.tr_entry(c, 'stock_transfer_receive', x);
  return next is(tests.ib_lines(v_e), '1141:D:141.91:B 1142:C:141.91:MAIN 1155:C:141.91:B>MAIN 1155:D:141.91:MAIN>B',
                 'receive: Dr inventory on the DESTINATION branch / Cr goods_in_transit on the SOURCE branch (+ the engine''s 1155 lines), the prorated part 141.91');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_shortage', x)), '5113:D:15.77:MAIN 1142:C:15.77:MAIN',
                 'shortage: Dr inventory_loss / Cr goods_in_transit on the SOURCE branch, the remainder 15.77');
  return next is((res ->> 'entry_id')::uuid, tests.tr_entry(c, 'stock_transfer_receive', x), 'the result names the receive entry');
  return next is((res ->> 'shortage_entry_id')::uuid, tests.tr_entry(c, 'stock_transfer_shortage', x), '... and the shortage entry');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit is exactly 0');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, '... and exactly 0 for the line');
  return next is((select stock_value_base from public.item_costs where item_id = a), 181.33::numeric, 'the value: 39.42 + 141.91 = 181.33');
  return next is(tests.stk_ledger(c), 181.33::numeric, '... and the ledger agrees');
  return query select * from tests.tr_ties(c, 'received with a shortage: ');
  return next is((select approved_by from audit.log where company_id = c and action = 'stock_transfer_receive' and record_id = x), tests.tr_k(r, 'mgr_m'),
                 'the audit event names the approver (the manager)');
  return next is((select shortage_approved_by from public.stock_transfers where id = x), tests.tr_k(r, 'mgr_m'), 'the document keeps the approver');

  -- the second receive (Review Focus 5)
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 1))));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a second receive: DOCUMENT_NOT_DRAFT');
  return next is(e -> 'detail' ->> 'status', 'received', '... status received');
  return next is(tests.tr_bal(c, wb, a), 9::numeric, '... nothing moved');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the receiving branch''s storekeeper cannot cancel (the source branch cancels)');
end $$;

-- ------------------------------------------------------------------ 03 a full receipt: the average is unchanged, cartons, no shortage
create or replace function tests.test_tr_03_full_receipt_cartons()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr03@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  wb uuid := tests.tr_k(r, 'wb'); v_carton uuid := tests.tr_k(r, 'carton'); x uuid; res jsonb; v_avg numeric;
begin
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);
  return next is(tests.stk_avg(bi), 2.3173195876::numeric, 'setup: average 2.3173195876');
  v_avg := tests.stk_avg(bi);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(bi, v_carton, 2)));
  res := public.stock_transfer_send(c, x);
  return next is(tests.tr_bal(c, w, bi), 24.5::numeric, '2 cartons = 24 pieces left the source');
  return next is((select k.cost_amount from public.stock_transfer_line_costs k where k.transfer_id = x), 55.62::numeric, 'X = round(24 x 2.3173195876, 2) = 55.62');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 2)));
  return next is((res ->> 'shortage')::boolean, false, 'no shortage');
  return next is(res -> 'shortage_entry_id', 'null'::jsonb, '... no shortage entry');
  return next is(tests.tr_bal(c, wb, bi), 24::numeric, 'the destination holds 24 pieces');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, 'goods_in_transit is exactly 0 for the line');
  return next is((select stock_value_base from public.item_costs where item_id = bi), 112.39::numeric, 'the value is back to 112.39');
  return next is(tests.stk_avg(bi), v_avg, 'the average cost did not change by the transfer');
  return next is((select last_cost_base from public.item_costs where item_id = bi), 2.7777::numeric, 'a transfer does not change the last purchase cost');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_receive', x)), '1141:D:55.62:B 1142:C:55.62:MAIN 1155:C:55.62:B>MAIN 1155:D:55.62:MAIN>B',
                 'the receive entry carries the whole X');
  return query select * from tests.tr_ties(c, 'full receipt: ');
  -- qty_received as a string, more than 6 decimals refused
  perform tests.as_postgres();
  perform tests.tr_stock(r, 'w', 'bi', 20, 3);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(bi, v_carton, 1)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is(tests.inv_verrs(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x,
                   jsonb_build_array(jsonb_build_object('line_id', tests.tr_lid(x, 1), 'qty_received', '0.0833333')))),
                 '[{"line":1,"field":"qty_received","code":"invalid"}]'::jsonb, 'qty_received whose base quantity has more than 6 decimals is invalid');
  res := public.stock_transfer_receive(c, x, jsonb_build_array(jsonb_build_object('line_id', tests.tr_lid(x, 1), 'qty_received', '1')));
  return next is(res ->> 'status', 'received', 'a string quantity is accepted');
end $$;

-- ------------------------------------------------------------------ 04 approvals (owner decision O6)
create or replace function tests.test_tr_04_shortage_approval_o6()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr04@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; e jsonb; tok text; res jsonb; v_before text;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform public.stock_transfer_send(c, x);

  -- the receiver holds inventory.adjust (a branch manager of all branches) and asks his OWN approval: refused
  tok := tests.tr_token(c, tests.tr_k(r, 'mgr_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x);
  return next ok(tok is not null, 'a manager can obtain a token from himself');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'the receiver never approves his own shortage: APPROVAL_REQUIRED');
  return next is(e -> 'detail' ->> 'reason', 'transfer_shortage', '... reason transfer_shortage');
  return next is(tests.tr_written(c), v_before, '... nothing was written');
  return next is(tests.tr_status(x), 'sent', '... still sent');
  -- the same receiver with another manager's approval
  tok := tests.tr_token(c, tests.tr_k(r, 'mgr_u'), tests.tr_k(r, 'mgr2_m'), '8765', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')), jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'received', 'another manager''s approval is accepted');
  return next is((select shortage_approved_by from public.stock_transfers where id = x), tests.tr_k(r, 'mgr2_m'), '... and recorded');
  perform tests.as_postgres();
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, 'goods_in_transit is exactly 0 for the line');
  return query select * from tests.tr_ties(c, 'approved shortage: ');

  -- a full receipt needs no approval; a token that is passed anyway is not consumed
  perform tests.tr_stock(r, 'w', 'a', 5, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform public.stock_transfer_send(c, x);
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'));
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 2)), jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'received', 'a full receipt needs no approval');
  perform tests.as_postgres();
  return next is((select used_at is null from private.approval_tokens where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')), true,
                 '... and the unused token is not consumed');
  return next is((select shortage_approved_by from public.stock_transfers where id = x), null, '... no approver recorded');
  -- a receive of 0 is a shortage of the whole line
  perform tests.tr_stock(r, 'w', 'a', 5, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 0, 'لم تصل'))));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'receiving 0 of a line is a shortage that needs approval');
end $$;

-- ------------------------------------------------------------------ 04b the owner exception (round 2 of Task 7): the role owner may approve his own shortage
create or replace function tests.test_tr_04b_shortage_owner_exception()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr04b@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; e jsonb; res jsonb; v_before text; v_ev jsonb; tok text;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform public.stock_transfer_send(c, x);
  -- the owner receives a shortage: still a note per short line, but no other approver
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 8))));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'the owner still has to write a note on a short line');
  return next is(tests.tr_written(c), v_before, '... nothing written');
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')));
  return next is(res ->> 'status', 'received', 'the owner receives a shortage with no approval');
  return next is((res ->> 'shortage')::boolean, true, '... with a shortage');
  perform tests.as_postgres();
  return next is((select shortage_approved_by from public.stock_transfers where id = x), null, '... shortage_approved_by stays null (no approver)');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, '... goods_in_transit is exactly 0 for the line');
  select new_data into v_ev from audit.log where company_id = c and action = 'stock_transfer_receive' and record_id = x order by occurred_at desc, id desc limit 1;
  return next is(v_ev ->> 'self_approved', 'true', '... the audit event records self_approved: true');
  return query select * from tests.tr_ties(c, 'owner shortage: ');
  -- a branch manager receiving his own shortage still needs another approver
  perform tests.tr_stock(r, 'w', 'a', 5, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 1, 'تلف'))));
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'transfer_shortage')), 'a branch manager receiving a shortage: APPROVAL_REQUIRED (not the owner)');
  -- a full receipt by the owner is not self approved
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'user'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 1)));
  perform tests.as_postgres();
  select new_data into v_ev from audit.log where company_id = c and action = 'stock_transfer_receive' and record_id = x order by occurred_at desc, id desc limit 1;
  return next is(v_ev ->> 'self_approved', 'false', 'a full receipt by the owner: self_approved false');
  -- m-3: when the owner supplies a token it is verified, consumed and recorded; self_approved applies only when none is given
  perform tests.tr_stock(r, 'w', 'a', 5, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform public.stock_transfer_send(c, x);
  tok := tests.tr_token(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'mgr2_m'), '8765', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'user'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 1, 'تلف')), jsonb_build_object('token', tok));
  perform tests.as_postgres();
  select new_data into v_ev from audit.log where company_id = c and action = 'stock_transfer_receive' and record_id = x order by occurred_at desc, id desc limit 1;
  return next is(v_ev ->> 'self_approved', 'false', 'an owner who supplies a token: the token is the approval (self_approved false)');
  return next is((select shortage_approved_by from public.stock_transfers where id = x), tests.tr_k(r, 'mgr2_m'), '... the approver is recorded');
  return next is((select used_at is not null from private.approval_tokens where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')), true, '... and the token is consumed');
  -- an invalid token is refused even for the owner (it is not ignored)
  perform tests.tr_stock(r, 'w', 'a', 5, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, '{"token":"garbage"}'::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 1, 'تلف'))));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'an owner with a garbage token: INVALID_APPROVER (the token is verified first)');
end $$;

-- ------------------------------------------------------------------ 05 branch scope of each step
create or replace function tests.test_tr_05_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr05@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; e jsonb; v_before text; res jsonb;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  -- the storekeeper of B (the receiver) cannot send; a cashier cannot
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of the destination branch cannot send');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot send');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_send(c, x);
  -- the storekeeper of MAIN (the sender) cannot receive at B (the plan's scope test)
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a storekeeper of another branch receives: BRANCH_OUT_OF_SCOPE');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot receive');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the receiving branch cannot cancel');
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown transfer: NOT_FOUND');
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 10)));
  return next is(res ->> 'status', 'received', 'the storekeeper of the destination branch receives');
  -- another company's member
  perform tests.as_postgres();
  perform tests.as_user(tests.tr_k(tests.tr_new('tr05b@x.test'), 'user'));
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a member of another company is refused');
end $$;

-- ------------------------------------------------------------------ 06 the same branch: send receives at once (no journal) or staged
create or replace function tests.test_tr_06_same_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr06@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); t uuid := tests.tr_k(r, 'transit'); x uuid; res jsonb; v_entries int; v_v numeric;
begin
  perform tests.tr_stock_a(r);
  v_entries := (select count(*)::int from public.journal_entries where company_id = c);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 4)));
  return next is((select auto_receive from public.stock_transfers where id = x), true, 'a same-branch draft receives automatically');
  res := public.stock_transfer_send(c, x);
  return next is(res ->> 'status', 'received', 'send of a same-branch transfer ends received');
  return next is((res ->> 'auto_received')::boolean, true, '... auto_received');
  return next is(res -> 'entry_id', 'null'::jsonb, '... no entry id');
  return next is(tests.tr_bal(c, w, a), 8.5::numeric, 'the source lost 4');
  return next is(tests.tr_bal(c, w2, a), 4::numeric, 'the other warehouse holds 4');
  return next is(tests.tr_bal(c, t, a), 0::numeric, 'nothing went through transit');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c), v_entries, 'out and in in one transaction post NO journal entry');
  return next is((select stock_value_base from public.item_costs where item_id = a), 197.10::numeric, 'the value is unchanged');
  return next is(tests.stk_avg(a), 15.768::numeric, 'the average is unchanged');
  return next is((select count(*)::int from public.stock_transfer_line_costs where company_id = c), 0, 'no in-transit cost stored');
  return next is((select received_at is not null and sent_at = received_at from public.stock_transfers where id = x), true, 'sent and received at the same instant');
  return next is((select string_agg(qty_received::text, ',') from public.stock_transfer_lines where transfer_id = x), '4.000000', 'the line is received in full');
  return query select * from tests.tr_ties(c, 'same branch, immediate: ');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 4)))) ->> 'code',
                 'DOCUMENT_NOT_DRAFT', 'there is nothing left to receive');

  -- staged on request: the goods_in_transit entries post (R19)
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 4)), '{"staged":true}'::jsonb);
  return next is((select auto_receive from public.stock_transfers where id = x), false, 'staged: true keeps a same-branch transfer in two steps');
  res := public.stock_transfer_send(c, x);
  return next is(res ->> 'status', 'sent', 'staged send: sent');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_send', x)), '1142:D:63.07:MAIN 1141:C:63.07:MAIN', 'staged send posts Dr goods_in_transit / Cr inventory 63.07');
  return next is(tests.tr_bal(c, t, a), 4::numeric, 'transit holds 4');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 4)));
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_receive', x)), '1141:D:63.07:MAIN 1142:C:63.07:MAIN', 'staged receive posts Dr inventory / Cr goods_in_transit (no 1155)');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit 0');
  return next is(tests.tr_bal(c, w2, a), 8::numeric, 'the other warehouse holds 8');
  return query select * from tests.tr_ties(c, 'same branch, staged: ');
  -- a transfer of the whole stock to another warehouse of the branch (the item empties at the source): still exact
  perform tests.tr_stock(r, 'w', 'ci', 3, 3.3333);
  x := tests.tr_draft(r, 'km_u', 'w', 'w2', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'ci'), p, 3)));
  res := public.stock_transfer_send(c, x);
  return next is(tests.tr_bal(c, w2, tests.tr_k(r, 'ci')), 3::numeric, 'a whole-stock transfer in one transaction');
  return query select * from tests.tr_ties(c, 'whole stock: ');
end $$;

-- ------------------------------------------------------------------ 07 cancel
create or replace function tests.test_tr_07_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr07@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  w uuid := tests.tr_k(r, 'w'); t uuid := tests.tr_k(r, 't'); tr uuid := tests.tr_k(r, 'transit'); x uuid; res jsonb; e jsonb; v_before text; v_e uuid;
begin
  perform tests.tr_stock_a(r);
  -- a draft: cancelled, nothing moves
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  v_before := tests.tr_written(c);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_cancel(c, x, 'لم يعد مطلوباً');
  return next is(res ->> 'status', 'cancelled', 'a draft is cancelled');
  return next is((res ->> 'was_sent')::boolean, false, '... was not sent');
  return next is(tests.tr_status(x), 'cancelled', 'status cancelled');
  perform tests.as_postgres();
  return next is((select cancel_reason from public.stock_transfers where id = x), 'لم يعد مطلوباً', 'the reason is kept');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_id = x), 0, 'no stock moved');
  return next is(tests.tr_entries(c), 0, 'no entry');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'cancelling twice: DOCUMENT_NOT_DRAFT');
  return next is(e -> 'detail' ->> 'status', 'cancelled', '... status cancelled');
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a cancelled transfer cannot be sent');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)), jsonb_build_object('id', x))));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'nor edited');

  -- a sent transfer before any receipt: the stock returns to the source exactly, the journal is reversed
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  res := public.stock_transfer_cancel(c, x);
  return next is((res ->> 'was_sent')::boolean, true, 'cancel of a sent transfer: was_sent');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, 'the source has its 12.5 back');
  return next is(tests.tr_bal(c, tr, a), 0::numeric, 'transit is empty');
  return next is((select stock_value_base from public.item_costs where item_id = a), 197.10::numeric, 'the value is exactly 197.10 again');
  return next is(tests.stk_avg(a), 15.768::numeric, 'and the average 15.768');
  v_e := tests.tr_entry(c, 'stock_transfer_cancel', x);
  return next is(tests.ib_lines(v_e), '1141:D:157.68:MAIN 1142:C:157.68:MAIN', 'the journal is reversed: Dr inventory / Cr goods_in_transit 157.68 on the source branch');
  return next is((res ->> 'entry_id')::uuid, v_e, '... named in the result');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit 0');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, '... for the line');
  return query select * from tests.tr_ties(c, 'cancel sent: ');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 10))));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a cancelled transfer cannot be received');
  perform tests.as_user(tests.tr_k(r, 'km_u'));

  -- cancel after the source was sold below zero meanwhile: the exact amount X returns, the books still tie
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, -5);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_cancel(c, x);
  return next is(tests.tr_bal(c, w, a), 7.5::numeric, 'cancel into a sold-down source: 2.5 - 5 + 10');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit 0');
  return query select * from tests.tr_ties(c, 'cancel after a sale: ');

  -- cancel after a receipt: refused
  perform tests.tr_stock(r, 'w', 'a', 10, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 2)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'cancel after a receipt is refused (the receipt is final)');
  return next is(e -> 'detail' ->> 'status', 'received', '... status received');
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L, %L)$q$, c, x, repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'the reason is at most 400 characters (checked before the state)');
end $$;

-- ------------------------------------------------------------------ 08 two-call atomicity and request_id
create or replace function tests.test_tr_08_double_calls_and_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr08@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; x2 uuid; res jsonb; res2 jsonb; e jsonb; v_req uuid := gen_random_uuid(); v_req2 uuid := gen_random_uuid(); v_w text; tok text;
begin
  perform tests.tr_stock_a(r);
  -- draft request_id: a repeat returns the stored draft
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_save_draft(c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('request_id', v_req)));
  v_w := tests.tr_written(c);
  res2 := public.stock_transfer_save_draft(c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('request_id', v_req)));
  return next is(res2 ->> 'id', res ->> 'id', 'the same request_id and payload: the same draft');
  return next is((res2 ->> 'replayed')::boolean, true, '... replayed: true');
  return next is(tests.tr_written(c), v_w, '... nothing written, not even audit');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 4)), jsonb_build_object('request_id', v_req))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with another payload: request_id/conflict');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('request_id', v_req))));
  return next is(e ->> 'code', 'DUPLICATE', 'another user''s request_id: DUPLICATE');
  return next is(e -> 'detail' ->> 'field', 'request_id', '... field request_id');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('request_id', v_req))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the stored draft''s branch gets BRANCH_OUT_OF_SCOPE before DUPLICATE');

  -- send twice, receive twice, cancel twice (two-call tests): each posts once
  x := (res ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'send, second call: DOCUMENT_NOT_DRAFT');
  return next is(tests.tr_written(c), v_w, '... nothing written by the second call');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)), jsonb_build_object('id', x))));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a sent transfer cannot be edited');

  -- receive with a request_id: replay by the same user
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 3))));
  v_w := tests.tr_written(c);
  res2 := public.stock_transfer_receive(c, x, jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 3))));
  return next is((res2 ->> 'replayed')::boolean, true, 'receive: the same request_id by the same user replays');
  return next is(res2 - 'replayed', res, '... the same result');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 3))));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'without a request_id the second receive is DOCUMENT_NOT_DRAFT');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x,
         jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 2, 'x')))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id with other lines: conflict');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x,
         jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 3)))));
  return next is(e ->> 'code', 'DUPLICATE', 'another user with the request_id: DUPLICATE');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x,
         jsonb_build_object('request_id', v_req2, 'lines', jsonb_build_array(tests.tr_rl(x, 1, 3)))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the destination branch: BRANCH_OUT_OF_SCOPE before DUPLICATE');
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_object('request_id', v_req2, 'bogus', 1, 'lines', '[]'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"bogus","code":"unknown"}]'::jsonb, 'unknown key in the object form');

  -- cancel twice
  perform tests.tr_stock(r, 'w', 'a', 10, 15);
  x2 := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x2);
  perform public.stock_transfer_cancel(c, x2);
  v_w := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x2));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'cancel, second call: DOCUMENT_NOT_DRAFT');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return query select * from tests.tr_ties(c, 'double calls: ');
end $$;

-- ------------------------------------------------------------------ 09 batch-tracked items: the same batch (identity and expiry) at the destination
create or replace function tests.test_tr_09_batches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr09@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); t uuid := tests.tr_k(r, 't');
  w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); tr uuid := tests.tr_k(r, 'transit'); b1 uuid; b2 uuid; bold uuid; x uuid; res jsonb;
  e jsonb; v_batches int; v_before text;
begin
  b1 := tests.stk_batch(c, t, 'L-1', date '2027-06-30'); b2 := tests.stk_batch(c, t, 'L-2', date '2028-01-31');
  bold := tests.stk_batch(c, t, 'L-0', date '2020-01-01');
  perform tests.tr_stock(r, 'w', 't', 10, 3.3333, b1);
  perform tests.tr_stock(r, 'w', 't', 5, 4.1, b2);
  perform tests.tr_stock(r, 'w', 't', 2, 1.5, bold);
  v_batches := (select count(*)::int from public.batches where company_id = c);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(t, p, 4, jsonb_build_object('batch_id', b1)), tests.tr_line(t, p, 3, jsonb_build_object('batch_id', b2))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_send(c, x);
  return next is(tests.tr_bal(c, w, t, b1), 6::numeric, 'batch L-1 at the source: 10 - 4');
  return next is(tests.tr_bal(c, tr, t, b1), 4::numeric, 'batch L-1 in transit: 4');
  return next is(tests.tr_bal(c, tr, t, b2), 3::numeric, 'batch L-2 in transit: 3');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 4), tests.tr_rl(x, 2, 3)));
  return next is(tests.tr_bal(c, wb, t, b1), 4::numeric, 'the destination holds batch L-1 (the same batch id): 4');
  return next is(tests.tr_bal(c, wb, t, b2), 3::numeric, '... and L-2: 3');
  return next is(tests.tr_bal(c, tr, t, b1) + tests.tr_bal(c, tr, t, b2), 0::numeric, 'transit is empty');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where company_id = c), v_batches, 'no batch was created');
  return next is((select expiry_date from public.batches where id = b1), date '2027-06-30', 'the expiry date is the same batch row');
  return next is((select count(*)::int from public.stock_moves where source_id = x and batch_id is distinct from b1 and batch_id is distinct from b2), 0, 'every move names its batch');
  return next is(tests.tr_git_line(c, x, 1) + tests.tr_git_line(c, x, 2), 0::numeric, 'goods_in_transit is exactly 0');
  return query select * from tests.tr_ties(c, 'batches: ');
  -- a shortage in a batch is written off from that batch in transit
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(t, p, 2, jsonb_build_object('batch_id', b1))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 1.5, 'تالف')),
           jsonb_build_object('token', tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x)));
  return next is(tests.tr_bal(c, tr, t, b1), 0::numeric, 'a shortage leaves no batch quantity in transit');
  return next is(tests.tr_bal(c, wb, t, b1), 5.5::numeric, 'L-1 at the destination: 4 + 1.5');
  return query select * from tests.tr_ties(c, 'batch shortage: ');
  -- an expired batch: warns by default (EXPIRED_BATCH), blocks by policy
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(t, p, 1, jsonb_build_object('batch_id', bold))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_send(c, x);
  return next is(res -> 'warnings' -> 0 ->> 'code', 'EXPIRED_BATCH', 'sending from an expired batch warns EXPIRED_BATCH');
  return next is(res -> 'warnings' -> 0 ->> 'line', '1', '... naming the line');
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(t, p, 1, jsonb_build_object('batch_id', bold))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'with the policy block the send is refused: EXPIRED_BATCH');
  return next is(tests.tr_written(c), v_before, '... nothing written');
  return next is(tests.tr_status(x), 'draft', '... still a draft');
end $$;

-- ------------------------------------------------------------------ 10 cost confidentiality
create or replace function tests.test_tr_10_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr10@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; res jsonb; res_s jsonb; v_all text; e jsonb; v_n int;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res_s := public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 9, 'نقص')),
           jsonb_build_object('token', tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x)));
  return next ok(res ->> 'status' = 'received', 'a storekeeper without inventory.cost.view drafts, sends and receives (quantities only)');
  v_all := res_s::text || res::text;
  return next ok(v_all !~ '157\.68|141\.91|15\.77|15\.768|39\.42|197\.1', 'no cost figure in either result');

  -- what the storekeeper can read
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_transfers where id = x), 1, 'the receiving storekeeper reads the transfer');
  return next is((select count(*)::int from public.stock_transfer_lines where transfer_id = x), 1, '... and its lines (quantities)');
  return next is((select count(*)::int from public.stock_transfer_line_costs), 0, '... but no cost row (RLS: inventory.cost.view)');
  return next is((select count(*)::int from public.journal_entries where source_type like 'stock_transfer%'), 0, 'the entries are restricted: none readable without the permission');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_transfer_line_costs), 0, 'the sending storekeeper reads no cost either');
  -- those who hold the permission
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select string_agg(cost_amount::text, ',') from public.stock_transfer_line_costs), '157.68', 'a manager with inventory.cost.view reads X');
  return next is((select count(*)::int from public.journal_entries where source_type like 'stock_transfer%'), 3, '... and the three entries (send, receive, shortage)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.stock_transfer_line_costs), 1, 'the owner reads X');
  -- the permission revoked from a manager
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.stock_transfer_line_costs), 0, 'with the permission revoked the manager reads no cost row');

  -- audit: no cost value, no cost key
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'stock_transfer_line_costs'), 1, 'the cost row is audited (insert)');
  -- structural (final fix wave): keys and json leaves, never a digit pattern over text that holds uuids and times
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'stock_transfer_line_costs'
                   and (coalesce(new_data, '{}'::jsonb) ? 'cost_amount' or coalesce(old_data, '{}'::jsonb) ? 'cost_amount'
                        or tests.ad_has_amount(new_data, array[157.68]) or tests.ad_has_amount(old_data, array[157.68]))), 0,
                 '... without the amount');
  return next is((select count(*)::int from audit.log
                   where (company_id = c and action like 'stock_transfer%' or (company_id = c and table_name in ('stock_transfers', 'stock_transfer_lines')))
                     and (tests.ad_has_amount(new_data, array[157.68, 141.91, 15.77]) or tests.ad_has_amount(old_data, array[157.68, 141.91, 15.77]))), 0,
                 'no audit row of the transfer documents holds an amount');

  -- errors carry no figure
  perform tests.stk_neg_off(c);
  perform tests.tr_stock(r, 'w', 'a', 1, 20);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 50)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'allow_negative_stock = false: INSUFFICIENT_STOCK passes through');
  return next ok(e::text !~ '[0-9]+\.[0-9]{2}($|[^0-9])' or e::text ~ 'available', 'the error names quantities');
  return next is(e -> 'detail' ->> 'requested', '50', '... requested 50');

  -- no direct writes for an API role
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next ok((tests.inv_err(format($q$insert into public.stock_transfer_line_costs (company_id, line_id, transfer_id, cost_amount) values (%L, %L, %L, 1)$q$, c, gen_random_uuid(), x))) ->> 'code' ~ '^permission denied',
                 'an API role cannot insert into the cost table');
  return next ok((tests.inv_err(format($q$update public.stock_transfers set status = 'received' where id = %L$q$, x))) ->> 'code' ~ '^permission denied', '... nor update a transfer');
  return next ok((tests.inv_err(format($q$delete from public.stock_transfer_lines where transfer_id = %L$q$, x))) ->> 'code' ~ '^permission denied', '... nor delete a line');
end $$;

-- ------------------------------------------------------------------ 11 negative stock: source, destination, allow_negative_stock = false
create or replace function tests.test_tr_11_negative_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr11@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb'); x uuid; res jsonb; e jsonb; v_before text; v_main uuid := tests.tr_k(r, 'main');
begin
  perform tests.tr_stock_a(r);
  -- (1) send more than is on hand (default setting): the source goes negative, a warning, X = the whole value + the negative part
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 15)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_transfer_send(c, x);
  return next is(res -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', 'sending below zero warns NEGATIVE_STOCK');
  return next is(res -> 'warnings' -> 0 ->> 'line', '1', '... naming the line');
  return next is(tests.tr_bal(c, w, a), -2.5::numeric, 'the source is at -2.5');
  return next is((select k.cost_amount from public.stock_transfer_line_costs k where k.transfer_id = x), 236.52::numeric, 'X = 197.10 + 39.42 = 236.52 (the engine''s amount, positive and negative part)');
  return next is((select stock_value_base from public.item_costs where item_id = a), -39.42::numeric, 'the value is the negative part');
  return query select * from tests.tr_ties(c, 'send below zero: ');
  -- (2) the destination receipt into negative company stock: the receipt carries exactly X, the engine keeps its own books
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 15)));
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_receive', x)), '1141:D:236.52:B 1142:C:236.52:MAIN 1155:C:236.52:B>MAIN 1155:D:236.52:MAIN>B',
                 'the receive entry carries exactly X (236.52)');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, 'goods_in_transit is exactly 0');
  return next is((select stock_value_base from public.item_costs where item_id = a), 197.10::numeric, 'the value is 197.10 again (12.5 on hand)');
  return query select * from tests.tr_ties(c, 'receipt after negative: ');

  -- (3) a destination that is negative because of a sale elsewhere: send everything, sell 4 at the source, receive 11 of 12.5
  perform tests.tr_stock(r, 'w', 'ci', 12.5, 15.768);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'ci'), p, 12.5)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.stk_doc(c, v_main, w, tests.tr_k(r, 'ci'), -4);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 11, 'نقص')),
            jsonb_build_object('token', tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x)));
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, 'a shortage into negative stock: goods_in_transit exactly 0 for the line');
  return next is((select sum(l.debit) from public.journal_entries e join public.journal_lines l on l.entry_id = e.id
                    where e.source_type = 'stock_transfer_receive' and e.source_id = x and l.debit > 0 and l.memo = 'سطر 1' and l.account_id = (select id from public.accounts where company_id = c and code = '1141')), 173.45::numeric,
                 'the receipt carries the prorated part round(197.10 x 11 / 12.5, 2) = 173.45');
  return query select * from tests.tr_ties(c, 'receipt into a sold-down item: ');

  -- (4) allow_negative_stock = false: INSUFFICIENT_STOCK, nothing written, the transfer stays a draft
  perform tests.stk_neg_off(c);
  perform tests.tr_stock(r, 'wb', 'bi', 3, 2);
  x := tests.tr_draft(r, 'kb_u', 'wb', 'w', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'bi'), p, 4)));
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_send(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'allow_negative_stock = false: the send is refused');
  return next is(e -> 'detail' ->> 'available', '3', '... available 3');
  return next is(e -> 'detail' ->> 'requested', '4', '... requested 4');
  return next is(e -> 'detail' ->> 'warehouse_id', wb::text, '... the warehouse');
  return next is(tests.tr_written(c), v_before, '... nothing written');
  return next is(tests.tr_status(x), 'draft', '... the transfer is still a draft');
  -- exactly what is there goes
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_save_draft(c, tests.tr_pl(r, 'wb', 'w', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'bi'), p, 3)), jsonb_build_object('id', x)));
  res := public.stock_transfer_send(c, x);
  return next is(res ->> 'status', 'sent', 'sending exactly the stock on hand is allowed');
  return next is(tests.tr_bal(c, wb, tests.tr_k(r, 'bi')), 0::numeric, 'the source is at 0');
  return query select * from tests.tr_ties(c, 'strict, emptied: ');
  -- the setting off, same-branch: INSUFFICIENT_STOCK as well, and the transit warehouse is not subject to it (receive works)
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 3)));
  return next is(res ->> 'status', 'received', 'the receive out of transit is not subject to allow_negative_stock');
end $$;

-- ------------------------------------------------------------------ 12 several lines: proration, the remainder, per line zero
create or replace function tests.test_tr_12_lines_proration()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr12@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci'); v_carton uuid := tests.tr_k(r, 'carton'); x uuid; res jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);
  perform tests.tr_stock(r, 'w', 'ci', 3, 3.3333);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10), tests.tr_line(ci, p, 3), tests.tr_line(bi, v_carton, 2)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.as_postgres();
  return next is((select string_agg(k.cost_amount::text, ',' order by l.line_no) from public.stock_transfer_line_costs k join public.stock_transfer_lines l on l.id = k.line_id
                   where k.transfer_id = x), '157.68,10.00,55.62', 'X per line: 157.68, 10.00 (the emptied item), 55.62');
  return next is(tests.stk_git_ledger(c), 223.30::numeric, 'goods_in_transit holds 223.30');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_send', x)),
                 '1142:D:157.68:MAIN 1141:C:157.68:MAIN 1142:D:10:MAIN 1141:C:10:MAIN 1142:D:55.62:MAIN 1141:C:55.62:MAIN', 'send: one pair per line');
  return query select * from tests.tr_ties(c, 'three lines sent: ');
  -- line 1 whole, line 2: 1 of 3 (3.33 received, 6.67 shortage), line 3: nothing (the whole 55.62 is the shortage)
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 10), tests.tr_rl(x, 2, 1, 'تلف'), tests.tr_rl(x, 3, 0, 'لم تصل')),
           jsonb_build_object('token', tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x)));
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_receive', x), false) like '1141:D:157.68:B 1142:C:157.68:MAIN 1141:D:3.33:B 1142:C:3.33:MAIN 1155:%', true,
                 'receive: lines 1 and 2 only (line 3 received nothing)');
  return next is(tests.ib_lines(tests.tr_entry(c, 'stock_transfer_shortage', x)), '5113:D:6.67:MAIN 1142:C:6.67:MAIN 5113:D:55.62:MAIN 1142:C:55.62:MAIN',
                 'shortage: line 2 takes the remainder 6.67, line 3 the whole 55.62');
  return next is(tests.tr_git_line(c, x, 1), 0::numeric, 'line 1: goods_in_transit exactly 0');
  return next is(tests.tr_git_line(c, x, 2), 0::numeric, 'line 2: exactly 0');
  return next is(tests.tr_git_line(c, x, 3), 0::numeric, 'line 3: exactly 0');
  return next is(tests.stk_git_ledger(c), 0::numeric, 'goods_in_transit exactly 0');
  return next is(tests.tr_bal(c, tests.tr_k(r, 'wb'), ci), 1::numeric, 'line 2: 1 received');
  return next is(tests.tr_bal(c, tests.tr_k(r, 'wb'), bi), 0::numeric, 'line 3: none received');
  return next is(tests.tr_bal(c, tests.tr_k(r, 'transit'), bi), 0::numeric, '... and nothing left in transit');
  return query select * from tests.tr_ties(c, 'three lines received: ');
end $$;

-- ------------------------------------------------------------------ 13 visibility, read only, schema, onboarding data
create or replace function tests.test_tr_13_visibility_readonly_schema()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr13@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; e jsonb; v_t text;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  -- a draft is the source branch's: the destination's storekeeper does not see it until it is sent
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_transfers), 0, 'the destination branch does not see a draft');
  return next is((select count(*)::int from public.stock_transfer_lines), 0, '... nor its lines');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_transfers), 1, 'the source branch does');
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_transfers), 1, 'once sent the destination branch sees it');
  return next is((select count(*)::int from public.stock_transfer_lines), 1, '... and its lines');
  -- a third branch
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.branch_upsert(c, '{"code":"C","name_ar":"فرع ج"}'::jsonb);
  perform tests.as_postgres();
  perform tests.add_member(c, tests.create_user('tr13k3@x.test'), 'storekeeper', array['C']);
  perform tests.as_user((select user_id from public.company_members where company_id = c and role = 'storekeeper' and all_branches = false
                          and not exists (select 1 from public.member_branches mb where mb.member_id = company_members.id and mb.branch_id in (tests.tr_k(r, 'main'), tests.tr_k(r, 'b'))) limit 1));
  return next is((select count(*)::int from public.stock_transfers), 0, 'a member of an unrelated branch sees neither');

  -- read-only company
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  foreach v_t in array array[
    format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)))),
    format($q$select public.stock_transfer_send(%L, %L)$q$, c, x),
    format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 10))),
    format($q$select public.stock_transfer_cancel(%L, %L)$q$, c, x)] loop
    e := tests.inv_err(v_t);
    return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'read-only company: ' || left(v_t, 40));
  end loop;
  perform tests.as_postgres();

  -- schema
  return next is((select count(*)::int from pg_class c2 where c2.relnamespace = 'public'::regnamespace and c2.relname in ('stock_transfers', 'stock_transfer_lines', 'stock_transfer_line_costs')
                    and c2.relrowsecurity and c2.relforcerowsecurity), 3, 'the three tables have RLS enabled and forced');
  return next is((select count(*)::int from pg_trigger t2 where t2.tgrelid in ('public.stock_transfers'::regclass, 'public.stock_transfer_lines'::regclass, 'public.stock_transfer_line_costs'::regclass)
                    and t2.tgfoid = 'private.audit_trigger'::regproc), 3, '... and the audit trigger');
  return next is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name in ('stock_transfers', 'stock_transfer_lines')
                    and column_name ~ 'cost|amount|value'), 0, 'neither readable table carries a cost column');
  return next is((select numeric_precision || ',' || numeric_scale from information_schema.columns where table_schema = 'public'
                    and table_name = 'stock_transfer_line_costs' and column_name = 'cost_amount'), '20,2', 'cost_amount is money scale (and its name is stripped from the audit)');
  -- the transit warehouse exists for every company (nothing new is created per company: no backfill)
  return next is((select count(*)::int from public.companies c2 where not exists (select 1 from public.warehouses w where w.company_id = c2.id and w.kind = 'transit')), 0,
                 'every company has its transit warehouse');
end $$;

-- ------------------------------------------------------------------ 14 audit events
create or replace function tests.test_tr_14_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr14@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  x uuid; x2 uuid; v_act text;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 10)));
  x2 := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_cancel(c, x2, 'سبب');
  perform tests.as_postgres();
  foreach v_act in array array['stock_transfer_save_draft', 'stock_transfer_send', 'stock_transfer_receive', 'stock_transfer_cancel'] loop
    return next ok((select count(*) from audit.log where company_id = c and action = v_act and table_name = 'stock_transfers') >= 1, 'audit event ' || v_act);
  end loop;
  return next is((select document_number from audit.log where company_id = c and action = 'stock_transfer_send' limit 1), 'TRF-MAIN-000001', 'the event carries the document number');
  return next is((select user_id from audit.log where company_id = c and action = 'stock_transfer_receive' limit 1), tests.tr_k(r, 'kb_u'), '... and the user');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_transfers' and action = 'update') >= 3, 'the status changes are audited by the table trigger');
end $$;

-- ------------------------------------------------------------------ 15 fix round 1 (R32): the shortage approver covers the SOURCE branch
create or replace function tests.test_tr_15_approver_covers_source_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr15@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  v_main_code text; v_c_id uuid; v_ac_m uuid; v_ab_m uuid; v_am_m uuid; x uuid; e jsonb; tok text; res jsonb; v_before text;
begin
  perform tests.tr_stock_a(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_c_id := (public.branch_upsert(c, '{"code":"C3","name_ar":"فرع ج"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  select code into v_main_code from public.branches where id = tests.tr_k(r, 'main');
  v_ac_m := tests.add_member(c, tests.create_user('ac.tr15@x.test'), 'branch_manager', array['C3']);
  v_ab_m := tests.add_member(c, tests.create_user('ab.tr15@x.test'), 'branch_manager', array['B']);
  v_am_m := tests.add_member(c, tests.create_user('am.tr15@x.test'), 'branch_manager', array[v_main_code]);
  update public.company_members set pin_hash = extensions.crypt('1111', extensions.gen_salt('bf')) where id in (v_ac_m, v_ab_m, v_am_m);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  -- an approver confined to an unrelated branch
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), v_ac_m, '1111', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'an approver of an unrelated branch is refused');
  return next is(e -> 'detail' ->> 'reason', 'approver_branch', '... with the detail {reason: approver_branch} (n-1: the PIN was right, the branch is not covered)');
  return next is(tests.tr_written(c), v_before, '... nothing was written');
  return next is(tests.tr_status(x), 'sent', '... still sent');
  -- an approver of the destination branch only
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), v_ab_m, '1111', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);       -- the issue of a bound token is audited: take the snapshot after it
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'an approver of the destination branch only is refused (the source bears the loss)');
  return next is(e -> 'detail' ->> 'reason', 'approver_branch', '... with the detail {reason: approver_branch}');
  return next is(tests.tr_written(c), v_before, '... nothing was written');
  -- the receiver himself (all branches, holds inventory.adjust) is still APPROVAL_REQUIRED (O6)
  tok := tests.tr_token(c, tests.tr_k(r, 'mgr_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'the receiver''s own token is still APPROVAL_REQUIRED');
  -- an approver covering the source branch
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), v_am_m, '1111', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')), jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'received', 'an approver covering the source branch is accepted');
  return next is((select shortage_approved_by from public.stock_transfers where id = x), v_am_m, '... and recorded');
  -- the token of an all-branches approver (the other manager) still works for another transfer
  perform tests.as_postgres();
  perform tests.tr_stock(r, 'w', 'a', 10, 15);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 3)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr2_m'), '8765', p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 2, 'تلف')), jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'received', 'an all-branches approver is accepted');
end $$;

-- ------------------------------------------------------------------ 16 fix round 1 (m-2): the source branch for the whole transit life
create or replace function tests.test_tr_16_transit_legs_under_the_source_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr16@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  t uuid := tests.tr_k(r, 'transit'); x uuid; tok text;
begin
  perform tests.tr_stock_a(r);
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 10)));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_send(c, x);
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => x);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  perform public.stock_transfer_receive(c, x, jsonb_build_array(tests.tr_rl(x, 1, 8, 'تلف')), jsonb_build_object('token', tok));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_moves where source_id = x and warehouse_id = t), 3, 'three transit legs (in, out, write-off)');
  return next is((select count(*)::int from public.stock_moves where source_id = x and warehouse_id = t and branch_id <> tests.tr_k(r, 'main')), 0,
                 'every transit leg is logged under the SOURCE branch');
  return next is((select sum(qty) from public.stock_moves where source_id = x and warehouse_id = t and branch_id = tests.tr_k(r, 'main')), 0::numeric,
                 'transit nets to 0 within the source branch');
  return next is((select branch_id from public.stock_moves where source_id = x and move_type = 'transfer_in' and warehouse_id = tests.tr_k(r, 'wb')),
                 tests.tr_k(r, 'b'), 'the destination in-move stays on the destination branch');
end $$;

-- ------------------------------------------------------------------ 17 Task AP: a shortage approval token is bound to the transfer it approves
create or replace function tests.test_tr_17_approval_bound_to_the_transfer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('tr17@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); a uuid := tests.tr_k(r, 'a');
  xa uuid; xb uuid; e jsonb; tok text; tok_a text; tok_b text; res jsonb; v_before text; v_h text;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'a', 20, 15);
  xa := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 4)));
  perform public.stock_transfer_send(c, xa);
  xb := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 4)));
  perform public.stock_transfer_send(c, xb);

  -- a token bound to A is refused on B, exactly like an unknown token (no detail), and is not consumed
  tok_a := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => xa);
  return next ok(tok_a is not null, 'a token bound to transfer A is issued');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xb, jsonb_build_array(tests.tr_rl(xb, 1, 3, 'تلف')),
         jsonb_build_object('token', tok_a)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'the token of transfer A is refused on transfer B: INVALID_APPROVER');
  return next is(e -> 'detail', 'null'::jsonb, '... with no detail (no oracle on which part mismatched)');
  return next is(tests.tr_written(c), v_before, '... nothing was written');
  perform tests.as_postgres();
  return next is((select used_at is null from private.approval_tokens where token_hash = encode(extensions.digest(tok_a, 'sha256'), 'hex')), true,
                 '... and the refused attempt did not consume the token');

  -- a legacy token with no context is refused by the transfer
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'));
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v_before := tests.tr_written(c);
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xa, jsonb_build_array(tests.tr_rl(xa, 1, 3, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token with no context is refused by the transfer');
  return next is(e -> 'detail', 'null'::jsonb, '... with no detail');
  return next is(tests.tr_written(c), v_before, '... nothing was written');

  -- the right transfer and type but another reason; another type with the same id
  tok := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => xa, p_reason => 'price_override');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xa, jsonb_build_array(tests.tr_rl(xa, 1, 3, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a wrong reason is refused');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  tok := public.approval_request_v2(c, tests.tr_k(r, 'mgr_m'), '4321', 'inventory.adjust', jsonb_build_object('type', 'journal_entry', 'id', xa, 'reason', 'transfer_shortage')) ->> 'approval_token';
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xa, jsonb_build_array(tests.tr_rl(xa, 1, 3, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a wrong type is refused');
  tok := public.approval_request_v2(c, tests.tr_k(r, 'mgr_m'), '4321', 'inventory.adjust', jsonb_build_object('type', 'stock_transfer', 'id', xa)) ->> 'approval_token';
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xa, jsonb_build_array(tests.tr_rl(xa, 1, 3, 'تلف')),
         jsonb_build_object('token', tok)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a context with no reason is refused');

  -- the right token is accepted once; the second use is refused
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, xa, jsonb_build_array(tests.tr_rl(xa, 1, 3, 'تلف')), jsonb_build_object('token', tok_a));
  return next is(res ->> 'status', 'received', 'the token bound to A is accepted on A');
  return next is((select shortage_approved_by from public.stock_transfers where id = xa), tests.tr_k(r, 'mgr_m'), '... the approver is recorded');
  perform tests.as_postgres();
  return next is((select used_at is not null from private.approval_tokens where token_hash = encode(extensions.digest(tok_a, 'sha256'), 'hex')), true, '... and the token is consumed');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb, %L::jsonb)$q$, c, xb, jsonb_build_array(tests.tr_rl(xb, 1, 3, 'تلف')),
         jsonb_build_object('token', tok_a)));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a second use of the spent token is refused');
  tok_b := tests.tr_token(c, tests.tr_k(r, 'kb_u'), tests.tr_k(r, 'mgr_m'), p_transfer => xb);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  res := public.stock_transfer_receive(c, xb, jsonb_build_array(tests.tr_rl(xb, 1, 3, 'تلف')), jsonb_build_object('token', tok_b));
  return next is(res ->> 'status', 'received', 'B is received with its own bound token');
end $$;
