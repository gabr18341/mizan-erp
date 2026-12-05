-- Owner decisions O29 and O30 (migration 20261219000001, public.warehouse_upsert redefined; controller ruling S12 for the open documents):
--  O29: a warehouse that holds stock (any balance row <> 0, positive or negative, any item or batch) or that an open stock document references
--       (transfer draft or sent, write-off draft, count in progress or submitted, manual voucher draft) cannot be stopped:
--       IN_USE {field:'is_active', reason:'has_stock'} / {field:'is_active', reason:'open_documents', documents:[numbers]};
--       and a stopped warehouse takes no new stock from the engine (purchase_receipt, opening, count_adjust, manual_receipt: warehouse_id/inactive).
--  O30: the branch's current default sales warehouse cannot be un-ticked (is_default_sales/required); the default moves by ticking another one.
-- Helpers: tests.sv_* (stock_vouchers.test.sql), tests.tr_* (transfers.test.sql). Every helper used here is plpgsql, so load order is irrelevant.

create or replace function tests.wh_up(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.warehouse_upsert(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.wh_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.warehouse_upsert(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- a new normal warehouse in MAIN made by the owner; returns its id
create or replace function tests.wh_new(r jsonb, p_code text)
returns uuid language plpgsql as $$
begin
  return (tests.wh_up(r, 'user', jsonb_build_object('branch_id', tests.tr_k(r, 'main'), 'code', p_code, 'name_ar', 'مخزن ' || p_code)) ->> 'id')::uuid;
end $$;

create or replace function tests.wh_stop(p_id uuid)
returns jsonb language plpgsql as $$
begin
  return jsonb_build_object('id', p_id, 'is_active', false);
end $$;

create or replace function tests.wh_active(p_id uuid)
returns boolean language plpgsql as $$
declare v boolean;
begin
  perform tests.as_postgres();
  select is_active into v from public.warehouses where id = p_id;
  return v;
end $$;

-- ------------------------------------------------------------------ 01 O29: stock
create or replace function tests.test_wh_01_stop_with_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('wh01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); p uuid := tests.tr_k(r, 'piece');
  w2 uuid := tests.tr_k(r, 'w2'); e jsonb; x uuid; v_b uuid;
begin
  -- an empty warehouse stops (and starts again)
  e := tests.wh_err(r, 'user', tests.wh_stop(w2) || jsonb_build_object('branch_id', r ->> 'main'));
  return next is(e, null::jsonb, 'a warehouse that never held stock can be stopped');
  return next is(tests.wh_active(w2), false, '... and is stopped');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w2, 'is_active', true));
  return next is(e, null::jsonb, '... and can be started again');
  -- positive stock
  perform tests.tr_stock(r, 'w2', 'a', 3, 10);
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'has_stock')), 'positive stock: IN_USE {field:is_active, reason:has_stock}');
  return next is(tests.wh_active(w2), true, '... still active');
  -- the same call may change other fields of a warehouse that holds stock (only stopping is refused)
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w2, 'name_ar', 'مخزن معدل', 'is_active', true));
  return next is(e, null::jsonb, 'renaming a warehouse with stock is fine');
  -- zero after an issue: the balance row stays at 0 and does not count
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w2', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 3))));
  perform tests.sv_post(r, 'km_u', x);
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where warehouse_id = w2 and item_id = a), 0::numeric, 'the issue left a balance row of exactly 0');
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e, null::jsonb, 'a balance row at zero does not hold the warehouse');
  return next is(tests.wh_active(w2), false, '... stopped');
  perform tests.wh_up(r, 'user', jsonb_build_object('id', w2, 'is_active', true));
  -- negative stock holds it too
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w2', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2))));
  perform tests.sv_post(r, 'km_u', x);
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where warehouse_id = w2 and item_id = a), -2::numeric, 'allow_negative_stock: the balance is -2');
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e -> 'detail' ->> 'reason', 'has_stock', 'negative stock: has_stock');
  -- a receipt brings it back to zero
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w2', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 2))));
  perform tests.sv_post(r, 'km_u', x);
  return query select * from tests.stk_ties(c, 'receipt into negative: ');
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e, null::jsonb, 'back at zero it stops');
  perform tests.wh_up(r, 'user', jsonb_build_object('id', w2, 'is_active', true));
  -- a batch row holds it too
  v_b := tests.stk_batch(c, t, 'WHB', null);
  perform tests.tr_stock(r, 'w2', 't', 2, 3, v_b);
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e -> 'detail' ->> 'reason', 'has_stock', 'a batch row with stock: has_stock');
  return next is(tests.wh_active(w2), true, '... still active');
  -- the other warehouse of the branch is not held by it
  e := tests.wh_err(r, 'user', tests.wh_stop(tests.tr_k(r, 'wb')) || jsonb_build_object('branch_id', r ->> 'b'));
  return next is(e, null::jsonb, 'a warehouse of another branch without stock stops');
  -- permissions unchanged
  e := tests.wh_err(r, 'km_u', tests.wh_stop(w2));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'settings.manage')), 'a storekeeper cannot change a warehouse (permission unchanged)');
  e := tests.wh_err(r, 'acc_u', tests.wh_stop(w2));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'nor an accountant');
