-- Mizan missing fields M5: a customer's type and legal data (بيانات العميل القانونية). The owner's example: the add-customer form has no
-- commercial registration field. A wholesale merchant sells to companies that have a tax number and a commercial registration, and a later
-- task prints them on the documents sold to that buyer; an individual buyer may be identified by a national ID.
--
-- Decisions
--   A. Six columns on public.customers (columns of the customer, not a table of their own: one row per customer, read with it):
--      customer_type text NOT NULL default 'individual' ('individual' | 'company'), and five NULLABLE texts: tax_number (1..40),
--      commercial_registration (1..60), national_id (1..40), contact_name (1..200), email (at most 254, the M3 shape: one @ with no space
--      around it and a dot in the domain). The texts follow M3's checks (20270121000003 B): not blank, trimmed (no leading / trailing space or
--      no-break space), no control character (C0 incl. tab and line break, DEL, C1), no line / paragraph separator and no bidi override or
--      isolate. The three numbers (tax_number, commercial_registration, national_id) are stored with their Arabic-Indic and Persian digits as
--      ASCII (fix round 1, I1: private.customer_number_text, applied by customer_upsert and the import before they check and store, as the
--      app's form does; a check on each column refuses any other digit, so whatever writes them stores the one form a search or a printer
--      reads); otherwise as typed (trimmed). The columns are new in this migration: no stored row to convert. Only the duplicate check (E)
--      compares them on a key.
--      Backfill (the one change to existing data): every existing customer gets a type - the cash customer 'individual', every other one
--      'company' (until M5 a customer was entered from the customers screen of a merchant who sells on credit; the owner's rule). The
--      column is added nullable, the marked block below fills it (the audit trigger off around it, as M2: one row image per customer would
--      say nothing), then it becomes NOT NULL with the default 'individual' (onboarding's cash customer and any other writer that names no
--      type: tests.party, a direct insert). Run again, the block updates no row (CI job db-upgrade requires UPDATE 0).
--   B. No type owns a field in the database: a tax number or a registration on an individual (a sole trader has them) and a national ID on a
--      company are accepted; nothing is required (many merchants are not registered). The forms show the fields of the chosen type: a
--      company tax number, registration and contact; an individual the national ID; and any field that already holds a value, whatever the
--      type (nothing stored is hidden). The e-mail for both.
--   C. The cash customer (عميل نقدي) stands for anyone who pays cash: it is always an individual and holds no tax number, registration or
--      national ID (check customers_cash_identity_check; customer_upsert answers IN_USE {field, reason:'cash_customer'} as for its code,
--      currency, limit, branches and active flag). Its contact and e-mail may be edited, as its name.
--   D. customer_upsert (latest earlier body 20270112000001; changes marked "M5"): the new keys go through p_customer with the RPC's own
--      rule - only the keys present change. customer_type: 'individual' | 'company' (trimmed); on a create, absent or json null = the
--      company's default, private.customer_default_type: 'company' when companies.activity_type = 'wholesale', else 'individual' (the
--      values are 'supermarket', 'wholesale', 'other'); json null on an update, or anything else = {field:'customer_type', code:'invalid'}.
--      The five texts as company_profile_update reads its texts (M3 C): json null or a blank text = cleared, a text trimmed and checked
--      ({field, code:'invalid'}), any other json type invalid; reported with the other errors, nothing written; the three numbers with their
--      digits as ASCII first (A). The branch rules are
--      unchanged: the legal data are edited like the name and phone (a branch-limited manager edits them on every customer he sees; the
--      credit terms stay as decision C of 20270112000001 says). Result {id, code, created} + customer_type (as stored) + warnings (E).
--   E. Duplicates are not refused: one company may register two accounts (two branches of one buyer, a person and his shop). When a tax
--      number or registration SENT in the call is held by another customer (compared on private.customer_identity_key: Arabic-Indic and
--      Persian digits as ASCII, Latin letters upper case, everything but A-Z and 0-9 dropped: '300-123' = '٣٠٠ ١٢٣'), the save goes through
--      and warnings carries {code:'TAX_NUMBER_IN_USE' | 'COMMERCIAL_REGISTRATION_IN_USE', field, party_id, party_code, party_name, count}
--      per field: the first holder by code and how many hold it (the app shows result warnings as ActionResult warnings). One convention
--      for the duplicate-number warnings of customers and suppliers (20270121000006 G, final fix round): the code is UPPER_SNAKE naming the
--      field, like every warning code of the repo (RATE_STALE, NEGATIVE_STOCK, employee_identity_set's ID_EXPIRED); the holder is
--      party_id / party_code / party_name / count; in an import, an earlier row of the file that has the number is first_row. Only customers the CALLER can see are compared (customers_select's rule: all branches, or a restriction row
--      on a branch the member covers), so the answer never says anything about a customer of the caller's other branches - not even that
--      one exists. Expression indexes on the key make the probe an index scan.
--   F. Import (import_customers_validate / _apply, latest earlier bodies 20270120000001; changes marked "M5"): optional columns customer_type
--      (individual / company, also «فرد» / «شركة»; blank = the company's default), tax_number, commercial_registration, national_id,
--      contact_name, email - same rules (the three numbers' digits as ASCII, A), errors {row, field, code:'invalid'} (no value echoed). The
--      preview carries them. validate's
--      'warnings' (empty until M5) carries {code, row, field, party_id, party_code, party_name, count} (code as E) for a number a visible
--      customer holds, and {code, row, field, first_row} for one an earlier row of the file holds (the first row that has it); the
--      file stays valid. apply passes the values to customer_upsert and returns validate's warnings in its live answer only: the stored job
--      result (import_jobs, read with sales.customers.manage of any branch) keeps 'warnings' [] as before (as M4), so it names no customer to
--      a manager of other branches; a replay answers []. A file without the new columns imports exactly as before (the type is the default).
--      While apply writes its rows it names its job in the transaction-local setting mizan.customer_import_apply (cleared after the rows, the
--      pattern of mizan.named_debit_voucher), and customer_upsert skips its duplicate probes then (validate has already found them; apply
--      discards customer_upsert's answer but the id) - fix round 1, m4. The setting only drops warnings, never a check.
--   G. Offline POS: private.pos_customers_json (latest earlier body 20270112000006) adds customer_type, tax_number and
--      commercial_registration to each customer (additive; pos_bootstrap and pos_delta are not redefined). Never national_id, email or
--      contact_name. An older till ignores the keys; a newer till reads an absent key as unknown. Existing customers reach a till's cache at
--      its next bootstrap, or when the customer changes (pos_delta sends customers by updated_at; the backfill does not touch updated_at).
--      Nothing printed changes in M5.
--   H. Privacy of the national ID (shared rule 9). customers is read by EVERY member of the company (customers_select: the POS and the
--      sale form look customers up), cashiers and storekeepers included, so a column readable like the others would hand every national ID
--      to every member. The narrowest existing pattern that keeps one column of a readable table back is company_members' column-level
--      SELECT (20261126234706, PIN hashes): authenticated loses its table-level SELECT on customers and gets SELECT on every column except
--      national_id (a column added to customers later must be granted explicitly). The number is read through ONE new RPC,
--      public.customer_national_id(p_company_id, p_customer_id) - added to scripts/rpc-signatures.json - with sales.customers.manage (the
--      right that writes it: a writer reads what he wrote) and the customer visible to the caller (else NOT_FOUND). It is never sent to the
--      POS (G), never on a share page (public_document_view names the customer only), never printed. audit_log_list (latest earlier body
--      20270121000004; marked "M5") still lists the row images of customers to audit.view, without the national_id key unless the caller
--      holds sales.customers.manage and sees that customer now (the default holders of audit.view - owner, accountant, external
--      accountant - all hold sales.customers.manage). The import's stored job never carries it (F).
-- New: the six columns and their checks; private.customer_default_type(uuid), private.customer_number_text(text), private.customer_identity_key(text),
-- private.customer_visible(uuid, uuid), private.customer_identity_dup(uuid, uuid, uuid, text, text) (executable by nobody but the definer
-- functions); public.customer_national_id(uuid, uuid). No new permission, no new error code, no new table.
-- Redefined (same signatures, volatility, security definer, search_path, settings and grants): public.customer_upsert,
-- public.import_customers_validate, public.import_customers_apply, private.pos_customers_json, public.audit_log_list.
set local lock_timeout = '5s';

-- ================================================================ the columns (A, C)
alter table public.customers add column customer_type text;

-- the backfill (A): one UPDATE between its own markers (CI job db-upgrade runs it again and requires UPDATE 0; the pgTAP test
-- sales_customer_identity/customer_identity.test.sql runs a copy, kept identical by scripts/__tests__/customer-type-backfill-drift.test.mjs)
alter table public.customers disable trigger audit_customers;
-- ==== BEGIN BACKFILL M5-TYPE ====
update public.customers c
   set customer_type = case when c.is_cash_customer then 'individual' else 'company' end
 where c.customer_type is null;
-- ==== END BACKFILL M5-TYPE ====
alter table public.customers enable trigger audit_customers;

alter table public.customers
  alter column customer_type set default 'individual',
  alter column customer_type set not null,
  add constraint customers_customer_type_check check (customer_type in ('individual', 'company')),
  add column tax_number text
    constraint customers_tax_number_check check (tax_number is null or (
      char_length(tax_number) between 1 and 40 and tax_number !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and tax_number !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
      and tax_number !~ '[\u0660-\u0669\u06f0-\u06f9]')),   -- fix round 1 (I1): ASCII digits only
  add column commercial_registration text
    constraint customers_commercial_registration_check check (commercial_registration is null or (
      char_length(commercial_registration) between 1 and 60 and commercial_registration !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and commercial_registration !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
      and commercial_registration !~ '[\u0660-\u0669\u06f0-\u06f9]')),   -- fix round 1 (I1): ASCII digits only
  add column national_id text
    constraint customers_national_id_check check (national_id is null or (
      char_length(national_id) between 1 and 40 and national_id !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and national_id !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
      and national_id !~ '[\u0660-\u0669\u06f0-\u06f9]')),   -- fix round 1 (I1): ASCII digits only
  add column contact_name text
    constraint customers_contact_name_check check (contact_name is null or (
      char_length(contact_name) between 1 and 200 and contact_name !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
      and contact_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column email text
    constraint customers_email_check check (email is null or (
      char_length(email) <= 254 and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
      and email !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  -- C: the cash customer is an individual without legal identifiers
  add constraint customers_cash_identity_check check (not is_cash_customer or (
    customer_type = 'individual' and tax_number is null and commercial_registration is null and national_id is null));

comment on column public.customers.customer_type is 'M5: individual | company (the cash customer is always individual).';
comment on column public.customers.tax_number is 'M5: the buyer''s tax number as typed, its digits ASCII (duplicates are warned, not refused).';
comment on column public.customers.commercial_registration is 'M5: the buyer''s commercial registration number as typed, its digits ASCII.';
comment on column public.customers.national_id is 'M5: an individual''s national ID, its digits ASCII. NOT readable through the table (column privileges): customer_national_id.';
comment on column public.customers.contact_name is 'M5: the person to deal with at a company customer.';
comment on column public.customers.email is 'M5: the customer''s e-mail.';

-- ================================================================ the national ID's privacy (H): column-level SELECT
-- every column but national_id (the company_members pattern, 20261126234706 step 3); a column added to customers later is granted explicitly
revoke select on public.customers from authenticated;
grant select (id, company_id, code, name, phone, address, price_list_id, currency, credit_limit, payment_terms_days, all_branches,
              is_cash_customer, is_active, notes, created_at, created_by, updated_at, updated_by,
              customer_type, tax_number, commercial_registration, contact_name, email)
  on public.customers to authenticated;

-- ================================================================ private helpers (D, E, H)
-- The type a new customer gets when none is sent (D): a wholesale company sells to companies, any other to individuals.
create or replace function private.customer_default_type(p_company uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select case when co.activity_type = 'wholesale' then 'company' else 'individual' end from public.companies co where co.id = p_company;
$$;
revoke execute on function private.customer_default_type(uuid) from public, anon, authenticated;

-- A customer's number as stored (A; fix round 1, I1): Arabic-Indic and Persian digits as ASCII, every other character kept (one character
-- for one: the length checks are unchanged). ONE place for customer_upsert, the import and the identity key; the app's form does the same
-- (src/features/sales/customer-model.ts checkLegalText).
create or replace function private.customer_number_text(p_text text)
returns text
language sql immutable parallel safe set search_path = ''
as $$
  select translate(p_text, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
$$;
revoke execute on function private.customer_number_text(text) from public, anon, authenticated;   -- definer functions and the indexes

-- The key two tax numbers / registrations are compared on (E): the number's digits as ASCII (customer_number_text), Latin letters upper
-- case, every other character dropped; null when nothing is left. ONE place for customer_upsert, the import and the indexes below.
create or replace function private.customer_identity_key(p_text text)
returns text
language sql immutable parallel safe set search_path = ''
as $$
  select nullif(regexp_replace(upper(private.customer_number_text(p_text)), '[^0-9A-Z]', '', 'g'), '');
$$;
revoke execute on function private.customer_identity_key(text) from public, anon, authenticated;   -- definer functions and the indexes
create index customers_tax_number_key_idx on public.customers (company_id, private.customer_identity_key(tax_number))
  where tax_number is not null;
create index customers_commercial_registration_key_idx on public.customers (company_id, private.customer_identity_key(commercial_registration))
  where commercial_registration is not null;

-- Whether the CURRENT caller can see a customer (H): customers_select's rule - open to all branches, or a restriction row on a branch the
-- member covers (private.can_access_branch). False for a customer that does not exist.
create or replace function private.customer_visible(p_company uuid, p_customer uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.customers c
                  where c.company_id = p_company and c.id = p_customer
                    and (c.all_branches
                         or exists (select 1 from public.customer_branches cb
                                     where cb.company_id = c.company_id and cb.customer_id = c.id
                                       and private.can_access_branch(cb.company_id, cb.branch_id))));
$$;
revoke execute on function private.customer_visible(uuid, uuid) from public, anon, authenticated;

-- The duplicate warning of one sent value (E): the other customers the member can see (customer_upsert's visibility rule: the member covers
-- every branch, the customer is open to all, or one of its restriction rows is on a branch of the member) whose key equals the value's.
-- {code:'TAX_NUMBER_IN_USE' | 'COMMERCIAL_REGISTRATION_IN_USE', field, party_id, party_code, party_name, count} for the first by code,
-- null when none.
create or replace function private.customer_identity_dup(p_company uuid, p_member uuid, p_self uuid, p_field text, p_value text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_key text := private.customer_identity_key(p_value);
  v_all boolean;
  v_ids uuid[];
  v_c public.customers%rowtype;
begin
  if v_key is null or p_field not in ('tax_number', 'commercial_registration') then
    return null;
  end if;
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company and m.id = p_member;
  -- one query per field, so each uses its expression index
  if p_field = 'tax_number' then
    v_ids := array(select c.id from public.customers c
                    where c.company_id = p_company and c.tax_number is not null and private.customer_identity_key(c.tax_number) = v_key
                      and c.id <> p_self
                      and (coalesce(v_all, false) or c.all_branches
                           or exists (select 1 from public.customer_branches cb
                                        join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = p_member))
                    order by c.code, c.id);
  else
    v_ids := array(select c.id from public.customers c
                    where c.company_id = p_company and c.commercial_registration is not null
                      and private.customer_identity_key(c.commercial_registration) = v_key
                      and c.id <> p_self
                      and (coalesce(v_all, false) or c.all_branches
                           or exists (select 1 from public.customer_branches cb
                                        join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = p_member))
                    order by c.code, c.id);
  end if;
  if cardinality(v_ids) = 0 then
    return null;
  end if;
  select * into v_c from public.customers c where c.company_id = p_company and c.id = v_ids[1];
  return jsonb_build_object('code', case p_field when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
                            'field', p_field, 'party_id', v_c.id, 'party_code', v_c.code, 'party_name', v_c.name, 'count', cardinality(v_ids));
end $$;
revoke execute on function private.customer_identity_dup(uuid, uuid, uuid, text, text) from public, anon, authenticated;

-- ================================================================ customer_upsert (D, E; latest earlier body: 20270112000001)
-- p_customer: {id?, code?, name, phone?, address?, price_list_id?, currency ('SDG'|'USD'), credit_limit?, payment_terms_days?,
--   branch_ids? [uuid] (empty or absent on create = all branches), notes?, is_active?,
--   M5: customer_type? ('individual'|'company'; create default = the company's), tax_number?, commercial_registration?, national_id?,
--   contact_name?, email?}.
-- Create: name required; code defaults to the next C00001 of the company. Update (id): only the keys present change, a json null clears a
-- nullable field; `branch_ids` (when present) is the complete restriction set ([] = all branches). The cash customer's flag cannot be
-- set or cleared here. Returns {id, code, created, customer_type, warnings} (M5: + customer_type, warnings [TAX_NUMBER_IN_USE | COMMERCIAL_REGISTRATION_IN_USE]).
-- Errors: VALIDATION_FAILED {errors:[{field, code}]}, DUPLICATE {field:'code'}, NOT_FOUND, BRANCH_OUT_OF_SCOPE,
-- IN_USE {field:'currency', reason:'has_entries'} (the currency of a customer with ledger lines is fixed),
-- IN_USE {field, reason:'cash_customer'} (the cash customer's code / currency / limit / branches / active flag; M5: its type, tax number,
-- registration, national ID).
create or replace function public.customer_upsert(p_company_id uuid, p_customer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_all boolean;
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.customers%rowtype;
  v_code text;
  v_name text;
  v_phone text;
  v_address text;
  v_pl uuid;
  v_currency text;
  v_limit numeric;
  v_terms int;
  v_notes text;
  v_active boolean;
  v_branches uuid[] := '{}';
  v_set_branches boolean := false;
  v_b uuid;
  v_n bigint;
  v_el jsonb;
  v_foreign uuid[] := '{}';
  -- M5: the type and the legal data
  c_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';   -- as company_profile_update (M3)
  v_type text;
  v_tax text;
  v_cr text;
  v_nid text;
  v_contact text;
  v_email text;
  v_k text;
  v_txt text;
  v_dup jsonb;
  v_warn jsonb := '[]'::jsonb;
begin
  v_member := private.authorize(p_company_id, 'sales.customers.manage');
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;

  if p_customer is null or jsonb_typeof(p_customer) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'customer', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- the row to change
  if coalesce(jsonb_typeof(p_customer -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_customer -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_customer ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- a branch-limited member sees (and so changes) only the customers open to him (decision C)
    select c.* into v_cur
      from public.customers c
     where c.company_id = p_company_id and c.id = v_id
       and (v_all or c.all_branches
            or exists (select 1 from public.customer_branches cb
                         join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                        where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = v_member))
       for update of c;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name; v_phone := v_cur.phone; v_address := v_cur.address; v_pl := v_cur.price_list_id;
    v_currency := v_cur.currency; v_limit := v_cur.credit_limit; v_terms := v_cur.payment_terms_days; v_notes := v_cur.notes;
    v_active := v_cur.is_active;
    v_type := v_cur.customer_type; v_tax := v_cur.tax_number; v_cr := v_cur.commercial_registration; v_nid := v_cur.national_id;   -- M5
    v_contact := v_cur.contact_name; v_email := v_cur.email;                                                                   -- M5
  else
    v_new := true;
    v_currency := 'SDG'; v_active := true;
  end if;

  -- ---------------------------------------------------------------- fields
  if v_new or p_customer ? 'name' then
    v_name := null;
    if jsonb_typeof(p_customer -> 'name') = 'string' then v_name := btrim(p_customer ->> 'name'); end if;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'code' and coalesce(jsonb_typeof(p_customer -> 'code'), 'null') <> 'null' then
    v_code := null;
    if jsonb_typeof(p_customer -> 'code') = 'string' then v_code := btrim(p_customer ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif not v_new and v_cur.is_cash_customer and v_code <> v_cur.code then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'code', 'reason', 'cash_customer')::text;
    end if;
  end if;
  if p_customer ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_customer -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_customer ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'address' then
    v_address := null;
    if jsonb_typeof(p_customer -> 'address') = 'string' then
      v_address := nullif(btrim(p_customer ->> 'address'), '');
      if char_length(v_address) > 500 then v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_customer -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_customer -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_customer ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_customer -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'price_list_id' then
    v_pl := null;
    if jsonb_typeof(p_customer -> 'price_list_id') = 'string' then
      begin
        v_pl := (p_customer ->> 'price_list_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
      end;
      if v_pl is not null and not exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_pl) then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
      end if;
    elsif jsonb_typeof(p_customer -> 'price_list_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'currency' then
    if jsonb_typeof(p_customer -> 'currency') = 'string' and (p_customer ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_customer ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'credit_limit' then
    v_limit := null;
    if jsonb_typeof(p_customer -> 'credit_limit') = 'number' then
      -- >= 0, < 1e16, at most 2 decimals for SDG and 4 for USD (the precision of the ledger)
      if (p_customer ->> 'credit_limit')::numeric >= 0 and (p_customer ->> 'credit_limit')::numeric < 10000000000000000
         and (p_customer ->> 'credit_limit')::numeric = round((p_customer ->> 'credit_limit')::numeric, case when v_currency = 'USD' then 4 else 2 end) then
        v_limit := (p_customer ->> 'credit_limit')::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'credit_limit', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'credit_limit') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'credit_limit', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'payment_terms_days' then
    v_terms := null;
    if jsonb_typeof(p_customer -> 'payment_terms_days') = 'number' then
      if (p_customer ->> 'payment_terms_days')::numeric = trunc((p_customer ->> 'payment_terms_days')::numeric)
         and (p_customer ->> 'payment_terms_days')::numeric between 0 and 3650 then
        v_terms := (p_customer ->> 'payment_terms_days')::int;
      else
        v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'payment_terms_days') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'is_active' then
    if jsonb_typeof(p_customer -> 'is_active') = 'boolean' then
      v_active := (p_customer ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- M5: the type, 'individual' | 'company' (trimmed); absent or json null on a create = the company's default (below); null on an update = invalid
  if p_customer ? 'customer_type' then
    if jsonb_typeof(p_customer -> 'customer_type') = 'string' and private.trim_ws(p_customer ->> 'customer_type') in ('individual', 'company') then
      v_type := private.trim_ws(p_customer ->> 'customer_type');
    elsif not (v_new and jsonb_typeof(p_customer -> 'customer_type') = 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'customer_type', 'code', 'invalid');
    end if;
  end if;
  -- M5: the legal data, each text read as company_profile_update reads it (M3 decision C): absent = unchanged; json null or a text blank after
  -- trimming = cleared; else trimmed (spaces and no-break spaces) and checked (the columns' checks: length, no control / separator / bidi
  -- character; the e-mail's shape); any other json type = invalid. Any type may hold any of them (decision B). Fix round 1 (I1): the three
  -- numbers with their Arabic-Indic and Persian digits as ASCII first (decision A), as the form sends them.
  foreach v_k in array array['tax_number', 'commercial_registration', 'national_id', 'contact_name', 'email'] loop
    continue when not p_customer ? v_k;
    v_txt := null;
    if jsonb_typeof(p_customer -> v_k) = 'string' then
      v_txt := p_customer ->> v_k;
      if v_k in ('tax_number', 'commercial_registration', 'national_id') then
        v_txt := private.customer_number_text(v_txt);
      end if;
      v_txt := nullif(regexp_replace(v_txt, '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g'), '');
      if v_txt is not null
         and not (v_txt !~ c_ctl
                  and case when v_k = 'email' then char_length(v_txt) <= 254 and v_txt ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
                           else char_length(v_txt) <= case v_k when 'commercial_registration' then 60 when 'contact_name' then 200 else 40 end end) then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
        continue;
      end if;
    elsif jsonb_typeof(p_customer -> v_k) <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      continue;
    end if;
    if v_k = 'tax_number' then v_tax := v_txt;
    elsif v_k = 'commercial_registration' then v_cr := v_txt;
    elsif v_k = 'national_id' then v_nid := v_txt;
    elsif v_k = 'contact_name' then v_contact := v_txt;
    else v_email := v_txt;
    end if;
  end loop;
  -- the restriction set: an array of distinct branch ids; [] / null = all branches
  if p_customer ? 'branch_ids' then
    v_set_branches := true;
    if jsonb_typeof(p_customer -> 'branch_ids') = 'array' then
      for v_el in select e from jsonb_array_elements(p_customer -> 'branch_ids') e loop
        begin
          if jsonb_typeof(v_el) <> 'string' then raise exception 'x'; end if;
          v_b := (v_el #>> '{}')::uuid;
          if v_b = any (v_branches) then raise exception 'x'; end if;
          v_branches := v_branches || v_b;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
          exit;
        end;
      end loop;
    elsif jsonb_typeof(p_customer -> 'branch_ids') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    end if;
  elsif v_new then
    v_set_branches := true;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- every branch must belong to the company and to the caller's scope (BRANCH_OUT_OF_SCOPE)
  foreach v_b in array v_branches loop
    perform private.authorize(p_company_id, 'sales.customers.manage', v_b);
  end loop;

  -- a branch-limited caller (decision C): a new customer defaults to his own scope; on an update he adds / removes only branches inside
  -- his scope (rows of other branches are kept untouched), cannot narrow a company-wide customer, cannot remove the last restriction,
  -- and changes credit terms only on customers whose allowed branches are all inside his scope. Refusals: BRANCH_OUT_OF_SCOPE.
  if not v_all then
    if v_new and cardinality(v_branches) = 0 then
      v_branches := array(select mb.branch_id from public.member_branches mb
                           where mb.company_id = p_company_id and mb.member_id = v_member order by mb.branch_id);
      v_set_branches := true;
    end if;
    if cardinality(v_branches) = 0 and v_new then
      raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
    end if;
    if not v_new then
      v_foreign := array(select cb.branch_id from public.customer_branches cb
                          where cb.company_id = p_company_id and cb.customer_id = v_id
                            and not exists (select 1 from public.member_branches mb
                                             where mb.company_id = cb.company_id and mb.member_id = v_member and mb.branch_id = cb.branch_id));
      if v_set_branches then
        if v_cur.all_branches and cardinality(v_branches) > 0 then
          raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';     -- narrowing a company-wide customer
        end if;
        if not v_cur.all_branches and cardinality(v_foreign) = 0 and cardinality(v_branches) = 0 then
          raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';     -- removing the last restriction
        end if;
        if v_cur.all_branches then v_set_branches := false; end if;                      -- [] on a company-wide customer: nothing to do
      end if;
      if (v_limit is distinct from v_cur.credit_limit or v_terms is distinct from v_cur.payment_terms_days
          or v_pl is distinct from v_cur.price_list_id or v_currency is distinct from v_cur.currency)
         and (v_cur.all_branches or cardinality(v_foreign) > 0) then
        raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- rules of existing customers
  if not v_new then
    if v_cur.is_cash_customer then
      if v_currency <> 'SDG' then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'cash_customer')::text;
      end if;
      if v_limit is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'credit_limit', 'reason', 'cash_customer')::text;
      end if;
      if v_set_branches and cardinality(v_branches) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'branch_ids', 'reason', 'cash_customer')::text;
      end if;
      if not v_active then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'cash_customer')::text;
      end if;
      -- M5 (decision C): the cash customer stands for anyone who pays cash: always an individual, without legal identifiers
      if v_type <> 'individual' then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'customer_type', 'reason', 'cash_customer')::text;
      end if;
      if v_tax is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'tax_number', 'reason', 'cash_customer')::text;
      end if;
      if v_cr is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'commercial_registration', 'reason', 'cash_customer')::text;
      end if;
      if v_nid is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'national_id', 'reason', 'cash_customer')::text;
      end if;
    end if;
    -- the currency of a customer with ledger lines is fixed (its balance is kept in that currency)
    if v_currency <> v_cur.currency
       and exists (select 1 from public.journal_lines l
                    where l.company_id = p_company_id and l.party_type = 'customer' and l.party_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'has_entries')::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- code (new customers: the next C00001, serialized per company)
  if v_new or (p_customer ? 'code' and coalesce(jsonb_typeof(p_customer -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('customer_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_customer ? 'code') or jsonb_typeof(p_customer -> 'code') = 'null') then
    select coalesce(max(substr(c.code, 2)::bigint), 0) + 1 into v_n
      from public.customers c where c.company_id = p_company_id and c.code ~* '^C[0-9]{1,15}$';
    v_code := 'C' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.customers c where c.company_id = p_company_id and lower(c.code) = lower(v_code)
               and c.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write
  if v_new and v_type is null then
    v_type := private.customer_default_type(p_company_id);   -- M5 (decision D): the company's default
  end if;
  if v_new then
    insert into public.customers (company_id, code, name, phone, address, price_list_id, currency, credit_limit, payment_terms_days,
                                  all_branches, is_cash_customer, is_active, notes, created_by, updated_by,
                                  customer_type, tax_number, commercial_registration, national_id, contact_name, email)   -- M5
    values (p_company_id, v_code, v_name, v_phone, v_address, v_pl, v_currency, v_limit, v_terms,
            cardinality(v_branches) = 0, false, v_active, v_notes, auth.uid(), auth.uid(),
            v_type, v_tax, v_cr, v_nid, v_contact, v_email)
    returning id into v_id;
  else
    update public.customers c
       set code = v_code, name = v_name, phone = v_phone, address = v_address, price_list_id = v_pl, currency = v_currency,
           credit_limit = v_limit, payment_terms_days = v_terms, notes = v_notes, is_active = v_active,
           customer_type = v_type, tax_number = v_tax, commercial_registration = v_cr, national_id = v_nid,   -- M5
           contact_name = v_contact, email = v_email,
           all_branches = case when v_set_branches then cardinality(v_branches) + cardinality(v_foreign) = 0 else c.all_branches end,
           updated_at = now(), updated_by = auth.uid()
     where c.company_id = p_company_id and c.id = v_id;
  end if;
  if v_set_branches then
    -- a limited caller replaces only the rows inside his scope (v_foreign are the rows of other branches, kept)
    delete from public.customer_branches cb
     where cb.company_id = p_company_id and cb.customer_id = v_id and not (cb.branch_id = any (v_branches))
       and not (cb.branch_id = any (v_foreign));
    insert into public.customer_branches (company_id, customer_id, branch_id, created_by)
    select p_company_id, v_id, b, auth.uid() from unnest(v_branches) b
    on conflict do nothing;
  end if;

  -- M5 (decision E): a tax number or registration sent here that another customer the caller can see already holds: saved all the same,
  -- with a warning naming that customer (the first by code) and how many hold it. Not while import_customers_apply writes its rows (decision
  -- F, fix round 1 m4: its validate found them already, and it keeps only the id of this answer).
  foreach v_k in array array['tax_number', 'commercial_registration'] loop
    continue when not p_customer ? v_k or coalesce(current_setting('mizan.customer_import_apply', true), '') <> '';
    v_dup := private.customer_identity_dup(p_company_id, v_member, v_id, v_k, case v_k when 'tax_number' then v_tax else v_cr end);
    if v_dup is not null then
      v_warn := v_warn || v_dup;
    end if;
  end loop;

  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'customer_type', v_type, 'warnings', v_warn);   -- M5: + customer_type, warnings
end $$;
revoke execute on function public.customer_upsert(uuid, jsonb) from public, anon;
grant execute on function public.customer_upsert(uuid, jsonb) to authenticated;

-- ================================================================ customer_national_id (H; new)
-- The one way to read a customer's national ID: sales.customers.manage (a read: allowed on a read-only company) and the customer visible to
-- the caller (customers_select's rule; else NOT_FOUND, as customer_statement). Result {customer_id, national_id} (null = none recorded).
create or replace function public.customer_national_id(p_company_id uuid, p_customer_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_nid text;
begin
  perform private.authorize(p_company_id, 'sales.customers.manage', null, false);
  if p_customer_id is null or not private.customer_visible(p_company_id, p_customer_id) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select c.national_id into v_nid from public.customers c where c.company_id = p_company_id and c.id = p_customer_id;
  return jsonb_build_object('customer_id', p_customer_id, 'national_id', v_nid);
end $$;
revoke all on function public.customer_national_id(uuid, uuid) from public, anon, authenticated;
grant execute on function public.customer_national_id(uuid, uuid) to authenticated;

-- ================================================================ import_customers_validate / _apply (F; latest earlier bodies: 20270120000001)
create or replace function public.import_customers_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_max constant int := 1000;
  v_max_open constant int := 500;   -- fix round 1 (I3): rows carrying an opening (each posts an entry)
  v_nopen int;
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
  v_t text;
  v_txt text;
  v_name text;
  v_phone text;
  v_cur text;
  v_limit numeric;
  v_terms int;
  v_bids uuid[];
  v_tok text;
  v_b jsonb;
  v_bad boolean;
  v_open numeric;
  v_obranch uuid;
  v_single uuid;
  v_nactive int;
  v_branches jsonb;
  v_usd boolean;
  v_seen jsonb := '{}'::jsonb;
  v_have jsonb;            -- fix round 1 (I3): the company's existing customers' name|phone keys, built once
  v_key text;
  v_n0 int;
  v_openings int := 0;
  v_valid boolean;
  -- M5: the type and the legal data
  c_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';   -- as customer_upsert
  v_deftype text;          -- the company's default type (a blank cell)
  v_type text;
  v_legal jsonb;           -- the row's tax_number, commercial_registration, national_id, contact_name, email (json null = none)
  v_f text;
  v_ikey text;
  v_idk jsonb;             -- the identity keys of the customers the caller can see: {"tax_number|<key>": {id, code, name, count}, ...}, built once
  v_iseen jsonb := '{}'::jsonb;   -- the same keys of the file's earlier rows: {"tax_number|<key>": row}
  v_warns jsonb[] := '{}';
begin
  v_member := private.authorize(p_company_id, 'sales.customers.manage', null, false);

  -- ---------------------------------------------------------------- shape (as import_items_validate)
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

  -- a balance needs the opening right (asked before anything is read); at most v_max_open rows carry one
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
  -- every lookup key of a branch (name_ar, code, name_en, lower-case and trimmed) -> {id, a (active), n (how many branches share the key)}
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('id', x.id, 'a', x.a, 'n', x.n)), '{}'::jsonb) into v_branches
    from (select y.k, (array_agg(y.id order by y.o, y.id))[1] as id, (array_agg(y.a order by y.o, y.id))[1] as a, count(distinct y.id) as n
            from (select lower(private.trim_ws(b.name_ar)) as k, b.id, b.is_active as a, 1 as o from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.code)), b.id, b.is_active, 2 from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.name_en)), b.id, b.is_active, 3 from public.branches b where b.company_id = p_company_id and b.name_en is not null) y
           group by y.k) x;   -- a key shared by two branches (a name equal to another's code) is ambiguous: not_found
  -- the duplicate key: lower(trimmed name) | the phone's digits and + (spaces, dashes and brackets do not make another customer)
  select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have
    from (select distinct lower(private.trim_ws(c.name)) || '|' || regexp_replace(coalesce(c.phone, ''), '[^0-9+]', '', 'g') as k
            from public.customers c where c.company_id = p_company_id) x;
  v_usd := exists (select 1 from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= clock_timestamp());   -- sales_rate_at's fallback
  -- M5: the default type, and the tax numbers / registrations of the customers the caller can see (customer_upsert's rule, decision E):
  -- per key the first holder by code and how many hold it
  v_deftype := private.customer_default_type(p_company_id);
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('id', x.id, 'code', x.code, 'name', x.name, 'count', x.n)), '{}'::jsonb) into v_idk
    from (select y.f || '|' || y.key as k, (array_agg(y.id order by y.code, y.id))[1] as id, (array_agg(y.code order by y.code, y.id))[1] as code,
                 (array_agg(y.name order by y.code, y.id))[1] as name, count(*) as n
            from (select 'tax_number' as f, private.customer_identity_key(c.tax_number) as key, c.id, c.code, c.name
                    from public.customers c
                   where c.company_id = p_company_id and c.tax_number is not null
                     and (v_all or c.all_branches or exists (select 1 from public.customer_branches cb
                                                              where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_mine)))
                  union all
                  select 'commercial_registration', private.customer_identity_key(c.commercial_registration), c.id, c.code, c.name
                    from public.customers c
                   where c.company_id = p_company_id and c.commercial_registration is not null
                     and (v_all or c.all_branches or exists (select 1 from public.customer_branches cb
                                                              where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_mine)))) y
           where y.key is not null
           group by y.f, y.key) x;

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_name := null; v_phone := null; v_cur := 'SDG'; v_limit := null; v_terms := null; v_bids := '{}'; v_open := null; v_obranch := null;
    v_type := v_deftype; v_legal := jsonb_build_object('tax_number', null, 'commercial_registration', null, 'national_id', null, 'contact_name', null, 'email', null);   -- M5
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('name', 'phone', 'currency', 'credit_limit', 'payment_terms_days', 'branches', 'opening_balance',
                     'customer_type', 'tax_number', 'commercial_registration', 'national_id', 'contact_name', 'email') then   -- M5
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
    -- currency
    if jsonb_typeof(v_row -> 'currency') in ('string', 'number') then
      v_txt := nullif(upper(private.trim_ws(v_row ->> 'currency')), '');
      v_cur := case when v_txt is null or v_txt in ('SDG', 'جنيه') then 'SDG' when v_txt in ('USD', 'دولار') then 'USD' end;
      if v_cur is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;
    -- credit_limit
    if jsonb_typeof(v_row -> 'credit_limit') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'credit_limit'), c_from, c_to), '');
      if v_txt is not null then
        if v_txt ~ '^[0-9]{1,16}(\.[0-9]+)?$' and v_txt::numeric < 10000000000000000
           and v_txt::numeric = round(v_txt::numeric, case when v_cur = 'USD' then 4 else 2 end) then
          v_limit := v_txt::numeric;
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'credit_limit', 'code', 'invalid'));
        end if;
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
    -- branches
    if jsonb_typeof(v_row -> 'branches') in ('string', 'number') then
      for v_tok in select private.trim_ws(t) from regexp_split_to_table(private.trim_ws(v_row ->> 'branches'), '[;؛]') t loop
        continue when v_tok = '';
        v_b := v_branches -> lower(v_tok);
        v_bad := true;
        if v_b is null or (v_b ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branches', 'code', 'not_found', 'value', v_tok));
        elsif not (v_b ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branches', 'code', 'inactive', 'value', v_tok));
        elsif (v_b ->> 'id')::uuid = any (v_bids) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branches', 'code', 'duplicate', 'value', v_tok));
        elsif not v_all and not ((v_b ->> 'id')::uuid = any (v_mine)) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branches', 'code', 'out_of_scope', 'value', v_tok));
        else
          v_bad := false;
        end if;
        if not v_bad then
          v_bids := v_bids || (v_b ->> 'id')::uuid;
        end if;
      end loop;
    end if;
    -- opening_balance (O40: no credit opening)
    if jsonb_typeof(v_row -> 'opening_balance') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'opening_balance'), c_from, c_to), '');
      if v_txt is null or v_txt ~ '^0*(\.0*)?$' then
        null;
      elsif v_txt ~ '^-' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'credit_not_supported'));
      elsif v_txt ~ '^[0-9]{1,12}(\.[0-9]+)?$' and v_txt::numeric < 1000000000000 and v_txt::numeric = round(v_txt::numeric, 2) then
        v_open := v_txt::numeric;
        v_obranch := coalesce(v_bids[1], case when not v_all and cardinality(v_mine) = 1 then v_mine[1] end, case when v_nactive = 1 then v_single end);
        if v_obranch is null and not exists (select 1 from unnest(v_errs[v_n0 + 1:]) e where e ->> 'field' = 'branches') then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'branch_required'));
        end if;
        if v_cur = 'USD' and not v_usd then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'no_exchange_rate'));
        end if;
      else
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'invalid'));
      end if;
    end if;
    -- M5: the type (individual / company, also «فرد» / «شركة»; blank = the company's default)
    if jsonb_typeof(v_row -> 'customer_type') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'customer_type')), '');
      v_type := case when v_txt is null then v_deftype when v_txt in ('individual', 'فرد') then 'individual' when v_txt in ('company', 'شركة') then 'company' end;
      if v_type is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'customer_type', 'code', 'invalid'));
        v_type := v_deftype;
      end if;
    end if;
    -- M5: the legal data, as customer_upsert checks it (no value is echoed in an error); fix round 1 (I1): the three numbers with their
    -- Arabic-Indic and Persian digits as ASCII first (decision A), so the preview and the stored customer hold what the form would store
    foreach v_f in array array['tax_number', 'commercial_registration', 'national_id', 'contact_name', 'email'] loop
      continue when coalesce(jsonb_typeof(v_row -> v_f), 'null') not in ('string', 'number');
      v_txt := v_row ->> v_f;
      if v_f in ('tax_number', 'commercial_registration', 'national_id') then
        v_txt := private.customer_number_text(v_txt);
      end if;
      v_txt := nullif(regexp_replace(v_txt, '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g'), '');
      continue when v_txt is null;
      if (v_txt !~ c_ctl
          and case when v_f = 'email' then char_length(v_txt) <= 254 and v_txt ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
                   else char_length(v_txt) <= case v_f when 'commercial_registration' then 60 when 'contact_name' then 200 else 40 end end) then
        v_legal := v_legal || jsonb_build_object(v_f, v_txt);
      else
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_f, 'code', 'invalid'));
      end if;
    end loop;
    -- M5 (decision E): a tax number / registration an earlier row of the file, or a customer the caller can see, already holds: a warning
    foreach v_f in array array['tax_number', 'commercial_registration'] loop
      v_ikey := private.customer_identity_key(v_legal ->> v_f);
      continue when v_ikey is null;
      if v_iseen ? (v_f || '|' || v_ikey) then
        v_warns := array_append(v_warns, jsonb_build_object('code', case v_f when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
                                                            'row', v_i, 'field', v_f, 'first_row', (v_iseen ->> (v_f || '|' || v_ikey))::int));
      else
        v_iseen := v_iseen || jsonb_build_object(v_f || '|' || v_ikey, v_i);
        if v_idk ? (v_f || '|' || v_ikey) then
          v_warns := array_append(v_warns, jsonb_build_object('code', case v_f when 'tax_number' then 'TAX_NUMBER_IN_USE' else 'COMMERCIAL_REGISTRATION_IN_USE' end,
            'row', v_i, 'field', v_f,
            'party_id', v_idk -> (v_f || '|' || v_ikey) -> 'id', 'party_code', v_idk -> (v_f || '|' || v_ikey) -> 'code',
            'party_name', v_idk -> (v_f || '|' || v_ikey) -> 'name', 'count', v_idk -> (v_f || '|' || v_ikey) -> 'count'));
        end if;
      end if;
    end loop;
    -- the same customer twice in the file, or already in the company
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
      v_prev := array_append(v_prev, jsonb_build_object('row', v_i, 'name', v_name, 'phone', v_phone, 'currency', v_cur, 'credit_limit', v_limit,
        'payment_terms_days', v_terms, 'branch_ids', to_jsonb(v_bids), 'opening_balance', v_open, 'opening_branch_id', v_obranch)
        || jsonb_build_object('customer_type', v_type) || v_legal);   -- M5
      if v_open is not null then v_openings := v_openings + 1; end if;
    end if;
  end loop;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors from unnest(v_errs) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;
  v_valid := jsonb_array_length(v_errors) = 0 and not v_trunc;
  return jsonb_build_object('valid', v_valid, 'errors', v_errors, 'truncated', v_trunc, 'rows', jsonb_array_length(v_rows),
    'customers', case when v_valid then cardinality(v_prev) else 0 end, 'openings', case when v_valid then v_openings else 0 end,
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end,
    -- M5: the duplicate warnings of the rows, in row order (empty before M5)
    'warnings', (select coalesce(jsonb_agg(t.w order by (t.w ->> 'row')::int, t.o), '[]'::jsonb) from unnest(v_warns) with ordinality t(w, o)));
