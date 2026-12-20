-- T7-C (migration 20270122000004), fix round 1: the amounts a customer statement link freezes (its own group: the share_statement bundle has
-- little headroom, and this file needs only the receivables fixture, not the snapshot helpers).
--   ssm_01 the window edge: an entry dated exactly 91 days back is in opening_balance, one dated 90 days back is a line
--   ssm_02 a customer without any movement: lines [], opening = closing = 0, totals 0
--   ssm_03 a USD customer: currency USD, amounts in dollars, equal to customer_statement's
-- Helpers: receivables/receipts_rules.test.sql (tests.rcp_new, tests.rcp_inv), inventory/stock_vouchers_dates.test.sql (tests.dd_cover),
-- inventory (tests.tr_k).

-- the company's date today (its time zone)
create or replace function tests.ssm_today(r jsonb)
returns date language sql stable as $$
  select (now() at time zone co.timezone)::date from public.companies co where co.id = tests.tr_k(r, 'company') $$;

-- a statement link made by the owner, its public page (as an anonymous visitor)
create or replace function tests.ssm_page(r jsonb, p_cust uuid)
returns jsonb language plpgsql as $$
declare t text; v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  t := public.share_link_create(tests.tr_k(r, 'company'), 'customer_statement', p_cust);
  perform tests.as_anon();
  v := public.public_document_view(t);
  perform tests.as_postgres();
  return v;
end $$;

-- customer_statement of the last 90 days as the owner
create or replace function tests.ssm_stmt(r jsonb, p_cust uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.customer_statement(tests.tr_k(r, 'company'), p_cust, tests.ssm_today(r) - 90, null);
  perform tests.as_postgres();
  return v;
end $$;

-- ------------------------------------------------------------------ ssm_01 the window edge and a non-zero opening balance
create or replace function tests.test_ssm_01_opening_edge()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('ssm01@x.test'); n uuid := tests.tr_k(r, 'n'); d date; v jsonb; s jsonb;
begin
  d := tests.ssm_today(r);
  perform tests.dd_cover(tests.tr_k(r, 'company'), d - 100);
  perform tests.rcp_inv(r, n, 70, d - 91);
  perform tests.rcp_inv(r, n, 30, d - 90);
  perform tests.as_postgres();
  v := tests.ssm_page(r, n);
  s := tests.ssm_stmt(r, n);
  return next is((v -> 'document' ->> 'opening_balance')::numeric, 70::numeric, 'ssm_01: the invoice dated 91 days back is the opening balance (70)');
  return next is(jsonb_array_length(v -> 'lines'), 1, 'ssm_01: the invoice dated 90 days back is the one line');
  return next is(v -> 'lines' -> 0 -> 'date', to_jsonb(d - 90), 'ssm_01: ... dated 90 days back (= document.from)');
  return next is(v -> 'document' -> 'from', to_jsonb(d - 90), 'ssm_01: from = 90 days back');
  return next is((v -> 'lines' -> 0 ->> 'debit')::numeric, 30::numeric, 'ssm_01: ... debit 30');
  return next is((v -> 'lines' -> 0 ->> 'balance')::numeric, 100::numeric, 'ssm_01: ... its running balance counts the opening: 100');
  return next is((v -> 'document' ->> 'debit_total')::numeric, 30::numeric, 'ssm_01: debit total of the window: 30');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, 100::numeric, 'ssm_01: closing balance 70 + 30 = 100');
  return next ok((v -> 'document' ->> 'opening_balance')::numeric = (s ->> 'opening_balance')::numeric
                 and (v -> 'document' ->> 'closing_balance')::numeric = (s ->> 'closing_balance')::numeric,
                 'ssm_01: opening and closing = customer_statement''s');
end $$;

-- ------------------------------------------------------------------ ssm_02 no movement
create or replace function tests.test_ssm_02_no_movement()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('ssm02@x.test'); v jsonb;
begin
  v := tests.ssm_page(r, tests.tr_k(r, 'n'));
  return next is(v -> 'lines', '[]'::jsonb, 'ssm_02: a customer without movement: lines []');
  return next is((v -> 'document' ->> 'opening_balance')::numeric, 0::numeric, 'ssm_02: opening 0');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, (v -> 'document' ->> 'opening_balance')::numeric, 'ssm_02: closing = opening');
  return next ok((v -> 'document' ->> 'debit_total')::numeric = 0 and (v -> 'document' ->> 'credit_total')::numeric = 0, 'ssm_02: totals 0');
  return next is(v -> 'document' -> 'truncated', 'false'::jsonb, 'ssm_02: not truncated');
end $$;

-- ------------------------------------------------------------------ ssm_03 a USD customer
create or replace function tests.test_ssm_03_usd()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('ssm03@x.test'); nu uuid := tests.tr_k(r, 'nu'); v jsonb; s jsonb;
begin
  perform tests.rcp_inv(r, nu, 40, null, 'USD');
  perform tests.rcp_inv(r, nu, 15, null, 'USD');
  perform tests.as_postgres();
  v := tests.ssm_page(r, nu);
  s := tests.ssm_stmt(r, nu);
  return next is(v -> 'document' ->> 'currency', 'USD', 'ssm_03: a USD customer''s statement is in USD');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, 55::numeric, 'ssm_03: closing 40 + 15 = 55 dollars (not pounds)');
  return next is((select array_agg((x ->> 'debit')::numeric order by (x ->> 'debit')::numeric) from jsonb_array_elements(v -> 'lines') x),
                 array[15, 40]::numeric[], 'ssm_03: the lines in dollars: 15 and 40');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, (s ->> 'closing_balance')::numeric, 'ssm_03: closing = customer_statement''s');
end $$;
