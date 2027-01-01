-- T013 PR 4b: what is refused, and the repeat of a request.
--   exr_01 shape      exr_02 what is refused, all together      exr_03 the repeat      exr_04 the cancel      exr_05 the turn of the year      exr_06 warnings
create or replace function tests.test_exr_01_shape()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exr01@x.test'); c text := r ->> 'company'; s uuid := tests.tr_k(r, 's1'); f text := tests.exp_print(r); x record; good jsonb := tests.exp_pl(r, '5123', 100, tests.exp_to(r, s)); paid jsonb := tests.exp_pl(r, '5123', 100, tests.exp_box(r, 'box')); k text;
begin
  for x in select * from (values
    ('not an object', '[]'::jsonb, 'expense/invalid'), ('empty', '{}', 'account_id/required amount/required currency/required payee/required request_id/required'),
    ('a key it does not know', good || '{"branch": 1}', 'branch/unknown'), ('a key of the other payee', jsonb_set(good, '{payee,cash_account_id}', r -> 'box'), 'cash_account_id/unknown'),
    ('a payee of no kind', good || '{"payee": {"type": "x"}}', 'payee/invalid'), ('a payee that is a word', good || '{"payee": "cash"}', 'payee/invalid'), ('a payee without who', good || '{"payee": {"type": "supplier"}}', 'branch_id/required supplier_id/required'),
    ('a box not named', paid || '{"payee": {"type": "cash"}}', 'cash_account_id/required'), ('ids that are none', good || '{"request_id": "x", "account_id": 7}', 'account_id/invalid request_id/invalid'),
    ('a currency', good || '{"currency": "EUR"}', 'currency/invalid'), ('nothing', good || '{"amount": 0}', 'amount/invalid'), ('below zero', good || '{"amount": -5}', 'amount/invalid'), ('three decimals', good || '{"amount": 1.005}', 'amount/invalid'),
    ('thirteen digits', good || '{"amount": 1000000000000}', 'amount/invalid'), ('a tax below zero', good || '{"tax_amount": -1}', 'tax_amount/invalid'), ('a tax of three decimals', good || '{"tax_amount": 1.001}', 'tax_amount/invalid'),
    ('a rate of nine decimals', good || '{"exchange_rate": 1.000000001}', 'exchange_rate/invalid'), ('a rate of nothing', good || '{"exchange_rate": 0}', 'exchange_rate/invalid'),
    ('days that are none', good || '{"expense_date": "2026-02-30", "document_date": "x", "due_date": 5}', 'document_date/invalid due_date/invalid expense_date/invalid'),
    ('texts', good || jsonb_build_object('reference', repeat('x', 61), 'description', repeat('x', 301)), 'description/too_long reference/too_long'), ('texts that are none', good || '{"reference": 5, "description": []}', 'description/invalid reference/invalid'),
    ('a picture elsewhere', good || '{"attachment_path": "other/x.jpg"}', 'attachment_path/invalid'), ('a picture above its folder', good || jsonb_build_object('attachment_path', c || '/../x.jpg'), 'attachment_path/invalid')) v(what, p, errs) loop
    return next is(tests.lat_errs(tests.exp_err(r, x.p)), 'VALIDATION_FAILED ' || x.errs, x.what);
  end loop;
  return next is(tests.exp_print(r), f, 'nothing written');
  foreach k in array array['tax_amount', 'exchange_rate', 'expense_date', 'document_date', 'due_date', 'reference', 'description', 'attachment_path'] loop good := good || jsonb_build_object(k, null); end loop;
  return next is(tests.exp_err(r, good), null, 'a key that is null is a key not sent');
end $$;