end $$;
revoke execute on function public.import_customers_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_customers_validate(uuid, jsonb) to authenticated;

create or replace function public.import_customers_apply(p_company_id uuid, p_rows jsonb)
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
  v_c jsonb;
  v_cust uuid;
  v_n int := 0;
  v_open int := 0;
  v_next bigint;           -- fix round 1 (I3): the next C00001 code, read once (customer_upsert would scan every code per row)
  v_state text;
  v_msg text;
  v_det text;
  v_detail jsonb;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'sales.customers.manage');
  -- the shape is judged by validate below; read here only what the replay needs (a malformed payload is refused by validate)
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

  -- ---------------------------------------------------------------- the import lock, then the replay (as import_items_apply)
  perform pg_advisory_xact_lock(hashtextextended('import_customers:' || p_company_id::text, 0));
  if v_req is not null and jsonb_typeof(v_rows) = 'array' then
    v_md5 := md5(v_rows::text);
    select * into v_prev from public.import_jobs j where j.company_id = p_company_id and j.kind = 'customers' and j.client_request_id = v_req;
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
  perform private.hit('c:' || p_company_id::text || ':import_customers_apply', 10, 3600);

  -- ---------------------------------------------------------------- the rows (validate: the shape, every row rule)
  v_val := public.import_customers_validate(p_company_id, p_rows);
  if not (v_val ->> 'valid')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_val -> 'errors', 'truncated', (v_val ->> 'truncated')::boolean)::text;
  end if;
  v_md5 := md5(v_rows::text);

  -- ---------------------------------------------------------------- write: each row through customer_upsert, its balance through customer_opening_set
  -- the codes: customer_upsert's own rule (the next C00001 of the company under the lock 'customer_code:<company>'), read once here and
  -- passed explicitly, so customer_upsert only checks each code's uniqueness (an index probe) instead of scanning every code per row
  perform pg_advisory_xact_lock(hashtextextended('customer_code:' || p_company_id::text, 0));
  select coalesce(max(substr(c.code, 2)::bigint), 0) into v_next
    from public.customers c where c.company_id = p_company_id and c.code ~* '^C[0-9]{1,15}$';
  -- fix round 1 (m4): customer_upsert skips its duplicate probes while this job writes its rows (validate found them; decision F)
  perform set_config('mizan.customer_import_apply', v_job::text, true);
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      v_next := v_next + 1;
      v_c := public.customer_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object('code', 'C' || lpad(v_next::text, 5, '0'), 'name', v_p -> 'name', 'phone', v_p -> 'phone',
               'currency', v_p -> 'currency', 'credit_limit', v_p -> 'credit_limit', 'payment_terms_days', v_p -> 'payment_terms_days',
               -- M5: the type and the legal data (a json null is stripped: not sent)
               'customer_type', v_p -> 'customer_type', 'tax_number', v_p -> 'tax_number', 'commercial_registration', v_p -> 'commercial_registration',
               'national_id', v_p -> 'national_id', 'contact_name', v_p -> 'contact_name', 'email', v_p -> 'email'))
               || jsonb_build_object('branch_ids', v_p -> 'branch_ids'));
      v_cust := (v_c ->> 'id')::uuid;
      v_n := v_n + 1;
      if coalesce(jsonb_typeof(v_p -> 'opening_balance'), 'null') <> 'null' then
        perform public.customer_opening_set(p_company_id, jsonb_build_object(
          'request_id', md5(v_job::text || ':' || (v_p ->> 'row'))::uuid, 'customer_id', v_cust, 'branch_id', v_p -> 'opening_branch_id',
          'lines', jsonb_build_array(jsonb_build_object('amount', v_p -> 'opening_balance'))));
        v_open := v_open + 1;
      end if;
    exception when others then
      -- the row's own refusal, with its row number; the whole import rolls back
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if v_state <> 'P0001' then
        -- fix round 1 (m5): any other error keeps its SQLSTATE (a serialization failure stays retryable) and names its row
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
  perform set_config('mizan.customer_import_apply', '', true);

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'customers', v_n, 'openings', v_open,
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'customers', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_customers_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'customers', v_n, 'openings', v_open));
  -- M5 (decision F): the live answer carries validate's duplicate warnings; the stored result (import_jobs, read with sales.customers.manage
  -- of any branch) keeps 'warnings' [] as before, so it names no customer to a manager of other branches (a replay answers [])
  return v_result || jsonb_build_object('warnings', v_val -> 'warnings');
