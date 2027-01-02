-- T013 PR 5b: the report of import expenses, and who reads it and the cost sheet.
--   ixx_01 its groupings, its rows, its proof      ixx_02 branch_ids is the expense's      ixx_03 as of a day      ixx_04 filters, pages, refusals      ixx_05 who reads it and the sheet
-- a grouping as text: name count amount distributed remaining
create or replace function tests.ixx_g(v jsonb) returns text language sql immutable as $$
  select string_agg(concat_ws(' ', coalesce(g ->> 'code', g ->> 'name', g ->> 'number', g ->> 'key'), g ->> 'count', g ->> 'amount', g ->> 'distributed', g ->> 'remaining'), ' | ' order by o) from jsonb_array_elements(v -> 'groups') with ordinality u(g, o) $$;
create or replace function tests.ixx_t(v jsonb) returns text language sql immutable as $$ select concat_ws(' ', v #>> '{totals,count}', v #>> '{totals,amount}', v #>> '{totals,distributed}', v #>> '{totals,remaining}') $$;
create or replace function tests.test_ixx_01_the_report()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ixx01@x.test'); t date := tests.dd_today(); x uuid := tests.tr_k(r, 'x'); v uuid; u uuid; s uuid; f jsonb; b jsonb; e uuid; n text; m text; z jsonb; vn text;
begin
  perform tests.exp_rate(r, 2550); perform tests.dst_jv(r, '[["1111", 5000000]]'); s := tests.exp_sup(r, 'شركة الشحن', 'USD');
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)), 2500, jsonb_build_object('invoice_date', t - 1)); u := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 5, 100)));
  select number into n from public.purchase_invoices where id = v; select number into m from public.purchase_invoices where id = u;
  f := tests.exp_new(r, '5122', 600, tests.exp_to(r, s)); b := tests.exp_new(r, '5125', 250000, tests.exp_box(r, 'box')); e := tests.dst_exp(r, '5121', 900);
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_lid((f ->> 'entry_id')::uuid, '5122'), 1000000, 'value'), jsonb_build_array(e, null, 'value')));
  perform tests.dst_new(r, u, jsonb_build_array(jsonb_build_array(tests.dst_lid((f ->> 'entry_id')::uuid, '5122'), 300000, 'value')));
  return next is(tests.ixx_g(tests.ixe(r)), '5121 1 900 900 0 | 5122 1 1530000 1300000 230000 | 5125 1 250000 0 250000', 'by kind, by itself');
  return next is(tests.ixx_t(tests.ixe(r)), '3 1780900 1300900 480000', '... the totals');
  return next is(tests.ixx_g(tests.ixe(r, '{"group_by": "supplier"}')), 'شركة الشحن 1 1530000 1300000 230000 | none 2 250900 900 250000', 'by supplier: what was paid in cash or by a journal has none');
  return next is(tests.ixx_g(tests.ixe(r, '{"group_by": "invoice"}')), format('%s 1 300000 300000 0 | %s 2 1000900 1000900 0 | none 2 480000 0 480000', m, n), 'by shipment: its part on each, and what is not distributed last');
  return next is(tests.ixx_g(tests.ixe(r, '{"group_by": "month"}')), to_char(t, 'YYYY-MM') || ' 3 1780900 1300900 480000', 'by month');
  select q.number into vn from public.vouchers q where q.journal_entry_id = (b ->> 'entry_id')::uuid;
  z := (select x2 from jsonb_array_elements(tests.ixe(r) -> 'rows') x2 where x2 ->> 'code' = '5122');
  return next is(z - array['journal_line_id', 'entry_id', 'source_id', 'account_id'], jsonb_build_object('number', (select number from public.journal_entries where id = (f ->> 'entry_id')::uuid), 'document_number', (select number from public.purchase_expenses where journal_entry_id = (f ->> 'entry_id')::uuid),
    'source_type', 'purchase_expense', 'date', t, 'code', '5122', 'name_ar', (select name_ar from public.accounts where id = tests.dst_acc(r, '5122')), 'name_en', (select name_en from public.accounts where id = tests.dst_acc(r, '5122')), 'supplier', jsonb_build_object('id', s, 'name', 'شركة الشحن'),
    'currency', 'USD', 'amount_currency', 600, 'amount', 1530000, 'distributed', 1300000, 'remaining', 230000, 'invoices', jsonb_build_array(jsonb_build_object('id', v, 'number', n, 'amount', 1000000), jsonb_build_object('id', u, 'number', m, 'amount', 300000))), 'the row of a bill: his number, his dollars, its shipments');
  return next ok(vn like 'EXP-%' and (select number like 'IEX-%' from public.purchase_expenses where journal_entry_id = (f ->> 'entry_id')::uuid), 'a voucher is EXP-, a bill IEX-');
  return next is((select string_agg(concat_ws(' ', x2 ->> 'code', coalesce(x2 ->> 'document_number' = vn, false), x2 -> 'supplier', x2 ->> 'currency'), ', ' order by x2 ->> 'code') from jsonb_array_elements(tests.ixe(r) -> 'rows') x2 where x2 ->> 'code' <> '5122'), '5121 f null SDG, 5125 t null SDG', 'a journal has the number of its entry alone; a voucher its own');
  return next is(tests.ixe_broken(r), null, 'the proof');
  return next is((tests.ixx_t(tests.ixe(r, '{"state": "open"}')), tests.ixx_t(tests.ixe(r, '{"state": "distributed"}')), tests.ixx_t(tests.ixe(r, jsonb_build_object('supplier_id', s))), tests.ixx_t(tests.ixe(r, jsonb_build_object('account_id', tests.dst_acc(r, '5125')))), tests.ixx_t(tests.ixe(r, jsonb_build_object('invoice_id', u)))),
    ('2 1780000 1300000 480000'::text, '1 900 900 0'::text, '1 1530000 1300000 230000'::text, '1 250000 0 250000'::text, '1 1530000 1300000 230000'::text), 'open, distributed, a supplier, a kind, a shipment: whole expenses');
