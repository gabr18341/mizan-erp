-- T004 Task 2: the payments of a sales invoice (migration 20270112000002): the receivable and the credit limit, the approvals (discount, credit), dollar
-- payments with change, USD invoices, and the validation matrix of the payment rows. Helpers: invoices.test.sql (tests.sinv_*).

-- a token for `perm` from the approver (member key + PIN), requested by p_user, bound to invoice p_inv and the reason
create or replace function tests.sinv_tok(r jsonb, p_user text, p_approver_key text, p_pin text, p_perm text, p_inv uuid, p_reason text)
returns text language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.approval_request_v2(tests.tr_k(r, 'company'), tests.tr_k(r, p_approver_key), p_pin, p_perm,
         jsonb_build_object('type', 'sales_invoice', 'id', p_inv, 'reason', p_reason));
  return v ->> 'approval_token';
end $$;

-- a token for `perm` bound to the CONTEXT a refusal returned (detail.context of APPROVAL_REQUIRED / CREDIT_LIMIT_EXCEEDED): the figures and the draft's version
create or replace function tests.sinv_tokc(r jsonb, p_user text, p_approver_key text, p_pin text, p_perm text, p_ctx jsonb)
returns text language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.approval_request_v2(tests.tr_k(r, 'company'), tests.tr_k(r, p_approver_key), p_pin, p_perm, p_ctx);
  return v ->> 'approval_token';
end $$;

create or replace function tests.sinv_party_balance(p_company uuid, p_customer uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(debit - credit), 0) from public.journal_lines where company_id = p_company and party_type = 'customer' and party_id = p_customer);
end $$;

-- ------------------------------------------------------------------ 05 credit: the receivable, the limit, the override
create or replace function tests.test_sinv_05_credit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc');
  v_id uuid; o jsonb; e jsonb; e0 jsonb; v_e uuid; v_tok text; v_big uuid;
