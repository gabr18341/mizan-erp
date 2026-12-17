-- T005 Task 3 (migration 20270120000002, decision E): supplier opening balances (supplier_opening_set / supplier_opening_undo), the mirror of the
-- customer openings (20270113000005). The opening date is read from the company's current fiscal year, so nothing depends on the calendar.
--   sop_01 a USD supplier: Cr 2111 in USD at the opening date's rate (party = the supplier) / Dr 3214 in SDG; lines, due dates, audit, replay
--   sop_02 undo: owner only, untouched only - after a payment it is final (opening_id/not_reversible {reason:'paid'})
--   sop_03 O12: the fiscal year of the opening is closed - no undo (period/year_closed), nothing written
--   sop_04 refusals: a debit opening (credit_not_supported, owner q1), already_opened, unknown keys, request_id DUPLICATE / conflict, rights
--   sop_05 the statement equals the ledger (SDG and USD suppliers, opening + payments + an undone opening)
-- Helpers: purchases_suppliers/suppliers.test.sql (tests.sup_*), sales/invoices.test.sql (tests.sinv_new), inventory (tests.tr_k, tests.inv_err).

-- the opening's SET call that returns {code, detail} of a refusal
create or replace function tests.sop_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.sup_err(r, p_user, format($q$select public.supplier_opening_set(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.sop_undo_err(r jsonb, p_user text, p_id uuid, p_reason text default 'خطأ إدخال')
returns jsonb language plpgsql as $$
begin
  return tests.sup_err(r, p_user, format($q$select public.supplier_opening_undo(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_id, p_reason));
end $$;

-- what the ledger says the company owes the supplier, in the supplier's currency (credit - debit; USD: the USD lines' amount_currency)
create or replace function tests.sop_ledger(r jsonb, p_supplier uuid)
returns numeric language plpgsql as $$
declare v_cur text;
begin
  perform tests.as_postgres();
  select currency into v_cur from public.suppliers where id = p_supplier;
  return (select coalesce(sum(case when v_cur = 'SDG' then l.credit - l.debit
                                   when l.currency = 'USD' then case when l.credit > 0 then l.amount_currency else - l.amount_currency end
                                   else 0 end), 0)
            from public.journal_lines l where l.company_id = tests.tr_k(r, 'company') and l.party_type = 'supplier' and l.party_id = p_supplier);
end $$;

-- ------------------------------------------------------------------ sop_01 a USD opening
create or replace function tests.test_sop_01_usd_opening()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sop01@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date;
  s uuid; p jsonb; o jsonb; o2 jsonb; v_rate numeric; v_n int;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مستورد دبي","currency":"USD","payment_terms_days":60}'::jsonb) ->> 'id')::uuid;
  p := jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'b',
         'lines', jsonb_build_array(jsonb_build_object('amount', 120.5, 'reference', 'INV-77'),
                                    jsonb_build_object('amount', 79.5, 'due_date', (od + 10)::text)));
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  o := public.supplier_opening_set(c, p);
  perform tests.as_postgres();
  v_rate := private.current_rate(c, 'USD', private.sales_rate_at(c, od));
  return next is((o ->> 'status') || ':' || (o ->> 'currency') || ':' || trim_scale((o ->> 'amount')::numeric) || ':' || (o ->> 'entry_date'),
                 'posted:USD:200:' || od, 'an opening of 200 USD on the opening date');
  return next ok((o ->> 'exchange_rate')::numeric = v_rate and (o ->> 'amount_base')::numeric = private.round_money(120.5 * v_rate) + private.round_money(79.5 * v_rate),
                 'at the rate of the opening date (' || trim_scale(v_rate) || '), the SDG base the sum of the rounded lines');
  return next is((select string_agg(a.code || ':' || case when l.debit > 0 then 'D' else 'C' end || ':' || l.currency || ':' || trim_scale(l.amount_currency)
                                    || ':' || coalesce(l.party_type, '-') || ':' || (l.branch_id = tests.tr_k(r, 'b')), ' ' order by l.line_no)
                    from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = (o ->> 'entry_id')::uuid),
                 '2111:C:USD:120.5:supplier:true 2111:C:USD:79.5:supplier:true 3214:D:SDG:' || trim_scale(private.round_money(120.5 * v_rate) + private.round_money(79.5 * v_rate)) || ':-:true',
                 'Cr 2111 per line in USD with the supplier, Dr 3214 in SDG, at branch B');
  return next is((select source_type || ':' || source_id from public.journal_entries where id = (o ->> 'entry_id')::uuid), 'supplier_opening:' || (o ->> 'id'),
                 'source supplier_opening, source_id = the opening');
  return next is((select string_agg(l.line_no || ':' || coalesce(l.due_date::text, '-') || ':' || coalesce(l.reference, '-'), ' ' order by l.line_no)
                    from public.supplier_opening_lines l where l.opening_id = (o ->> 'id')::uuid),
                 '1:-:INV-77 2:' || (od + 10) || ':-', 'the lines keep the given due date; none = the opening date + the terms (q1), as the customers');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'supplier_opening_set' and record_id = (o ->> 'id')::uuid), 1,
                 'audit supplier_opening_set');
  v_n := (select count(*)::int from public.journal_entries where company_id = c);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  o2 := public.supplier_opening_set(c, p);
  return next is(o2 ->> 'replayed', 'true', 'the same request again is replayed');
  return next is(o2 - 'replayed', o, '... with the stored result');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c), v_n, '... and nothing is written');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((public.supplier_statement(c, s) ->> 'closing_balance')::numeric, 200::numeric, 'the statement shows 200 USD owed');
