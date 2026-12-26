-- T012, what the two reviews of the first build found; every number is the reviewers' own.
--   dlx_01 nothing reserved: a warehouse with a batch below zero sells and transfers what its other batch holds, as before T012 (M1); something reserved: it does not
--   dlx_02 an item with batches sold before it ever was in the warehouse is in the three reports, like any other item (M3)
--   dlx_03 no note, and no cancelled rest, is dated before the day a note of its lines was reversed (M2); a date out of any range is a coded error (S2)
--   dlx_04 a third of 100.00 delivered and the rest cancelled in two parts: no cent on 1141 (L1)
--   dlx_05 a later sale of goods that have all expired is posted and says so (owner's decision, S4)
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

create or replace function tests.test_dlx_02_batches_never_here()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dlx2@x.test'); c uuid := tests.tr_k(r, 'company'); f text; v text; b uuid; k uuid;
begin
  perform tests.dld_sell(r, '[["y",5,50],["x",5,50]]');
  foreach f in array array['report_stock_balances', 'report_negative_stock', 'report_stock_valuation'] loop
    perform tests.as_user(tests.tr_k(r, 'user'));
    execute format('select string_agg(concat_ws('' '', e ->> ''code'', trim_scale((e ->> ''qty'')::numeric), trim_scale((e ->> ''reserved'')::numeric), trim_scale((e ->> ''available'')::numeric)), '', '' order by e ->> ''code'') from jsonb_array_elements(public.%I(%L, ''{}'') -> ''rows'') e where e ->> ''code'' in (''X1'', ''Y1'')', f, c) into v;
    perform tests.as_postgres();
    return next is(v, 'X1 0 5 -5, Y1 0 5 -5', f || ': five reserved of each, five short');
  end loop;
  -- its goods come: the row without a batch is not shown beside them, and no count or sale meets it
  b := tests.stk_batch(c, tests.tr_k(r, 'y'), 'B1', '2031-01-01');
  perform tests.tr_stock(r, 'w', 'y', 3, 20, b);
  foreach f in array array['report_stock_balances', 'report_negative_stock'] loop
    perform tests.as_user(tests.tr_k(r, 'user'));
    execute format('select string_agg(concat_ws('' '', e ->> ''batch_no'', trim_scale((e ->> ''qty'')::numeric), trim_scale((e ->> ''reserved'')::numeric), trim_scale((e ->> ''available'')::numeric)), '', '') from jsonb_array_elements(public.%I(%L, ''{}'') -> ''rows'') e where e ->> ''code'' = ''Y1''', f, c) into v;
    perform tests.as_postgres();
    return next is(v, 'B1 3 5 -2', f || ': three came in a batch: one row, two short');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user'));
  k := (public.stock_count_start(c, tests.tr_k(r, 'w'), jsonb_build_object('item_ids', jsonb_build_array(r -> 'y'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select string_agg(coalesce(x.batch_no, 'none'), ',') from public.stock_count_lines l left join public.batches x on x.id = l.batch_id where l.count_id = k), 'B1', 'a count sheet has the batch alone');
end $t$;

create or replace function tests.test_dlx_03_dates()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dlx3@x.test'); c uuid := tests.tr_k(r, 'company'); d date := tests.dd_today(); inv uuid; n jsonb; e jsonb; x text;
begin
  perform tests.dd_cover(c, d - 4); perform tests.tr_stock(r, 'w', 'x', 50, 100);
  inv := (tests.dld_sell(r, '[["x",20,150]]', jsonb_build_object('invoice_date', d - 1)) ->> 'id')::uuid;
  n := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,20]]', jsonb_build_object('note_date', d - 1)));
  perform tests.dld_rev(r, 'user', (n ->> 'id')::uuid);
  e := tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,20]]', jsonb_build_object('note_date', d - 1)));
  return next is(e #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'note_date', 'code', 'before_reversal', 'reverse_date', d)), 'delivered yesterday, reversed today: not delivered yesterday again');
  e := tests.inv_err(format('select tests.dld_ret(%L::jsonb, %L, ''[[1,20,150]]'', true, %L::jsonb)', r, inv, jsonb_build_object('return_date', d - 1)));
  perform tests.as_postgres();
  return next is(e #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'return_date', 'code', 'before_reversal', 'reverse_date', d)), 'nor is its rest cancelled yesterday');
  return next is((select sum(l.debit - l.credit) from public.journal_lines l join public.journal_entries j on j.id = l.entry_id join public.accounts a on a.id = l.account_id
                   where l.company_id = c and a.system_key = 'inventory_undelivered' and j.entry_date <= d - 1), 0::numeric, '1143 as of yesterday: 0, not a debit of 2,000');
  return next lives_ok(format('select tests.dld_note(%L::jsonb, ''user'', %L::jsonb)', r, tests.dld_pl(r, inv, '[[1,5]]')), 'today it is delivered');
  foreach x in array array['0001-01-01', '9999-12-31', '0000-01-01', '2026-02-30', '99999-01-01'] loop
    e := tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,1]]', jsonb_build_object('note_date', x)));
    return next is(e ->> 'code' || ' ' || (e #>> '{detail,errors,0,code}'), 'VALIDATION_FAILED ' || case x when '0001-01-01' then 'before_invoice' when '9999-12-31' then 'future' else 'invalid' end, x || ': a coded error');
  end loop;
  e := tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,99999999999999]]'));
  return next is(e #>> '{detail,errors,0,code}', 'exceeds_remaining', 'the largest quantity too');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dlx_04_thirds_of_a_rest()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_base(tests.dld_new('dlx4@x.test', false)); c uuid := tests.tr_k(r, 'company'); inv uuid; v jsonb;
begin
  perform tests.tr_stock(r, 'w', 'x', 3, 33.3333333333);
  inv := (tests.dld_sell(r, '[["x",3,50]]') ->> 'id')::uuid;
  v := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,1]]'));
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'delivery_note')), 'inventory:C:33.33 inventory_undelivered:D:33.33', 'one delivered: 33.33');
  v := tests.dld_ret(r, inv, '[[1,1,50]]', true);
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:33.34 inventory_undelivered:D:33.34', 'one cancelled: 33.34, and nothing on inventory');
  v := tests.dld_ret(r, inv, '[[1,1,50]]', true);
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:33.33 inventory_undelivered:D:33.33', 'the last: 33.33');
  return next is(tests.dld_st(r, 'x'), '2/0/2 A=33.335 1141=66.67 1143=0 V=66.67 5111=33.33', 'the end');
  v := tests.dld_ret(r, inv, '[[1,1,50]]');
  return next is(tests.dld_st(r, 'x'), '3/0/3 A=33.3333333333 1141=100 1143=0 V=100 5111=0', 'the delivered one comes back: nothing is left on the cost of sales');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dlx_05_all_expired()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dlx5@x.test', false); c uuid := tests.tr_k(r, 'company'); y uuid := tests.tr_k(r, 'y'); b1 uuid; b2 uuid; v jsonb; inv uuid;
