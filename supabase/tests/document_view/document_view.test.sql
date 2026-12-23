-- Migration 20270122000013 (T8-5): document_view, the member's view of a document, is what the document's share link shows; for exactly those who may
-- make that link. Every comparison below is of the two real functions: the member's as `authenticated`, the link's as `anon`.
-- Helpers: seller_snapshot (tests.ssn_*), party_snapshot (tests.psn_*), share_identity (tests.sbi_*), share_statement (tests.sst_*),
-- purchases_orders (tests.po_*); helpers.test.sql here (tests.dvw, tests.dvw_link). The payslip: ../document_view_hr.

-- the fixture: every kind of document the six types have, {name: [type, id]}, in the main branch (`*_b`: branch B)
create or replace function tests.dvw_docs(r jsonb)
returns jsonb language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); cu uuid := tests.psn_cust(r, 'شركة النيل'); cu2 uuid := tests.psn_cust(r, 'عميل ثان'); d jsonb := '{}'::jsonb;
  v uuid; v_ref uuid; l jsonb; o jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  l := jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 2, 500), tests.sinv_l(tests.tr_k(r, 'bi'), 1, 300));
  v := tests.sinv_draft(r, 'user', tests.sinv_pl(r, l, jsonb_build_array(tests.sinv_p('cash', 200), tests.sinv_p('credit', 1100)), jsonb_build_object('customer_id', cu, 'notes', 'ملاحظة')));
  perform tests.sinv_post(r, 'user', v);
  d := d || jsonb_build_object('invoice', jsonb_build_array('sales_invoice', v));
  d := d || jsonb_build_object('walk_in', jsonb_build_array('sales_invoice', tests.sbi_sell(r, tests.tr_k(r, 'cash_cust'), 'cash')));
  v := tests.sbi_sell(r, cu2);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_invoice_cancel(c, v, 'خطأ');
  d := d || jsonb_build_object('cancelled', jsonb_build_array('sales_invoice', v));
  d := d || jsonb_build_object('invoice_b', jsonb_build_array('sales_invoice', tests.sst_sell(r, cu, 450, 'wb')));
  v := tests.sbi_sell(r, cu2);
  d := d || jsonb_build_object('returned', jsonb_build_array('sales_invoice', v), 'return', jsonb_build_array('sales_return', tests.ssn_return(r, v)));
  o := jsonb_build_object('customer_id', cu);
  d := d || jsonb_build_object('quote_draft', jsonb_build_array('sales_quote', tests.sinv_qsave(r, 'user', tests.sinv_qp(r, l, o)) ->> 'id'),
                               'quote_sent', jsonb_build_array('sales_quote', tests.sinv_qsave(r, 'user', tests.sinv_qp(r, l, o || '{"status":"sent"}')) ->> 'id'));
  o := jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3), tests.po_l(tests.tr_k(r, 'bi'), 2));
  d := d || jsonb_build_object('order_draft', jsonb_build_array('purchase_order', tests.po_new_order(r, 'user', 'w', 's1', o) ->> 'id'),
                               'order_sent', jsonb_build_array('purchase_order', tests.po_new_order(r, 'user', 'w', 's1', o, '{"status":"sent"}') ->> 'id'));
  -- one that settles both branches' invoices and leaves a part on account; one that settles a debt named by itself
  d := d || jsonb_build_object('receipt', jsonb_build_array('customer_receipt', tests.sst_receipt(r, cu, 2000)));
  perform tests.as_user(tests.tr_k(r, 'user'));   -- a payment to him: a debt a receipt can name
  v_ref := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'amount', 250, 'party_type', 'customer', 'party_id', cu2)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_ref);
  perform tests.as_postgres();
  select l2.id into v_ref from public.vouchers x join public.journal_lines l2 on l2.entry_id = x.journal_entry_id and l2.party_type = 'customer' where x.id = v_ref;
  d := d || jsonb_build_object('receipt_debit', jsonb_build_array('customer_receipt',
              tests.srcp_post(r, 'user', tests.srcp_pl(r, cu2, 100, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('debit_id', v_ref, 'amount', 100))))) ->> 'id'));
  perform tests.as_postgres();
  return d;