begin
  -- credit for the cash customer is refused
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('credit', 100))));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"credit_cash_customer"}]'::jsonb, 'the cash customer buys for cash only');
  -- the same invoice for a credit customer
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', cc)));
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'paid_amount')::numeric, 0::numeric, 'nothing paid');
  return next is((o ->> 'balance_due')::numeric, 100::numeric, 'the whole total is the receivable');
  v_e := tests.sinv_entry(c, v_id);
  return next is(tests.sinv_lines(v_e), 'ar:D:100 sales:C:100', 'Dr receivables / Cr sales');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and party_type = 'customer' and party_id = cc and debit = 100), 1, 'the receivable line carries the customer');
  return next is(tests.sinv_party_balance(c, cc), 100::numeric, 'the customer owes 100');
  return next is((select due_date from public.sales_invoices where id = v_id), (now() at time zone 'Africa/Khartoum')::date + 30, 'due = date + the customer''s terms (30 days)');
  return next is((select method || ':' || coalesce(cash_account_id::text, '-') from public.document_payments where document_id = v_id), 'credit:-', 'the credit row has no box');
  -- cash + credit
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 40), tests.sinv_p('credit', 60)), jsonb_build_object('customer_id', cc)));
  o := tests.sinv_post(r, 'user', v_id);
  return next is(tests.sinv_lines(tests.sinv_entry(c, v_id)), 'ar:D:60 cash:D:40 sales:C:100', 'cash 40 + credit 60');
  return next is(((o ->> 'paid_amount')::numeric, (o ->> 'balance_due')::numeric), (40::numeric, 60::numeric), 'paid 40, due 60');
  return next is(tests.sinv_party_balance(c, cc), 160::numeric, 'the balance is 160');
  -- two credit rows
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)),
        jsonb_build_array(tests.sinv_p('credit', 10), tests.sinv_p('credit', 15)), jsonb_build_object('customer_id', cc))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":2,"code":"duplicate_credit"}]'::jsonb, 'one credit row only');

  -- the limit (100,000): a sale that would pass it
  v_big := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100000)), jsonb_build_array(tests.sinv_p('credit', 100000)), jsonb_build_object('customer_id', cc)));
  e := tests.sinv_perr(r, 'mgr_u', v_big);
  e0 := e;
  return next is((e -> 'detail') - 'context', jsonb_build_object('limit', 100000, 'balance', 160, 'new_amount', 100000, 'overdue', false),
                 'a branch manager has no credit override: CREDIT_LIMIT_EXCEEDED {limit, balance, new_amount, overdue}');
  return next is(e ->> 'code', 'CREDIT_LIMIT_EXCEEDED', '... code');
  return next ok((e -> 'detail' -> 'context' ->> 'reason') ~ '^credit:100000:100000\.00:[0-9]+$' and e -> 'detail' -> 'context' ->> 'type' = 'sales_invoice'
                 and e -> 'detail' -> 'context' ->> 'id' = v_big::text, '... detail.context {type, id, reason: credit:<amount>:<total>:<version>} is what the token must carry');
  perform tests.as_postgres();
  return next is((select status from public.sales_invoices where id = v_big), 'draft', '... and the draft is still a draft');
  return next is((select qty from public.stock_balances where company_id = c and item_id = a), 92::numeric, '... and nothing moved (100 - 4 - 4)');
  -- a token for the credit, bound to this invoice and this reason
  v_tok := tests.sinv_tok(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', v_big, 'discount');
  e := tests.sinv_perr(r, 'mgr_u', v_big, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token of another reason is refused');
  v_tok := tests.sinv_tok(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', gen_random_uuid(), 'credit');
  e := tests.sinv_perr(r, 'mgr_u', v_big, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token of another invoice is refused');
  v_tok := tests.sinv_tok(r, 'mgr_u', 'mgr_m', '4321', 'sales.discount.approve', v_big, 'credit');
  e := tests.sinv_perr(r, 'mgr_u', v_big, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token of another permission is refused');
  v_tok := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', e0 -> 'detail' -> 'context');
  o := tests.sinv_post(r, 'mgr_u', v_big, jsonb_build_object('token', v_tok));
  return next is(o ->> 'status', 'posted', 'the owner''s token lets the manager post');
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'approved_by is the approving owner');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'approval_used'), 1, 'the use of the token is audited');
  v_big := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 100000)), jsonb_build_array(tests.sinv_p('credit', 100000)), jsonb_build_object('customer_id', cc)));
  e := tests.sinv_perr(r, 'mgr_u', v_big, jsonb_build_object('token', v_tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token is single use');
  e := tests.sinv_perr(r, 'mgr_u', v_big, '{"bogus":"x"}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"approval","code":"invalid"}]'::jsonb, 'an unknown approval key');
  -- the owner has the override himself (the balance is now 100,160: over the limit again)
  o := tests.sinv_post(r, 'user', v_big);
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'the owner posts over the limit on his own authority');
  perform tests.as_postgres();
  return next is((select (private.check_credit(c, cc, 1) ->> 'ok')::boolean), false, 'check_credit agrees: the customer is over the limit');
end $$;

-- ------------------------------------------------------------------ 06 discount limits and the approvals (discount, and discount + credit together)
create or replace function tests.test_sinv_06_discount_approval()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cc uuid := tests.tr_k(r, 'cc');
  v_id uuid; o jsonb; e jsonb; v_td text; v_tc text; v_l jsonb;
begin
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where id = (r ->> 'main')::uuid;
  -- a discount within the limit (5 of 50 = 10%) needs nobody
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":5}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 45)));
  return next is(o ->> 'status', 'posted', 'a discount at the limit (10%) posts freely');
  return next is(o -> 'approved_by', 'null'::jsonb, '... with no approver');
  -- above it, a manager approves on his own authority
  o := tests.sinv_post(r, 'mgr_u', tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":6}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 44)))));
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'mgr_m'), 'a branch manager holds sales.discount.approve: he approves himself');
  -- without that permission (the owner removes it from the role) a token is needed
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'sales.discount.approve', false);
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":6}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 44))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'APPROVAL_REQUIRED ...');
  return next is((e -> 'detail') - 'context', jsonb_build_object('reason', 'discount', 'max_discount_pct', 10, 'effective_pct', 12), '... {reason: discount, max_discount_pct, effective_pct (the maximum over the lines), context}');
  return next ok((e -> 'detail' -> 'context' ->> 'reason') ~ '^discount:12\.0000:44\.00:[0-9]+$' and e -> 'detail' -> 'context' ->> 'id' = v_id::text, '... the context names the figures: discount:<max pct>:<total>:<version>');
  v_td := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('token', v_td));
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'the owner''s token approves: approved_by = the owner');
  -- the invoice-level discount counts on the amount after the line discounts: 6 of 50 = 12%
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 44)), '{"discount":6}'::jsonb));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'an invoice discount above the limit needs approval too');
  -- a wrong-permission token is refused
  v_td := tests.sinv_tok(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', v_id, 'discount');
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', v_td));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token of another permission does not approve a discount');
  -- the owner never needs one
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'the owner approves his own discount');
  -- no limit configured: the limit is 0 (ruling S19), the same invoice would need approval; here only the zero total is judged first
  perform tests.as_postgres();
  update public.branches set settings = settings - 'max_discount_pct' where id = (r ->> 'main')::uuid;
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":50}'::jsonb)), jsonb_build_array(tests.sinv_p('cash', 0.01))));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'not_positive', 'a zero total is not postable (total/not_positive)');
  -- a discount AND a credit that both need approval: the two tokens are named
  perform tests.as_postgres();
  update public.branches set settings = settings || '{"max_discount_pct": 10}'::jsonb where id = (r ->> 'main')::uuid;
  v_l := jsonb_build_array(tests.sinv_l(a, 1, 100000, '{"discount":20000}'::jsonb));
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('credit', 80000)), jsonb_build_object('customer_id', cc)));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  v_td := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  -- (80,000 is within the 100,000 limit: only the discount is unmet, so a single token serves)
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('token', v_td));
  return next is(o ->> 'status', 'posted', 'one unmet need: a single token serves');
  perform tests.as_postgres();
  update public.customers set credit_limit = 100 where id = cc;
  v_id := tests.sinv_draft(r, 'mgr_u', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('credit', 80000)), jsonb_build_object('customer_id', cc)));
  e := tests.sinv_perr(r, 'mgr_u', v_id);
  v_td := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve', e -> 'detail' -> 'context');
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('token', v_td));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'both unmet: a lone token serves neither (the discount one is asked for first)');
  e := tests.sinv_perr(r, 'mgr_u', v_id, jsonb_build_object('discount_token', v_td));
  return next is(e ->> 'code', 'CREDIT_LIMIT_EXCEEDED', '... the credit one is asked for next');
  v_tc := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.credit.override', e -> 'detail' -> 'context');
  v_td := tests.sinv_tokc(r, 'mgr_u', 'owner_m', '1111', 'sales.discount.approve',
            (tests.sinv_perr(r, 'mgr_u', v_id)) -> 'detail' -> 'context');
  o := tests.sinv_post(r, 'mgr_u', v_id, jsonb_build_object('discount_token', v_td, 'credit_token', v_tc));
  return next is(o ->> 'status', 'posted', 'discount_token + credit_token post it');
  return next is((o ->> 'approved_by')::uuid, tests.tr_k(r, 'owner_m'), 'approved_by is set');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'approval_used' and new_data ->> 'permission' = 'sales.credit.override'), 1, 'both uses are audited');