end $$;

-- ------------------------------------------------------------------ 02 O29 (S12): open documents
create or replace function tests.test_wh_02_stop_with_open_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('wh02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece'); w uuid := tests.tr_k(r, 'w');
  e jsonb; x uuid; n text; k uuid; v_x uuid; v_y uuid; v_z uuid;
begin
  perform tests.tr_stock_a(r);
  -- a transfer draft out of the warehouse, then into it
  v_x := tests.wh_new(r, 'X1'); v_y := tests.wh_new(r, 'Y1');
  r := r || jsonb_build_object('x', v_x, 'y', v_y);
  x := tests.tr_draft(r, 'km_u', 'x', 'w', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform tests.as_postgres();
  select number into n from public.stock_transfers where id = x;
  e := tests.wh_err(r, 'user', tests.wh_stop(v_x));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(n))),
                 'a transfer draft from the warehouse: IN_USE open_documents naming it');
  x := tests.tr_draft(r, 'km_u', 'w', 'x', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform tests.as_postgres();
  e := tests.wh_err(r, 'user', tests.wh_stop(v_x));
  return next is(e -> 'detail' -> 'documents', (select jsonb_agg(number order by number) from public.stock_transfers where company_id = c and status = 'draft'), '... and one into it: both named');
  -- cancel both: it stops
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_transfer_cancel(c, t.id) from public.stock_transfers t where t.company_id = c and t.status = 'draft';
  e := tests.wh_err(r, 'user', tests.wh_stop(v_x));
  return next is(e, null::jsonb, 'cancelled transfers hold nothing: the warehouse stops');
  perform tests.wh_up(r, 'user', jsonb_build_object('id', v_x, 'is_active', true));
  -- a SENT transfer (not yet received) holds its destination
  v_z := tests.tr_k(r, 'wb');   -- another branch: a transfer between branches stays 'sent' until the destination receives it (same branch: auto receive)
  x := tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 1)));
  perform public.stock_transfer_send(c, x);
  perform tests.as_postgres();
  select number into n from public.stock_transfers where id = x;
  e := tests.wh_err(r, 'user', tests.wh_stop(v_z));
  return next is(e -> 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(n)), 'a sent transfer not yet received holds its destination');
  e := tests.wh_err(r, 'user', tests.wh_stop(w));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'the source (the default sales warehouse) is refused for being the default, as before');
  -- a write-off draft
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := public.stock_adjustment_save_draft(c, jsonb_build_object('warehouse_id', v_x, 'reason', 'lost', 'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'unit_id', p, 'qty', 1))));
  n := e ->> 'number';
  e := tests.wh_err(r, 'user', tests.wh_stop(v_x));
  return next is(e -> 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(n)), 'a write-off draft holds its warehouse');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_adjustment_cancel(c, (select id from public.stock_adjustments where company_id = c and number = n));
  e := tests.wh_err(r, 'user', tests.wh_stop(v_x));
  return next is(e, null::jsonb, '... cancelled: the warehouse stops');
  -- a count in progress
  perform tests.wh_up(r, 'user', jsonb_build_object('id', v_x, 'is_active', true));
  perform tests.as_user(tests.tr_k(r, 'user'));
  k := (public.stock_count_start(c, v_y, jsonb_build_object('item_ids', jsonb_build_array(a))) ->> 'id')::uuid;
  perform tests.as_postgres();
  select number into n from public.stock_counts where id = k;
  e := tests.wh_err(r, 'user', tests.wh_stop(v_y));
  return next is(e -> 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(n)), 'a count in progress holds its warehouse');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_cancel(c, k);
  e := tests.wh_err(r, 'user', tests.wh_stop(v_y));
  return next is(e, null::jsonb, '... cancelled: the warehouse stops');
  -- a manual voucher draft
  perform tests.wh_up(r, 'user', jsonb_build_object('id', v_y, 'is_active', true));
  x := tests.sv_draft(r, 'km_u', jsonb_build_object('direction', 'receipt', 'warehouse_id', v_y, 'reason_id', r ->> 'rr_adj', 'lines', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.as_postgres();
  select number into n from public.stock_vouchers where id = x;
  e := tests.wh_err(r, 'user', tests.wh_stop(v_y));
  return next is(e -> 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', jsonb_build_array(n)), 'a manual voucher draft holds its warehouse');
  perform tests.sv_cancel(r, 'km_u', x);
  e := tests.wh_err(r, 'user', tests.wh_stop(v_y));
  return next is(e, null::jsonb, '... cancelled: the warehouse stops');
  -- a posted voucher / a received transfer hold nothing by themselves (only the stock does)
  perform tests.wh_up(r, 'user', jsonb_build_object('id', v_y, 'is_active', true));
  x := tests.sv_draft(r, 'km_u', jsonb_build_object('direction', 'receipt', 'warehouse_id', v_y, 'reason_id', r ->> 'rr_adj', 'lines', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.sv_post(r, 'km_u', x);
  e := tests.wh_err(r, 'user', tests.wh_stop(v_y));
  return next is(e -> 'detail' ->> 'reason', 'has_stock', 'a posted voucher holds the warehouse through its stock (has_stock, not open_documents)');
end $$;

-- ------------------------------------------------------------------ 03 O30: the default sales warehouse
create or replace function tests.test_wh_03_default_warehouse()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('wh03@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); main uuid := tests.tr_k(r, 'main'); e jsonb;
begin
  perform tests.as_postgres();
  return next is((select is_default_sales from public.warehouses where id = w), true, 'MAIN''s own warehouse is its default');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'is_default_sales', false));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'is_default_sales', 'code', 'required')))),
                 'un-ticking the current default: VALIDATION_FAILED is_default_sales/required');
  return next is((select is_default_sales from public.warehouses where id = w), true, '... unchanged');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'is_default_sales', false, 'is_active', false));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'is_default_sales', 'un-ticking and stopping together: refused on is_default_sales');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'is_active', false));
  return next is(e -> 'detail' -> 'errors', '[{"field":"is_default_sales","code":"inactive"}]'::jsonb, 'stopping the default is still refused: is_default_sales/inactive (existing rule kept)');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'name_ar', 'الرئيسي', 'is_default_sales', true));
  return next is(e, null::jsonb, 'editing the default and keeping the tick is fine');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'name_ar', 'الرئيسي 2'));
  return next is(e, null::jsonb, 'editing the default without the key is fine');
  -- a non-default may carry is_default_sales false
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w2, 'is_default_sales', false));
  return next is(e, null::jsonb, 'a non-default with is_default_sales false is fine');
  -- the default moves by ticking another one
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w2, 'is_default_sales', true));
  return next is(e, null::jsonb, 'ticking another warehouse of the branch moves the default');
  perform tests.as_postgres();
  return next is((select string_agg(code || ':' || is_default_sales::text, ',' order by code collate "C") from public.warehouses where company_id = c and branch_id = main and kind = 'normal'),
                 'MAIN:false,W2:true', '... the old default is cleared, the new one set');
  return next is((select count(*)::int from public.warehouses where company_id = c and branch_id = main and is_default_sales), 1, 'exactly one default');
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w2, 'is_default_sales', false));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'required', 'the new default cannot be un-ticked either');
  -- a stopped warehouse cannot become the default
  perform tests.wh_up(r, 'user', jsonb_build_object('id', w, 'is_active', false));
  e := tests.wh_err(r, 'user', jsonb_build_object('id', w, 'is_default_sales', true));
  return next is(e -> 'detail' -> 'errors', '[{"field":"is_default_sales","code":"inactive"}]'::jsonb, 'a stopped warehouse cannot be ticked as the default (existing rule)');
  -- the transit warehouse is untouched
  perform tests.as_postgres();
  e := tests.wh_err(r, 'user', jsonb_build_object('id', (select id from public.warehouses where company_id = c and kind = 'transit'), 'is_default_sales', false));
  return next is(e -> 'detail' -> 'errors', '[{"field":"kind","code":"transit"}]'::jsonb, 'the transit warehouse is still refused (kind/transit)');
  -- every branch with an active normal warehouse has exactly one default (the db-upgrade assertion, here on the fixture)
  perform tests.as_postgres();
  return next is((select count(*)::int from (select b.id from public.branches b
                    where b.company_id = c and exists (select 1 from public.warehouses x where x.branch_id = b.id and x.kind = 'normal' and x.is_active)
                      and (select count(*) from public.warehouses d where d.branch_id = b.id and d.is_default_sales) <> 1) q), 0,
                 'every branch with an active normal warehouse has exactly one default');
  -- branch B's own default (made with the branch) cannot be un-ticked either, and its second warehouse moves it
  e := tests.wh_err(r, 'user', jsonb_build_object('id', (select id from public.warehouses where company_id = c and branch_id = tests.tr_k(r, 'b') and is_default_sales), 'is_default_sales', false));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'required', 'branch B: the same');