end $$;

-- the fixture's company with stock in both branches
create or replace function tests.dvw_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.po_new(p_email);
begin
  perform tests.tr_stock(r, 'wb', 'a', 50, 10);
  perform tests.as_postgres();
  return r;
end $$;

-- ------------------------------------------------------------------ 01 every type and state: the two answers are one
create or replace function tests.test_dvw_01_same_as_the_link()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('dvw01@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); d jsonb := tests.dvw_docs(r); k text; m jsonb; l jsonb; t text;
begin
  for k in select x from jsonb_object_keys(d) x order by 1 loop
    m := tests.dvw(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid);
    l := tests.dvw_link(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid);
    return next ok(m ? 'ok' and m -> 'ok' ->> 'type' = d -> k ->> 0, 'dvw_01: ' || k || ': the owner reads it');
    return next is(m, l, 'dvw_01: ' || k || ': ... and it is what its link shows');
  end loop;
  -- what is in them, so that the comparisons above are of full papers
  m := tests.dvw(c, u, 'customer_receipt', (d -> 'receipt' ->> 1)::uuid) -> 'ok';
  return next ok(jsonb_array_length(m -> 'allocations') = 2 and (m ->> 'on_account')::numeric > 0, 'dvw_01: (the receipt settles two invoices and leaves a part on account)');
  return next is(jsonb_array_length(tests.dvw(c, u, 'customer_receipt', (d -> 'receipt_debit' ->> 1)::uuid) -> 'ok' -> 'debit_allocations'), 1, 'dvw_01: (the other names a debt)');
  m := tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) -> 'ok';
  return next is(m -> 'customer' ->> 'phone', '0912345678', 'dvw_01: the customer''s phone is on the invoice');
  return next is(jsonb_array_length(m -> 'lines') || ':' || jsonb_array_length(m -> 'payments'), '2:2', 'dvw_01: (its lines and payments)');
  return next ok(m::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-' and position('cost' in m::text) = 0, 'dvw_01: no id and no cost');
  -- a revoked link stays closed, and the member's view does not depend on it
  t := tests.ssn_share(r, 'user', 'sales_invoice', (d -> 'invoice' ->> 1)::uuid);
  perform tests.as_user(u);
  perform public.share_link_revoke(c, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid);
  return next is(tests.shr_verr(t) ->> 'code', 'NOT_FOUND', 'dvw_01: a revoked link: NOT_FOUND, as before');
  return next is(tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) -> 'ok', m, 'dvw_01: ... and the member reads the document as before');
end $$;

-- ------------------------------------------------------------------ 02 what is still owed, for a member of one branch and one named on every branch
create or replace function tests.test_dvw_02_owed_across_branches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('dvw02@x.test'); c uuid := tests.tr_k(r, 'company'); v_dep uuid; v_ret uuid; v_far uuid; x uuid; k text; u uuid; w record; m jsonb;
  us jsonb := '{}'::jsonb;