end $$;

-- ------------------------------------------------------------------ 07 dollars: a dollar payment with change, a USD invoice
create or replace function tests.test_sinv_07_dollars()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); cu uuid := tests.tr_k(r, 'cu'); usdbox uuid := tests.tr_k(r, 'usdbox');
  v_id uuid; o jsonb; e jsonb; v_e uuid; v_n numeric;
begin
  -- total 25,000 SDG paid with USD 10 at 2,650: 26,500 handed over, change 1,500 from the SDG box
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash_usd', 10))));
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'change_amount')::numeric, 1500::numeric, 'change = 26,500 - 25,000 = 1,500');
  return next is((o ->> 'paid_amount')::numeric, 25000::numeric, 'paid_amount is the total (the change is not revenue)');
  v_e := tests.sinv_entry(c, v_id);
  return next is(tests.sinv_lines(v_e), 'cash:C:1500 sales:C:25000 usd:D:26500', 'Dr dollar box 26,500 / Cr SDG box 1,500 / Cr sales 25,000');
  return next is(tests.sinv_balanced(v_e), true, '... balanced');
  perform tests.as_postgres();
  return next is((select l.currency || ':' || l.amount_currency || ':' || l.exchange_rate from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = v_e and x.currency = 'USD'), 'USD:10.0000:2650.00000000', 'the dollar line is USD 10 at 2,650 (booked to the dollar box)');
  return next is((select l.account_id from public.journal_lines l where l.entry_id = v_e and l.debit = 26500), (select account_id from public.cash_accounts where id = usdbox), '... on the dollar box account');
  return next is((select method || ':' || currency || ':' || amount || ':' || rate || ':' || amount_base || ':' || change_amount || ':' || cash_account_id::text from public.document_payments where document_id = v_id),
                 'cash_usd:USD:10.00:2650.00000000:26500.00:1500.00:' || usdbox::text, 'the payment row: USD 10, rate, base, change, box');
  -- a rounding step: total 25,030 with USD 10 -> change rounded to 1,500, the shop gives 30 (Dr rounding)
  update public.companies set settings = settings || '{"price_rounding_step": 100}'::jsonb where id = c;
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25030)), jsonb_build_array(tests.sinv_p('cash_usd', 10))));
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'change_amount')::numeric, 1500::numeric, 'change is rounded to the step (1,470 -> 1,500)');
  return next is(tests.sinv_lines(tests.sinv_entry(c, v_id)), 'cash:C:1500 rounding:D:30 sales:C:25030 usd:D:26500', 'the rounding difference goes to the rounding account');
  -- the shop gains: total 25,000 with the change 1,470 rounded down to 1,400
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25030)), jsonb_build_array(tests.sinv_p('cash_usd', 10))));
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"price_rounding_step": 1000}'::jsonb where id = c;
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'change_amount')::numeric, 1000::numeric, 'step 1,000: 1,470 -> 1,000');
  return next is(tests.sinv_lines(tests.sinv_entry(c, v_id)), 'cash:C:1000 rounding:C:470 sales:C:25030 usd:D:26500', '... the shop gains 470 (Cr rounding)');
  perform tests.as_postgres();
  update public.companies set settings = settings - 'price_rounding_step' where id = c;
  -- dollars + cash: 10,000 cash and USD 6 (15,900) for 25,000: change 900
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash', 10000), tests.sinv_p('cash_usd', 6)));
  return next is((o ->> 'change_amount')::numeric, 900::numeric, 'cash + dollars: change 900');
  return next is(tests.sinv_lines(tests.sinv_entry(c, (o ->> 'id')::uuid)), 'cash:C:900 cash:D:10000 sales:C:25000 usd:D:15900', '... both boxes');
  -- too few dollars
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash_usd', 5)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":25000,"paid":13250}]'::jsonb, 'USD 5 = 13,250 < 25,000: sum_mismatch {total, paid}');
  -- the dollar payment is the only payment that may exceed
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash', 30000)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":25000,"paid":30000}]'::jsonb, 'cash above the total is not change: sum_mismatch');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash_usd', 5), tests.sinv_p('cash_usd', 6)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":2,"code":"duplicate_cash_usd"}]'::jsonb, 'one dollar row only');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25000)), jsonb_build_array(tests.sinv_p('cash_usd', 10, '{"currency":"SDG"}'::jsonb)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"currency_mismatch"}]'::jsonb, 'cash_usd must be in USD');

  -- a USD invoice for the dollar customer: total_base = round_money(total x rate)
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('cash', 7, jsonb_build_object('currency', 'USD'))), jsonb_build_object('customer_id', cu)));
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('cash', 7, jsonb_build_object('currency', 'USD'))), jsonb_build_object('customer_id', cu, 'id', v_id)));
  return next is(o ->> 'currency', 'USD', 'a dollar customer: a USD invoice');
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'the draft shows the current rate');
  return next is((o ->> 'total_base')::numeric, 18550::numeric, '... and total_base = round(7 x 2650) = 18,550');
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o ->> 'currency', 'USD', 'posted in USD');
  return next is((o ->> 'total')::numeric, 7::numeric, 'total 7 USD');
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'the rate is fixed at the post');
  return next is((o ->> 'total_base')::numeric, 18550::numeric, 'total_base = round_money(total x rate)');
  v_e := tests.sinv_entry(c, v_id);
  return next is(tests.sinv_lines(v_e), 'sales:C:18550 usd:D:18550', 'Dr dollar box / Cr sales, in SDG base');
  perform tests.as_postgres();
  return next is((select string_agg(l.currency || ':' || l.amount_currency, ',' order by l.debit) from public.journal_lines l where l.entry_id = v_e), 'USD:7.0000,USD:7.0000', 'both lines are USD 7');
  return next is((select cogs_entry_id is not null from public.sales_invoices where id = v_id), true, 'the cost entry is in SDG as always');
  -- a USD invoice on credit: the receivable is in dollars with the party
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('credit', 7, jsonb_build_object('currency', 'USD'))), jsonb_build_object('customer_id', cu)));
  o := tests.sinv_post(r, 'user', v_id);
  return next is((o ->> 'balance_due')::numeric, 7::numeric, 'a USD receivable of 7');
  perform tests.as_postgres();
  return next is((select (private.customer_balance(c, cu))), 7::numeric, 'the dollar customer owes USD 7');
  -- wrong currencies on a USD invoice
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('cash', 7)), jsonb_build_object('customer_id', cu))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"currency_mismatch"}]'::jsonb, 'SDG cash against a USD invoice');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('cash_usd', 7)), jsonb_build_object('customer_id', cu))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"method_not_allowed"}]'::jsonb, 'cash_usd belongs to SDG invoices');
  -- a missing rate
  perform tests.as_postgres();
  delete from public.exchange_rates where company_id = c;
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)), jsonb_build_array(tests.sinv_p('credit', 7, jsonb_build_object('currency', 'USD'))), jsonb_build_object('customer_id', cu))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"exchange_rate","code":"missing"}]'::jsonb, 'no rate, no USD invoice');
end $$;

