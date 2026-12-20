-- Mizan missing fields M3: the company's legal identity on its documents (هوية الشركة على المستندات). A tax invoice names its seller: the
-- legal name, the tax number, the commercial registration and the address. Until now a company held only `name`, and invoices, receipts and the
-- public share page printed that name with the branch's address and phone.
--
-- Decisions
--   A. Nine NULLABLE text columns on public.companies: legal_name, name_en, tax_number, commercial_registration, address, city, country, phone,
--      email. Company identity, not settings: columns, never keys of companies.settings (company_update_settings does not know them; its
--      unknown-key rule refuses them there). No default, no backfill: every existing company keeps null in each, and null = not printed.
--   B. Checks (the last word for any writer; the RPC reports the same rules as {field, code:'invalid'} first). Every text column: not blank,
--      trimmed (no leading / trailing space or no-break space), no control character (C0 incl. tab and line break, DEL, C1), no line or
--      paragraph separator (U+2028, U+2029: every field is one line on paper) and no bidi override or isolate (U+202A-202E, U+2066-2069: a
--      document must print what was typed, in the order it was typed), within its length:
--      legal_name 200, name_en 200, tax_number 40, commercial_registration 60, address 500, city 100, country 100. phone: the house phone shape of
--      customers, suppliers and employees ('^[+0-9][0-9 ()+-]{3,29}$'). email: at most 254, one @ with no space around it and a dot in the
--      domain (the member_invite shape), and no control, separator or bidi character.
--   C. public.company_profile_update(p_company_id uuid, p_profile jsonb) returns jsonb - NEW, added to scripts/rpc-signatures.json.
--      Authorized with private.authorize(p_company_id, 'settings.manage') - the permission of company_update_settings (latest body
--      20270113000020) - which also refuses a company that may not write (SUBSCRIPTION_READ_ONLY: read_only, suspended, a trial or a
--      subscription past its 3 days of grace; private.company_write_allowed) and sets mizan.member_id for the audit row.
--      p_profile: an object of at least one of the nine keys; anything else = VALIDATION_FAILED {field:'profile', code:'invalid'}; an unknown key
--      = {field:<key>, code:'unknown'}. Per key: absent = unchanged; json null, or a text blank after trimming = cleared (null); a text =
--      trimmed (spaces and no-break spaces), then checked by rule B ({field, code:'invalid'}); any other json type = invalid. Every error of the
--      call is reported at once and nothing is written. The row trigger audit_companies records the change (old and new row); updated_at /
--      updated_by as company_update_settings. Result {profile:{the nine keys as stored}}.
--   D. public.public_document_view (latest body 20270120000009): the answer's `company` grows from {name} to {name, legal_name, name_en,
--      tax_number, commercial_registration, address, city, country, phone, email} (additive; `name` unchanged), for every document type. These
--      are what the company prints on its documents for its customers, suppliers and employees: nothing private (no id of any kind; the owner
--      decides what to fill). An older page reads `company.name` only, as before.
--   E. private.pos_common_json (latest body 20270113000024): the `company` object gains the same nine keys (additive). pos_bootstrap and
--      pos_delta return them through the common part (they are not redefined). An older till ignores them; a newer till facing an older
--      server or an older cached payload treats an absent key as null (src/pos/print/receipt-core.ts companyIdentity).
--   F. Reads: companies_select is unchanged (any active member reads the company row, as it reads its name and settings). The fields are
--      printed on every invoice, so the narrowest existing permission that needs them is any member who prints one.
--
-- Redefines (bodies copied verbatim from the latest earlier definition; the changes are marked "M3"):
--   * public.public_document_view(text)                     (latest earlier body: 20270120000009_hr_reports_payslip.sql)
--   * private.pos_common_json(uuid, public.pos_terminals)  (latest earlier body: 20270113000024_pos_categories.sql)
-- Creates: the nine columns and their checks; public.company_profile_update(uuid, jsonb). No new private helper, no new permission, no new
-- error code, no table, no backfill.
set local lock_timeout = '5s';