end $$;

create or replace function tests.test_ixx_02_branches()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.dst_co('ixx02@x.test'), 'accb', 'accountant', 'b'), 'accm', 'accountant', 'main'); v uuid := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100))); n text; a uuid := tests.tr_k(r, 'main'); b uuid := tests.tr_k(r, 'b'); z jsonb;
begin
  select number into n from public.purchase_invoices where id = v;
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 500), null, 'value'), jsonb_build_array(tests.dst_exp(r, '5122', 70, null, 'b'), null, 'value'))); perform tests.dst_exp(r, '5123', 9, null, 'b');
  return next is(tests.ixx_t(tests.ixe(r, jsonb_build_object('branch_ids', jsonb_build_array(a)))), '1 500 500 0', 'MAIN: 500, the expense of MAIN');
  return next is(tests.ixx_t(tests.ixe(r, jsonb_build_object('branch_ids', jsonb_build_array(b)))), '2 79 70 9', 'B: 79, though the shipment is of MAIN; 9 remaining');
  return next is(tests.ixx_t(tests.ixe(r, jsonb_build_object('invoice_id', v))), '2 570 570 0', 'the shipment, no branch chosen: 570');
  return next is((tests.ixx_t(tests.ixe(r)), tests.ixx_t(tests.ixe(r, '{"branch_ids": []}')), tests.ixx_g(tests.ixe(r, '{"group_by": "invoice"}'))), ('3 579 570 9'::text, '3 579 570 9'::text, n || ' 2 570 570 0 | none 1 9 0 9'), 'all of it; an empty list is every branch');
  -- an accountant of B: his own expenses, the shipment without a name
  z := tests.ixe(r, '{"group_by": "invoice"}', 'accb');
  return next is((tests.ixx_t(z), z -> 'groups', z #> '{rows}' @> '[{"invoices": [{"hidden": true, "amount": 70}]}]'), ('2 79 70 9'::text, '[{"key": "hidden", "count": 1, "amount": 70, "hidden": true, "remaining": 0, "distributed": 70}, {"key": "none", "count": 1, "amount": 9, "remaining": 9, "distributed": 0}]'::jsonb, true), 'the accountant of B: 79, a shipment he cannot reach is an amount');
  return next ok(strpos(z::text, n) = 0 and strpos(z::text, v::text) = 0, '... its number and its id are nowhere');
  return next is((tests.ixx_t(tests.ixe(r, jsonb_build_object('branch_ids', jsonb_build_array(a)), 'accb')), tests.ixx_t(tests.ixe(r, jsonb_build_object('invoice_id', v), 'accb')), tests.ixx_t(tests.ixe(r, jsonb_build_object('invoice_id', gen_random_uuid()), 'accb'))), ('0 0 0 0'::text, '0 0 0 0'::text, '0 0 0 0'::text), '... he asks for MAIN, or for that shipment: nothing, as for one that is not there');
  return next is((tests.ixx_t(tests.ixe(r, '{}', 'accm')), tests.ixe_broken(r)), ('1 500 500 0'::text, null::text), 'the accountant of MAIN; the proof');
end $$;

create or replace function tests.test_ixx_03_as_of_a_day()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ixx03@x.test'); c uuid := tests.tr_k(r, 'company'); t date := tests.dd_today(); v uuid := tests.dsr_ship(r, 12); a uuid := tests.dst_exp(r, '5121', 100, t - 10); b uuid := tests.dst_exp(r, '5122', 50, t - 8); d uuid;
begin
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(a, 60, 'value')), jsonb_build_object('distribution_date', t - 5));
  return next is((select string_agg(tests.ixx_t(tests.ixe(r, jsonb_build_object('date_to', t - q.n))), ' | ' order by q.n desc) from unnest(array[11, 10, 8, 6, 5, 0]) q(n)), '0 0 0 0 | 1 100 0 100 | 2 150 0 150 | 2 150 0 150 | 2 150 60 90 | 2 150 60 90', 'a distribution counts from its day');
  perform tests.dst_cancel(r, d); perform tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', c, (select entry_id from public.journal_lines where id = b)));
  return next is((tests.ixx_t(tests.ixe(r, jsonb_build_object('date_to', t - 1))), tests.ixx_t(tests.ixe(r))), ('2 150 60 90'::text, '1 100 0 100'::text), 'cancelled and reversed today: yesterday they stood');
  return next is((tests.ixx_t(tests.ixe(r, jsonb_build_object('date_from', t - 9, 'date_to', t - 1))), tests.ixe_broken(r)), ('1 50 0 50'::text, null::text), 'the span is of the expenses'' days; the proof');
  return next is((select string_agg(g ->> 'key', ',' order by o) from jsonb_array_elements(tests.ixe(r, jsonb_build_object('group_by', 'month', 'date_to', t - 1)) -> 'groups') with ordinality u(g, o)), (select string_agg(m, ',' order by m desc) from (select distinct to_char(x, 'YYYY-MM') as m from unnest(array[t - 10, t - 8]) x) q), 'the months, the last first');