create or replace function tests.test_exr_02_refusals()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_boxb(tests.dst_co('exr02@x.test')); o jsonb := tests.dst_co('exr02o@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1'); u uuid := tests.tr_k(r, 's2'); off uuid := tests.exp_sup(r, 'موقوف'); f text; x record; t date := tests.dd_today(); a jsonb; b jsonb; d jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.supplier_upsert(c, jsonb_build_object('id', off, 'is_active', false)); perform tests.as_postgres();
  a := tests.exp_pl(r, '5123', 100, tests.exp_to(r, s)); d := tests.exp_pl(r, '5123', 100, tests.exp_to(r, u)); b := tests.exp_pl(r, '5123', 100, tests.exp_box(r, 'box')); f := tests.exp_print(r);
  for x in select * from (values
    ('another company''s box', b || jsonb_build_object('payee', jsonb_build_object('type', 'cash', 'cash_account_id', o -> 'box')), 'cash_account_id/not_found'),
    ('another company''s supplier and account', a || jsonb_build_object('payee', tests.exp_to(r, tests.tr_k(o, 's1')), 'account_id', tests.dst_acc(o, '5123')), 'supplier_id/not_found account_id/not_import_account'),
    ('a supplier who was stopped', a || jsonb_build_object('payee', tests.exp_to(r, off)), 'supplier_id/inactive'), ('an account of something else', a || jsonb_build_object('account_id', tests.dst_acc(r, '5211')), 'account_id/not_import_account'),
    ('dollars to a pound supplier', a || '{"currency": "USD"}', 'currency/mismatch'), ('pounds from the dollar box', b || jsonb_build_object('payee', tests.exp_box(r, 'usdbox')), 'currency/mismatch'),
    ('a cent of a dollar that is no piastre', d || '{"amount": 0.01, "exchange_rate": 0.3}', 'amount/invalid'), ('a million millions of pounds', d || '{"amount": 500000000000}', 'amount/invalid'),
    ('a tax that is no piastre', d || '{"amount": 1, "tax_amount": 0.01, "exchange_rate": 0.3}', 'tax_amount/invalid'), ('a tax as large as the amount', a || '{"tax_amount": 100}', 'tax_amount/exceeds_amount'),
    ('a tax from a box', b || '{"tax_amount": 17}', 'tax_amount/supplier_only'), ('his paper''s days, from a box', b || jsonb_build_object('document_date', t, 'due_date', t), 'document_date/supplier_only due_date/supplier_only'),
    ('a rate for pounds', a || '{"exchange_rate": 2}', 'exchange_rate/not_allowed'), ('tomorrow', a || jsonb_build_object('expense_date', t + 1), 'expense_date/future'), ('his paper of tomorrow', a || jsonb_build_object('document_date', t + 1), 'document_date/future'),
    ('his paper of ten years ago', a || jsonb_build_object('document_date', t - 3651), 'document_date/too_old'), ('due before his paper', a || jsonb_build_object('document_date', t - 2, 'due_date', t - 3), 'due_date/before_bill_date'),
    ('due in ten years', a || jsonb_build_object('due_date', t + 3651), 'due_date/too_far'),
    ('all together', a || jsonb_build_object('currency', 'USD', 'tax_amount', 200, 'due_date', t - 1, 'expense_date', t), 'currency/mismatch tax_amount/exceeds_amount due_date/before_bill_date')) v(what, p, errs) loop
    return next is(tests.lat_errs(tests.exp_err(r, x.p)), 'VALIDATION_FAILED ' || x.errs, x.what);
  end loop;
  return next is((tests.exp_err(r, a || jsonb_build_object('document_date', t - 2, 'due_date', t - 3)) #>> '{detail,errors,0,bill_date}', tests.exp_err(r, a || jsonb_build_object('due_date', t + 3651)) #>> '{detail,errors,0,max}', tests.exp_err(r, a || jsonb_build_object('document_date', t - 3651)) #>> '{detail,errors,0,max}'), ((t - 2)::text, '3650'::text, '3650'::text), 'with what each sentence needs');
  return next is(tests.exp_print(r), f, 'nothing written');
  update public.cash_accounts set is_active = false where id = tests.tr_k(r, 'box');
  return next is(tests.lat_errs(tests.exp_err(r, b)), 'VALIDATION_FAILED cash_account_id/inactive', 'a box that was stopped');
  update public.branches set is_active = false where id = tests.tr_k(r, 'b');
  return next is((tests.lat_errs(tests.exp_err(r, a || jsonb_build_object('payee', tests.exp_to(r, s, 'b')))), tests.lat_errs(tests.exp_err(r, b || jsonb_build_object('payee', tests.exp_box(r, 'boxb'))))), ('VALIDATION_FAILED branch_id/inactive'::text, 'VALIDATION_FAILED branch_id/inactive'::text), 'a branch that was stopped');
  delete from public.exchange_rates where company_id = c;
  return next is((tests.lat_errs(tests.exp_err(r, d)), tests.lat_errs(tests.exp_err(r, b || jsonb_build_object('payee', tests.exp_box(r, 'usdbox'), 'currency', 'USD', 'exchange_rate', 2600))), tests.exp_err(r, d || '{"exchange_rate": 2600}')), ('VALIDATION_FAILED exchange_rate/missing'::text, 'VALIDATION_FAILED exchange_rate/missing'::text, null::jsonb), 'no rate at all: asked for; a bill takes the one typed');
end $$;

create or replace function tests.test_exr_03_the_repeat()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('exr03@x.test'), 'acc', 'accountant'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.exp_sup(r, 'مورد', 'SDG', 30); pb jsonb := tests.exp_pl(r, '5123', 100, tests.exp_to(r, s), '{"tax_amount": 17, "reference": "R-1"}'); pv jsonb := tests.exp_pl(r, '5123', 50, tests.exp_box(r, 'box')); b jsonb; v jsonb; f text; w jsonb; k uuid := gen_random_uuid(); n text; p jsonb;
begin
  b := tests.exp_post(r, pb); v := tests.exp_post(r, pv); f := tests.exp_print(r);
  return next is((tests.exp_post(r, pb), tests.exp_post(r, pv)), (b || '{"replayed": true}', v || '{"replayed": true}'), 'the same request: the same answer, said to be one');
  foreach p in array array[pb, pv] loop n := p #>> '{payee,type}';
    return next is((tests.exp_err(r, p, 'acc') ->> 'code', tests.exp_err(r, p, 'acc') #>> '{detail,field}', tests.lat_errs(tests.exp_err(r, p || '{"amount": 101}'))), ('DUPLICATE'::text, 'request_id'::text, 'VALIDATION_FAILED request_id/conflict'::text), n || ': another person; another content');
  end loop;
  return next is(tests.lat_errs(tests.exp_err(r, pb || jsonb_build_object('request_id', pv -> 'request_id'))), 'VALIDATION_FAILED request_id/conflict', 'a bill under the id of a voucher');
  return next is(tests.exp_print(r), f, 'nothing written');
  perform tests.exp_vcancel(r, tests.exp_id(v)); perform tests.exp_cancel(r, tests.exp_id(b), 'user', 'خطأ', k);
  return next is((tests.exp_post(r, pv) #>> '{document,status}', tests.exp_post(r, pb) #>> '{document,status}', tests.exp_post(r, pb) ->> 'replayed'), ('cancelled'::text, 'cancelled'::text, 'true'::text), 'cancelled since: the state of now');
  return next is((tests.lat_errs(tests.exp_err(r, pb || jsonb_build_object('request_id', k))), tests.lat_errs(tests.exp_err(r, pv || jsonb_build_object('request_id', k)))), ('VALIDATION_FAILED request_id/conflict'::text, 'VALIDATION_FAILED request_id/conflict'::text), 'the id of a cancel');
  perform tests.as_user(tests.tr_k(r, 'user')); k := gen_random_uuid();
  perform public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'request_id', k, 'cash_account_id', r ->> 'box', 'amount', 5, 'counter_account_id', tests.dst_acc(r, '3211'))); perform tests.as_postgres();
  return next is(tests.lat_errs(tests.exp_err(r, pv || jsonb_build_object('request_id', k))), 'VALIDATION_FAILED request_id/conflict', 'the id of another kind of voucher');
end $$;

create or replace function tests.test_exr_04_the_cancel()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.dst_co('exr04@x.test'), 'acc', 'accountant'), 'accb', 'accountant', 'b'); s uuid := tests.exp_sup(r, 'مورد', 'SDG', 30); pb jsonb := tests.exp_pl(r, '5123', 100, tests.exp_to(r, s)); b jsonb; b2 jsonb; i uuid; k uuid := gen_random_uuid(); f text; x jsonb; g text;
begin
  b := tests.exp_post(r, pb); b2 := tests.exp_new(r, '5123', 7, tests.exp_to(r, s)); i := tests.exp_id(b); f := tests.exp_print(r);
  return next is((tests.lat_errs(tests.exp_cerr(r, i, 'user', '  ')), tests.lat_errs(tests.exp_cerr(r, i, 'user', repeat('x', 401))), tests.lat_errs(tests.exp_cerr(r, i, 'user', 'x', null))), ('VALIDATION_FAILED reason/required'::text, 'VALIDATION_FAILED reason/too_long'::text, 'VALIDATION_FAILED request_id/required'::text), 'a reason and an id');
  return next is((tests.exp_cerr(r, gen_random_uuid()) ->> 'code', tests.exp_cerr(r, i, 'accb') ->> 'code', tests.exp_cerr(r, i, 'km_u') ->> 'code'), ('NOT_FOUND'::text, 'BRANCH_OUT_OF_SCOPE'::text, 'INSUFFICIENT_PERMISSION'::text), 'not there; another branch''s; the storekeeper');
  return next is(tests.lat_errs(tests.exp_cerr(r, i, 'user', 'x', (pb ->> 'request_id')::uuid)), 'VALIDATION_FAILED request_id/conflict', 'the id of a post');
  return next is(tests.exp_print(r), f, 'nothing written');
  foreach g in array array['update public.purchase_expenses set due_date = due_date + 1 where id = %L', 'update public.purchase_expenses set amount = 5 where id = %L', 'delete from public.purchase_expenses where id = %L',
    'update public.purchase_expenses set status = ''cancelled'', due_date = due_date + 1, cancelled_at = now(), cancelled_by = created_by, cancel_date = expense_date, cancel_reason = ''x'', cancel_request_id = gen_random_uuid(), reversal_entry_id = journal_entry_id where id = %L'] loop
    return next is(tests.inv_err(format(g, i)) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a posted bill does not change: ' || left(g, 60));
  end loop;
  x := tests.exp_cancel(r, i, 'user', 'سبب', k);
  return next is((tests.exp_cancel(r, i, 'user', 'سبب', k), (select (status, cancel_date, due_date) from public.purchase_expenses where id = i)::text), (x || '{"replayed": true}', format('(cancelled,%s,%s)', tests.dd_today(), tests.dd_today() + 30)), 'the same request: the same answer; it keeps its due date');
  return next is((tests.exp_cerr(r, i, 'acc', 'سبب', k) ->> 'code', tests.lat_errs(tests.exp_cerr(r, i, 'user', 'آخر', k)), tests.lat_errs(tests.exp_cerr(r, tests.exp_id(b2), 'user', 'سبب', k)), tests.exp_cerr(r, i) -> 'detail'), ('DUPLICATE'::text, 'VALIDATION_FAILED request_id/conflict'::text, 'VALIDATION_FAILED request_id/conflict'::text, '{"status": "cancelled"}'::jsonb), 'another person, another reason, another bill; cancelled already');
  return next is(tests.inv_err(format('update public.purchase_expenses set status = ''posted'' where id = %L', i)) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'it does not come back');
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = tests.tr_k(r, 'company') and tests.dd_today() between start_date and end_date;
  return next is(tests.exp_cerr(r, tests.exp_id(b2)) ->> 'code', 'PERIOD_CLOSED', 'today closed');
end $$;

-- last year is open but for its December, and nobody has posted in this one
create or replace function tests.test_exr_05_the_turn_of_the_year()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exr05@x.test'); c uuid := tests.tr_k(r, 'company'); j1 date := make_date(extract(year from tests.dd_today())::int, 1, 1); v uuid; e uuid; x jsonb; a jsonb; d jsonb;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', j1 - 12)); e := tests.dst_exp(r, '5123', 100, j1 - 12);
  delete from public.fiscal_periods where company_id = c and start_date >= j1; delete from public.fiscal_years where company_id = c and start_date >= j1;
  a := tests.exp_pl(r, '5126', 30, tests.exp_to(r, tests.tr_k(r, 's1'))); d := tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 40, 'value')));
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and end_date = j1 - 1;
  return next is((tests.exp_err(r, a || jsonb_build_object('expense_date', j1 - 1)) #> '{detail,errors}', tests.dst_err(r, d || jsonb_build_object('distribution_date', j1 - 1)) #> '{detail,errors}'),
    (jsonb_build_array(jsonb_build_object('field', 'expense_date', 'code', 'period_closed', 'first_open', j1)), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'period_closed', 'first_open', j1))), '31 December, December closed: the first open day is the first of the year, for both');
  return next is((select count(*)::int from public.fiscal_years where company_id = c and start_date = j1), 0, '... and the refusal left no year');
  x := tests.exp_post(r, a || jsonb_build_object('expense_date', j1));
  return next is((x ->> 'date', (select count(*)::int from public.fiscal_periods where company_id = c and start_date >= j1)), (j1::text, 12), 'a bill of the first day is posted, in a new year');
  delete from public.fiscal_periods where company_id = c and start_date >= j1; delete from public.fiscal_years where company_id = c and start_date >= j1;
  return next is(tests.dst_post(r, d || jsonb_build_object('distribution_date', j1)) ->> 'distribution_date', j1::text, 'and a distribution of it');
