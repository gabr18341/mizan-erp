-- T004 Task 6: POS shifts and the cash drawer (migration 20270112000006): shifts, cash movements and shift closes through pos_sync
-- (idempotent by client_uuid), the online pos_shift_open / pos_shift_close, expected cash and the over/short entry.
-- Helpers: sync.test.sql (tests.pos_*).

create or replace function tests.pos_shift(r jsonb, p_term text, p_opening numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('client_uuid', gen_random_uuid(), 'cashier_member_id', r ->> 'cash_m', 'opened_at', now(), 'opening_cash', p_opening)
         || coalesce(p_extra, '{}'::jsonb) $$;

-- ------------------------------------------------------------------ 01 a full offline shift in one batch
create or replace function tests.test_pos_sh_01_offline_shift()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('psh01@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; i1 jsonb; i2 jsonb; b jsonb; o jsonb; v_shift uuid; v_je uuid;
  v_m1 uuid := gen_random_uuid(); v_m2 uuid := gen_random_uuid();
begin
  s := tests.pos_shift(r, 't1', 10000);
  v_shift := (s ->> 'client_uuid')::uuid;
  -- 5,000 cash; 3,000 paid with 5,000 cash (2,000 change); a bank payment does not touch the drawer
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 5000)), 5000, null, jsonb_build_object('shift_client_uuid', v_shift));
  i2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 3000)), 3000,
                      jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 5000, 'currency', 'SDG')),
                      jsonb_build_object('shift_client_uuid', v_shift, 'change_due', 2000));
  b := jsonb_build_object(
    'shifts', jsonb_build_array(s),
    'cash_movements', jsonb_build_array(
       jsonb_build_object('client_uuid', v_m1, 'shift_client_uuid', v_shift, 'kind', 'in', 'amount', 1000, 'reason', 'فكة', 'created_at', now(),
                          'counter_account_id', r ->> 'bank_acc'),
       jsonb_build_object('client_uuid', v_m2, 'shift_client_uuid', v_shift, 'kind', 'out', 'amount', 500, 'reason', 'مصروف', 'created_at', now(),
                          'counter_account_id', r ->> 'exp')),
    'invoices', jsonb_build_array(i1, i2,
       tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000,
                     jsonb_build_array(jsonb_build_object('method', 'bank', 'amount', 4000, 'currency', 'SDG', 'reference', 'TRX-1')),
                     jsonb_build_object('shift_client_uuid', v_shift))),
    'shift_closes', jsonb_build_array(jsonb_build_object('shift_client_uuid', v_shift, 'closed_at', now(), 'counted_cash', 18000, 'expected_cash', 18500)));
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'posted posted posted posted posted posted posted', 'shift, two movements, three invoices and the close: all posted');
  perform tests.as_postgres();
  return next is((select status from public.pos_shifts where id = v_shift), 'closed', 'the shift is closed');
  return next is((select expected_cash from public.pos_shifts where id = v_shift), 18500.00::numeric(20, 2),
                 'expected = 10,000 opening + 5,000 + 3,000 cash sales + 1,000 in - 500 out (the bank sale is not in the drawer)');
  return next is((select counted_cash - expected_cash from public.pos_shifts where id = v_shift), -500.00::numeric(20, 2), 'short by 500');
  v_je := (select over_short_entry_id from public.pos_shifts where id = v_shift);
  return next is(tests.sinv_lines(v_je), 'cash:C:500 cash_over_short:D:500', 'the shortage: Dr cash over/short / Cr the drawer cash box');
  return next is((select count(*)::int from public.sales_invoices where shift_id = v_shift), 3, 'the invoices belong to the shift');
  return next is((select count(*)::int from public.pos_cash_movements where shift_id = v_shift), 2, 'the movements are stored');
  -- E2-I3: a drawer movement reaches the books (drawer <-> its counter account)
  return next is(tests.sinv_lines((select journal_entry_id from public.pos_cash_movements where id = v_m2)), '5229:D:500 cash:C:500'::text,
                 'the out of 500: Dr the expense account / Cr the drawer box');
  return next is(tests.sinv_lines((select journal_entry_id from public.pos_cash_movements where id = v_m1)),
                 (select string_agg(x, ' ' order by x collate "C") from unnest(array['cash:D:1000',
                    (select coalesce(system_key, code) from public.accounts where id = tests.tr_k(r, 'bank_acc')) || ':C:1000']) x),
                 'the in of 1,000 from the bank box: Dr the drawer box / Cr the bank box');

  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'duplicate duplicate duplicate duplicate duplicate duplicate duplicate', 'the same batch again: all duplicates');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'pos_shift'), 1, '... one over/short entry');