end $$;
revoke execute on function public.import_customers_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_customers_apply(uuid, jsonb) to authenticated;

-- ================================================================ pos_customers_json (G; latest earlier body: 20270112000006)
create or replace function private.pos_customers_json(p_company uuid, p_branch uuid, p_since timestamptz)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', c.code, 'name', c.name, 'phone', c.phone, 'currency', c.currency,
           'price_list_id', c.price_list_id, 'credit_limit', c.credit_limit, 'payment_terms_days', c.payment_terms_days,
           'is_cash_customer', c.is_cash_customer, 'is_active', c.is_active, 'balance', private.customer_balance(p_company, c.id),
           -- M5 (decision G): what a later receipt prints of its buyer; never the national ID, the e-mail or the contact
           'customer_type', c.customer_type, 'tax_number', c.tax_number, 'commercial_registration', c.commercial_registration)
         order by c.code nulls first, c.id), '[]'::jsonb)
    from public.customers c
   where c.company_id = p_company
     and (case when p_since is null then c.is_active else c.updated_at >= p_since end)
     and (c.all_branches or exists (select 1 from public.customer_branches cb where cb.company_id = p_company and cb.customer_id = c.id and cb.branch_id = p_branch));
$$;
revoke execute on function private.pos_customers_json(uuid, uuid, timestamptz) from public, anon, authenticated;