-- ================================================================ the columns (A, B)
alter table public.companies
  add column legal_name text
    constraint companies_legal_name_check check (legal_name is null or (
      char_length(legal_name) between 1 and 200 and legal_name !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and legal_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column name_en text
    constraint companies_name_en_check check (name_en is null or (
      char_length(name_en) between 1 and 200 and name_en !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and name_en !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column tax_number text
    constraint companies_tax_number_check check (tax_number is null or (
      char_length(tax_number) between 1 and 40 and tax_number !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and tax_number !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column commercial_registration text
    constraint companies_commercial_registration_check check (commercial_registration is null or (
      char_length(commercial_registration) between 1 and 60 and commercial_registration !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and commercial_registration !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column address text
    constraint companies_address_check check (address is null or (
      char_length(address) between 1 and 500 and address !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and address !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column city text
    constraint companies_city_check check (city is null or (
      char_length(city) between 1 and 100 and city !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and city !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column country text
    constraint companies_country_check check (country is null or (
      char_length(country) between 1 and 100 and country !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and country !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column phone text
    constraint companies_phone_check check (phone is null or phone ~ '^[+0-9][0-9 ()+-]{3,29}$'),
  add column email text
    constraint companies_email_check check (email is null or (
      char_length(email) <= 254 and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
      and email !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'));

comment on column public.companies.legal_name is 'M3: the registered legal name printed on documents (null = the company name is printed).';
comment on column public.companies.name_en is 'M3: the company name in English, for the English side of documents.';
comment on column public.companies.tax_number is 'M3: the seller''s tax number printed on tax invoices (null = not printed).';
comment on column public.companies.commercial_registration is 'M3: the commercial registration number printed on documents (null = not printed).';
comment on column public.companies.address is 'M3: the company''s registered address (the branch address still prints as before).';
comment on column public.companies.city is 'M3: the city of the company address.';
comment on column public.companies.country is 'M3: the country of the company address.';
comment on column public.companies.phone is 'M3: the company phone printed on documents (the branch phone still prints as before).';
comment on column public.companies.email is 'M3: the company email printed on documents.';

-- ================================================================ company_profile_update (C; new)
create or replace function public.company_profile_update(p_company_id uuid, p_profile jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_clean jsonb := '{}'::jsonb;   -- the keys sent, cleaned: a text, or json null (= clear)
  v_key text;
  v_val jsonb;
  v_txt text;
  v_max int;
  v_ok boolean;
  v_keys constant text[] := array['legal_name', 'name_en', 'tax_number', 'commercial_registration', 'address', 'city', 'country', 'phone', 'email'];
  v_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';   -- control characters (tab and line break too), line / paragraph separators, bidi overrides / isolates
  v_row public.companies%rowtype;
begin
  perform private.authorize(p_company_id, 'settings.manage');   -- the permission of company_update_settings; refuses a read-only company

  if p_profile is null or jsonb_typeof(p_profile) <> 'object' or p_profile = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'profile', 'code', 'invalid')))::text;
  end if;

  for v_key, v_val in select e.key, e.value from jsonb_each(p_profile) e order by e.key loop
    if v_key <> all (v_keys) then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
      continue;
    end if;
    if jsonb_typeof(v_val) = 'null' then
      v_clean := v_clean || jsonb_build_object(v_key, null);   -- clears the column
      continue;
    end if;
    if jsonb_typeof(v_val) <> 'string' then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      continue;
    end if;
    v_txt := regexp_replace(v_val #>> '{}', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
    if v_txt = '' then
      v_clean := v_clean || jsonb_build_object(v_key, null);   -- a blank text clears it too
      continue;
    end if;
    if v_key = 'phone' then
      v_ok := v_txt ~ '^[+0-9][0-9 ()+-]{3,29}$';
    elsif v_key = 'email' then
      v_ok := char_length(v_txt) <= 254 and v_txt ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' and v_txt !~ v_ctl;
    else
      v_max := case v_key when 'legal_name' then 200 when 'name_en' then 200 when 'tax_number' then 40 when 'commercial_registration' then 60
                          when 'address' then 500 else 100 end;   -- city, country
      v_ok := char_length(v_txt) <= v_max and v_txt !~ v_ctl;
    end if;
    if v_ok then
      v_clean := v_clean || jsonb_build_object(v_key, v_txt);
    else
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- a key not sent keeps its value; the row trigger audit_companies records the change
  update public.companies c
     set legal_name = case when v_clean ? 'legal_name' then v_clean ->> 'legal_name' else c.legal_name end,
         name_en = case when v_clean ? 'name_en' then v_clean ->> 'name_en' else c.name_en end,
         tax_number = case when v_clean ? 'tax_number' then v_clean ->> 'tax_number' else c.tax_number end,
         commercial_registration = case when v_clean ? 'commercial_registration' then v_clean ->> 'commercial_registration' else c.commercial_registration end,
         address = case when v_clean ? 'address' then v_clean ->> 'address' else c.address end,
         city = case when v_clean ? 'city' then v_clean ->> 'city' else c.city end,
         country = case when v_clean ? 'country' then v_clean ->> 'country' else c.country end,
         phone = case when v_clean ? 'phone' then v_clean ->> 'phone' else c.phone end,
         email = case when v_clean ? 'email' then v_clean ->> 'email' else c.email end,
         updated_at = now(), updated_by = auth.uid()
   where c.id = p_company_id
  returning c.* into v_row;

  return jsonb_build_object('profile', jsonb_build_object(
    'legal_name', v_row.legal_name, 'name_en', v_row.name_en, 'tax_number', v_row.tax_number,
    'commercial_registration', v_row.commercial_registration, 'address', v_row.address, 'city', v_row.city,
    'country', v_row.country, 'phone', v_row.phone, 'email', v_row.email));
end $$;
revoke all on function public.company_profile_update(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.company_profile_update(uuid, jsonb) to authenticated;

-- ================================================================ public_document_view (D; latest earlier body: 20270120000009)
create or replace function public.public_document_view(p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_link  record;
  v_rule  record;
  v_doc   jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_more  jsonb;
  v_more_key text;
  v_branch uuid;
  v_customer uuid;
  v_company jsonb;                -- M3: the company's name and legal identity (was its name, text)
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
  v_supplier uuid;                 -- PO: the supplier of a purchase order
  v_employee uuid;                 -- T5-9: the employee of a payslip
  v_out jsonb;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:public_document_view';
  if found then
    perform private.hit('tok:' || md5(p_token), v_rule.max_hits, v_rule.window_seconds);
  end if;

  select s.company_id, s.document_type, s.document_id into v_link
    from private.share_links s
   where s.token = p_token and s.revoked_at is null and (s.expires_at is null or s.expires_at > now());
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_link.document_type = 'sales_invoice' then
    select i.branch_id, i.customer_id,
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_doc
      from public.sales_invoices i
     where i.company_id = v_link.company_id and i.id = v_link.document_id and i.status <> 'draft';
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_invoice_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.invoice_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_invoice' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_return' then
    select r.branch_id, r.customer_id,
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_doc
      from public.sales_returns r
      left join public.sales_invoices oi on oi.company_id = r.company_id and oi.id = r.original_invoice_id
     where r.company_id = v_link.company_id and r.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_return_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.return_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_return' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_quote' then   -- Q: a quote of any status; no cost, no id, no member
    select q.branch_id, q.customer_id,
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_doc
      from public.sales_quotes q
      join public.companies co on co.id = q.company_id
     where q.company_id = v_link.company_id and q.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_quote_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.quote_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'purchase_order' then   -- PO (decision G): item, unit and quantity only - never a cost, never received_qty
    select o.branch_id, o.supplier_id,
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_doc
      from public.purchase_orders o
     where o.company_id = v_link.company_id and o.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.purchase_order_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.units u on u.company_id = l.company_id and u.id = l.unit_id
       where l.company_id = v_link.company_id and l.order_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): one employee's line of an approved / paid run; no id, no bank, no account
    select l.branch_id, l.employee_id,
           jsonb_build_object('number', r.number, 'month', to_char(r.month, 'YYYY-MM'), 'kind', r.kind, 'status', r.status, 'currency', 'SDG',
                              'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                              'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                              'basic', l.basic, 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'allowances', l.allowances,
                              'deductions', l.deductions, 'adjustments', l.adjustments, 'advances', l.advances, 'net', l.net,
                              'paid_amount', l.paid_amount)
      into v_branch, v_employee, v_doc
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = v_link.company_id and l.id = v_link.document_id and r.status in ('approved', 'paid');
    if found then
      -- the employee's own allowances and deductions (an employer contribution is not his pay; no account ids)
      select coalesce(jsonb_agg(jsonb_build_object('kind', x ->> 'kind', 'code', x ->> 'code', 'name_ar', x ->> 'name_ar', 'amount', (x ->> 'amount')::numeric)
                                order by case x ->> 'kind' when 'allowance' then 0 else 1 end, (x ->> 'code') collate "C"), '[]'::jsonb)
        into v_lines
        from public.payroll_lines l, jsonb_array_elements(l.components) x
       where l.company_id = v_link.company_id and l.id = v_link.document_id and x ->> 'kind' in ('allowance', 'deduction');
      v_more_key := 'adjustments';
      select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'amount', a.amount) order by a.created_at, a.id), '[]'::jsonb)
        into v_more
        from public.payroll_adjustments a
       where a.company_id = v_link.company_id and a.line_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id,
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_doc
      from public.vouchers v
      join public.cash_accounts ca on ca.company_id = v.company_id and ca.id = v.cash_account_id
     where v.company_id = v_link.company_id and v.id = v_link.document_id and v.type = 'receipt' and v.party_type = 'customer' and v.status <> 'draft';
    if found then
      v_more_key := 'allocations';
      select coalesce(jsonb_agg(jsonb_build_object('number', i.number, 'currency', a.currency, 'amount', a.amount)
                                order by i.due_date nulls last, i.invoice_date, i.posted_at, i.number collate "C"), '[]'::jsonb)
        into v_more
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
       where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'sales_invoice';
      -- N6: the earlier debts it settled by name (no id: what they are, their date, the customer's own reference of an opening line, the amount),
      -- and the part left on the customer's account (the receipt currency), so the page never calls a named settlement a credit
      v_extra := jsonb_build_object(
        'debit_allocations', (
          select coalesce(jsonb_agg(jsonb_build_object('kind', case when e.source_type = 'customer_opening' then 'opening_balance' else 'earlier_debt' end,
                                                       'date', l.entry_date, 'reference', ol.reference, 'currency', a.currency, 'amount', a.amount)
                                    order by l.entry_date, l.line_no, l.id), '[]'::jsonb)
            from public.voucher_allocations a
            join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
            join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
            left join public.customer_opening_lines ol on e.source_type = 'customer_opening' and ol.company_id = e.company_id
                                                      and ol.opening_id = e.source_id and ol.line_no = l.line_no
           where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'customer_debit'),
        'on_account', (private.customer_receipt_result(v_link.company_id, v_link.document_id) -> 'unallocated'));
    end if;
  end if;

  if v_doc is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  -- M3: the name as before, and the identity the company prints on its documents (null = not set; nothing private, no id)
  select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                            'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                            'country', c.country, 'phone', c.phone, 'email', c.email)
    into v_company from public.companies c where c.id = v_link.company_id;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', v_company,   -- M3: was jsonb_build_object('name', <name>)
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    'customer', (select jsonb_build_object('name', cu.name) from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer),
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  if v_link.document_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             || jsonb_build_object('supplier', (select jsonb_build_object('name', s.name) from public.suppliers s
                                                 where s.company_id = v_link.company_id and s.id = v_supplier));
  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = v_link.company_id and e.id = v_employee));
  end if;
  return v_out;
end $$;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;

-- ================================================================ pos_common_json (E; latest earlier body: 20270113000024)
-- what every bootstrap and delta carries in full (small): the settings, the rate, taxes, units, price lists, users, quick buttons, the open shift
create or replace function private.pos_common_json(p_company uuid, p_term public.pos_terminals)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    -- last_number (E2-I4): the highest numeric suffix of this terminal's invoices on the server (posted, or waiting in an open rejected issue); a device
    -- whose local counter was lost continues after it (it takes max(local, last_number)). 0 = none yet.
    'terminal', jsonb_build_object('id', p_term.id, 'code', p_term.code, 'name', p_term.name, 'branch_id', p_term.branch_id,
                  'last_number', greatest(
                    (select coalesce(max(substr(i.number, char_length(p_term.code) + 2)::bigint), 0) from public.sales_invoices i
                      where i.company_id = p_company and i.terminal_id = p_term.id and i.number is not null),
                    (select coalesce(max(substr(x.payload ->> 'number', char_length(p_term.code) + 2)::bigint), 0) from public.sync_issues x
                      where x.company_id = p_company and x.terminal_id = p_term.id and x.doc_type = 'invoice' and x.kind = 'rejected' and x.status = 'open'
                        and left(x.payload ->> 'number', char_length(p_term.code) + 1) = p_term.code || '-'
                        and substr(x.payload ->> 'number', char_length(p_term.code) + 2) ~ '^[0-9]{6,9}$'))),
    'company', (select jsonb_build_object('id', c.id, 'name', c.name, 'base_currency', c.base_currency, 'timezone', c.timezone,
                        'logo_path', c.logo_path,   -- T6: the object in company-logos the till keeps for offline printing (null = no logo)
                        -- M3: the legal identity the receipt prints offline (null = not set)
                        'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                        'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                        'country', c.country, 'phone', c.phone, 'email', c.email,
                        'settings', (select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb) from jsonb_each(coalesce(c.settings, '{}'::jsonb)) s
                                      where s.key in ('allow_negative_stock', 'price_rounding_step', 'scale_barcode', 'receipt', 'whatsapp_template')))
                  from public.companies c where c.id = p_company),
    'subscription_ends_at', (select coalesce(c.subscription_ends_at, c.trial_ends_at) from public.companies c where c.id = p_company),
    'branch', (select jsonb_build_object('id', b.id, 'code', b.code, 'name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone,
                       'settings', coalesce(b.settings, '{}'::jsonb))
                 from public.branches b where b.company_id = p_company and b.id = p_term.branch_id),
    'warehouse', (select jsonb_build_object('id', w.id, 'code', w.code, 'name_ar', w.name_ar) from public.warehouses w
                   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1),
    'cash_account_id', private.pos_drawer_box(p_company, p_term.branch_id),
    -- the accounts a drawer movement may name as counter_account_id (E2-I3)
    'cash_counters', (select coalesce(jsonb_agg(jsonb_build_object('account_id', x.account_id, 'kind', x.kind, 'code', x.code, 'name_ar', x.name_ar, 'name_en', x.name_en)
                                                order by x.kind, x.code collate "C"), '[]'::jsonb)
                        from private.pos_counter_accounts(p_company, p_term.branch_id, private.pos_drawer_box(p_company, p_term.branch_id)) x),
    'rates', private.pos_rates(p_company),
    'taxes', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name_ar', t.name_ar, 'rate', t.rate, 'is_inclusive', t.is_inclusive, 'is_active', t.is_active)
                                        order by t.name_ar), '[]'::jsonb) from public.taxes t where t.company_id = p_company),
    -- allows_fractions (O22 / R54): the device refuses a fraction of a whole-only unit before the sale (a quantity flag, not a cost)
    'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name_ar', u.name_ar, 'name_en', u.name_en, 'is_active', u.is_active,
                                                           'allows_fractions', u.allows_fractions) order by u.name_ar), '[]'::jsonb)
                from public.units u where u.company_id = p_company),
    'price_lists', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name_ar', l.name_ar, 'name_en', l.name_en, 'is_default', l.is_default) order by l.name_ar), '[]'::jsonb)
                      from public.price_lists l where l.company_id = p_company and l.is_active),
    'users', private.pos_users_json(p_company, p_term.branch_id),
    'quick_buttons', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'item_id', q.item_id, 'item_unit_id', q.item_unit_id, 'position', q.position, 'label', q.label)
                                                order by q.position, q.id), '[]'::jsonb)
                        from public.pos_quick_buttons q where q.company_id = p_company and (q.branch_id is null or q.branch_id = p_term.branch_id)),
    -- CAT: the company's active item categories, the till's filter chips (names only)
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name_ar', g.name_ar, 'name_en', g.name_en, 'parent_id', g.parent_id)
                                             order by g.name_ar, g.id), '[]'::jsonb)
                     from public.item_categories g where g.company_id = p_company and g.is_active),
    'open_shift', (select jsonb_build_object('id', s.id, 'opened_at', s.opened_at, 'opening_cash', s.opening_cash, 'cashier_member_id', s.cashier_member_id)
                     from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open'));
$$;
revoke execute on function private.pos_common_json(uuid, public.pos_terminals) from public, anon, authenticated;