end $$;

create or replace function tests.test_ixx_04_filters()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ixx04@x.test'); t date := tests.dd_today(); i int; q record; z jsonb;
begin
  for i in 1 .. 7 loop perform tests.dst_exp(r, case when i % 2 = 0 then '5122' else '5121' end, i * 10, t - i); end loop;
  z := tests.ixe(r, '{"limit": 3}');
  return next is(((select jsonb_agg(x -> 'amount') from jsonb_array_elements(z -> 'rows') x), tests.ixx_t(z)), ('[10, 20, 30]'::jsonb, '7 280 0 280'::text), 'a page, the newest first; the totals of all');
  return next is((select jsonb_agg(x -> 'amount') from jsonb_array_elements(tests.ixe(r, '{"limit": 3, "offset": 6}') -> 'rows') x), '[70]'::jsonb, 'the last page');
  for q in select * from (values ('{"date_from": "x"}', 'date_from/invalid'), ('{"date_to": "2027-02-31"}', 'date_to/invalid'), ('{"account_id": "x"}', 'account_id/invalid'), ('{"supplier_id": 5}', 'supplier_id/invalid'), ('{"invoice_id": "x"}', 'invoice_id/invalid'), ('{"branch_ids": "x"}', 'branch_ids/invalid'),
      ('{"branch_ids": ["x"]}', 'branch_ids/invalid'), ('{"state": "half"}', 'state/invalid'), ('{"group_by": "day"}', 'group_by/invalid'), ('{"limit": 0}', 'limit/invalid'), ('{"limit": 201}', 'limit/invalid'), ('{"offset": -1}', 'offset/invalid'), ('{"search": "x"}', 'search/unknown'), ('[]', 'filters/invalid'),
      (jsonb_build_object('date_from', t, 'date_to', t - 1)::text, 'from/after_to')) w(f, want) loop
    return next is(tests.lat_errs(tests.ixe_err(r, q.f::jsonb)), 'VALIDATION_FAILED ' || q.want, q.want);
  end loop;
