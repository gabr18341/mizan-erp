-- T009 PR B, 10: the till knows a customer's second phone and English name (بحث نقطة البيع عن العميل بهاتفه الثاني واسمه بالإنجليزية).
-- Marks as 20270123000010.
--
-- Two additive keys of a customer in pos_bootstrap and pos_delta: phone2 and name_en (null = none), for the till's own search. An older cached till ignores
-- them. As before never the national ID, the passport number, the e-mail or the contact person.
-- A device already in use gets them for a customer when he changes, or for all of them at its weekly bootstrap: until then he is found as before.
-- Redefined (same signature, volatility, security, settings and grants): private.pos_customers_json.
set local lock_timeout = '5s';

-- ================================================================ private.pos_customers_json (latest earlier body: 20270123000002_customer_fields.sql)
create or replace function private.pos_customers_json(p_company uuid, p_branch uuid, p_since timestamptz)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name, 'phone', c.phone, 'currency', c.currency,
           'price_list_id', c.price_list_id, 'credit_limit', c.credit_limit, 'payment_terms_days', c.payment_terms_days,
           'is_cash_customer', c.is_cash_customer, 'is_active', c.is_active, 'balance', private.customer_balance(p_company, c.id),
           -- M5 (decision G): what a later receipt prints of its buyer; never the national ID, the e-mail or the contact
           'customer_type', c.customer_type, 'tax_number', c.tax_number, 'commercial_registration', c.commercial_registration/*T9-A>*/, 'whatsapp', c.whatsapp/*<T9-A*//*T9-B>*/, 'phone2', c.phone2, 'name_en', c.name_en/*<T9-B*/)
         order by c.code nulls first, c.id), '[]'::jsonb)
    from public.customers c
   where c.company_id = p_company
     and (case when p_since is null then c.is_active else c.updated_at >= p_since end)
     and (c.all_branches or exists (select 1 from public.customer_branches cb where cb.company_id = p_company and cb.customer_id = c.id and cb.branch_id = p_branch));
$$;
