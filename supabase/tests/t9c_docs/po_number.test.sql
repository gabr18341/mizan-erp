-- T009 PR C (migration 20270123000020): the customer's purchase order number on the sales invoice and the quote. Its paper: ../t9c_papers.
-- Fixtures: tests.po_new, tests.sinv_* (sales), tests.t9a (t9a_parties).

-- ------------------------------------------------------------------ 01 the customer's purchase order number: the invoice
create or replace function tests.test_t9c_01_po_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9c01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); pl jsonb; v jsonb; v_id uuid; bad jsonb; fp text; e jsonb;
begin
  pl := tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25)));
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl);
  v_id := (v ->> 'id')::uuid;
  return next ok(v ? 'customer_po_number' and v ->> 'customer_po_number' is null, 'an invoice without one: null');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', '  PO-٢٠٢٦/۴۵  '));
  return next is(v ->> 'customer_po_number', 'PO-2026/45', 'trimmed, its digits ASCII');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id));
  return next is(v ->> 'customer_po_number', 'PO-2026/45', 'a save that does not send it keeps it');
  foreach bad in array array[to_jsonb(repeat('x', 61)), '5', 'true', '["a"]', to_jsonb(E'a\nb'::text), to_jsonb('a' || chr(8238) || 'b')] loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', bad))), 'customer_po_number:invalid', 'refused: ' || left(bad::text, 12));
  end loop;
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || '{"customer_po":"x"}')), 'customer_po:unknown', 'an unknown key is refused as before');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', repeat('9', 60)));
  return next is(length(v ->> 'customer_po_number'), 60, 'sixty characters are taken');
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', '   '));
  return next is(v -> 'customer_po_number', 'null'::jsonb, 'blank: none');
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-1'));
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', null));
  return next is((select customer_po_number from public.sales_invoices where id = v_id), null, 'null clears it');
  perform tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-1'));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select status || ' ' || customer_po_number from public.sales_invoices where id = v_id), 'posted A-1', 'posted with it');
  return next is(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || jsonb_build_object('id', v_id, 'customer_po_number', 'A-2')) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a posted one is not edited');
  begin
    update public.sales_invoices set customer_po_number = 'A-2' where id = v_id;
    return next fail('the guard let a posted number change');
  exception when others then return next is(sqlerrm, 'DOCUMENT_NOT_DRAFT', '... nor by any other way (sales_doc_guard)'); end;
  -- two invoices of one order, and the same request twice
  pl := pl || jsonb_build_object('customer_po_number', 'A-1', 'request_id', gen_random_uuid());
  v := tests.t9a(r, 'user', 'sales_invoice_save_draft', pl);
  return next ok(v ? 'id', 'a second invoice of the same order is taken');
  return next is(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl) ->> 'id', v ->> 'id', 'the same press twice: one invoice');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_invoice_save_draft', pl || '{"customer_po_number":"A-3"}')), 'request_id:conflict', 'another number under that press: refused');
end $$;

