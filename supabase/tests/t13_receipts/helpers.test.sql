-- T013 PR 1: helpers of the receipt tests (t13_receipts, t13_audit); no test here, so that a group that needs only these carries nothing else.
-- po_new with two empty items: `x` (plain) and `y` (batches)
create or replace function tests.rcp_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.po_new(p_email); c uuid := tests.tr_k(r, 'company');
begin
  r := r || jsonb_build_object('x', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'X1'), 'y', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Y1', true));
  perform tests.dd_cover(c, tests.dd_pd());   -- the year before too: the tests date documents some days back, in January as well
  return r;
end $$;
-- the purchase of the examples: x 10 at 100 (the invoice's warehouse), x 5 at 130 and y 3 at 50 (batch B1) into `w2`; carriage 180 on the supplier
create or replace function tests.rcp_two(r jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select tests.pin_pl(r, 's1', jsonb_build_array(
           tests.pin_l(tests.tr_k(r, 'x'), 10, 100, '{"warehouse_id": null}'),
           tests.pin_l(tests.tr_k(r, 'x'), 5, 130, jsonb_build_object('warehouse_id', r ->> 'w2')),
           tests.pin_l(tests.tr_k(r, 'y'), 3, 50, jsonb_build_object('warehouse_id', r ->> 'w2', 'batch_no', 'B1', 'expiry_date', '2031-01-31'))),
         '{"extra_costs": [{"amount": 180, "paid_by": "supplier"}]}'::jsonb || p_extra) $$;
-- what a warehouse holds: code:qty of the two items, in the order of their codes
create or replace function tests.rcp_stock(r jsonb, p_wh text)
returns text language sql stable as $$
  select coalesce(string_agg(i.code || ':' || trim_scale(sb.qty), ' ' order by i.code), '') from public.stock_balances sb join public.items i on i.id = sb.item_id
   where sb.warehouse_id = tests.tr_k(r, p_wh) and i.code in ('X1', 'Y1') and sb.qty <> 0 $$;
create or replace function tests.rcp_line(p_invoice uuid, p_no int)
returns uuid language sql stable as $$ select id from public.purchase_invoice_lines where invoice_id = p_invoice and line_no = p_no $$;
-- the message a statement is refused with (tests.inv_err reads its detail, which a table's own rule writes in words)
create or replace function tests.rcp_msg(p_sql text)
returns text language plpgsql as $$ begin execute p_sql; return null; exception when others then return sqlerrm; end $$;