end $$;

create or replace function tests.test_ixx_05_who()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.dst_co('ixx05@x.test'), 'acc', 'accountant'), 'accb', 'accountant', 'b'); o jsonb := tests.dst_co('ixx05o@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100))); d uuid; u text; i uuid; no uuid := gen_random_uuid();
begin
  d := tests.frt_exp(r, v, 500); insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 3, 10)))) ->> 'id')::uuid; perform tests.as_postgres();
  foreach u in array array['km_u', 'cash_u', 'mgr_u'] loop
    return next is((tests.ico_err(r, v, u) ->> 'code', tests.ixe_err(r, '{}', u) ->> 'code', tests.ico_err(r, v, u) = tests.ico_err(r, no, u)), ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text, true), u || ': refused both, and learns nothing of what exists');
  end loop;
  r := r || jsonb_build_object('z', o -> 'user');
  return next is((tests.ico_err(r, v, 'z') ->> 'code', tests.ixe_err(r, '{}', 'z') ->> 'code'), ('NOT_A_MEMBER'::text, 'NOT_A_MEMBER'::text), 'a stranger');
  return next is(tests.ico_err(o, v) ->> 'code', 'NOT_FOUND', 'another company''s owner, in his own');
  return next is((tests.ico_err(r, v, 'acc'), tests.ixe_err(r, '{}', 'acc')), (null::jsonb, null::jsonb), 'the accountant reads both');
  return next is((tests.ico_err(r, v, 'accb'), tests.ico_err(r, i, 'accb'), tests.ixe_err(r, '{}', 'accb')), (tests.ico_err(r, no, 'accb'), tests.ico_err(r, no, 'accb'), null::jsonb), 'the accountant of B: a sheet of MAIN, or goods received at once there, is as one that is not there; the report is his');
  return next is(tests.ico_err(r, no, 'accb') ->> 'code', 'NOT_FOUND', '... not found');
  return next is((select string_agg(p.proname, ',') from pg_proc p where p.proname in ('report_import_costs', 'report_import_expenses') and (has_function_privilege('anon', p.oid, 'execute') or not has_function_privilege('authenticated', p.oid, 'execute') or not p.prosecdef or p.provolatile <> 'v'
    or p.proacl::text ~ '(^|[{,])=X' or not p.proconfig @> array['search_path=""', 'statement_timeout=15s'])), null, 'for who signed in, never anon or public; definer, an empty path, counted by the rate limit');
  -- who closes periods and sees costs, without a right of purchases: no role is so today
  delete from public.role_permissions where role_code = 'accountant' and permission like 'purchases.%';
  return next is((tests.ixe_err(r, '{}', 'acc'), tests.dst_call(r, 'acc', format('select public.report_unallocated_import_expenses(%L)', c)), tests.ico_err(r, v, 'acc') ->> 'code'), (null::jsonb, null::jsonb, 'INSUFFICIENT_PERMISSION'::text), 'who closes periods: the report, as that of what is not distributed, and not the sheet');
  delete from public.role_permissions where role_code = 'accountant' and permission = 'inventory.cost.view';
  return next is((tests.ixe_err(r, '{}', 'acc') ->> 'code', tests.ico_err(r, v, 'acc') ->> 'code'), ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text), '... without the cost view: neither');
end $$;