-- ------------------------------------------------------------------ 02 the quote, and what it becomes
create or replace function tests.test_t9c_02_po_quote()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9c02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); q jsonb; v jsonb; v_id uuid; v_inv uuid;
begin
  q := jsonb_build_object('branch_id', r -> 'main', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)));
  v := tests.t9a(r, 'user', 'sales_quote_save', q || '{"customer_po_number":" طلب ١٢ "}');
  v_id := (v ->> 'id')::uuid;
  return next is(v ->> 'customer_po_number', 'طلب 12', 'a quote takes it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', q || jsonb_build_object('id', v_id)) ->> 'customer_po_number', 'طلب 12', 'a save that does not send it keeps it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'status', 'accepted')) ->> 'customer_po_number', 'طلب 12', 'a change of status keeps it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', 'PO-7')) ->> 'customer_po_number', 'PO-7', 'an accepted quote takes it without its lines');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', repeat('x', 61)))), 'customer_po_number:invalid', 'its limits');
  return next is(tests.t9a_err(tests.t9a(r, 'user', 'sales_quote_save', q || '{"po":"x"}')), 'po:unknown', 'an unknown key is refused as before');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, v_id);
  perform tests.as_postgres();
  return next is((select status || ' ' || customer_po_number from public.sales_invoices where id = v_inv), 'draft PO-7', 'the invoice made from it carries it');
  return next is(tests.t9a(r, 'user', 'sales_quote_save', jsonb_build_object('id', v_id, 'customer_po_number', 'PO-8')) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a converted quote is final');
  v := tests.t9a(r, 'user', 'sales_quote_save', q || '{"customer_po_number":""}');
  return next is(v -> 'customer_po_number', 'null'::jsonb, 'blank: none');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, (v ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((select customer_po_number from public.sales_invoices where id = v_inv), null, '... and none on the invoice');
end $$;

-- ------------------------------------------------------------------ 09 the lists' search: what the member may read, each found by a part of the number
-- 'code' of a refusal, or the numbers found, in order
create or replace function tests.t9c_find(p_user uuid, c uuid, p_type text, p_q text)
returns text language plpgsql as $$
declare v text;
begin
  if p_user is null then perform tests.as_anon(); else perform tests.as_user(p_user); end if;
  begin
    execute format('select string_agg(x.customer_po_number, '','' order by x.customer_po_number) from public.%I(%L, %L) x', p_type || '_by_po', c, p_q) into v;
  exception when others then v := sqlerrm; end;
  perform tests.as_postgres();
  return coalesce(v, '');
end $$;
create or replace function tests.test_t9c_09_search()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9c09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); o uuid := tests.tr_k(r, 'user'); r2 jsonb := tests.po_new('t9c09b@x.test');
  po text; k text; q text; rl text; u uuid; want text; got text; may boolean; v uuid;
begin
  foreach po in array array['PO-7731', 'po-50%_x', 'طلب 77 أ', 'a\b'] loop
    perform tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))) || jsonb_build_object('customer_po_number', po));
    perform tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 25))) || jsonb_build_object('customer_po_number', po));
  end loop;
  perform tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));  -- without one
  foreach k in array array['sales_invoices', 'sales_quotes'] loop
    return next is(tests.t9c_find(o, c, k, 'po-77'), 'PO-7731', k || ': a part, any case');
    return next is(tests.t9c_find(o, c, k, ' ٧٧ '), 'PO-7731,طلب 77 أ', '... its digits as they are typed, two characters');
    return next is(tests.t9c_find(o, c, k, '%'), 'po-50%_x', '... a percent sign is itself');
    return next is(tests.t9c_find(o, c, k, '_'), 'po-50%_x', '... an underscore too');
    return next is(tests.t9c_find(o, c, k, '\'), 'a\b', '... and a backslash');
    return next is(tests.t9c_find(o, c, k, 'nothing'), '', '... none: no rows');
    foreach q in array array['', '   ', repeat('x', 61)] loop return next is(tests.t9c_find(o, c, k, q), 'VALIDATION_FAILED', '... refused: ' || left(q, 5)); end loop;
    return next is(tests.t9c_find(tests.tr_k(r2, 'user'), c, k, '77'), 'NOT_A_MEMBER', '... another company''s owner');
    return next is(tests.t9c_find(tests.tr_k(r2, 'user'), tests.tr_k(r2, 'company'), k, '77'), '', '... finds nothing of it in his own');
    return next ok(tests.t9c_find(null, c, k, '77') like 'permission denied%', '... no session');
    return next is(tests.t9c_find(tests.tr_k(r, 'bm_u'), c, k, '77'), '', '... the manager of another branch finds none of this one');
    -- every role finds what the table's own policy lets it read
    foreach rl in array array['branch_manager', 'cashier', 'storekeeper', 'accountant', 'external_accountant', 'hr'] loop
      select m.user_id into u from public.company_members m where m.company_id = c and m.role = rl and m.all_branches limit 1;
      if u is null then u := tests.create_user(rl || '.t9c09@x.test'); perform tests.add_member(c, u, rl, null); end if;
      perform tests.as_user(u);
      execute format('select string_agg(customer_po_number, '','' order by customer_po_number) from public.%I where company_id = %L and customer_po_number ilike %L', k, c, '%77%') into want;
      perform tests.as_postgres();
      select bool_or(private.role_grants(c, rl, p)) into may from unnest(case k when 'sales_quotes' then array['sales.invoice.create', 'sales.invoice.post', 'pos.use', 'reports.profit.view']
        else array['sales.invoice.create', 'sales.invoice.post', 'sales.invoice.cancel', 'sales.receipt.post', 'pos.use', 'reports.profit.view'] end) p;
      got := tests.t9c_find(u, c, k, '77');
      return next is(got, case when may then want else 'INSUFFICIENT_PERMISSION' end, '... ' || rl || ': as the policy');
      return next is(want is not null, may, '... ' || rl || ' (the policy itself)');
    end loop;
  end loop;
  -- each permission that opens a document's search opens it on its own, and nothing else does (made for this test: a role with that one permission)
  u := tests.create_user('one.t9c09@x.test'); perform tests.add_member(c, u, 'hr', null);
  foreach k in array array['sales_invoices', 'sales_quotes'] loop
    foreach po in array array['sales.invoice.create', 'sales.invoice.post', 'sales.invoice.cancel', 'sales.receipt.post', 'pos.use', 'reports.profit.view', 'sales.customers.view'] loop
      delete from public.role_permissions where role_code = 'hr';
      insert into public.role_permissions (role_code, permission) values ('hr', po);
      may := po in ('sales.invoice.create', 'sales.invoice.post', 'pos.use', 'reports.profit.view') or (k = 'sales_invoices' and po in ('sales.invoice.cancel', 'sales.receipt.post'));
      return next is(tests.t9c_find(u, c, k, '7731'), case when may then 'PO-7731' else 'INSUFFICIENT_PERMISSION' end, k || ': with ' || po || ' alone');
    end loop;
  end loop;
  -- a company whose subscription ended reads, so it searches
  update public.companies set status = 'read_only', subscription_ends_at = now() - interval '20 days' where id = c;
  return next is(private.company_write_allowed(c), false, 'the subscription has ended: nothing is written');
  foreach k in array array['sales_invoices', 'sales_quotes'] loop
    return next is(tests.t9c_find(o, c, k, '7731'), 'PO-7731', k || ': ... and still searched');
  end loop;
  u := tests.tr_k(r, 'mgr_u');
  if u is not null then
    perform tests.add_mfa_factor(u);
    return next is(tests.t9c_find(u, c, 'sales_invoices', '77'), 'MFA_REQUIRED', 'a two-step account from a one-step session');
  end if;
  return next is((select count(*)::int from pg_indexes where indexname in ('sales_invoices_customer_po_trgm_idx', 'sales_quotes_customer_po_trgm_idx') and indexdef like '%gin_trgm_ops%'), 2, 'each by a trigram index');
end $$;