begin
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'OLD', tests.dd_today() - 3) returning id into b1;
  perform tests.tr_stock(r, 'w', 'y', 10, 10, b1); perform tests.tr_stock(r, 'w', 'x', 10, 10);
  update public.companies set settings = settings || '{"expired_batch_policy":"warn"}' where id = c;
  v := tests.dld_sell(r, '[["y",1,30]]');
  return next is(v -> 'warnings', '[]'::jsonb, 'a company that lets expired goods go: nothing to say');
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}' where id = c;
  v := tests.dld_sell(r, '[["x",1,30],["y",4,30]]'); inv := (v ->> 'id')::uuid;
  return next is(v ->> 'status', 'posted', 'one that blocks them: the later invoice is posted');
  return next is(v -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'STOCK_EXPIRED', 'line', 2, 'detail', jsonb_build_object('item_id', y, 'warehouse_id', r -> 'w'))), 'and says that all of the item here has expired');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[2,4]]')) ->> 'code', 'EXPIRED_BATCH', 'its delivery is still refused');
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'NEW', tests.dd_today() + 30) returning id into b2;
  perform tests.tr_stock(r, 'w', 'y', 1, 10, b2);
  v := tests.dld_sell(r, '[["y",2,30]]');
  return next is(v -> 'warnings', '[]'::jsonb, 'some of it still good: nothing to say');
end $t$;
