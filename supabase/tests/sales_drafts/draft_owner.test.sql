-- T004 follow-ups Task 3 (S7, migration 20270113000017): a draft is replaced only by its creator or by a member who holds sales.invoice.cancel at its branch.
-- Helpers: invoices.test.sql (tests.sinv_*), invoices_quotes.test.sql (tests.sinv_q*).

-- a seller (cashier with sales.invoice.create by override, all branches) = B; the owner ('user') = A
create or replace function tests.sdo_seller(r jsonb)
returns uuid language plpgsql as $$
declare v_u uuid;
begin
  perform tests.as_postgres();
  -- no stock role holds sales.invoice.create without sales.invoice.cancel: this company lets cashiers save sales drafts (a role override)
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (tests.tr_k(r, 'company'), 'cashier', 'sales.invoice.create', true);
  v_u := tests.create_user('sdo.seller.' || gen_random_uuid()::text || '@x.test');
  perform tests.add_member(tests.tr_k(r, 'company'), v_u, 'cashier', null);
  return v_u;
end $$;

create or replace function tests.test_sdo_01_05_draft_creator_check()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('sdo01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); a_u uuid := tests.tr_k(r, 'user');
  v_b uuid := tests.sdo_seller(r); r_b jsonb := r || jsonb_build_object('seller', v_b);
  v_id uuid; v_before jsonb; v_after jsonb; e jsonb; o jsonb; v_q jsonb; v_inv uuid; v_n int;
  v_pl jsonb := tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 30)), jsonb_build_array(tests.sinv_p('cash', 60)));
  v_pl2 jsonb;
begin
  v_id := tests.sinv_draft(r, 'user', v_pl);
  v_pl2 := tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 5, 30)), jsonb_build_array(tests.sinv_p('cash', 150)), jsonb_build_object('id', v_id));
  perform tests.as_postgres();
  v_before := (select jsonb_build_object('t', total, 'p', draft_payments, 'by', created_by, 'u', updated_at, 'n', (select count(*) from public.sales_invoice_lines l where l.invoice_id = i.id))
                 from public.sales_invoices i where i.id = v_id);
  -- sdo_01: seller B (same branch, sales.invoice.create) cannot replace A's draft; nothing changes
  perform tests.as_user(v_b);
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, v_pl2));
  return next is(e, '{"code":"DRAFT_NOT_OWN","detail":null}'::jsonb, 'sdo_01: another seller gets DRAFT_NOT_OWN (no detail)');
  perform tests.as_postgres();
  v_after := (select jsonb_build_object('t', total, 'p', draft_payments, 'by', created_by, 'u', updated_at, 'n', (select count(*) from public.sales_invoice_lines l where l.invoice_id = i.id))
                from public.sales_invoices i where i.id = v_id);
  return next is(v_after, v_before, 'sdo_01: the draft, its lines and its payments are unchanged');
  -- sdo_02: A re-saves their own draft
  o := tests.sinv_save(r, 'user', v_pl2);
  return next is(o ->> 'total', '150.00', 'sdo_02: the creator replaces their own draft');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_invoice_save_draft' and record_id = v_id and (new_data ? 'taken_over_from')), 0, 'sdo_02: no take-over in the audit');
  -- sdo_03: the branch manager (all branches) re-saves A's draft, audited with taken_over_from
  o := tests.sinv_save(r, 'mgr_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 3, 30)), null, jsonb_build_object('id', v_id)));
  return next is(o ->> 'total', '90.00', 'sdo_03: a branch manager replaces another member''s draft');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_invoice_save_draft' and record_id = v_id
                     and new_data ->> 'taken_over_from' = a_u::text), 1, 'sdo_03: the audit event names the creator (taken_over_from)');
  return next is((select created_by from public.sales_invoices where id = v_id), a_u, 'sdo_03: the draft is still the creator''s');
  -- sdo_04: a manager of ANOTHER branch (bm_u, branch B only) gets BRANCH_OUT_OF_SCOPE, not DRAFT_NOT_OWN
  e := tests.sinv_serr(r, 'bm_u', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('id', v_id)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'sdo_04: a manager of another branch: BRANCH_OUT_OF_SCOPE');
  -- unknown id is still NOT_FOUND before anything else
  perform tests.as_user(v_b);
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('id', gen_random_uuid()))));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown draft is NOT_FOUND');
  -- the creation replay stays DUPLICATE for another user
  perform tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('request_id', '11111111-1111-4111-8111-111111111111')));
  perform tests.as_user(v_b);
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('request_id', '11111111-1111-4111-8111-111111111111'))));
  return next is(e ->> 'code', 'DUPLICATE', 'the creation replay by another user stays DUPLICATE');
  -- DRAFT_NOT_OWN comes before DOCUMENT_NOT_DRAFT: B on A's POSTED invoice is refused as not own
  o := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 30)));
  perform tests.as_user(v_b);
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('id', o ->> 'id'))));
  return next is(e, '{"code":"DRAFT_NOT_OWN","detail":null}'::jsonb, 'check order: another seller on a POSTED invoice gets DRAFT_NOT_OWN, before DOCUMENT_NOT_DRAFT');
  -- the creator on the posted invoice reaches DOCUMENT_NOT_DRAFT
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 30)), null, jsonb_build_object('id', o ->> 'id')));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'the creator on a posted invoice: DOCUMENT_NOT_DRAFT');
  -- sdo_05: a draft made by sales_quote_to_invoice as A is A's: B is refused
  v_q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), '{}'::jsonb));
  perform tests.as_user(a_u);
  v_inv := public.sales_quote_to_invoice(c, (v_q ->> 'id')::uuid);
  perform tests.as_user(v_b);
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('id', v_inv))));
  return next is(e ->> 'code', 'DRAFT_NOT_OWN', 'sdo_05: a draft converted from a quote by A: B gets DRAFT_NOT_OWN');
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), null, jsonb_build_object('id', v_inv)));
  return next is(o ->> 'status', 'draft', 'sdo_05: A continues it');
end $$;