begin
  foreach k in array array['branch_manager:B', 'accountant:B', 'branch_manager:MAIN,B'] loop
    x := tests.create_user(md5(k) || '.dvw02@x.test');
    perform tests.add_member(c, x, split_part(k, ':', 1), string_to_array(split_part(k, ':', 2), ','));
    us := us || jsonb_build_object(k, x);
  end loop;
  -- a deposit first (on account), then an invoice of 800 on credit
  x := tests.psn_cust(r, 'له عربون'); perform tests.sst_receipt(r, x, 1000); v_dep := tests.sst_sell(r, x, 800, 'wb');
  -- an invoice of 500, and the whole of another one returned on credit
  x := tests.psn_cust(r, 'له مرتجع'); v_ret := tests.sst_sell(r, x, 500, 'wb'); perform tests.ssn_return(r, tests.sst_sell(r, x, 600, 'wb'));
  -- an invoice of B, 450, of which the main branch took 150
  x := tests.psn_cust(r, 'دفع في الرئيسي'); v_far := tests.sst_sell(r, x, 450, 'wb'); x := tests.sst_receipt(r, x, 150);
  for w in select * from (values ('deposit', v_dep, 800), ('return', v_ret, 500), ('main', v_far, 300)) z(n, id, owed) loop
    for k, u in select key, value::uuid from jsonb_each_text(us) order by key loop
      m := tests.dvw(c, u, 'sales_invoice', w.id);
      return next is((m -> 'ok' -> 'document' ->> 'open_amount')::numeric, w.owed::numeric, format('dvw_02: %s: %s reads what is still owed', w.n, k));
      return next is(m, tests.dvw_link(c, u, 'sales_invoice', w.id), format('dvw_02: %s: %s: ... as on the link', w.n, k));
    end loop;
  end loop;
  -- the receipt itself is the main branch's
  return next is(tests.dvw(c, (us ->> 'accountant:B')::uuid, 'customer_receipt', x) ->> 'code', 'NOT_FOUND', 'dvw_02: the other branch''s receipt is not for a member of B');
  m := tests.dvw(c, (us ->> 'branch_manager:MAIN,B')::uuid, 'customer_receipt', x);
  return next is(jsonb_array_length(m -> 'ok' -> 'allocations'), 1, 'dvw_02: a member of both reads it, with the invoice of B it settled');
end $$;

-- ------------------------------------------------------------------ 03 who: every role, in the main branch and in B, is answered as when he makes the link
create or replace function tests.test_dvw_03_every_role()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('dvw03@x.test'); c uuid := tests.tr_k(r, 'company'); d jsonb := tests.dvw_docs(r); r2 jsonb := tests.dvw_new('dvw03b@x.test');
  v_role text; v_br text; k text; u uuid; m jsonb; l jsonb; v_seen jsonb := '{}'::jsonb; v_bad text; n int := 0;
begin
  for v_role in select code from public.roles where code <> 'owner' order by 1 loop
    foreach v_br in array array['MAIN', 'B'] loop
      u := tests.create_user(v_role || '.' || lower(v_br) || '.dvw03@x.test');
      perform tests.add_member(c, u, v_role, array[v_br]);
      v_bad := null; v_seen := v_seen || jsonb_build_object(v_role || ':' || v_br, '[]'::jsonb);
      for k in select x from jsonb_object_keys(d) x order by 1 loop
        m := tests.dvw(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid);
        l := tests.dvw_link(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid);
        n := n + 1;
        if m is distinct from l then v_bad := concat_ws(' ', v_bad, k); end if;
        if m ? 'ok' then v_seen := jsonb_set(v_seen, array[v_role || ':' || v_br], (v_seen -> (v_role || ':' || v_br)) || to_jsonb(k)); end if;
      end loop;
      return next is(v_bad, null, format('dvw_03: %s of %s: the same answer, or the same refusal, as his link for every document', v_role, v_br));
    end loop;
  end loop;
  return next ok(n >= 100, 'dvw_03: (' || n || ' pairs compared)');
  return next is(v_seen -> 'cashier:MAIN', '["cancelled", "invoice", "quote_draft", "quote_sent", "return", "returned", "walk_in"]'::jsonb, 'dvw_03: a cashier: the invoices, returns and quotes of his branch, which the tables show him; no receipt, no order');
  return next is(v_seen -> 'cashier:B', '["invoice_b"]'::jsonb, 'dvw_03: ... of B: its invoice alone');
  return next is(v_seen -> 'storekeeper:MAIN', '[]'::jsonb, 'dvw_03: a storekeeper: nothing');
  return next is(v_seen -> 'hr:MAIN', '[]'::jsonb, 'dvw_03: hr: none of these');
  return next ok(v_seen -> 'accountant:MAIN' ? 'receipt' and not v_seen -> 'accountant:MAIN' ? 'invoice_b', 'dvw_03: an accountant of the main branch: its receipts, and no invoice of B');
  -- outside
  u := tests.tr_k(r2, 'user');
  return next is(tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) ->> 'code', 'NOT_A_MEMBER', 'dvw_03: the owner of another company');
  return next is(tests.dvw(tests.tr_k(r2, 'company'), u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) ->> 'code', 'NOT_FOUND', 'dvw_03: ... naming his own company: absent');
  u := tests.create_user('gone.dvw03@x.test');
  perform tests.add_member(c, u, 'accountant', null, 'suspended');
  return next is(tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) ->> 'code', 'NOT_A_MEMBER', 'dvw_03: a suspended member');
  -- the second factor; a company that may only read
  u := tests.tr_k(r, 'user');
  update public.companies set trial_ends_at = now() - interval '30 days' where id = c;
  return next ok(tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) ? 'ok', 'dvw_03: a company that may only read still prints');
  perform tests.add_mfa_factor(u);
  return next is(tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) ->> 'code', 'MFA_REQUIRED', 'dvw_03: with an authenticator and no second step: refused');
  return next is(tests.mmfa_err(u, 'aal2', format('select public.document_view(%L, %L, %L)', c, 'sales_invoice', d -> 'invoice' ->> 1)), 'ok', 'dvw_03: ... with it: read');