end $$;

-- ------------------------------------------------------------------ 02 a device total that differs from the server: a warning; over is credited
create or replace function tests.test_pos_sh_02_over_and_mismatch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('psh02@x.test'); s jsonb; v_shift uuid; o jsonb;
begin
  s := tests.pos_shift(r, 't1', 0); v_shift := (s ->> 'client_uuid')::uuid;
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object(
         'shifts', jsonb_build_array(s),
         'invoices', jsonb_build_array(tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000, null,
                                                    jsonb_build_object('shift_client_uuid', v_shift))),
         'shift_closes', jsonb_build_array(jsonb_build_object('shift_client_uuid', v_shift, 'closed_at', now(), 'counted_cash', 2300, 'expected_cash', 2100))));
  return next is(tests.pos_st(o), 'posted posted posted', 'posted');
  return next ok(o -> 'results' -> 2 -> 'warnings' @> '[{"code":"EXPECTED_CASH_MISMATCH"}]'::jsonb, 'the device expected cash differs: EXPECTED_CASH_MISMATCH');
  perform tests.as_postgres();
  return next is(tests.sinv_lines((select over_short_entry_id from public.pos_shifts where id = v_shift)), 'cash:D:300 cash_over_short:C:300',
                 'over by 300: Dr cash box / Cr cash over/short');
end $$;

-- ------------------------------------------------------------------ 03 online shifts, the rules
create or replace function tests.test_pos_sh_03_online()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('psh03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; v_shift uuid; e jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.pos_shift_open(c, tests.tr_k(r, 't1'), 5000);
  v_shift := (o ->> 'id')::uuid;
  return next is(o ->> 'status', 'open', 'a cashier opens a shift online');
  return next is(tests.inv_err(format($q$select public.pos_shift_open(%L, %L, 0)$q$, c, tests.tr_k(r, 't1'))) -> 'detail' -> 'errors',
                 '[{"field":"terminal_id","code":"shift_open"}]'::jsonb, 'one open shift per terminal');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.pos_shift_close(c, v_shift, 5000);
  return next is(o ->> 'status', 'closed', 'closed with the exact cash');
  return next is(o ->> 'over_short_entry_id', null, '... no over/short entry');
  return next is(tests.inv_err(format($q$select public.pos_shift_close(%L, %L, 5000)$q$, c, v_shift)) -> 'detail' -> 'errors',
                 '[{"field":"shift_id","code":"not_open"}]'::jsonb, 'a closed shift cannot be closed again');

  -- closing a shift the server does not know is rejected
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('shift_closes', jsonb_build_array(
         jsonb_build_object('shift_client_uuid', gen_random_uuid(), 'closed_at', now(), 'counted_cash', 0))));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'VALIDATION_FAILED', 'closing an unknown shift is rejected');

  -- a storekeeper cannot open a shift
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.pos_shift_open(%L, %L, 0)$q$, c, tests.tr_k(r, 't2')));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'pos.use is required');
  perform tests.as_postgres();
  update public.pos_terminals set status = 'revoked' where id = tests.tr_k(r, 't2');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_shift_open(%L, %L, 0)$q$, c, tests.tr_k(r, 't2'))) ->> 'code', 'TERMINAL_NOT_ACTIVE',
                 'a revoked terminal: TERMINAL_NOT_ACTIVE');
end $$;