end $$;

-- ------------------------------------------------------------------ 04 the engine and a stopped warehouse
create or replace function tests.test_wh_04_engine_inactive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('wh04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); main uuid := tests.tr_k(r, 'main'); w2 uuid := tests.tr_k(r, 'w2');
  v_t text; e jsonb; v_type text;
begin
  perform tests.wh_up(r, 'user', jsonb_build_object('id', w2, 'is_active', false));
  perform tests.as_postgres();
  foreach v_type in array array['purchase_receipt', 'opening', 'count_adjust', 'manual_receipt', 'write_off_reversal', 'sale_return'] loop
    e := tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, 1, %s, %L, 'x', gen_random_uuid(), null, now(), %s)$q$, c, main, w2, a,
           case when v_type = 'write_off_reversal' then 'null' else '5' end, v_type, case when v_type = 'write_off_reversal' then '5' else 'null' end));
    return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w2)),
                   'S13: the engine refuses ' || v_type || ' into a stopped warehouse: warehouse_id/inactive naming the warehouse');
  end loop;
  -- the one exception: transfer_in completes a transfer that was already sent
  foreach v_type in array array['transfer_in'] loop
    e := tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, 1, 5, %L, 'x', gen_random_uuid(), null, now())$q$, c, main, w2, a, v_type));
    return next ok(coalesce(e -> 'detail' -> 'errors', '[]'::jsonb) <> jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w2)), v_type || ' into a stopped warehouse is not refused for being stopped (completes a sent transfer)');
  end loop;
  -- an outbound move out of a stopped warehouse with legacy stock is not refused (nothing new comes in)
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = w2;
  perform tests.tr_stock(r, 'w2', 'a', 4, 10);
  update public.warehouses set is_active = false where id = w2;     -- the legacy state: stopped with stock (the RPC would refuse it now)
  e := tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'sale', 'x', gen_random_uuid(), null, now())$q$, c, main, w2, a));
  return next is(e is null, true, 'a sale out of a stopped warehouse that still holds stock goes through (legacy data keeps working)');
  -- a voucher post into a warehouse stopped after the draft: the voucher's own check refuses (as before)
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = w2;
  v_t := (tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w2', 'rr_adj', jsonb_build_array(tests.sv_l(a, tests.tr_k(r, 'piece'), 1)))))::text;
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = w2;
  e := tests.sv_perr(r, 'km_u', v_t::uuid);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w2)), 'a voucher into a warehouse stopped after the draft: warehouse_id/inactive');