end $$;

-- ------------------------------------------------------------------ sop_02 undo: owner only, and final after a payment
create or replace function tests.test_sop_02_undo_after_payment()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sop02@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date;
  s uuid; s2 uuid; o jsonb; o2 jsonb; u jsonb; e jsonb;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد يُسدَّد"}'::jsonb) ->> 'id')::uuid;
  s2 := (tests.sup_up(r, 'acc_u', '{"name":"مورد بلا سداد"}'::jsonb) ->> 'id')::uuid;
  o := tests.sup_open(r, 'acc_u', s, array[1000]::numeric[]);
  o2 := tests.sup_open(r, 'acc_u', s2, array[300]::numeric[]);
  perform tests.sup_pay(r, 'user', s, 400);
  e := tests.sop_undo_err(r, 'user', (o ->> 'id')::uuid);
  return next is(e -> 'detail' -> 'errors', '[{"field":"opening_id","code":"not_reversible","reason":"paid"}]'::jsonb,
                 'paid in part: the owner cannot undo it (opening_id/not_reversible paid)');
  perform tests.as_postgres();
  return next is((select status from public.supplier_openings where id = (o ->> 'id')::uuid), 'posted', '... it stays posted');
  -- an untouched opening: owner only, with a reason
  e := tests.sop_undo_err(r, 'acc_u', (o2 ->> 'id')::uuid);
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:owner', 'an accountant cannot undo');
  e := tests.sop_undo_err(r, 'user', (o2 ->> 'id')::uuid, '  ');
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason is required');
  perform tests.as_user(tests.tr_k(r, 'user'));
  u := public.supplier_opening_undo(c, (o2 ->> 'id')::uuid, 'رصيد خاطئ');
  return next is(u ->> 'status', 'undone', 'the owner undoes an untouched opening');
  perform tests.as_postgres();
  return next is((select status || ':' || (undone_reason = 'رصيد خاطئ') || ':' || (undo_entry_id = (u ->> 'undo_entry_id')::uuid)
                    from public.supplier_openings where id = (o2 ->> 'id')::uuid), 'undone:true:true', 'kept as history with the reason and the reversal');
  return next is((select status from public.journal_entries where id = (o2 ->> 'entry_id')::uuid) || ':'
                 || (select entry_date || ':' || source_type from public.journal_entries where id = (u ->> 'undo_entry_id')::uuid),
                 'reversed:' || od || ':reversal', 'the entry is reversed on the opening date');
  return next is(tests.sop_ledger(r, s2), 0::numeric, 'nothing is owed to that supplier any more');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'supplier_opening_undo'), 1, 'audit supplier_opening_undo');
  e := tests.sop_undo_err(r, 'user', (o2 ->> 'id')::uuid);
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'status'), 'DOCUMENT_NOT_DRAFT:undone', 'a second undo: DOCUMENT_NOT_DRAFT');
  e := tests.sop_undo_err(r, 'user', gen_random_uuid());
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown opening: NOT_FOUND');
  o2 := tests.sup_open(r, 'acc_u', s2, array[350]::numeric[]);
  return next is(o2 ->> 'status', 'posted', 'after the undo a new opening may be set');
end $$;

-- ------------------------------------------------------------------ sop_03 O12: a closed fiscal year is final
create or replace function tests.test_sop_03_year_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sop03@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; o jsonb; e jsonb; n0 int;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد السنة المقفلة"}'::jsonb) ->> 'id')::uuid;
  o := tests.sup_open(r, 'acc_u', s, array[900]::numeric[]);
  perform tests.as_postgres();
  update public.fiscal_years set status = 'closed' where company_id = c and (o ->> 'entry_date')::date between start_date and end_date;
  n0 := (select count(*)::int from public.journal_entries where company_id = c);
  e := tests.sop_undo_err(r, 'user', (o ->> 'id')::uuid);
  return next is(e, '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"period","code":"year_closed"}]}}'::jsonb,
                 'the fiscal year of the opening is closed: period/year_closed');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c) || ':' || (select status from public.supplier_openings where id = (o ->> 'id')::uuid),
                 n0 || ':posted', 'nothing written, the opening stays');
end $$;

