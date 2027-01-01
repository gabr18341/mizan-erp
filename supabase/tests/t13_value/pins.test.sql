-- T013 PR 3: the undo of what a claim shared (private.purchase_value_unspread), by pinned histories: each catches one planted fault that random histories miss (pr3-brief 11).
-- One line 12 x 100, carriage 120 (110 a unit) unless it says otherwise; every claim is of 2 units, goods only. The figures were worked by two models before this function was
-- written. `never` = the same history without the claim: equal in all but 16, 27, 28 and 29, the accepted differences a, e, f and g of the design (§4.4-F).
--   clv_01 pins 1-15   clv_02 pins 16-29   clv_03 the rows of the design's 6k, and examples 6d, E and F
create or replace function tests.clv_pins()
returns table (n int, two boolean, stock jsonb, ops jsonb, fig text, never text, t numeric) language sql immutable as $$ values
  (1, true, null::jsonb, '[["C",1,2],["R",1,10],["U",0,10],["R",2,10],["X",0]]'::jsonb, '1100 / 1100', '1100 / 1100', 220),
  (2, false, null, '[["R",1,10],["U",0,2],["C",1,2],["S",0,8],["G",1,2],["X",2]]', '220 / 880', '220 / 880', 220),
  (3, false, null, '[["R",1,10],["S",0,5],["C",1,2],["U",0,2],["G",1,2],["X",2]]', '550 / 550', '550 / 550', 220),
  (4, false, null, '[["R",1,10],["W",0,2],["C",1,2],["S",0,2],["G",1,2],["X",2]]', '880 / 220', '880 / 220', 220),
  (5, false, null, '[["C",1,2],["R",1,10],["S",0,10],["G",2,10],["X",0]]', '1100 / 0', '1100 / 0', 220),
  (6, false, null, '[["R",1,5],["R",1,5],["C",1,2],["V",1],["U",0,5],["G",4,2],["X",2]]', '220 / 330', '220 / 330', 770),
  (7, false, null, '[["B",0,10,100],["S",0,8],["C",1,2],["R",1,10],["K",0],["X",2]]', '300 / 800', '300 / 800', 220),
  (8, false, null, '[["R",1,5],["R",1,5],["C",1,2],["V",1],["X",2]]', '550 / 0', '550 / 0', 770),
  (9, false, null, '[["C",1,2],["R",1,10],["U",0,2],["X",0]]', '880 / 220', '880 / 220', 220),
  (10, false, null, '[["C",1,2],["R",1,10],["U",0,5],["B",0,10,100],["X",0]]', '1550 / 550', '1550 / 550', 220),
  (11, false, null, '[["R",1,10],["C",1,2],["S",0,5],["X",1]]', '550 / 550', '550 / 550', 220),
  (12, false, null, '[["R",1,10],["W",0,2],["C",1,2],["X",2]]', '880 / 0', '880 / 0', 220),
  (13, false, null, '[["C",1,2],["R",1,5],["X",0]]', '550 / 0', '550 / 0', 770),
  (14, false, null, '[["R",1,10],["S",0,8],["C",1,2],["B",0,10,100],["V",0],["X",2]]', '120 / 880', '120 / 880', 1320),
  (15, false, null, '[["C",1,2],["B",0,10,100],["S",0,5],["R",1,5],["X",0]]', '1050 / 500', '1050 / 500', 770),
  (16, false, '[5,110]', '[["R",1,10],["C",1,2],["S",0,5],["X",1]]', '1093.33 / 556.67', '1100 / 550', 220),
  (17, false, null, '[["R",1,5],["R",1,5],["U",0,2],["C",1,2],["V",1],["X",3]]', '330 / 220', '330 / 220', 770),
  (18, false, null, '[["R",1,5],["C",1,2],["V",0],["R",1,10],["U",0,2],["X",1]]', '880 / 220', '880 / 220', 220),
  (19, false, null, '[["B",0,5,110],["R",1,10],["S",0,5],["C",1,2],["K",0],["S",0,2],["X",3]]', '330 / 770', '330 / 770', 220),
  (20, false, null, '[["C",1,2],["R",1,5],["R",1,5],["S",0,5],["X",0]]', '550 / 550', '550 / 550', 220),
  (21, false, null, '[["R",1,5],["S",0,2],["C",1,2],["R",1,5],["S",0,5],["X",2]]', '330 / 770', '330 / 770', 220),
  (22, true, null, '[["R",1,10],["R",2,10],["C",1,2],["U",0,5],["X",2]]', '1650 / 550', '1650 / 550', 220),
  (23, false, null, '[["R",1,5],["P",1,2],["C",1,2],["U",0,2],["X",2]]', '110 / 240', '110 / 240', 770),
  (24, false, null, '[["R",1,10],["S",0,5],["C",1,2],["X",2],["B",0,10,100],["V",0]]', '450 / 550', '450 / 550', 1320),
  (25, false, null, '[["C",1,2],["R",1,10],["X",0],["S",0,5]]', '550 / 550', '550 / 550', 220),
  (26, false, null, '[["C",1,2],["R",1,5],["X",0],["R",1,7],["V",1]]', '770 / 0', '770 / 0', 550),
  (27, false, null, '[["B",0,5,110],["R",1,10],["S",0,5],["C",1,2],["S",0,2],["K",0],["X",3]]', '334 / 766', '330 / 770', 220),
  (28, false, null, '[["R",1,10],["T",0,4],["C",1,2],["S",0,3],["I",1],["X",2]]', '766 / 334', '770 / 330', 220),
  (29, false, null, '[["R",1,5],["R",1,5],["S",0,2],["C",1,2],["V",0],["S",0,1],["X",3]]', '219.33 / 330.67', '220 / 330', 770) $$;