end $$;

create or replace function tests.test_exr_06_warnings()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('exr06@x.test'), 'accb', 'accountant', 'b'); s uuid := tests.exp_sup(r, 'مورد', 'USD'); b jsonb; b2 jsonb; t date := tests.dd_today();
begin
  perform tests.exp_rate(r, 2500, 9);
  b := tests.exp_new(r, '5123', 10, tests.exp_to(r, s), jsonb_build_object('reference', 'Inv-7', 'expense_date', t - 5));
  return next is((b #>> '{warnings,0,code}', jsonb_array_length(b -> 'warnings')), ('RATE_STALE'::text, 1), 'the day''s rate is days old');
  return next is(tests.exp_new(r, '5123', 10, tests.exp_box(r, 'usdbox'), jsonb_build_object('expense_date', t - 5)) #>> '{warnings,0,code}', 'RATE_STALE', '... from a box too');
  return next is((tests.exp_new(r, '5123', 10, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 5, 'exchange_rate', 2510)) -> 'warnings', tests.exp_new(r, '5123', 10, tests.exp_box(r, 'usdbox'), jsonb_build_object('expense_date', t - 5, 'exchange_rate', 2510)) -> 'warnings'), ('[]'::jsonb, '[]'::jsonb), 'a rate that was typed is not old');
  b2 := tests.exp_new(r, '5123', 20, tests.exp_to(r, s), '{"reference": "INV-7"}');
  return next is(b2 -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'REFERENCE_REPEATED', 'number', b #> '{document,number}')), 'his number again: said, not refused');
  return next is(tests.exp_post(r, tests.exp_pl(r, '5123', 20, tests.exp_to(r, s, 'b'), '{"reference": "INV-7"}'), 'accb') -> 'warnings', '[]'::jsonb, 'a bill of a branch he cannot reach is not told');
  perform tests.exp_cancel(r, tests.exp_id(b)); perform tests.exp_cancel(r, tests.exp_id(b2));
  perform tests.as_postgres(); return next is((select string_agg(x ->> 'code', ',') from jsonb_array_elements(tests.exp_new(r, '5123', 20, tests.exp_to(r, tests.tr_k(r, 's2')), '{"reference": "INV-7"}') -> 'warnings') x), null, 'nor another supplier''s');
end $$;