-- ------------------------------------------------------------------ sop_04 refusals
create or replace function tests.test_sop_04_refusals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sop04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; o jsonb; p jsonb; e jsonb;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد الرفض"}'::jsonb) ->> 'id')::uuid;
  e := tests.sop_err(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main',
         'lines', '[{"amount": -500}, {"amount": 10.555}, {"amount": 5, "due": "x"}]'::jsonb, 'color', 'red'));
  return next is((select string_agg(coalesce(x ->> 'line', '-') || ':' || (x ->> 'field') || '/' || (x ->> 'code'), ' ' order by n) from jsonb_array_elements(e -> 'detail' -> 'errors') with ordinality y(x, n)),
                 '-:color/unknown 1:amount/credit_not_supported 2:amount/invalid 3:due/unknown',
                 'a debit opening (an advance before Mizan) is deferred: credit_not_supported (owner q1); wrong cents and keys are named');
  e := tests.sop_err(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', gen_random_uuid(), 'lines', '[{"amount": 5}]'::jsonb));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ' ' order by (x ->> 'field') collate "C") from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 'branch_id/required supplier_id/not_found', 'an unknown supplier; two active branches need a branch');
  e := tests.sop_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'lines', '[{"amount": 5}]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"required"}]'::jsonb, 'the request id is required');
  e := tests.sop_err(r, 'bm_u', jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'b', 'lines', '[{"amount": 5}]'::jsonb));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:accounting.opening', 'a branch manager cannot set an opening');
  p := jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main', 'lines', '[{"amount": 250}]'::jsonb);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  o := public.supplier_opening_set(c, p);
  e := tests.sop_err(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main', 'lines', '[{"amount": 5}]'::jsonb));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'supplier_id', 'code', 'already_opened', 'opening_id', o ->> 'id')),
                 'one live opening per supplier: already_opened {opening_id}');
  e := tests.sop_err(r, 'user', p);
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"request_id"}}'::jsonb, 'the same request id by another user: DUPLICATE');
  e := tests.sop_err(r, 'acc_u', jsonb_set(p, '{lines,0,amount}', '260'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request id with another payload: request_id/conflict');
end $$;

-- ------------------------------------------------------------------ sop_05 the statement equals the ledger
create or replace function tests.test_sop_05_statement_equals_ledger()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sop05@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date;
  s uuid; su uuid; o jsonb; st jsonb; v_last jsonb;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد الكشف"}'::jsonb) ->> 'id')::uuid;
  su := (tests.sup_up(r, 'acc_u', '{"name":"مورد الكشف بالدولار","currency":"USD"}'::jsonb) ->> 'id')::uuid;
  -- SDG: an opening undone, a new opening of two lines, two payments (one in B)
  o := tests.sup_open(r, 'acc_u', s, array[999]::numeric[]);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_opening_undo(c, (o ->> 'id')::uuid, 'تصحيح');
  perform tests.sup_open(r, 'acc_u', s, array[5000, 2500.75]::numeric[]);
  perform tests.sup_pay(r, 'user', s, 1200);
  perform tests.sup_pay(r, 'user', s, 300.25);
  perform tests.as_user(tests.tr_k(r, 'user'));
  st := public.supplier_statement(c, s);
  return next is((st ->> 'closing_balance')::numeric, tests.sop_ledger(r, s), 'SDG: the statement''s closing balance = the ledger (credit - debit)');
  return next is((st ->> 'closing_balance')::numeric, 6000.50::numeric, '... = 7,500.75 - 1,200 - 300.25');
  v_last := st -> 'rows' -> (jsonb_array_length(st -> 'rows') - 1);
  return next is((v_last ->> 'balance')::numeric, (st ->> 'closing_balance')::numeric, 'the running balance ends on the closing balance');
  return next is((st -> 'totals' ->> 'credit')::numeric - (st -> 'totals' ->> 'debit')::numeric + (st ->> 'opening_balance')::numeric,
                 (st ->> 'closing_balance')::numeric, 'opening + credits - debits = closing');
  -- a range that starts after the opening date: the opening balance carries it
  perform tests.as_user(tests.tr_k(r, 'user'));
  st := public.supplier_statement(c, s, od + 1, greatest((r ->> 'today')::date, od + 1));
  return next is((st ->> 'closing_balance')::numeric, 6000.50::numeric, 'from the day after the opening: the same closing balance');
  return next is((st ->> 'opening_balance')::numeric, case when (r ->> 'today')::date > od then 7500.75 else 6000.50 end,
                 '... the openings (dated the opening date) are in the opening balance, the payments (today) in the rows unless today is that date');
  -- USD: an opening of 100 and a USD payment of 30
  perform tests.sup_open(r, 'acc_u', su, array[100]::numeric[]);
  perform tests.sup_pay(r, 'user', su, 30, 'usdbox');
  perform tests.as_user(tests.tr_k(r, 'user'));
  st := public.supplier_statement(c, su);
  return next is((st ->> 'closing_balance')::numeric, tests.sop_ledger(r, su), 'USD: the statement = the ledger (USD amounts)');
  return next is((st ->> 'currency') || ':' || trim_scale((st ->> 'closing_balance')::numeric), 'USD:70', '... 70 USD owed');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.supplier_statement(%L, %L, %L, %L)$q$, c, s, od + 1, od)) -> 'detail', '{"errors":[{"field":"from","code":"invalid"}]}'::jsonb,
                 'from after to: from/invalid');
end $$;