create or replace function tests.clv_pin(r jsonb, p_from int, p_to int)
returns setof text language plpgsql as $$
declare p record; h jsonb; v text; w numeric;
begin
  for p in select * from tests.clv_pins() q where q.n between p_from and p_to order by q.n loop
    h := tests.his_new(r, case when p.two then '[[0, 12, 100], [0, 10, 100]]'::jsonb else '[[0, 12, 100]]'::jsonb end, case when p.two then 220 else 120 end, p.stock);
    h := tests.his_run(h, p.ops);
    v := tests.his_fig(h);
    return next is((v, tests.his_1144(h)), (p.fig, p.t), format('pin %s: %s', p.n, p.ops));
    w := tests.clm_bal(r, 'supplier_claims');
    return next is((w, tests.clm_broken(r)), (0::numeric, null::text), format('pin %s: 1156 is empty again, the invariants', p.n));
    if p.n = 12 then return next is(tests.clm_bal(r, 'inventory_loss') - (h ->> 'l0')::numeric, 220::numeric, 'pin 12: the write-off that stands: 220 on 5113'); end if;
    if p.n = 26 then return next is((select (trim_scale(k.expense_total), trim_scale(k.goods_total))::text from public.purchase_line_costs k where k.line_id = tests.rcp_line((h ->> 'inv')::uuid, 1)), '(120,1200)', 'pin 26: the line carries its 120 again'); end if;
    h := tests.his_new(r, case when p.two then '[[0, 12, 100], [0, 10, 100]]'::jsonb else '[[0, 12, 100]]'::jsonb end, case when p.two then 220 else 120 end, p.stock);
    h := tests.his_run(h, p.ops, (select (n - 1)::int from jsonb_array_elements(p.ops) with ordinality q(e, n) where e ->> 0 = 'C'));
    v := tests.his_fig(h);
    return next is((v, tests.his_1144(h)), (p.never, p.t), format('pin %s without the claim', p.n));
  end loop;
end $$;
create or replace function tests.test_clv_01_pins() returns setof text language plpgsql as $$ begin return query select * from tests.clv_pin(tests.his_co('clv01@x.test'), 1, 15); end $$;
create or replace function tests.test_clv_02_pins() returns setof text language plpgsql as $$ begin return query select * from tests.clv_pin(tests.his_co('clv02@x.test'), 16, 29); end $$;