end $$;

-- ------------------------------------------------------------------ 05 S13: a write-off reversal never puts stock into a stopped warehouse
create or replace function tests.test_wh_05_reverse_into_stopped()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('wh05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece'); w2 uuid := tests.tr_k(r, 'w2');
  x uuid; e jsonb; res jsonb; v_w text;
begin
  perform tests.tr_stock(r, 'w2', 'a', 5, 10);
  x := (tests.ad_do(r, tests.ad_pl(r, 'w2', 'lost', jsonb_build_array(tests.ad_l(a, p, 5)))) ->> 'id')::uuid;
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e, null::jsonb, 'the written-off warehouse holds nothing: it stops');
  v_w := tests.tr_written(c);
  e := tests.ad_rerr(r, 'user', x, 'تراجع');
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(
                   jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w2)))),
                 'S13: the reversal into the stopped warehouse is refused early: warehouse_id/inactive naming it');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.ad_status(x), 'posted', '... the write-off is still posted');
  perform tests.wh_up(r, 'user', jsonb_build_object('id', w2, 'is_active', true));
  res := tests.ad_rev(r, 'user', x, 'تراجع');
  return next is(res ->> 'status', 'posted', 'reactivated: the reversal succeeds');
  return next is(tests.tr_bal(c, w2, a), 5::numeric, '... and the stock is back');
  return query select * from tests.stk_ties(c, 'reversal: ');
  e := tests.wh_err(r, 'user', tests.wh_stop(w2));
  return next is(e -> 'detail' ->> 'reason', 'has_stock', '... and the warehouse is held again');
end $$;
