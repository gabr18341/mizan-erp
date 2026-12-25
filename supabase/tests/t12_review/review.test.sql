-- T012, what the two reviews of the first build found; every number is the reviewers' own.
--   dlx_01 nothing reserved: a warehouse with a batch below zero sells and transfers what its other batch holds, as before T012 (M1); something reserved: it does not
-- Helpers: deliveries.test.sql.

create or replace function tests.test_dlx_01_nothing_reserved()
returns setof text language plpgsql as $t$
declare r jsonb; c uuid; y uuid; b1 uuid; b2 uuid; how text; e jsonb; t uuid;
begin
  foreach how in array array['no batch named', 'the batch named', 'a transfer', 'something reserved'] loop
    r := tests.dld_new('dlx1' || md5(how) || '@x.test'); c := tests.tr_k(r, 'company'); y := tests.tr_k(r, 'y');
    b1 := tests.stk_batch(c, y, 'NEG', '2031-01-01'); b2 := tests.stk_batch(c, y, 'POS', '2031-02-01');
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), y, -5, null, b1, 'write_off');
    perform tests.tr_stock(r, 'w', 'y', 10, 20, b2);
    if how = 'something reserved' then perform tests.dld_sell(r, '[["y",1,30]]'); end if;
    perform tests.as_user(tests.tr_k(r, 'user'));
    perform public.company_update_settings(c, '{"allow_negative_stock":false}');
    perform tests.as_postgres();
    if how = 'a transfer' then
      t := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(y, tests.tr_k(r, 'piece'), 8, jsonb_build_object('batch_id', b2))));
      e := tests.dd_serr2(r, 'user', t);
    else
      e := tests.inv_err(format('select tests.dld_sell(%L::jsonb, %L::jsonb, ''{"delivery_mode":"immediate"}'')', r,
             jsonb_build_array(jsonb_build_array('y', 8, 30, case when how = 'the batch named' then jsonb_build_object('batch_id', b2) else '{}'::jsonb end))));
    end if;
    perform tests.as_postgres();
    if how = 'something reserved' then
      return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', y, 'warehouse_id', r -> 'w', 'available', 4, 'requested', 8)), how || ': batches of -5 and 10, one sold and not delivered: four are for sale');
    else
      return next is(coalesce(e ->> 'code', 'accepted'), 'accepted', how || ': eight of the ten leave, the other batch being five below zero');
      return next is((select trim_scale(qty) from public.stock_balances where warehouse_id = tests.tr_k(r, 'w') and batch_id = b2), 2::numeric, how || ': two are left');
    end if;
  end loop;
end $t$;
