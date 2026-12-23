-- T009 PR A, 3: a supplier's kind (local or imported), country, category and the credit limit the supplier gives (حقول المورد).
-- Marks as 20270123000002: a copied body without its /*T9-A>*/ ... /*<T9-A*/ parts is its latest earlier one.
--
-- Decisions
--   A. Four nullable columns: supplier_kind ('local' | 'imported'), country (an ISO 3166-1 alpha-2 code: the app names it in the reader's language and
--      offers the list), category_id (party_categories of kind supplier), credit_limit (>= 0, the supplier's currency, the customers' column type).
--   B. supplier_upsert takes the four keys: absent = unchanged, null = cleared, {field, code}: invalid; category_id not_found | inactive. A supplier made
--      local in a call that names no country, and that has none, is given Sudan.
--   C. credit_limit warns, it never refuses: no posting function reads it. What is used of it is report_ap_aging's balance, read by who may read that
--      report (what we owe is cost).
--   D. Import: supplier_kind (also «محلي» / «مستورد»), country (the code; the import page turns a country's name into it), category (by name), credit_limit;
--      a new key is in the preview only when the row has a value.
-- Redefined (same signatures, volatility, security, settings and grants): public.supplier_upsert, public.import_suppliers_validate,
--   public.import_suppliers_apply.
set local lock_timeout = '5s';

alter table public.suppliers
  add column supplier_kind text constraint suppliers_supplier_kind_check check (supplier_kind is null or supplier_kind in ('local', 'imported')),
  add column country text constraint suppliers_country_check check (country is null or country ~ '^[A-Z]{2}$'),
  add column category_id uuid,
  add column credit_limit numeric(20, 4) constraint suppliers_credit_limit_check check (credit_limit is null or credit_limit >= 0),
  add constraint suppliers_category_fk foreign key (company_id, category_id) references public.party_categories (company_id, id) on delete restrict;
create index suppliers_category_idx on public.suppliers (company_id, category_id);
comment on column public.suppliers.country is 'T009: ISO 3166-1 alpha-2.';
comment on column public.suppliers.credit_limit is 'T009: what the supplier lets the company owe, in the supplier''s currency; a notice, never a refusal.';

-- ================================================================ public.supplier_upsert (latest earlier body: 20270122000007_create_request_id.sql)
create or replace function public.supplier_upsert(p_company_id uuid, p_supplier jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.suppliers%rowtype;
  v_code text;
  v_name text;
  v_phone text;
  v_address text;
  v_currency text;
  v_terms int;
  v_notes text;
  v_active boolean;
  v_k text;
  v_n bigint;
  v_cname text;
  -- M6: the legal, contact and bank data (F), the stored bank row, the warnings (G)
  v_idk constant text[] := array['tax_number', 'commercial_registration', 'contact_name', 'email', 'bank_name', 'bank_account_no', 'iban'];
  v_id_new jsonb := '{}'::jsonb;    -- the new keys as they will be stored (only the keys sent)
  v_val text;
  v_ecode text;
  v_tax text;
  v_cr text;
  v_contact text;
  v_email text;
  v_bank public.supplier_bank%rowtype;
  v_bname text;
  v_bacc text;
  v_iban text;
  v_bank_changed boolean := false;
  v_warn jsonb := '[]'::jsonb;
  v_other record;
/*T9-A>*/  v_skind text; v_country text; v_txt text;
  v_cat uuid;
  v_limit numeric;/*<T9-A*/
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');

  if p_supplier is null or jsonb_typeof(p_supplier) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'supplier', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'supplier_upsert', p_supplier);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_supplier := p_supplier - 'request_id';
/*<rq*/

  -- ---------------------------------------------------------------- the row to change
  if coalesce(jsonb_typeof(p_supplier -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_supplier -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_supplier ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select s.* into v_cur from public.suppliers s where s.company_id = p_company_id and s.id = v_id for update of s;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
/*T9-A>*/    v_skind := v_cur.supplier_kind; v_country := v_cur.country; v_cat := v_cur.category_id; v_limit := v_cur.credit_limit;/*<T9-A*/
    v_code := v_cur.code; v_name := v_cur.name; v_phone := v_cur.phone; v_address := v_cur.address;
    v_currency := v_cur.currency; v_terms := v_cur.payment_terms_days; v_notes := v_cur.notes; v_active := v_cur.is_active;
    -- M6: the stored legal and contact data, and the bank row (locked after the supplier row: one order everywhere)
    v_tax := v_cur.tax_number; v_cr := v_cur.commercial_registration; v_contact := v_cur.contact_name; v_email := v_cur.email;
    select b.* into v_bank from public.supplier_bank b where b.company_id = p_company_id and b.supplier_id = v_id for update of b;
    v_bname := v_bank.bank_name; v_bacc := v_bank.bank_account_no; v_iban := v_bank.iban;
  else
    v_new := true;
    v_currency := 'SDG'; v_active := true;
  end if;

  -- ---------------------------------------------------------------- fields
  for v_k in select k from jsonb_object_keys(p_supplier) k loop
    if v_k not in ('id', 'code', 'name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'is_active'/*T9-A>*/, 'supplier_kind', 'country', 'category_id', 'credit_limit'/*<T9-A*/)
       and v_k <> all (v_idk) then   -- M6
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_supplier ? 'name' then
    v_name := null;
    if jsonb_typeof(p_supplier -> 'name') = 'string' then v_name := btrim(p_supplier ->> 'name'); end if;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'code' and coalesce(jsonb_typeof(p_supplier -> 'code'), 'null') <> 'null' then
    v_code := null;
    if jsonb_typeof(p_supplier -> 'code') = 'string' then v_code := btrim(p_supplier ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_supplier -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_supplier ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_supplier -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'address' then
    v_address := null;
    if jsonb_typeof(p_supplier -> 'address') = 'string' then
      v_address := nullif(btrim(p_supplier ->> 'address'), '');
      if char_length(v_address) > 500 then v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_supplier -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_supplier -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_supplier ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_supplier -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'currency' then
    if jsonb_typeof(p_supplier -> 'currency') = 'string' and (p_supplier ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_supplier ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'payment_terms_days' then
    v_terms := null;
    if jsonb_typeof(p_supplier -> 'payment_terms_days') = 'number' then
      if (p_supplier ->> 'payment_terms_days')::numeric = trunc((p_supplier ->> 'payment_terms_days')::numeric)
         and (p_supplier ->> 'payment_terms_days')::numeric between 0 and 3650 then
        v_terms := (p_supplier ->> 'payment_terms_days')::int;
      else
        v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_supplier -> 'payment_terms_days') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'is_active' then
    if jsonb_typeof(p_supplier -> 'is_active') = 'boolean' then
      v_active := (p_supplier ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
/*T9-A>*/  -- local | imported; the country as its ISO code; a local supplier whose country was never said is in Sudan
  foreach v_k in array array['supplier_kind', 'country'] loop
    continue when not p_supplier ? v_k;
    v_txt := case when jsonb_typeof(p_supplier -> v_k) = 'string' then nullif(private.trim_ws(p_supplier ->> v_k), '') end;
    if v_k = 'country' then v_txt := upper(v_txt); end if;
    if jsonb_typeof(p_supplier -> v_k) not in ('string', 'null')
       or not coalesce(case v_k when 'country' then v_txt ~ '^[A-Z]{2}$' else v_txt in ('local', 'imported') end, true) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif v_k = 'country' then
      v_country := v_txt;
    else
      v_skind := v_txt;
    end if;
  end loop;
  if v_skind = 'local' and v_country is null and p_supplier ? 'supplier_kind' and not p_supplier ? 'country' then
    v_country := 'SD';
  end if;
  -- the category: one of the company's supplier categories; a stopped one only stays where it already is
  if p_supplier ? 'category_id' then
    v_cat := null;
    if jsonb_typeof(p_supplier -> 'category_id') = 'string'
       and (p_supplier ->> 'category_id') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_cat := (p_supplier ->> 'category_id')::uuid;
      v_txt := (select case when g.is_active or g.id = v_cur.category_id then 'ok' else 'inactive' end
                  from public.party_categories g where g.company_id = p_company_id and g.kind = 'supplier' and g.id = v_cat);
      if v_txt is distinct from 'ok' then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', coalesce(v_txt, 'not_found'));
      end if;
    elsif jsonb_typeof(p_supplier -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  -- what the supplier lets the company owe, in the supplier's currency (customer_upsert's rule for credit_limit); a warning, never a refusal
  if p_supplier ? 'credit_limit' then
    v_limit := null;
    if jsonb_typeof(p_supplier -> 'credit_limit') = 'number'
       and (p_supplier ->> 'credit_limit')::numeric >= 0 and (p_supplier ->> 'credit_limit')::numeric < 10000000000000000
       and (p_supplier ->> 'credit_limit')::numeric = round((p_supplier ->> 'credit_limit')::numeric, case when v_currency = 'USD' then 4 else 2 end) then
      v_limit := (p_supplier ->> 'credit_limit')::numeric;
    elsif jsonb_typeof(p_supplier -> 'credit_limit') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'credit_limit', 'code', 'invalid');
    end if;
  end if;/*<T9-A*/
  -- M6 (F): the seven new keys - absent = unchanged; json null or a blank text = cleared; a text = cleaned and checked (C); anything else invalid
  foreach v_k in array v_idk loop
    continue when not (p_supplier ? v_k);
    v_val := null;
    v_ecode := null;
    if jsonb_typeof(p_supplier -> v_k) = 'string' then
      select x.o_value, x.o_code into v_val, v_ecode from private.supplier_identity_value(v_k, p_supplier ->> v_k) x;
    elsif jsonb_typeof(p_supplier -> v_k) <> 'null' then
      v_ecode := 'invalid';
    end if;
    if v_ecode is not null then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', v_ecode);
    else
      v_id_new := v_id_new || jsonb_build_object(v_k, v_val);
    end if;
  end loop;
  if v_id_new ? 'tax_number' then v_tax := v_id_new ->> 'tax_number'; end if;
  if v_id_new ? 'commercial_registration' then v_cr := v_id_new ->> 'commercial_registration'; end if;
  if v_id_new ? 'contact_name' then v_contact := v_id_new ->> 'contact_name'; end if;
  if v_id_new ? 'email' then v_email := v_id_new ->> 'email'; end if;
  if v_id_new ? 'bank_name' then v_bname := v_id_new ->> 'bank_name'; end if;
  if v_id_new ? 'bank_account_no' then v_bacc := v_id_new ->> 'bank_account_no'; end if;
  if v_id_new ? 'iban' then v_iban := v_id_new ->> 'iban'; end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- the currency of a supplier with ledger lines is fixed (its balance is kept in that currency)
  if not v_new and v_currency <> v_cur.currency
     and exists (select 1 from public.journal_lines l
                  where l.company_id = p_company_id and l.party_type = 'supplier' and l.party_id = v_id) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'has_entries')::text;
  end if;

  -- ---------------------------------------------------------------- code (new suppliers: the next S00001, serialized per company)
  if v_new or (p_supplier ? 'code' and coalesce(jsonb_typeof(p_supplier -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('supplier_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_supplier ? 'code') or jsonb_typeof(p_supplier -> 'code') = 'null') then
    select coalesce(max(substr(s.code, 2)::bigint), 0) + 1 into v_n
      from public.suppliers s where s.company_id = p_company_id and s.code ~* '^S[0-9]{1,15}$';
    v_code := 'S' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.suppliers s where s.company_id = p_company_id and lower(s.code) = lower(v_code)
               and s.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write (the row trigger audits it)
  begin
    if v_new then
      insert into public.suppliers (company_id, code, name, phone, address, currency, payment_terms_days, notes, is_active, created_by, updated_by,
                                    tax_number, commercial_registration, contact_name, email/*T9-A>*/, supplier_kind, country, category_id, credit_limit/*<T9-A*/)   -- M6
      values (p_company_id, v_code, v_name, v_phone, v_address, v_currency, v_terms, v_notes, v_active, auth.uid(), auth.uid(),
              v_tax, v_cr, v_contact, v_email/*T9-A>*/, v_skind, v_country, v_cat, v_limit/*<T9-A*/)                                                     -- M6
      returning id into v_id;
    else
      update public.suppliers s
         set code = v_code, name = v_name, phone = v_phone, address = v_address, currency = v_currency, payment_terms_days = v_terms,
             notes = v_notes, is_active = v_active, updated_at = now(), updated_by = auth.uid(),
             tax_number = v_tax, commercial_registration = v_cr, contact_name = v_contact, email = v_email/*T9-A>*/,
             supplier_kind = v_skind, country = v_country, category_id = v_cat, credit_limit = v_limit/*<T9-A*/   -- M6
       where s.company_id = p_company_id and s.id = v_id;
    end if;
  exception when unique_violation then
    -- fix round 1 (minor): the code index is the last word (the check above runs under the code lock, this covers any other writer)
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'suppliers_company_code_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end;

  -- M6 (D): the bank row, only when a bank key was sent and a value really changes (the stamp trigger stamps it; the row trigger audits it)
  if (v_id_new ?| array['bank_name', 'bank_account_no', 'iban'])
     and (v_bname, v_bacc, v_iban) is distinct from (v_bank.bank_name, v_bank.bank_account_no, v_bank.iban) then
    if v_bank.id is null then
      insert into public.supplier_bank (company_id, supplier_id, bank_name, bank_account_no, iban, created_by, updated_by)
      values (p_company_id, v_id, v_bname, v_bacc, v_iban, auth.uid(), auth.uid());
    else
      update public.supplier_bank b
         set bank_name = v_bname, bank_account_no = v_bacc, iban = v_iban, updated_at = now(), updated_by = auth.uid()
       where b.company_id = p_company_id and b.id = v_bank.id;
    end if;
    v_bank_changed := true;
  end if;

  -- M6 (G): a number sent in this call and held by another supplier of the company is warned, not refused (the first other one by code,
  -- and how many other suppliers hold it)
  foreach v_k in array array['tax_number', 'commercial_registration'] loop
    continue when not (v_id_new ? v_k) or private.supplier_ident_key(v_id_new ->> v_k) is null;
    if v_k = 'tax_number' then
      select s.id, s.code, s.name, count(*) over () as n into v_other from public.suppliers s
       where s.company_id = p_company_id and s.id <> v_id and s.tax_number is not null
         and private.supplier_ident_key(s.tax_number) = private.supplier_ident_key(v_tax)
       order by lower(s.code), s.id limit 1;
    else
      select s.id, s.code, s.name, count(*) over () as n into v_other from public.suppliers s
       where s.company_id = p_company_id and s.id <> v_id and s.commercial_registration is not null
         and private.supplier_ident_key(s.commercial_registration) = private.supplier_ident_key(v_cr)
       order by lower(s.code), s.id limit 1;
    end if;
    if found then
      v_warn := v_warn || jsonb_build_object('code', case v_k when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
                                             'field', v_k, 'party_id', v_other.id, 'party_code', v_other.code, 'party_name', v_other.name,
                                             'count', v_other.n);
    end if;
  end loop;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'warnings', v_warn, 'bank_changed', v_bank_changed)/*rq>*/)/*<rq*/;   -- M6: + warnings, bank_changed
end $$;

-- ================================================================ public.import_suppliers_validate (latest earlier body: 20270121000006_pur_supplier_identity.sql)
create or replace function public.import_suppliers_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_max constant int := 1000;
  v_max_open constant int := 500;   -- fix round 1 (I1): rows carrying an opening (each posts a journal entry)
  v_nopen int;
  v_have jsonb;                     -- fix round 1 (I1): the company's existing suppliers' name|phone keys, built once
  v_member uuid;
  v_all boolean;
  v_mine uuid[];
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_errs jsonb[] := '{}';
  v_prev jsonb[] := '{}';
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_txt text;
  v_name text;
  v_phone text;
  v_address text;
  v_notes text;
  v_cur text;
  v_terms int;
  v_tok text;
  v_b jsonb;
  v_bid uuid;
  v_bbad boolean;
  v_open numeric;
  v_obranch uuid;
  v_single uuid;
  v_nactive int;
  v_branches jsonb;
  v_usd boolean;
  v_seen jsonb := '{}'::jsonb;
  v_key text;
  v_n0 int;
  v_openings int := 0;
  v_valid boolean;
  -- M6 (H): the seven new columns, their cleaned values, the existing and the file's tax / registration keys, the warnings
  v_idk constant text[] := array['tax_number', 'commercial_registration', 'contact_name', 'email', 'bank_name', 'bank_account_no', 'iban'];
  v_ids jsonb;
  v_ival text;
  v_icode text;
  v_ikey text;
  v_have_id jsonb;                  -- {tax_number: {key: {id, code, name, count}}, commercial_registration: {...}}, the first holder by code
  v_seen_id jsonb := '{"tax_number": {}, "commercial_registration": {}}'::jsonb;   -- key -> the first row of the file with it
  v_rwarn jsonb;
  v_warn jsonb[] := '{}';
/*T9-A>*/  v_cats jsonb;                     -- the supplier categories by lower-case name (name_ar, else name_en): {id, a (active)}/*<T9-A*/
begin
  v_member := private.authorize(p_company_id, 'purchases.suppliers.manage', null, false);

  -- ---------------------------------------------------------------- shape (as import_customers_validate)
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id' or p_rows ? 'file_name') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_rows -> 'request_id') <> 'string' then raise exception 'x'; end if;
        perform (p_rows ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null'
       and (jsonb_typeof(p_rows -> 'file_name') <> 'string' or char_length(p_rows ->> 'file_name') > 200) then
      v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;

  -- a balance needs the opening right (asked before anything is read); at most v_max_open rows carry one (fix round 1, I1)
  select count(*)::int into v_nopen from jsonb_array_elements(v_rows) r
   where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'opening_balance') in ('string', 'number')
     and translate(private.trim_ws(r ->> 'opening_balance'), c_from, c_to) !~ '^0*(\.0*)?$';
  if v_nopen > 0 then
    perform private.authorize(p_company_id, 'accounting.opening', null, false);
  end if;
  if v_nopen > v_max_open then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_openings', 'max', v_max_open)))::text;
  end if;

  -- ---------------------------------------------------------------- reference data: the caller's scope, the branches, the USD rate
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_mine := array(select mb.branch_id from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_member order by mb.branch_id);
  select count(*)::int, (array_agg(b.id))[1] into v_nactive, v_single from public.branches b where b.company_id = p_company_id and b.is_active;
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('id', x.id, 'a', x.a, 'n', x.n)), '{}'::jsonb) into v_branches
    from (select y.k, (array_agg(y.id order by y.o, y.id))[1] as id, (array_agg(y.a order by y.o, y.id))[1] as a, count(distinct y.id) as n
            from (select lower(private.trim_ws(b.name_ar)) as k, b.id, b.is_active as a, 1 as o from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.code)), b.id, b.is_active, 2 from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.name_en)), b.id, b.is_active, 3 from public.branches b where b.company_id = p_company_id and b.name_en is not null) y
           group by y.k) x;
  v_usd := exists (select 1 from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= clock_timestamp());
  -- the duplicate key (fix round 1, I1, as import_customers 3670f0c): lower(trimmed name) | the phone's digits and + (spaces, dashes and brackets
  -- do not make another supplier); the existing suppliers' keys are read ONCE before the rows (no scan per row)
  select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have
    from (select distinct lower(private.trim_ws(s.name)) || '|' || regexp_replace(coalesce(s.phone, ''), '[^0-9+]', '', 'g') as k
            from public.suppliers s where s.company_id = p_company_id) x;
  -- M6 (H): the existing suppliers' tax / registration keys, read ONCE before the rows (the first holder of each key by code, and how
  -- many hold it)
  select jsonb_build_object(
           'tax_number', coalesce((select jsonb_object_agg(y.k, y.o) from (
              select distinct on (z.k) z.k, jsonb_build_object('id', z.id, 'code', z.code, 'name', z.name, 'count', z.n) as o
                from (select private.supplier_ident_key(s.tax_number) as k, s.id, s.code, s.name,
                             count(*) over (partition by private.supplier_ident_key(s.tax_number)) as n
                        from public.suppliers s
                       where s.company_id = p_company_id and s.tax_number is not null and private.supplier_ident_key(s.tax_number) is not null) z
               order by z.k, lower(z.code), z.id) y), '{}'::jsonb),
           'commercial_registration', coalesce((select jsonb_object_agg(y.k, y.o) from (
              select distinct on (z.k) z.k, jsonb_build_object('id', z.id, 'code', z.code, 'name', z.name, 'count', z.n) as o
                from (select private.supplier_ident_key(s.commercial_registration) as k, s.id, s.code, s.name,
                             count(*) over (partition by private.supplier_ident_key(s.commercial_registration)) as n
                        from public.suppliers s
                       where s.company_id = p_company_id and s.commercial_registration is not null
                         and private.supplier_ident_key(s.commercial_registration) is not null) z
               order by z.k, lower(z.code), z.id) y), '{}'::jsonb))
    into v_have_id;