-- ================================================================ audit_log_list (H; latest earlier body: 20270121000004_hr_employee_identity.sql)
create or replace function public.audit_log_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_limit int := 50;
  v_table text; v_action text;
  v_record uuid; v_user uuid;
  v_from timestamptz; v_to timestamptz;
  v_cur_at timestamptz; v_cur_id bigint;
  v_field text := 'filters';
  v_rows jsonb; v_count int; v_next jsonb;
  v_cost boolean;   -- CC
  v_pay boolean;    -- T5-7 (fix round 1, I3)
  v_adv boolean;    -- T5-7 (fix round 1, I3)
  v_hid uuid[];     -- T5-8b
  v_idn boolean;    -- M4
  v_cnid boolean;   -- M5
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7
  v_hid := private.hr_cash_hidden_ids(p_company_id);                                           -- T5-8b
  v_idn := private.has_permission(p_company_id, 'hr.employees.manage');                        -- M4
  v_cnid := private.has_permission(p_company_id, 'sales.customers.manage');                    -- M5

  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    v_field := 'limit';
    if v_f ? 'limit' then
      if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
         or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 200 then
        raise exception 'x';
      end if;
      v_limit := (v_f ->> 'limit')::int;
    end if;
    v_field := 'table_name';  v_table  := nullif(v_f ->> 'table_name', '');
    v_field := 'action';      v_action := nullif(v_f ->> 'action', '');
    v_field := 'record_id';   v_record := nullif(v_f ->> 'record_id', '')::uuid;
    v_field := 'user_id';     v_user   := nullif(v_f ->> 'user_id', '')::uuid;
    v_field := 'from';        v_from   := nullif(v_f ->> 'from', '')::timestamptz;
    v_field := 'to';          v_to     := nullif(v_f ->> 'to', '')::timestamptz;
    v_field := 'cursor';
    if v_f ? 'cursor' and jsonb_typeof(v_f -> 'cursor') <> 'null' then
      v_cur_at := (v_f -> 'cursor' ->> 'occurred_at')::timestamptz;
      v_cur_id := (v_f -> 'cursor' ->> 'id')::bigint;
      if v_cur_at is null or v_cur_id is null then raise exception 'x'; end if;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', v_field, 'code', 'invalid')))::text;
  end;

  -- M5 (decision H): a row of customers is listed as before, but its images carry national_id only for a caller who may read it
  -- (customer_national_id's rule: sales.customers.manage and the customer visible to the caller now); for anyone else the key is removed
  select coalesce(jsonb_agg(to_jsonb(t)
                            || case when t.table_name = 'customers' and (t.old_data ? 'national_id' or t.new_data ? 'national_id')
                                         and not (v_cnid and private.customer_visible(p_company_id, t.record_id))
                                    then jsonb_build_object('old_data', t.old_data - 'national_id', 'new_data', t.new_data - 'national_id')
                                    else '{}'::jsonb end
                            order by t.occurred_at desc, t.id desc), '[]'::jsonb), count(*)
    into v_rows, v_count
    from (select l.* from audit.log l
           where l.company_id = p_company_id
             and (v_table is null or l.table_name = v_table)
             and (v_record is null or l.record_id = v_record)
             and (v_user is null or l.user_id = v_user)
             and (v_action is null or l.action = v_action)
             and (v_from is null or l.occurred_at >= v_from)
             and (v_to is null or l.occurred_at <= v_to)
             and (v_cur_at is null or (l.occurred_at, l.id) < (v_cur_at, v_cur_id))
             -- CC (R20 rule 6): a caller without inventory.cost.view gets no row that carries a line of a restricted entry: the rows
             -- of journal_lines (debit / credit) of a restricted entry, and the rows of journal_entries of a restricted entry
             -- (its post event carries the total) or whose old / new draft lines name a cost-sensitive account (a draft edited
             -- later keeps its earlier images hidden). Rows of every other table, and of unrestricted entries, are listed.
             and (v_cost
                  or l.table_name not in ('journal_entries', 'journal_lines')
                  or not (case when l.table_name = 'journal_lines'
                               then private.entry_cost_restricted(l.company_id, (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid, null)
                               else private.entry_cost_restricted(l.company_id, l.record_id, l.new_data -> 'draft_lines')
                                    or private.entry_cost_restricted(l.company_id, null, l.old_data -> 'draft_lines') end))
             -- CC (R21): while the company's opening data holds a restricted entry, the opening import batches (their result carries the
             -- 3214 balance) and the opening_apply events (opening_balance, difference) are not listed to a caller without the permission
             -- (the opening test is evaluated inside this statement, in its snapshot, once: an uncorrelated sub-select)
             and ((select not private.opening_cost_restricted(p_company_id))
                  or (l.table_name <> 'opening_import_batches' and l.action <> 'opening_apply'))
             -- T5-7 (fix round 1, I3; q9): salaries and pay components (their row images carry the amounts) only with hr.payroll.view;
             -- advances and their installments (amounts, schedules, postponements) with hr.advances.manage or hr.payroll.view
             and (v_pay or l.table_name not in ('employee_salary', 'employee_components'))
             and (v_adv or l.table_name not in ('employee_advances', 'advance_installments'))
             -- T5-8 (carry 4): the payroll rows (lines, adjustments, payments, runs) and the pay component rates only with hr.payroll.view
             and (v_pay or l.table_name not in ('payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments',
                                                'payroll_payment_lines', 'pay_components'))
             -- T5-8b: the rows of a payroll / advance voucher the caller may not read, of its entry and reversal, and of their lines
             and (cardinality(v_hid) = 0
                  or not coalesce(case l.table_name
                            when 'vouchers' then l.record_id = any (v_hid)
                            when 'journal_entries' then l.record_id = any (v_hid)
                            when 'journal_lines' then (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid = any (v_hid)
                            when 'voucher_allocations' then (coalesce(l.new_data, l.old_data) ->> 'voucher_id')::uuid = any (v_hid)
                            else false end, false))
             -- M4: an employee's identity (its row images carry the document and insurance numbers) only with hr.employees.manage, and
             -- only for an employee of the caller's branches (the employee's current branch: the rule of the table's own policy)
             and (l.table_name <> 'employee_identity'
                  or (v_idn and exists (select 1 from public.employees e
                                         where e.company_id = p_company_id
                                           and e.id = (coalesce(l.new_data, l.old_data) ->> 'employee_id')::uuid
                                           and private.can_access_branch(e.company_id, e.branch_id))))
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;
revoke execute on function public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.audit_log_list(uuid, jsonb) to authenticated;