end $$;

-- ------------------------------------------------------------------ 05 refusals, grants, and that it leaves nothing behind
create or replace function tests.test_dvw_05_refusals_and_no_trace()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('dvw05@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); v_cust uuid := tests.psn_cust(r, 'عميل');
  v_inv uuid := tests.sbi_sell(r, v_cust); v_drf uuid; a bigint; s bigint;
begin
  v_drf := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100))));
  return next is(tests.dvw(c, u, 'sales_invoice', v_drf) -> 'detail' -> 'errors', '[{"field":"doc_id","code":"not_posted"}]'::jsonb, 'dvw_05: a draft invoice');
  return next is(tests.dvw(c, u, 'customer_statement', v_cust), '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"doc_type","code":"invalid"}]}}'::jsonb, 'dvw_05: a statement');
  return next is(tests.dvw(c, u, 'journal', v_inv) -> 'detail' -> 'errors', '[{"field":"doc_type","code":"invalid"}]'::jsonb, 'dvw_05: an unknown type');
  return next is(tests.dvw(c, u, null, null) -> 'detail' -> 'errors', '[{"field":"doc_type","code":"invalid"},{"field":"doc_id","code":"required"}]'::jsonb, 'dvw_05: nothing named');
  return next is(tests.dvw(c, u, 'sales_invoice', gen_random_uuid()), '{"code":"NOT_FOUND","detail":null}'::jsonb, 'dvw_05: an absent document');
  return next is(tests.dvw(c, u, 'sales_return', v_inv), '{"code":"NOT_FOUND","detail":null}'::jsonb, 'dvw_05: an invoice named as a return');
  select count(*) into a from audit.log;
  select count(*) into s from private.share_links;
  return next ok(tests.dvw(c, u, 'sales_invoice', v_inv) ? 'ok', 'dvw_05: (read)');
  return next is((select count(*) from audit.log) - a + (select count(*) from private.share_links) - s, 0::bigint, 'dvw_05: no link and no audit row');
  return next is((select string_agg(p.proname || ':' || p.provolatile::text || ':' || p.prosecdef::text, ' ' order by p.proname collate "C") from pg_proc p
                   where p.proname in ('document_view', 'document_view_build', 'public_document_view')),
                 'document_view:s:true document_view_build:s:true public_document_view:v:true', 'dvw_05: the member''s and the builder are stable');
  return next ok(has_function_privilege('authenticated', 'public.document_view(uuid, text, uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.document_view(uuid, text, uuid)', 'execute'), 'dvw_05: document_view: a session, never anon');
  return next ok(not has_function_privilege('authenticated', 'private.document_view_build(uuid, text, uuid)', 'execute')
                 and not has_function_privilege('anon', 'private.document_view_build(uuid, text, uuid)', 'execute')
                 and not has_function_privilege('service_role', 'private.document_view_build(uuid, text, uuid)', 'execute'), 'dvw_05: the builder: nobody');
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute')
                 and not has_function_privilege('authenticated', 'public.public_document_view(text)', 'execute'), 'dvw_05: the link''s: anon alone, as before');
end $$;