/*T9-A>*/  select coalesce(jsonb_object_agg(x.k, x.o), '{}'::jsonb) into v_cats
    from (select distinct on (y.k) y.k, y.o
            from (select lower(private.trim_ws(g.name_ar)) as k, 1 as n, g.id, jsonb_build_object('id', g.id, 'a', g.is_active) as o
                    from public.party_categories g where g.company_id = p_company_id and g.kind = 'supplier'
                  union all
                  select lower(private.trim_ws(g.name_en)), case when g.is_active then 2 else 3 end, g.id, jsonb_build_object('id', g.id, 'a', g.is_active)
                    from public.party_categories g where g.company_id = p_company_id and g.kind = 'supplier' and g.name_en is not null) y
           order by y.k, y.n, y.id) x;/*<T9-A*/
  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_name := null; v_phone := null; v_address := null; v_notes := null; v_cur := 'SDG'; v_terms := null; v_bid := null; v_bbad := false;
    v_open := null; v_obranch := null;
    v_ids := '{}'::jsonb; v_rwarn := '[]'::jsonb;   -- M6
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'opening_balance', 'branch'/*T9-A>*/, 'supplier_kind', 'country', 'category', 'credit_limit'/*<T9-A*/)
         and v_k <> all (v_idk) then   -- M6
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      elsif jsonb_typeof(v_row -> v_k) in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
      end if;
    end loop;

    -- name
    v_name := case when jsonb_typeof(v_row -> 'name') in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'name'), '') end;
    if v_name is null then
      if coalesce(jsonb_typeof(v_row -> 'name'), 'null') not in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'required'));
      end if;
    elsif char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'invalid'));
    end if;
    -- phone
    if jsonb_typeof(v_row -> 'phone') in ('string', 'number') then
      v_phone := nullif(translate(private.trim_ws(v_row ->> 'phone'), c_from, c_to), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'phone', 'code', 'invalid'));
        v_phone := null;
      end if;
    end if;
    -- address, notes
    if jsonb_typeof(v_row -> 'address') in ('string', 'number') then
      v_address := nullif(private.trim_ws(v_row ->> 'address'), '');
      if char_length(v_address) > 500 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'address', 'code', 'invalid'));
      end if;
    end if;
    if jsonb_typeof(v_row -> 'notes') in ('string', 'number') then
      v_notes := nullif(private.trim_ws(v_row ->> 'notes'), '');
      if char_length(v_notes) > 1000 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'notes', 'code', 'invalid'));
      end if;
    end if;
    -- currency
    if jsonb_typeof(v_row -> 'currency') in ('string', 'number') then
      v_txt := nullif(upper(private.trim_ws(v_row ->> 'currency')), '');
      v_cur := case when v_txt is null or v_txt in ('SDG', 'جنيه') then 'SDG' when v_txt in ('USD', 'دولار') then 'USD' end;
      if v_cur is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;
    -- payment_terms_days
    if jsonb_typeof(v_row -> 'payment_terms_days') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'payment_terms_days'), c_from, c_to), '');
      if v_txt is not null then
        if v_txt ~ '^[0-9]{1,4}(\.0*)?$' and v_txt::numeric <= 3650 then
          v_terms := v_txt::numeric::int;
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'payment_terms_days', 'code', 'invalid'));
        end if;
      end if;
    end if;
    -- branch (of the opening balance)
    if jsonb_typeof(v_row -> 'branch') in ('string', 'number') then
      v_tok := private.trim_ws(v_row ->> 'branch');
      if v_tok <> '' then
        v_b := v_branches -> lower(v_tok);
        v_bbad := true;
        if v_b is null or (v_b ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'not_found', 'value', v_tok));
        elsif not (v_b ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'inactive', 'value', v_tok));
        elsif not v_all and not ((v_b ->> 'id')::uuid = any (v_mine)) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'out_of_scope', 'value', v_tok));
        else
          v_bbad := false;
          v_bid := (v_b ->> 'id')::uuid;
        end if;
      end if;
    end if;
    -- opening_balance (owner q1: no debit opening)
    if jsonb_typeof(v_row -> 'opening_balance') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'opening_balance'), c_from, c_to), '');
      if v_txt is null or v_txt ~ '^0*(\.0*)?$' then
        null;
      elsif v_txt ~ '^-' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'credit_not_supported'));
      elsif v_txt ~ '^[0-9]{1,12}(\.[0-9]+)?$' and v_txt::numeric < 1000000000000 and v_txt::numeric = round(v_txt::numeric, 2) then
        v_open := v_txt::numeric;
        v_obranch := coalesce(v_bid, case when not v_all and cardinality(v_mine) = 1 then v_mine[1] end, case when v_nactive = 1 then v_single end);
        if v_obranch is null and not v_bbad then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'branch_required'));
        end if;
        if v_cur = 'USD' and not v_usd then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'no_exchange_rate'));
        end if;
      else
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'invalid'));
      end if;
    end if;
    -- M6 (H): the seven new columns, the rules of supplier_upsert (private.supplier_identity_value); a number held by an existing supplier
    -- or by an earlier row of the file is a warning of this row (kept only if the row passes)
    foreach v_k in array v_idk loop
      v_ival := null; v_icode := null;
      continue when coalesce(jsonb_typeof(v_row -> v_k), 'null') not in ('string', 'number');   -- not in the row (an old file): not in its preview
      select x.o_value, x.o_code into v_ival, v_icode from private.supplier_identity_value(v_k, v_row ->> v_k) x;
      if v_icode is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', v_icode));
      end if;
      v_ids := v_ids || jsonb_build_object(v_k, v_ival);
      if v_k in ('tax_number', 'commercial_registration') then
        v_ikey := private.supplier_ident_key(v_ival);
        continue when v_ikey is null;
        if v_have_id -> v_k ? v_ikey then
          v_rwarn := v_rwarn || (jsonb_build_object('code', case v_k when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
                                                    'row', v_i, 'field', v_k, 'party_id', v_have_id -> v_k -> v_ikey -> 'id',
                                                    'party_code', v_have_id -> v_k -> v_ikey -> 'code', 'party_name', v_have_id -> v_k -> v_ikey -> 'name',
                                                    'count', v_have_id -> v_k -> v_ikey -> 'count'));
        elsif v_seen_id -> v_k ? v_ikey then
          v_rwarn := v_rwarn || (jsonb_build_object('code', case v_k when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
                                                    'row', v_i, 'field', v_k, 'first_row', (v_seen_id -> v_k ->> v_ikey)::int));
        else
          v_seen_id := jsonb_set(v_seen_id, array[v_k, v_ikey], to_jsonb(v_i));
        end if;
      end if;
    end loop;
