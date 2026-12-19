-- Mizan missing fields M6: a supplier's legal, contact and bank data (بيانات المورد القانونية والبنكية). Until now a supplier held a code,
-- name, phone, address, currency, payment terms and notes: no tax number or commercial registration for a purchase tax invoice, no person to
-- call or e-mail address, and no bank account to pay him into (a payer typed it from a message every time).
--
-- Decisions
--   A. Four NULLABLE text columns on public.suppliers: tax_number (1..40), commercial_registration (1..60), contact_name (1..200), email (at
--      most 254). No default, no backfill: every existing supplier keeps null in each. They are read with the supplier (any purchases.* right,
--      the unchanged suppliers_select): a buyer prints the tax number on the purchase documents of a later task, nothing in them is private.
--      Checks (the last word for any writer; supplier_upsert reports the same rules as {field, code} first), the house rule of M3's company
--      identity: trimmed (private.trim_ws: no blank or invisible mark at either end), not blank, no control character (C0 incl. tab and line
--      break, DEL, C1), no line / paragraph separator (U+2028, U+2029) and no bidi override or isolate (U+202A-202E, U+2066-2069); e-mail: one
--      @ with no blank around it and a dot in the domain (the member_invite / company e-mail shape). The tax number and the registration are
--      stored with their Arabic-Indic and Persian digits as ASCII (typed on an Arabic keyboard, the same number; one character for one, so
--      the lengths are unchanged), as M5 stores a customer's (private.customer_number_text): their checks refuse those digits (wave-2 fix).
--   B. The bank data in a table of its own, public.supplier_bank (one row per supplier, unique (company_id, supplier_id), composite FK to
--      suppliers on delete restrict), NOT columns of suppliers: suppliers_select lets any purchases.* right read every column, and a branch
--      manager (purchases.invoice.post, .order.create, .return.post by default) has no business reading where the company's money goes.
--      Shared rule 9 (the narrowest existing permission that needs it): read by purchases.suppliers.manage (who keeps the card and types the
--      account) OR purchases.payment.post (who pays into it), company-level as suppliers are (a supplier has no branch). By default: the
--      owner, the accountant, the external accountant - all of whom already held both rights, so no current screen loses anything; the
--      branch manager, cashier and storekeeper read none. The pattern of employee_salary / employee_identity: forced RLS, a select-only
--      grant, no write grant, the audit trigger; written only through supplier_upsert (and the import that calls it). A column-level grant
--      on suppliers was not chosen: every screen reads suppliers with select * and would break.
--      Columns: bank_name (1..100, the rule of A), bank_account_no, iban, bank_changed_at (not null), bank_changed_by (the auth user, as
--      created_by / updated_by).
--   C. bank_account_no and iban are TWO fields, not one field and a type. bank_account_no is the number the bank or the mobile-banking app
--      shows (a Bank of Khartoum / Bankak account, Fawry, O-Cash, a wallet's +249 number): free of shape, 1..40 of ASCII letters and
--      digits, blanks, '.', '/', '-' (a leading '+' allowed), both ends a letter or digit, no double blank; Arabic-Indic digits are stored as
--      ASCII (typed on an Arabic keyboard, the same number). Local formats are never refused for not being an IBAN. iban is an International
--      Bank Account Number only (a Gulf, Egyptian or other foreign supplier; Sudan's SD IBAN of 18 characters too): stored compact and upper
--      case (blanks and dashes removed, Arabic digits made ASCII), shape ^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$ and the ISO 13616 check (mod 97 =
--      1, private.iban_valid) - a mistyped IBAN sends the money to nobody or to someone else, so its check digits are worth checking. A
--      supplier abroad gives both (his account number at his bank and its IBAN), and a payment by Bankak needs the number while a transfer to
--      the Gulf needs the IBAN: one field with a type would keep only one of them. Errors: {field, code:'invalid'}, and for an IBAN of the
--      right shape whose check digits do not match {field:'iban', code:'checksum'} (the screen says "a digit is mistyped").
--   D. The bank stamp. bank_changed_at / bank_changed_by are set by a BEFORE trigger (private.supplier_bank_stamp) - for any writer, and no
--      writer can set them otherwise: an INSERT is stamped now() / auth.uid(); an UPDATE is stamped only when bank_name, bank_account_no or
--      iban really changes (is distinct from), else the stored stamp is kept. supplier_upsert writes the bank row only when a bank key is sent
--      and a value really changes (the values compared as they would be stored), so a save that sends the same values writes nothing, stamps
--      nothing and audits nothing; sending only nulls for a supplier without bank data makes no row. Clearing the data is a change.
--      bank_first_entry (not null, set by the same trigger, never by a writer): true while the stamp is the row's INSERT - the first time
--      bank data was entered for the supplier (supplier_upsert never inserts a row of nulls, and no one deletes the row) - and false from
--      the first real change on, for good: clearing the data and entering it again is a change, never a first entry again. The payment
--      screen says a first entry calmly and warns of a change (E).
--   E. Fraud protection: every change of the bank data is in the audit log with its old and new values - the audit trigger on supplier_bank
--      (private.audit_trigger, the row's old and new images, who and when). audit_log_list (latest body 20270121000005, merged) lists the rows of
--      supplier_bank only to a caller holding purchases.suppliers.manage or purchases.payment.post (the table's own rule, B), as M4 did for
--      employee_identity: audit.view alone (a company may give it to a role by override) does not read where the money goes. The payment
--      screen warns when the data changed within the last 30 days, naming the day and the member (read from supplier_bank: the payer holds
--      purchases.payment.post); a first entry within the 30 days (bank_first_entry, D) is said as information, not as a warning.
--      supplier_payment_post is not changed and never refuses for it (src/features/purchases/supplier-identity-model.ts bankChangeNotice).
--   F. supplier_upsert (latest body 20270120000002 B): p_supplier also takes tax_number, commercial_registration, contact_name, email,
--      bank_name, bank_account_no, iban. Per key: absent = unchanged; json null, or a text blank after trimming = cleared; a text is cleaned
--      and checked by private.supplier_identity_value (ONE place for the rules, read by the import too); any other json type =
--      {field, code:'invalid'}. Every error of the call is reported at once and nothing is written. No new field is required. The result
--      grows (additive) from {id, code, created} to {id, code, created, warnings, bank_changed}.
--   G. Duplicates are warned, never refused. When the tax number (or the commercial registration) SENT in the call is held by another
--      supplier of the company - compared by private.supplier_ident_key, the rule of M5's private.customer_identity_key: Arabic-Indic and
--      Persian digits made ASCII, Latin letters upper case, every other character dropped (blanks, NBSP, '.', '/', '_', '-', and any
--      invisible mark pasted from an Arabic text and kept inside the stored number: LRM, RLM, ALM, ZWSP, ZWNJ, ZWJ, WORD JOINER, BOM, the
--      soft hyphen...; wave-2 fix) ("300-123 456" = "٣٠٠١٢٣٤٥٦"); a number with no letter or digit left has no key and is never compared - the save goes
--      through and `warnings` carries {code:'TAX_NUMBER_IN_USE' | 'COMMERCIAL_REGISTRATION_IN_USE', field, party_id, party_code,
--      party_name, count} naming the other supplier (the first by code; a stopped one counts) and how many other suppliers hold it. One
--      convention for the duplicate-number warnings of customers and suppliers (20270121000005 E, final fix round): the code is UPPER_SNAKE
--      naming the field, like every warning code of the repo (ORDER_QTY_EXCEEDED, NEGATIVE_STOCK, RATE_STALE, employee_identity_set's
--      ID_EXPIRED); the holder is party_id / party_code / party_name / count; in an import, an earlier row of the file that has the number
--      is first_row. A save that does not send the number warns of nothing. Suppliers are company-wide (no branch column, and
--      suppliers_select is a company-level right), and the writer (purchases.suppliers.manage) reads every supplier with its tax number and
--      registration, so the warning tells him nothing he cannot read. Indexed: (company_id, key) where the number is not null.
--   H. The import (import_suppliers_validate / _apply, latest bodies 20270120000002 F): seven new optional columns, the same keys. validate
--      cleans and checks each with private.supplier_identity_value ({row, field, code}); the preview carries the seven cleaned values;
--      `warnings` (always [] until M6) carries, for each passing row, {code, row, field, party_id, party_code, party_name, count} when the
--      number is held by an existing supplier (the existing keys read ONCE before the rows, as the name|phone keys) and {code, row, field,
--      first_row} when an earlier row of the file has it (the first row that has it). apply passes the seven keys to supplier_upsert (so the bank stamp of D applies:
--      bank_changed_by = the importer) and returns supplier_upsert's warnings with their row; they are stored in the job's result (a replay
--      answers the same). They name suppliers, never a bank value: no bank value is stored in import_jobs or the import's audit event. A
--      file without the new columns is validated and applied exactly as before (warnings []).
--   I. Not changed: printed documents (a later task snapshots the supplier on purchase invoices), supplier_payment_post and its signature,
--      suppliers_select, supplier_deactivate, the openings.
--
-- Redefines (bodies copied verbatim from the latest earlier definition; the changes are marked "M6"):
--   * public.supplier_upsert(uuid, jsonb)            (latest earlier body: 20270120000002_pur_suppliers.sql)
--   * public.import_suppliers_validate(uuid, jsonb)  (latest earlier body: 20270120000002_pur_suppliers.sql)
--   * public.import_suppliers_apply(uuid, jsonb)     (latest earlier body: 20270120000002_pur_suppliers.sql)
--   * public.audit_log_list(uuid, jsonb)             (latest earlier body: 20270121000005_sales_customer_identity.sql; wave-2 merge)
-- Creates: the four columns of suppliers and their checks; public.supplier_bank; private.iban_valid(text), private.supplier_ident_key(text),
-- private.supplier_identity_value(text, text), private.supplier_bank_stamp() (executable by nobody but the definer functions, the checks
-- and the indexes). No new RPC, no new permission, no new error code, no backfill.
set local lock_timeout = '5s';

-- ================================================================ helpers (C, D, G)
-- The ISO 13616 check of an IBAN already in its stored form (compact, upper case): the first four characters moved to the end, each letter
-- made two digits (A = 10 .. Z = 35), the number mod 97 = 1. null for null. Read by the supplier_bank check and private.supplier_identity_value.
create or replace function private.iban_valid(p_iban text)
returns boolean
language sql immutable parallel safe set search_path = ''
as $$
  select case when p_iban is null then null
              when p_iban !~ '^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$' then false
              else (select string_agg(case when x.ch ~ '[A-Z]' then (ascii(x.ch) - 55)::text else x.ch end, '' order by x.n)
                      from unnest(string_to_array(substr(p_iban, 5) || substr(p_iban, 1, 4), null)) with ordinality x(ch, n))::numeric % 97 = 1
         end;
$$;
revoke execute on function private.iban_valid(text) from public, anon, authenticated;

-- The key of "the same number" (G), the rule of M5's private.customer_identity_key: Arabic-Indic and Persian digits made ASCII, Latin
-- letters upper case, every other character dropped (separators, blanks and any invisible mark, a list of marks would always miss one);
-- null when nothing is left. Read by the two indexes, supplier_upsert's warnings and import_suppliers_validate's.
create or replace function private.supplier_ident_key(p_value text)
returns text
language sql immutable parallel safe set search_path = ''
as $$
  select nullif(regexp_replace(upper(translate(p_value, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789')), '[^0-9A-Z]', '', 'g'), '');
$$;
revoke execute on function private.supplier_ident_key(text) from public, anon, authenticated;

-- ONE place for the rules of the seven new keys (A, C): a text as typed -> its stored form (o_value; null when blank: cleared) and an error
-- code (o_code: null | 'invalid' | 'checksum'). Read by supplier_upsert and import_suppliers_validate. p_key outside the seven = 'invalid'.
create or replace function private.supplier_identity_value(p_key text, p_raw text, out o_value text, out o_code text)
language plpgsql immutable parallel safe set search_path = ''
as $$
declare
  c_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';   -- control characters (tab and line break too), line / paragraph separators, bidi overrides / isolates
  v text;
  v_ok boolean;
begin
  o_value := null;
  o_code := null;
  v := private.trim_ws(p_raw);
  if p_key in ('bank_account_no', 'iban', 'tax_number', 'commercial_registration') then   -- wave-2 fix: the two numbers too (A)
    v := translate(v, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  end if;
  if v is null or v = '' then
    return;   -- blank = cleared
  end if;
  if p_key = 'email' then
    v_ok := char_length(v) <= 254 and v ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' and v !~ c_ctl;
  elsif p_key = 'bank_account_no' then
    v := regexp_replace(v, '[[:space:]\u00a0]+', ' ', 'g');
    v_ok := char_length(v) <= 40 and v ~ '^[+]?[0-9A-Za-z]([0-9A-Za-z /.-]*[0-9A-Za-z])?$';
  elsif p_key = 'iban' then
    v := upper(regexp_replace(v, '[[:space:]\u00a0-]+', '', 'g'));
    if v !~ '^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$' then
      v_ok := false;
    elsif not private.iban_valid(v) then
      o_code := 'checksum';
      return;
    else
      v_ok := true;
    end if;
  elsif p_key in ('tax_number', 'commercial_registration', 'contact_name', 'bank_name') then
    v_ok := char_length(v) <= case p_key when 'tax_number' then 40 when 'commercial_registration' then 60 when 'contact_name' then 200 else 100 end
            and v !~ c_ctl;
  else
    v_ok := false;
  end if;
  if v_ok then
    o_value := v;
  else
    o_code := 'invalid';
  end if;
end $$;
revoke execute on function private.supplier_identity_value(text, text) from public, anon, authenticated;

-- ================================================================ the columns of suppliers (A, G)
alter table public.suppliers
  add column tax_number text
    constraint suppliers_tax_number_check check (tax_number is null or (
      char_length(tax_number) between 1 and 40 and tax_number = private.trim_ws(tax_number)
      and tax_number !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
      and tax_number !~ '[\u0660-\u0669\u06f0-\u06f9]')),   -- wave-2 fix: ASCII digits only (A)
  add column commercial_registration text
    constraint suppliers_commercial_registration_check check (commercial_registration is null or (
      char_length(commercial_registration) between 1 and 60 and commercial_registration = private.trim_ws(commercial_registration)
      and commercial_registration !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
      and commercial_registration !~ '[\u0660-\u0669\u06f0-\u06f9]')),   -- wave-2 fix: ASCII digits only (A)
  add column contact_name text
    constraint suppliers_contact_name_check check (contact_name is null or (
      char_length(contact_name) between 1 and 200 and contact_name = private.trim_ws(contact_name)
      and contact_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  add column email text
    constraint suppliers_email_check check (email is null or (
      char_length(email) <= 254 and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
      and email !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'));

comment on column public.suppliers.tax_number is 'M6: the supplier''s tax number as typed, its digits ASCII (null = none). A second supplier with the same number is warned, not refused.';
comment on column public.suppliers.commercial_registration is 'M6: the supplier''s commercial registration number as typed, its digits ASCII (null = none). Duplicates are warned, not refused.';
comment on column public.suppliers.contact_name is 'M6: the person to call at the supplier.';
comment on column public.suppliers.email is 'M6: the supplier''s e-mail address.';

-- G: "is this number held by another supplier" - one indexed probe per save (supplier_upsert), the existing keys read once (the import)
create index suppliers_tax_number_key_idx on public.suppliers (company_id, private.supplier_ident_key(tax_number)) where tax_number is not null;
create index suppliers_commercial_registration_key_idx on public.suppliers (company_id, private.supplier_ident_key(commercial_registration))
  where commercial_registration is not null;

-- ================================================================ supplier_bank (B, C, D)
create table public.supplier_bank (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  supplier_id     uuid not null,
  bank_name       text check (bank_name is null or (char_length(bank_name) between 1 and 100 and bank_name = private.trim_ws(bank_name)
                                                    and bank_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  bank_account_no text check (bank_account_no is null or (char_length(bank_account_no) between 1 and 40
                                                          and bank_account_no ~ '^[+]?[0-9A-Za-z]([0-9A-Za-z /.-]*[0-9A-Za-z])?$'
                                                          and bank_account_no !~ '  ')),
  iban            text check (iban is null or (iban ~ '^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$' and private.iban_valid(iban))),
  bank_changed_at timestamptz not null default now(),   -- D: set by the stamp trigger only
  bank_changed_by uuid,                                 -- D: the auth user who last changed the bank data
  bank_first_entry boolean not null default true,       -- D: the stamp is the row's insert (the first entry), not a change; trigger only
  created_at      timestamptz not null default now(),
  created_by      uuid,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  unique (company_id, id),
  unique (company_id, supplier_id),   -- one row per supplier
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict
);
-- the payment screen's warning reads the rows changed in the last 30 days of one company (E)
create index supplier_bank_changed_idx on public.supplier_bank (company_id, bank_changed_at desc);
comment on table public.supplier_bank is
  'M6: where a supplier is paid. Read only with purchases.suppliers.manage or purchases.payment.post; written by supplier_upsert; every change audited.';
comment on column public.supplier_bank.bank_account_no is 'M6: the local account number as the bank or the mobile-banking app (Bankak...) shows it.';
comment on column public.supplier_bank.iban is 'M6: an International Bank Account Number (compact, upper case, ISO 13616 check digits).';
comment on column public.supplier_bank.bank_changed_at is 'M6: when the bank data last really changed (the stamp trigger; the payment screen warns for 30 days).';
comment on column public.supplier_bank.bank_changed_by is 'M6: the auth user who last really changed the bank data.';
comment on column public.supplier_bank.bank_first_entry is
  'M6: true while the stamp is the first entry of the bank data (the row''s insert); false from the first real change on (the stamp trigger).';

-- D: the stamp - for any writer, and never otherwise
create or replace function private.supplier_bank_stamp()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.bank_changed_at := now();
    new.bank_changed_by := auth.uid();
    new.bank_first_entry := true;    -- the first entry of the bank data (supplier_upsert never inserts a row of nulls)
  elsif (new.bank_name, new.bank_account_no, new.iban) is distinct from (old.bank_name, old.bank_account_no, old.iban) then
    new.bank_changed_at := now();
    new.bank_changed_by := auth.uid();
    new.bank_first_entry := false;   -- a real change, for good (clear and enter again is a change too)
  else
    new.bank_changed_at := old.bank_changed_at;
    new.bank_changed_by := old.bank_changed_by;
    new.bank_first_entry := old.bank_first_entry;
  end if;
  return new;
end $$;
revoke execute on function private.supplier_bank_stamp() from public, anon, authenticated;
create trigger supplier_bank_stamp before insert or update on public.supplier_bank
  for each row execute function private.supplier_bank_stamp();

alter table public.supplier_bank enable row level security;
alter table public.supplier_bank force row level security;
revoke all on public.supplier_bank from public, anon, authenticated;
grant select on public.supplier_bank to authenticated;
create policy supplier_bank_select on public.supplier_bank for select to authenticated
  using ((select private.has_permission(company_id, 'purchases.suppliers.manage'))
         or (select private.has_permission(company_id, 'purchases.payment.post')));
create trigger audit_supplier_bank after insert or update or delete on public.supplier_bank
  for each row execute function private.audit_trigger();

-- ================================================================ supplier_upsert (F, D, G; latest earlier body: 20270120000002_pur_suppliers.sql)
-- Unchanged except the marked M6 lines.
create or replace function public.supplier_upsert(p_company_id uuid, p_supplier jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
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
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');

  if p_supplier is null or jsonb_typeof(p_supplier) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'supplier', 'code', 'invalid')))::text;
  end if;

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
    if v_k not in ('id', 'code', 'name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'is_active')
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
                                    tax_number, commercial_registration, contact_name, email)   -- M6
      values (p_company_id, v_code, v_name, v_phone, v_address, v_currency, v_terms, v_notes, v_active, auth.uid(), auth.uid(),
              v_tax, v_cr, v_contact, v_email)                                                     -- M6
      returning id into v_id;
    else
      update public.suppliers s
         set code = v_code, name = v_name, phone = v_phone, address = v_address, currency = v_currency, payment_terms_days = v_terms,
             notes = v_notes, is_active = v_active, updated_at = now(), updated_by = auth.uid(),
             tax_number = v_tax, commercial_registration = v_cr, contact_name = v_contact, email = v_email   -- M6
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
  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'warnings', v_warn, 'bank_changed', v_bank_changed);   -- M6: + warnings, bank_changed
end $$;
revoke execute on function public.supplier_upsert(uuid, jsonb) from public, anon;
grant execute on function public.supplier_upsert(uuid, jsonb) to authenticated;

-- ================================================================ import_suppliers_validate (H; latest earlier body: 20270120000002_pur_suppliers.sql)
-- Unchanged except the marked M6 lines.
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
      if v_k not in ('name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'opening_balance', 'branch')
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
revoke execute on function public.import_suppliers_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_suppliers_validate(uuid, jsonb) to authenticated;

-- ================================================================ import_suppliers_apply (H; latest earlier body: 20270120000002_pur_suppliers.sql)
-- Unchanged except the marked M6 lines.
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
                    'bank_account_no', v_p -> 'bank_account_no', 'iban', v_p -> 'iban'))));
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
revoke execute on function public.import_suppliers_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_suppliers_apply(uuid, jsonb) to authenticated;

-- ================================================================ audit_log_list (E; latest earlier body: 20270121000005_sales_customer_identity.sql)
-- Wave-2 merge (M5 + M6): this is M5's body (20270121000005: v_cnid and the national_id-stripping projection of customers rows, over M4's
-- employee_identity filter of 20270121000004, both unchanged) plus the marked M6 lines (v_bank and the supplier_bank WHERE line).
-- Unchanged except the marked M6 lines; the M4 and M5 lines are kept exactly as their migrations wrote them.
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
  v_bank boolean;   -- M6 (merged wave 2 after M5's v_cnid)
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7
  v_hid := private.hr_cash_hidden_ids(p_company_id);                                           -- T5-8b
  v_idn := private.has_permission(p_company_id, 'hr.employees.manage');                        -- M4
  v_cnid := private.has_permission(p_company_id, 'sales.customers.manage');                    -- M5
  v_bank := private.has_permission(p_company_id, 'purchases.suppliers.manage')                 -- M6 (merged wave 2)
            or private.has_permission(p_company_id, 'purchases.payment.post');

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
             -- M6: a supplier's bank data (its row images carry the account numbers) only with purchases.suppliers.manage or
             -- purchases.payment.post (the table's own rule; suppliers have no branch)
             and (v_bank or l.table_name <> 'supplier_bank')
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