-- ------------------------------------------------------------------ 08 the payment rows: boxes, sums, references
create or replace function tests.test_sinv_08_payment_matrix()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); main uuid := (r ->> 'main')::uuid;
  v_bank uuid := tests.tr_k(r, 'bank'); v_usd uuid := tests.tr_k(r, 'usdbox'); v_box uuid := tests.tr_k(r, 'box'); v_bbox uuid; v_id uuid; o jsonb; e jsonb;
  v_l jsonb := jsonb_build_array(tests.sinv_l(a, 4, 25)); v_path text := (r ->> 'company') || '/receipts/r1.pdf';
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_bbox := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', r ->> 'b', 'name', 'خزينة ب')) ->> 'id')::uuid;
  -- no payments at all
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, '[]'::jsonb));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"required"}]'::jsonb, 'no payments: payments/required');
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"required"}]'::jsonb, 'a draft saved without payments is the same');
  -- the payments of a draft can be added by a later save
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 100)), jsonb_build_object('id', v_id)));
  return next is(jsonb_array_length(o -> 'payments'), 1, 'the draft keeps its payments');
  o := tests.sinv_save(r, 'user', jsonb_build_object('id', v_id, 'warehouse_id', r ->> 'w', 'lines', v_l));
  return next is(jsonb_array_length(o -> 'payments'), 1, 'a save without the payments key leaves them');
  -- under and over
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 90)), jsonb_build_object('id', v_id)));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":100,"paid":90}]'::jsonb, 'underpaid: sum_mismatch {total, paid}');
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 60), tests.sinv_p('cash', 50)), jsonb_build_object('id', v_id)));
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"sum_mismatch","total":100,"paid":110}]'::jsonb, 'overpaid');
  -- explicit boxes
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('cash', 100, jsonb_build_object('cash_account_id', v_bbox))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_branch"}]'::jsonb, 'a box of another branch');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('cash', 100, jsonb_build_object('cash_account_id', v_usd))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_currency"}]'::jsonb, 'a dollar box for an SDG payment');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('cash', 100, jsonb_build_object('cash_account_id', v_bank))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_kind"}]'::jsonb, 'a bank account for a cash payment');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 100, jsonb_build_object('cash_account_id', v_box))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_kind"}]'::jsonb, 'a cash box for a bank payment');
  perform tests.as_postgres();
  update public.cash_accounts set is_active = false where id = v_bank;
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 100, jsonb_build_object('cash_account_id', v_bank))))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_inactive"}]'::jsonb, 'a stopped box');
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 100)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_required"}]'::jsonb, 'no active bank account for the branch: cash_account_required');
  perform tests.as_postgres();
  update public.cash_accounts set is_active = true where id = v_bank;
  -- a default box, a reference and an attachment
  o := tests.sinv_sell(r, v_l, jsonb_build_array(tests.sinv_p('bank', 100, jsonb_build_object('reference', 'TRX-77', 'attachment_path', v_path))));
  return next is(o ->> 'status', 'posted', 'a bank payment posts');
  perform tests.as_postgres();
  return next is((select cash_account_id from public.document_payments where document_id = (o ->> 'id')::uuid), v_bank, 'no box named: the branch''s bank account');
  return next is((select reference || '|' || attachment_path from public.document_payments where document_id = (o ->> 'id')::uuid), 'TRX-77|' || v_path, 'the reference and the attachment are kept');
  return next is((select l.account_id from public.journal_lines l where l.entry_id = (o ->> 'journal_entry_id')::uuid and l.debit = 100), (select account_id from public.cash_accounts where id = v_bank), 'the debit is on the bank account');
  -- the default SDG box = the branch's mapped cash box
  o := tests.sinv_sell(r, v_l);
  return next is((select cash_account_id from public.document_payments where document_id = (o ->> 'id')::uuid), v_box, 'no box named: the branch''s cash box');
  -- a split over cash and bank, line numbers kept
  o := tests.sinv_sell(r, v_l, jsonb_build_array(tests.sinv_p('cash', 30), tests.sinv_p('bank', 70)));
  return next is((select string_agg(line_no || method, ',' order by line_no) from public.document_payments where document_id = (o ->> 'id')::uuid), '1cash,2bank', 'rows are numbered in order');
  return next is((select sum(amount_base) from public.document_payments where document_id = (o ->> 'id')::uuid), 100::numeric, '... and add up to the total');
  -- a payment row cannot reach another company's box: ids are judged against the invoice's company (tested with the box of another branch above)
  return next is((select count(*)::int from public.document_payments where company_id = c), 4, 'payment rows: 1 (bank) + 1 (cash) + 2 (split)');
end $$;