/*T9-A>*/    -- the four further columns, supplier_upsert's rules (the kind also «محلي» / «مستورد»; the country as its ISO code; the category by its name)
    foreach v_k in array array['supplier_kind', 'country', 'category', 'credit_limit'] loop
      continue when coalesce(jsonb_typeof(v_row -> v_k), 'null') not in ('string', 'number');
      v_txt := nullif(private.trim_ws(v_row ->> v_k), '');
      continue when v_txt is null;
      v_icode := null;
      if v_k = 'supplier_kind' then
        v_txt := case when lower(v_txt) in ('local', 'محلي') then 'local' when lower(v_txt) in ('imported', 'مستورد') then 'imported' end;
        if v_txt is null then v_icode := 'invalid'; else v_ids := v_ids || jsonb_build_object(v_k, v_txt); end if;
      elsif v_k = 'country' then
        if upper(v_txt) ~ '^[A-Z]{2}$' then v_ids := v_ids || jsonb_build_object(v_k, upper(v_txt)); else v_icode := 'invalid'; end if;
      elsif v_k = 'category' then
        if (v_cats -> lower(v_txt) ->> 'a')::boolean then
          v_ids := v_ids || jsonb_build_object('category_id', v_cats -> lower(v_txt) -> 'id');
        else
          v_icode := case when v_cats ? lower(v_txt) then 'inactive' else 'not_found' end;
        end if;
      else
        v_txt := translate(v_txt, c_from, c_to);
        if v_txt ~ '^[0-9]{1,16}(\.[0-9]+)?$' and v_txt::numeric < 10000000000000000
           and v_txt::numeric = round(v_txt::numeric, case when v_cur = 'USD' then 4 else 2 end) then
          v_ids := v_ids || jsonb_build_object(v_k, v_txt::numeric);
        else
          v_icode := 'invalid';
        end if;
      end if;
      if v_icode is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', v_icode)
                                       || case when v_k = 'category' then jsonb_build_object('value', left(v_txt, 80)) else '{}'::jsonb end);
      end if;
    end loop;/*<T9-A*/
    -- the same supplier twice in the file, or already in the company
    if v_name is not null then
      v_key := lower(v_name) || '|' || regexp_replace(coalesce(v_phone, ''), '[^0-9+]', '', 'g');
      if v_seen ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'duplicate_row', 'value', (v_seen ->> v_key)::int));
      else
        v_seen := v_seen || jsonb_build_object(v_key, v_i);
        if v_have ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if cardinality(v_errs) = v_n0 then
      v_prev := array_append(v_prev, jsonb_build_object('row', v_i, 'name', v_name, 'phone', v_phone, 'address', v_address, 'currency', v_cur,
        'payment_terms_days', v_terms, 'notes', v_notes, 'opening_balance', v_open, 'opening_branch_id', v_obranch) || v_ids);   -- M6: + the new columns the row carries
      if v_open is not null then v_openings := v_openings + 1; end if;
      v_warn := v_warn || array(select jsonb_array_elements(v_rwarn));   -- M6: the warnings of a passing row
    end if;
  end loop;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors from unnest(v_errs) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;
  v_valid := jsonb_array_length(v_errors) = 0 and not v_trunc;
  return jsonb_build_object('valid', v_valid, 'errors', v_errors, 'truncated', v_trunc, 'rows', jsonb_array_length(v_rows),
    'suppliers', case when v_valid then cardinality(v_prev) else 0 end, 'openings', case when v_valid then v_openings else 0 end,
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end,
    'warnings', coalesce(to_jsonb(v_warn), '[]'::jsonb));   -- M6: the duplicate-number warnings of the passing rows (H)
end $$;

-- ================================================================ public.import_suppliers_apply (latest earlier body: 20270121000006_pur_supplier_identity.sql)
create or replace function public.import_suppliers_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_rows jsonb;
  v_req uuid;
  v_file text;
  v_md5 text;
  v_prev public.import_jobs%rowtype;
  v_val jsonb;
  v_job uuid := gen_random_uuid();
  v_p jsonb;
  v_s jsonb;
  v_sup uuid;
  v_n int := 0;
  v_open int := 0;
  v_next bigint;           -- fix round 1 (I1): the next S00001 code, read once (supplier_upsert would scan every code per row)
  v_state text;
  v_msg text;
  v_det text;
  v_detail jsonb;
  v_result jsonb;
  v_warn jsonb := '[]'::jsonb;   -- M6: supplier_upsert's warnings, with their row
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');
  -- the shape is judged by validate below; read here only what the replay needs
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' then
    v_rows := p_rows -> 'rows';
    begin
      v_req := case when jsonb_typeof(p_rows -> 'request_id') = 'string' then (p_rows ->> 'request_id')::uuid end;
    exception when others then
      v_req := null;
    end;
    v_file := case when jsonb_typeof(p_rows -> 'file_name') = 'string' and char_length(p_rows ->> 'file_name') <= 200
                   then nullif(private.trim_ws(p_rows ->> 'file_name'), '') end;
  end if;
  -- a balance needs the opening right, as a write (before the replay, so a replay never shows what the caller may not create)
  if jsonb_typeof(v_rows) = 'array'
     and exists (select 1 from jsonb_array_elements(v_rows) r
                  where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'opening_balance') in ('string', 'number')
                    and translate(private.trim_ws(r ->> 'opening_balance'), c_from, c_to) !~ '^0*(\.0*)?$') then
    perform private.authorize(p_company_id, 'accounting.opening');
  end if;

  -- ---------------------------------------------------------------- the import lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('import_suppliers:' || p_company_id::text, 0));
  if v_req is not null and jsonb_typeof(v_rows) = 'array' then
    v_md5 := md5(v_rows::text);
    select * into v_prev from public.import_jobs j where j.company_id = p_company_id and j.kind = 'suppliers' and j.client_request_id = v_req;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':import_suppliers_apply', 10, 3600);

  -- ---------------------------------------------------------------- the rows (validate: the shape, every row rule)
  v_val := public.import_suppliers_validate(p_company_id, p_rows);
  if not (v_val ->> 'valid')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_val -> 'errors', 'truncated', (v_val ->> 'truncated')::boolean)::text;
  end if;
  v_md5 := md5(v_rows::text);

  -- ---------------------------------------------------------------- write: each row through supplier_upsert, its balance through supplier_opening_set
  -- the codes: supplier_upsert's own rule (the next S00001 under the lock 'supplier_code:<company>'), read once here and passed explicitly,
  -- so supplier_upsert only probes each code's uniqueness (the code index) instead of scanning every code per row
  perform pg_advisory_xact_lock(hashtextextended('supplier_code:' || p_company_id::text, 0));
  select coalesce(max(substr(s.code, 2)::bigint), 0) into v_next
    from public.suppliers s where s.company_id = p_company_id and s.code ~* '^S[0-9]{1,15}$';
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      v_next := v_next + 1;
      v_s := public.supplier_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object('code', 'S' || lpad(v_next::text, 5, '0'),
               'name', v_p -> 'name', 'phone', v_p -> 'phone',
               'address', v_p -> 'address', 'currency', v_p -> 'currency', 'payment_terms_days', v_p -> 'payment_terms_days',
               'notes', v_p -> 'notes')
               -- M6: the seven new values (absent from an old file's preview: nothing is added)
               || jsonb_strip_nulls(jsonb_build_object('tax_number', v_p -> 'tax_number', 'commercial_registration', v_p -> 'commercial_registration',
                    'contact_name', v_p -> 'contact_name', 'email', v_p -> 'email', 'bank_name', v_p -> 'bank_name',
                    'bank_account_no', v_p -> 'bank_account_no', 'iban', v_p -> 'iban'/*T9-A>*/,
                    'supplier_kind', v_p -> 'supplier_kind', 'country', v_p -> 'country', 'category_id', v_p -> 'category_id', 'credit_limit', v_p -> 'credit_limit'/*<T9-A*/))));
      v_sup := (v_s ->> 'id')::uuid;
      v_warn := v_warn || coalesce((select jsonb_agg(w || jsonb_build_object('row', (v_p ->> 'row')::int) order by o)
                                      from jsonb_array_elements(v_s -> 'warnings') with ordinality x(w, o)), '[]'::jsonb);   -- M6
      v_n := v_n + 1;
      if coalesce(jsonb_typeof(v_p -> 'opening_balance'), 'null') <> 'null' then
        perform public.supplier_opening_set(p_company_id, jsonb_build_object(
          'request_id', md5(v_job::text || ':' || (v_p ->> 'row'))::uuid, 'supplier_id', v_sup, 'branch_id', v_p -> 'opening_branch_id',
          'lines', jsonb_build_array(jsonb_build_object('amount', v_p -> 'opening_balance'))));
        v_open := v_open + 1;
      end if;
    exception when others then
      -- the row's own refusal, with its row number; the whole import rolls back
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if v_state <> 'P0001' then
        -- fix round 1 (minor, as import_customers m5): any other error keeps its SQLSTATE (a serialization failure stays retryable) and names its row
        raise exception using errcode = v_state, message = v_msg,
          detail = jsonb_build_object('row', (v_p ->> 'row')::int, 'detail', nullif(v_det, ''))::text;
      end if;
      begin
        v_detail := coalesce(nullif(v_det, '')::jsonb, '{}'::jsonb);
        if jsonb_typeof(v_detail) <> 'object' then v_detail := jsonb_build_object('detail', v_detail); end if;
      exception when others then
        v_detail := jsonb_build_object('detail', v_det);
      end;
      raise exception using errcode = 'P0001', message = v_msg, detail = (v_detail || jsonb_build_object('row', (v_p ->> 'row')::int))::text;
    end;
  end loop;

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'suppliers', v_n, 'openings', v_open,
                                 'warnings', v_warn);   -- M6: the duplicate-number warnings (they name suppliers, never a bank value)
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'suppliers', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_suppliers_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'suppliers', v_n, 'openings', v_open));
  return v_result;
end $$;
