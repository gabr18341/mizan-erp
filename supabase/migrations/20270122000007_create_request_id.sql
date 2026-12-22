-- Mizan: a request id for the creates that had none, so that a create repeated after a lost answer, or pressed twice at once, makes ONE record.
-- The documents (invoices, vouchers, entries, ...) keep theirs in their own table since T002-T005; this is the same rule for the rest.
--
-- Decisions
--   A. ONE table, private.create_requests, unique on (company_id, request_id) (nulls not distinct: a platform function has no company), and ONE
--      pair of helpers: private.create_claim (form of the id, lock, look-up, answer) and private.create_keep (the row). A refused call keeps
--      nothing: the row is written last, in the call's own transaction.
--   B. Order in every function: who he is, his permission and the payload's shape, unchanged; THEN the claim; then the old body. The payload
--      reaches the old body without its request_id, so its checks of unknown keys are what they were.
--   C. Same id, same content (md5 of the payload without the id), same function, same user: the first answer with "replayed": true. Nothing is
--      written and nothing audited. Its other permissions (a branch, the prices) are asked again first: who lost one since is refused as an
--      ordinary call would be, before anything of the first call is said. Other content or another function: VALIDATION_FAILED request_id /
--      conflict, as the documents answer, with `kept` (the first answer) so the form can name the record. Another user: DUPLICATE {field: request_id}, as the documents answer.
--   D. A payload that names a record (`id`) is an update: a repeat sets the same values again, so its request id is checked for its form and
--      not kept (as the documents' draft saves do). No request id, or null: exactly the behaviour before this file.
--   E. What is kept is the answer, less what a repeat does not need: no amount of a salary, a component or a payslip, no account number of a
--      payment method, no units or barcodes of an item; of a warning only its code and field, never the other party it names (who repeats the
--      call may no longer be allowed to see that party). request_hash is an unsalted md5 of the payload, and a payload may hold an amount: who
--      can read the table could find it by trying amounts. The table is private, RLS on, no grant to anyone, so only the database's owner can.
--   F. Rows are never removed by age: a few hundred bytes per record made by hand. A row removed by age would let a page left open longer than
--      that record twice. A company's rows go with it (on delete cascade); the platform's own (company_id null: plans, payment methods,
--      extensions) stay for good.
--   G. Two functions have no payload to carry the id and nothing that stops two at once: admin_subscription_extend ADDS months, barcode_generate
--      gave one unit two barcodes. No signature changes (the rule of scripts/check-rpc-signatures.ts: a change is a `_v2`): each gets a `_v2`
--      that claims, calls the old one, unchanged, and keeps its answer: barcode_generate_v2(company, item unit, request id) and
--      admin_subscription_extend_v2(company, {months, payment_note, request_id, expected_ends_at}). NOT needed, because two at once are stopped
--      already: member_invite (the company's row locked, one open invite per address) and payroll_run_create (an advisory lock, one live run per
--      month and branch).
--   H. An addition to a payslip removed since is answered with "gone": true; a barcode removed since is generated anew under the same id.
--   I. expected_ends_at (optional, null = it had none): the end of the subscription the admin saw. Another end now: VALIDATION_FAILED
--      {field: expected_ends_at, code: changed, ends_at}, nothing added. The app compared it before the call, where two admins could pass.
--
-- New: private.create_requests, private.create_claim, private.create_keep, public.admin_subscription_extend_v2, public.barcode_generate_v2
-- (scripts/rpc-signatures.json 189 -> 191). The bodies are the latest ones, with nothing changed outside the marks /*rq>*/ ... /*<rq*/ (scripts/__tests__/request-id-bodies.test.mjs).
set local lock_timeout = '5s';

create table private.create_requests (
  id            bigint generated always as identity primary key,
  company_id    uuid references public.companies (id) on delete cascade,   -- null = a platform function
  request_id    uuid not null,
  rpc           text not null,
  request_hash  text not null,
  response      jsonb not null,
  created_by    uuid not null,
  created_at    timestamptz not null default now(),
  constraint create_requests_company_request_uq unique nulls not distinct (company_id, request_id)
);
alter table private.create_requests enable row level security;
revoke all on private.create_requests from public, anon, authenticated;

-- What this call is: null = no request id (or an update), go on as before; {.., response} = made already, answer it; else a claim for create_keep.
-- p_permission / p_branches: what else the first call was allowed (one branch or an array of them; none = the whole company), asked again
-- before a replay or a conflict is answered.
create function private.create_claim(p_company_id uuid, p_rpc text, p_payload jsonb, p_permission text default null, p_branches jsonb default null)
returns jsonb
language plpgsql set search_path = ''
as $$
declare
  v_req uuid;
  v_hash text;
  v_was private.create_requests%rowtype;
  v_b text;
begin
  if coalesce(jsonb_typeof(p_payload -> 'request_id'), 'null') = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_payload -> 'request_id') <> 'string'
     or (p_payload ->> 'request_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_payload -> 'id'), 'null') <> 'null' then
    return null;
  end if;
  v_req := (p_payload ->> 'request_id')::uuid;
  v_hash := md5((p_payload - 'request_id')::text);

  -- two at once with one id: the second waits here, then sees what the first made
  perform pg_advisory_xact_lock(hashtextextended('create_request:' || coalesce(p_company_id::text, '') || ':' || v_req::text, 0));
  if p_company_id is null then
    select * into v_was from private.create_requests r where r.company_id is null and r.request_id = v_req;
  else
    select * into v_was from private.create_requests r where r.company_id = p_company_id and r.request_id = v_req;
  end if;
  if v_was.id is null then
    return jsonb_build_object('company_id', p_company_id, 'request_id', v_req, 'rpc', p_rpc, 'request_hash', v_hash);
  end if;

  if v_was.created_by is distinct from auth.uid() then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
  end if;
  -- before anything of the first call is said, a conflict too; a branch that is no uuid is the body's to refuse
  if p_permission is not null then
    perform private.authorize(p_company_id, p_permission);
    for v_b in select e #>> '{}' from jsonb_array_elements(case jsonb_typeof(p_branches) when 'array' then p_branches when 'string' then jsonb_build_array(p_branches)
                                                                                          else '[]'::jsonb end) e loop
      if v_b ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        perform private.authorize(p_company_id, p_permission, v_b::uuid);
      end if;
    end loop;
  end if;
  if v_was.rpc <> p_rpc or v_was.request_hash <> v_hash then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = (jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))
                || case when v_was.rpc = p_rpc and jsonb_typeof(v_was.response) = 'object' then jsonb_build_object('kept', v_was.response - 'warnings') else '{}'::jsonb end)::text;
  end if;
  return jsonb_build_object('company_id', p_company_id, 'request_id', v_req, 'rpc', p_rpc, 'request_hash', v_hash,
    'response', case when jsonb_typeof(v_was.response) = 'object' then v_was.response || '{"replayed": true}'::jsonb else v_was.response end);
end $$;

-- Keeps the answer of a claimed call (p_keys: these keys of it alone; E: of a warning its code and field) and gives the answer back whole. No
-- claim: only gives it back. A plain insert: were the claim's lock ever to fail, the unique constraint refuses the second and its record with it.
create function private.create_keep(p_claim jsonb, p_response jsonb, p_keys text[] default null)
returns jsonb
language plpgsql set search_path = ''
as $$
declare
  v_keep jsonb := p_response;
begin
  if p_claim is not null then
    if p_keys is not null then
      select coalesce(jsonb_object_agg(k, p_response -> k), '{}'::jsonb) into v_keep from unnest(p_keys) k where p_response ? k;
    end if;
    if jsonb_typeof(v_keep -> 'warnings') = 'array' then
      v_keep := v_keep || jsonb_build_object('warnings', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('code', w -> 'code', 'field', w -> 'field')) order by n), '[]'::jsonb)
                                                            from jsonb_array_elements(v_keep -> 'warnings') with ordinality x(w, n)));
    end if;
    insert into private.create_requests (company_id, request_id, rpc, request_hash, response, created_by)
    values ((p_claim ->> 'company_id')::uuid, (p_claim ->> 'request_id')::uuid, p_claim ->> 'rpc', p_claim ->> 'request_hash', v_keep, auth.uid());
  end if;
  return p_response;
end $$;
revoke execute on function private.create_claim(uuid, text, jsonb, text, jsonb), private.create_keep(jsonb, jsonb, text[]) from public, anon, authenticated;

-- ================================================================ public.admin_subscription_extend_v2 (G, I): one id, one extension
create function public.admin_subscription_extend_v2(p_company_id uuid, p_extension jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb;
  v_rq jsonb;
  v_ends timestamptz;
begin
  -- who may: the checks of admin_subscription_extend, before a repeat is answered
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if p_extension is null or jsonb_typeof(p_extension) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'extension', 'code', 'invalid')))::text;
  end if;
  select jsonb_agg(jsonb_build_object('field', k, 'code', 'unknown') order by k collate "C") into v_errors
    from jsonb_object_keys(p_extension) k where k not in ('months', 'payment_note', 'request_id', 'expected_ends_at');
  if v_errors is null and coalesce(p_extension ->> 'months', '') !~ '^[0-9]{1,3}$' then
    v_errors := jsonb_build_array(jsonb_build_object('field', 'months', 'code', 'invalid'));
  end if;
  if v_errors is null and p_extension ? 'expected_ends_at' then
    begin
      v_ends := (p_extension ->> 'expected_ends_at')::timestamptz;
    exception when others then
      v_errors := jsonb_build_array(jsonb_build_object('field', 'expected_ends_at', 'code', 'invalid'));
    end;
  end if;
  if v_errors is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- what he saw is no part of what he asks: the page read again after a lost answer shows the end that press made
  v_rq := private.create_claim(null, 'admin_subscription_extend', (p_extension - 'expected_ends_at') || jsonb_build_object('company_id', p_company_id));
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  if p_extension ? 'expected_ends_at' then
    -- the lock admin_subscription_extend takes next: two admins at once are compared one after the other
    perform 1 from public.companies c where c.id = p_company_id and c.subscription_ends_at is not distinct from v_ends for no key update;
    if not found and exists (select 1 from public.companies c where c.id = p_company_id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'expected_ends_at', 'code', 'changed',
                   'ends_at', (select c.subscription_ends_at from public.companies c where c.id = p_company_id))))::text;
    end if;
  end if;
  return private.create_keep(v_rq, public.admin_subscription_extend(p_company_id, (p_extension ->> 'months')::int, p_extension ->> 'payment_note'));
end $$;

-- ================================================================ public.barcode_generate_v2 (G, H): one id, one barcode
create function public.barcode_generate_v2(p_company_id uuid, p_item_unit_id uuid, p_request_id uuid default null)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_rq jsonb;
  v_barcode text;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');
  v_rq := private.create_claim(p_company_id, 'barcode_generate', jsonb_build_object('item_unit_id', p_item_unit_id, 'request_id', p_request_id));
  -- the barcode this id made, while the unit still has it; one removed since is made anew, and its row then holds the new one
  if v_rq ? 'response' and exists (select 1 from public.item_barcodes b where b.company_id = p_company_id and b.item_unit_id = p_item_unit_id
                                                                          and b.barcode = v_rq ->> 'response') then
    return v_rq ->> 'response';
  end if;
  v_barcode := public.barcode_generate(p_company_id, p_item_unit_id);
  if v_rq ? 'response' then
    update private.create_requests r set response = to_jsonb(v_barcode) where r.company_id = p_company_id and r.request_id = p_request_id;
    return v_barcode;
  end if;
  return private.create_keep(v_rq, to_jsonb(v_barcode)) #>> '{}';
end $$;

revoke execute on function public.admin_subscription_extend_v2(uuid, jsonb), public.barcode_generate_v2(uuid, uuid, uuid) from public, anon;
grant execute on function public.admin_subscription_extend_v2(uuid, jsonb), public.barcode_generate_v2(uuid, uuid, uuid) to authenticated;

-- ================================================================ public.customer_upsert (body of 20270121000005_sales_customer_identity.sql + the marked lines)
create or replace function public.customer_upsert(p_company_id uuid, p_customer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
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
/*rq>*/  v_rq := private.create_claim(p_company_id, 'customer_upsert', p_customer, 'sales.customers.manage', p_customer -> 'branch_ids');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_customer := p_customer - 'request_id';
/*<rq*/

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

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'customer_type', v_type, 'warnings', v_warn)/*rq>*/)/*<rq*/;   -- M5: + customer_type, warnings
end $$;

-- ================================================================ public.supplier_upsert (body of 20270121000006_pur_supplier_identity.sql + the marked lines)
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
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'warnings', v_warn, 'bank_changed', v_bank_changed)/*rq>*/)/*<rq*/;   -- M6: + warnings, bank_changed
end $$;

-- ================================================================ public.employee_upsert (body of 20270120000007_hr_core.sql + the marked lines)
create or replace function public.employee_upsert(p_company_id uuid, p_employee jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.employees%rowtype;
  v_k text;
  v_code text;
  v_name text;
  v_phone text;
  v_branch uuid;
  v_dept uuid;
  v_dname text;
  v_job text;
  v_member uuid;
  v_pay text;
  v_bank text;
  v_hired date;
  v_ended date;
  v_notes text;
  v_n bigint;
  v_cname text;
  v_bactive boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_employee is null or jsonb_typeof(p_employee) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'employee', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'employee_upsert', p_employee, 'hr.employees.manage', p_employee -> 'branch_id');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_employee := p_employee - 'request_id';
/*<rq*/

  -- ---------------------------------------------------------------- the row to change (the caller must cover its current branch)
  if coalesce(jsonb_typeof(p_employee -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_employee -> 'id') <> 'string' or (p_employee ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_employee ->> 'id')::uuid;
    select e.* into v_cur from public.employees e where e.company_id = p_company_id and e.id = v_id for no key update of e;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'hr.employees.manage', v_cur.branch_id);
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.full_name; v_phone := v_cur.phone; v_branch := v_cur.branch_id; v_dept := v_cur.department_id;
    v_job := v_cur.job_title; v_member := v_cur.member_id; v_pay := v_cur.pay_method; v_bank := v_cur.bank_account_display;
    v_hired := v_cur.hired_on; v_ended := v_cur.ended_on; v_notes := v_cur.notes;
  else
    v_new := true;
    v_pay := 'cash';
  end if;

  -- ---------------------------------------------------------------- fields (only the keys present change; a json null clears a nullable one)
  for v_k in select k from jsonb_object_keys(p_employee) k loop
    if v_k not in ('id', 'code', 'full_name', 'phone', 'branch_id', 'department_id', 'department_name', 'job_title', 'member_id', 'pay_method',
                   'bank_account_display', 'hired_on', 'ended_on', 'notes') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_employee ? 'full_name' then
    v_name := case when jsonb_typeof(p_employee -> 'full_name') = 'string' then btrim(p_employee ->> 'full_name') end;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'full_name', 'code', case when v_name is null or v_name = '' then 'required' else 'invalid' end);
    end if;
  end if;
  if p_employee ? 'code' and coalesce(jsonb_typeof(p_employee -> 'code'), 'null') <> 'null' then
    v_code := case when jsonb_typeof(p_employee -> 'code') = 'string' then btrim(p_employee ->> 'code') end;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_employee -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_employee ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_employee -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'job_title' then
    v_job := null;
    if jsonb_typeof(p_employee -> 'job_title') = 'string' then
      v_job := nullif(btrim(p_employee ->> 'job_title'), '');
      if char_length(v_job) > 120 then v_errors := v_errors || jsonb_build_object('field', 'job_title', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'job_title') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'job_title', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'bank_account_display' then
    v_bank := null;
    if jsonb_typeof(p_employee -> 'bank_account_display') = 'string' then
      v_bank := nullif(btrim(p_employee ->> 'bank_account_display'), '');
      if char_length(v_bank) > 60 then v_errors := v_errors || jsonb_build_object('field', 'bank_account_display', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'bank_account_display') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'bank_account_display', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_employee -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_employee ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_employee -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_employee ? 'pay_method' then
    if jsonb_typeof(p_employee -> 'pay_method') = 'string' and (p_employee ->> 'pay_method') in ('cash', 'bank') then
      v_pay := p_employee ->> 'pay_method';
    else
      v_errors := v_errors || jsonb_build_object('field', 'pay_method', 'code', 'invalid');
    end if;
  end if;
  -- dates
  if v_new or p_employee ? 'hired_on' then
    v_hired := null;
    if coalesce(jsonb_typeof(p_employee -> 'hired_on'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'hired_on', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_employee -> 'hired_on') <> 'string' or (p_employee ->> 'hired_on') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_hired := (p_employee ->> 'hired_on')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'hired_on', 'code', 'invalid');
      end;
    end if;
  end if;
  if p_employee ? 'ended_on' then
    v_ended := null;
    if jsonb_typeof(p_employee -> 'ended_on') <> 'null' then
      begin
        if jsonb_typeof(p_employee -> 'ended_on') <> 'string' or (p_employee ->> 'ended_on') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_ended := (p_employee ->> 'ended_on')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'ended_on', 'code', 'invalid');
      end;
    end if;
  end if;
  if v_hired is not null and v_ended is not null and v_ended < v_hired then
    v_errors := v_errors || jsonb_build_object('field', 'ended_on', 'code', 'before_hire');
  end if;
  -- the branch (a new or moved employee: an active branch the caller covers)
  if v_new or p_employee ? 'branch_id' then
    if coalesce(jsonb_typeof(p_employee -> 'branch_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    elsif jsonb_typeof(p_employee -> 'branch_id') <> 'string' or (p_employee ->> 'branch_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    else
      select b.is_active into v_bactive from public.branches b where b.company_id = p_company_id and b.id = (p_employee ->> 'branch_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      elsif (p_employee ->> 'branch_id')::uuid is distinct from v_branch then
        perform private.authorize(p_company_id, 'hr.employees.manage', (p_employee ->> 'branch_id')::uuid);
        if not v_bactive then
          v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
        end if;
        v_branch := (p_employee ->> 'branch_id')::uuid;
      end if;
    end if;
  end if;
  -- the department: an id of the company, or a name (found case-insensitively, else created below)
  if p_employee ? 'department_id' and p_employee ? 'department_name'
     and coalesce(jsonb_typeof(p_employee -> 'department_id'), 'null') <> 'null' and coalesce(jsonb_typeof(p_employee -> 'department_name'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'conflict');
  elsif p_employee ? 'department_id' then
    v_dept := null;
    if jsonb_typeof(p_employee -> 'department_id') = 'string' and (p_employee ->> 'department_id') ~ c_uuid then
      v_dept := (p_employee ->> 'department_id')::uuid;
      if not exists (select 1 from public.departments d where d.company_id = p_company_id and d.id = v_dept) then
        v_errors := v_errors || jsonb_build_object('field', 'department_id', 'code', 'not_found');
      end if;
    elsif jsonb_typeof(p_employee -> 'department_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'department_id', 'code', 'invalid');
    end if;
  elsif p_employee ? 'department_name' then
    v_dept := null;
    if jsonb_typeof(p_employee -> 'department_name') = 'string' then
      v_dname := nullif(btrim(p_employee ->> 'department_name'), '');
      if char_length(v_dname) > 120 or v_dname ~ '[\u0001-\u001f\u007f]' then
        v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'invalid');
        v_dname := null;
      end if;
    elsif jsonb_typeof(p_employee -> 'department_name') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'department_name', 'code', 'invalid');
    end if;
  end if;
  -- the linked member (B): a member of THIS company, linked to no other employee
  if p_employee ? 'member_id' then
    v_member := null;
    if jsonb_typeof(p_employee -> 'member_id') = 'string' and (p_employee ->> 'member_id') ~ c_uuid then
      v_member := (p_employee ->> 'member_id')::uuid;
      if not exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_member) then
        v_errors := v_errors || jsonb_build_object('field', 'member_id', 'code', 'not_found');
        v_member := null;
      end if;
    elsif jsonb_typeof(p_employee -> 'member_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'member_id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_member is not null and exists (select 1 from public.employees e where e.company_id = p_company_id and e.member_id = v_member
                                                                        and e.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'member_id')::text;
  end if;

  -- ---------------------------------------------------------------- the department by name (created when absent)
  if v_dname is not null then
    select d.id into v_dept from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_dname);
    if v_dept is null then
      insert into public.departments (company_id, name_ar, created_by, updated_by) values (p_company_id, v_dname, auth.uid(), auth.uid())
      on conflict (company_id, lower(btrim(name_ar))) do nothing
      returning id into v_dept;
      if v_dept is null then
        select d.id into v_dept from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_dname);
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- code (new employees: the next E00001, serialized per company)
  if v_new or (p_employee ? 'code' and coalesce(jsonb_typeof(p_employee -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('employee_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_employee ? 'code') or jsonb_typeof(p_employee -> 'code') = 'null') then
    select coalesce(max(substr(e.code, 2)::bigint), 0) + 1 into v_n
      from public.employees e where e.company_id = p_company_id and e.code ~* '^E[0-9]{1,15}$';
    v_code := 'E' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.employees e where e.company_id = p_company_id and lower(e.code) = lower(v_code) and e.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write (the row trigger audits it)
  begin
    if v_new then
      insert into public.employees (company_id, branch_id, department_id, member_id, code, full_name, phone, job_title, pay_method,
                                    bank_account_display, hired_on, ended_on, status, notes, created_by, updated_by)
      values (p_company_id, v_branch, v_dept, v_member, v_code, v_name, v_phone, v_job, v_pay, v_bank, v_hired, v_ended,
              case when v_ended is null then 'active' else 'ended' end, v_notes, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.employees e
         set branch_id = v_branch, department_id = v_dept, member_id = v_member, code = v_code, full_name = v_name, phone = v_phone,
             job_title = v_job, pay_method = v_pay, bank_account_display = v_bank, hired_on = v_hired, ended_on = v_ended,
             status = case when v_ended is null then 'active' else 'ended' end, notes = v_notes, updated_at = now(), updated_by = auth.uid()
       where e.company_id = p_company_id and e.id = v_id;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname = 'employees_company_code_uq' then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
    elsif v_cname = 'employees_company_id_member_id_key' then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'member_id')::text;
    end if;
    raise;
  end;
  if not v_new and v_cur.ended_on is distinct from v_ended then
    perform private.audit_event(p_company_id, case when v_ended is null then 'employee_reactivate' else 'employee_end' end, 'employees', v_id, v_code,
      jsonb_build_object('ended_on', v_ended, 'was', v_cur.ended_on));
  end if;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'status', case when v_ended is null then 'active' else 'ended' end)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.employee_salary_set (body of 20270120000007_hr_core.sql + the marked lines)
create or replace function public.employee_salary_set(p_company_id uuid, p_employee_id uuid, p_salary jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_emp public.employees%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_from date;
  v_basic numeric;
  v_cur text := 'SDG';
  v_id uuid;
  v_created boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  select e.* into v_emp from public.employees e where e.company_id = p_company_id and e.id = p_employee_id for share of e;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.employees.manage', v_emp.branch_id);
  perform private.authorize(p_company_id, 'hr.payroll.view', v_emp.branch_id);
  if p_salary is null or jsonb_typeof(p_salary) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'salary', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'employee_salary_set', p_salary || jsonb_build_object('employee_id', p_employee_id));
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_salary := p_salary - 'request_id';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_salary) k loop
    if v_k not in ('effective_from', 'basic', 'currency') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_salary -> 'effective_from'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_salary -> 'effective_from') <> 'string' or (p_salary ->> 'effective_from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_from := (p_salary ->> 'effective_from')::date;
      if v_from < v_emp.hired_on then
        v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'before_hire', 'hired_on', v_emp.hired_on);
      elsif v_emp.ended_on is not null and v_from > v_emp.ended_on then
        v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'after_end', 'ended_on', v_emp.ended_on);
      end if;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_salary -> 'basic'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'basic', 'code', 'required');
  elsif jsonb_typeof(p_salary -> 'basic') <> 'number' or (p_salary ->> 'basic')::numeric < 0 or (p_salary ->> 'basic')::numeric >= 1000000000000
        or (p_salary ->> 'basic')::numeric <> round((p_salary ->> 'basic')::numeric, 2) then
    v_errors := v_errors || jsonb_build_object('field', 'basic', 'code', 'invalid');
  else
    v_basic := (p_salary ->> 'basic')::numeric;
  end if;
  if coalesce(jsonb_typeof(p_salary -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_salary -> 'currency') = 'string' and (p_salary ->> 'currency') in ('SDG', 'USD') then
      v_cur := p_salary ->> 'currency';   -- q4: a USD basic is fixed in SDG at the approval-day rate by the payroll (T005 Task 8)
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  insert into public.employee_salary (company_id, employee_id, effective_from, basic, currency, created_by, updated_by)
  values (p_company_id, v_emp.id, v_from, v_basic, v_cur, auth.uid(), auth.uid())
  on conflict (company_id, employee_id, effective_from) do update
    set basic = excluded.basic, currency = excluded.currency, updated_at = now(), updated_by = auth.uid()
  returning id, (xmax = 0) into v_id, v_created;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'employee_id', v_emp.id, 'effective_from', v_from, 'basic', v_basic, 'currency', v_cur, 'created', v_created)/*rq>*/, array['id', 'employee_id', 'effective_from', 'created'])/*<rq*/;
end $$;

-- ================================================================ public.employee_component_set (body of 20270120000007_hr_core.sql + the marked lines)
create or replace function public.employee_component_set(p_company_id uuid, p_employee_id uuid, p_component jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_emp public.employees%rowtype;
  v_comp public.pay_components%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_rate numeric;
  v_from date;
  v_to date;
  v_id uuid;
  v_created boolean;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  -- fix round 1 (m1): FOR NO KEY UPDATE - two sets of one employee queue, so not_latest / the closing of the earlier row see each other
  select e.* into v_emp from public.employees e where e.company_id = p_company_id and e.id = p_employee_id for no key update of e;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.employees.manage', v_emp.branch_id);
  perform private.authorize(p_company_id, 'hr.payroll.view', v_emp.branch_id);
  if p_component is null or jsonb_typeof(p_component) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'component', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'employee_component_set', p_component || jsonb_build_object('employee_id', p_employee_id));
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_component := p_component - 'request_id';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_component) k loop
    if v_k not in ('component_id', 'rate', 'effective_from', 'effective_to') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_component -> 'component_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'required');
  elsif jsonb_typeof(p_component -> 'component_id') <> 'string' or (p_component ->> 'component_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'invalid');
  else
    select c.* into v_comp from public.pay_components c where c.company_id = p_company_id and c.id = (p_component ->> 'component_id')::uuid;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'not_found');
    elsif not v_comp.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'component_id', 'code', 'inactive');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'rate'), 'null') <> 'null' then
    if jsonb_typeof(p_component -> 'rate') = 'number' and (p_component ->> 'rate')::numeric >= 0 and (p_component ->> 'rate')::numeric < 1000000000000
       and (p_component ->> 'rate')::numeric = round((p_component ->> 'rate')::numeric, 4)
       and (v_comp.calc is distinct from 'percent_of_basic' or (p_component ->> 'rate')::numeric <= 100) then
      v_rate := (p_component ->> 'rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'effective_from'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_component -> 'effective_from') <> 'string' or (p_component ->> 'effective_from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_from := (p_component ->> 'effective_from')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_component -> 'effective_to'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_component -> 'effective_to') <> 'string' or (p_component ->> 'effective_to') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_to := (p_component ->> 'effective_to')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'effective_to', 'code', 'invalid');
    end;
  end if;
  if v_from is not null and v_from < v_emp.hired_on then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'before_hire', 'hired_on', v_emp.hired_on);
  elsif v_from is not null and v_emp.ended_on is not null and v_from > v_emp.ended_on then   -- fix round 1 (m2): as employee_salary_set
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'after_end', 'ended_on', v_emp.ended_on);
  end if;
  if v_from is not null and v_to is not null and v_to < v_from then
    v_errors := v_errors || jsonb_build_object('field', 'effective_to', 'code', 'before_start');
  end if;
  if jsonb_array_length(v_errors) = 0
     and exists (select 1 from public.employee_components x where x.company_id = p_company_id and x.employee_id = v_emp.id
                                                               and x.component_id = v_comp.id and x.effective_from > v_from) then
    v_errors := v_errors || jsonb_build_object('field', 'effective_from', 'code', 'not_latest');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- a new start closes the open earlier row of the same component the day before (D)
  update public.employee_components x set effective_to = v_from - 1, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.employee_id = v_emp.id and x.component_id = v_comp.id
     and x.effective_from < v_from and (x.effective_to is null or x.effective_to >= v_from);
  insert into public.employee_components (company_id, employee_id, component_id, rate, effective_from, effective_to, created_by, updated_by)
  values (p_company_id, v_emp.id, v_comp.id, v_rate, v_from, v_to, auth.uid(), auth.uid())
  on conflict (company_id, employee_id, component_id, effective_from) do update
    set rate = excluded.rate, effective_to = excluded.effective_to, updated_at = now(), updated_by = auth.uid()
  returning id, (xmax = 0) into v_id, v_created;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'employee_id', v_emp.id, 'component_id', v_comp.id, 'rate', v_rate, 'effective_from', v_from,
                            'effective_to', v_to, 'created', v_created)/*rq>*/, array['id', 'employee_id', 'component_id', 'effective_from', 'created'])/*<rq*/;
end $$;

-- ================================================================ public.item_upsert (body of 20270120000004_pur_invoices.sql + the marked lines)
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.items%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_category uuid;
  v_kind text;
  v_base uuid;
  v_currency text;
  v_tax uuid;
  v_track boolean;
  v_weighed boolean;
  v_scale text;
  v_alert int;
  v_min numeric;
  v_active boolean;
  v_has_units boolean;
  v_has_prices boolean;
  v_units jsonb;
  v_prices jsonb;
  v_pu jsonb := '[]'::jsonb;        -- parsed units: [{unit_id, factor, barcodes | null}]
  v_pp jsonb := '[]'::jsonb;        -- parsed prices: [{price_list_id, unit_id, price}]
  v_unit_ids uuid[] := '{}';
  v_all_barcodes text[] := '{}';
  v_e jsonb;
  v_i int;
  v_b jsonb;
  v_j int;
  v_tmp uuid;
  v_num numeric;
  v_txt text;
  v_moves boolean := false;
  v_prices_change boolean := false;
  v_dup text;
  v_cname text;
  v_pgdetail text;
  v_ref_active boolean;               -- T003 Task 8 (R39 m-2): is the category / unit a NEW reference active
  v_field text;                       -- final fix wave (I-1 / M-1): the stock-identity field that changes
  v_docs jsonb;                       -- final fix wave (I-1): the open documents that hold the item
  v_scale_bad boolean := false;       -- final fix wave (I-4): the scale code itself is wrong (no extra 'required')
  r record;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_item is null or jsonb_typeof(p_item) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'item_upsert', p_item, case when jsonb_typeof(p_item -> 'prices') = 'array' and p_item -> 'prices' <> '[]'::jsonb then 'inventory.prices.manage' end);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_item := p_item - 'request_id';
/*<rq*/

  -- ---------------------------------------------------------------- identity
  if coalesce(jsonb_typeof(p_item -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_item -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_item ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.items i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;

  -- start from the stored row (update) or the defaults (create); a key present then overrides
  if v_new then
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
  end if;

  -- ---------------------------------------------------------------- scalar fields
  if v_new or p_item ? 'code' then
    v_code := null;
    -- final fix wave (I-4): the invisible characters at the ends go (private.trim_ws, as the import); one left inside => invalid_chars
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := private.trim_ws(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid_chars');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_item ->> 'name_ar'); end if;   -- I-4
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_item ->> 'name_en'), '');   -- I-4
      if char_length(v_name_en) > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'kind' then
    if jsonb_typeof(p_item -> 'kind') = 'string' and (p_item ->> 'kind') in ('stock', 'service') then
      v_kind := p_item ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'price_currency' then
    if jsonb_typeof(p_item -> 'price_currency') = 'string' and (p_item ->> 'price_currency') in ('SDG', 'USD') then
      v_currency := p_item ->> 'price_currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'price_currency', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'track_batches' then
    if jsonb_typeof(p_item -> 'track_batches') = 'boolean' then
      v_track := (p_item ->> 'track_batches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_weighed' then
    if jsonb_typeof(p_item -> 'is_weighed') = 'boolean' then
      v_weighed := (p_item ->> 'is_weighed')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_weighed', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_active' then
    if jsonb_typeof(p_item -> 'is_active') = 'boolean' then
      v_active := (p_item ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'scale_code' then
    v_scale := null;
    if jsonb_typeof(p_item -> 'scale_code') = 'string' then
      v_scale := private.trim_ws(p_item ->> 'scale_code');   -- I-4
      if v_scale ~ '[^\u0001-\u007f]' then
        -- I-4: Arabic-Indic / Persian digits or a mark inside: invalid_chars, as the import says
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid_chars');
        v_scale := null; v_scale_bad := true;
      elsif v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null; v_scale_bad := true;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
      v_scale_bad := true;
    end if;
  end if;
  if p_item ? 'expiry_alert_days' and jsonb_typeof(p_item -> 'expiry_alert_days') <> 'null' then
    if jsonb_typeof(p_item -> 'expiry_alert_days') = 'number'
       and (p_item ->> 'expiry_alert_days')::numeric = trunc((p_item ->> 'expiry_alert_days')::numeric)
       and (p_item ->> 'expiry_alert_days')::numeric between 0 and 3650 then
      v_alert := (p_item ->> 'expiry_alert_days')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expiry_alert_days', 'code', 'invalid');
    end if;
  elsif p_item ? 'expiry_alert_days' then
    v_alert := 30;
  end if;
  if p_item ? 'min_stock' then
    v_min := null;
    if jsonb_typeof(p_item -> 'min_stock') = 'number' then
      v_num := (p_item ->> 'min_stock')::numeric;
      if v_num < 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
        v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
      else
        v_min := v_num;
      end if;
    elsif jsonb_typeof(p_item -> 'min_stock') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
    end if;
  end if;

  -- ---------------------------------------------------------------- references: category, base unit, tax
  if p_item ? 'category_id' then
    v_category := null;
    if jsonb_typeof(p_item -> 'category_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'category_id')::uuid;
        if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp) then
          v_category := v_tmp;
          -- T003 Task 8 (R39 m-2): a NEW reference to an inactive category is refused; the row is locked FOR SHARE so that a deactivation
          -- (item_category_upsert takes it FOR UPDATE) waits for this transaction and then finds the item (IN_USE), or has committed and is seen here
          if v_tmp is distinct from v_cur.category_id then
            select c.is_active into v_ref_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'tax_id' then
    v_tax := null;
    if jsonb_typeof(p_item -> 'tax_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'tax_id')::uuid;
        if exists (select 1 from public.taxes t where t.company_id = p_company_id and t.id = v_tmp) then
          v_tax := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'tax_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'base_unit_id' then
    v_base := null;
    if jsonb_typeof(p_item -> 'base_unit_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'base_unit_id')::uuid;
        if exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
          v_base := v_tmp;
          -- T003 Task 8 (R39 m-2), as the category above (unit_upsert locks the row FOR UPDATE). A unit the item ALREADY holds in item_units is
          -- not a new reference (round 2): making it the base unit is allowed even when it has been deactivated since.
          if v_tmp is distinct from v_cur.base_unit_id
             and not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_cur.id and iu.unit_id = v_tmp) then
            select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
    end if;
  end if;

  -- cross-field rules (I-4: a scale code already refused as invalid / invalid_chars adds no 'required')
  if v_scale_bad then
    null;
  elsif v_weighed and v_scale is null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'required');
  elsif not v_weighed and v_scale is not null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'not_allowed');
  end if;
  if v_kind = 'service' and v_track then
    v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'not_allowed');
  end if;

  -- ---------------------------------------------------------------- units
  v_has_units := p_item ? 'units';
  if v_new and not v_has_units then
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  elsif v_has_units then
    v_units := p_item -> 'units';
    if jsonb_typeof(v_units) <> 'array' or jsonb_array_length(v_units) = 0 or jsonb_array_length(v_units) > 20 then
      v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_units) with ordinality e loop
        declare
          v_uid uuid;
          v_factor numeric;
          v_bcs jsonb := null;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          -- unit
          v_uid := null;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              if not exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'not_found');
              elsif v_tmp = any (v_unit_ids) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'duplicate');
              else
                v_uid := v_tmp;
                v_unit_ids := v_unit_ids || v_tmp;
                -- T003 Task 8 (R39 m-2): a unit the item does not have yet must be active (locked FOR SHARE, as above)
                if not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                  select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
                  if not v_ref_active then
                    v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'inactive');
                  end if;
                end if;
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- factor: > 0, numeric(20,6)
          if jsonb_typeof(v_e -> 'factor') = 'number' then
            v_num := (v_e ->> 'factor')::numeric;
            if v_num <= 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
            else
              v_factor := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
          end if;
          -- the base unit: factor exactly 1
          if v_uid is not null and v_uid is not distinct from v_base then
            if v_factor is not null and v_factor <> 1 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'base_factor');
            end if;
          -- T003 9c (R52): a factor that is not a whole number makes part of a base unit, so the base unit must take fractions (else a count in
          -- the base unit could not record the balance); the answer is to make the smallest unit the base. This also refuses moving the item to
          -- a whole-only base while it keeps such a factor (the payload's factors are relative to the new base). The base unit row is taken FOR
          -- SHARE, so unit_upsert (FOR UPDATE, then it looks for such factors) and this save never pass each other.
          elsif v_factor is not null and v_factor <> trunc(v_factor) and v_base is not null
                and not coalesce((select u.allows_fractions from public.units u where u.company_id = p_company_id and u.id = v_base for share), false) then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'fraction_base');
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                -- final fix wave (I-4): explicit code points, not the collation: a blank or a control inside (or a length outside 1..64) is
                -- invalid; any other character outside printable ASCII (Arabic-Indic digits, marks) is invalid_chars, as the import says
                if jsonb_typeof(v_b) = 'string' then v_txt := private.trim_ws(v_b #>> '{}'); end if;
                if v_txt is null or v_txt = '' or char_length(v_txt) > 64 or v_txt ~ '[\u0001-\u0020\u007f]' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt !~ '^[\u0021-\u007e]+$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid_chars');
                elsif v_txt = any (v_all_barcodes) then
                  -- the same barcode twice in one payload (two units or two items' worth of data)
                  raise exception using errcode = 'P0001', message = 'DUPLICATE',
                    detail = jsonb_build_object('field', 'barcode', 'barcode', v_txt)::text;
                else
                  v_all_barcodes := v_all_barcodes || v_txt;
                  v_bcs := v_bcs || to_jsonb(v_txt);
                end if;
              end loop;
            end if;
          end if;
          if v_uid is not null and v_factor is not null then
            v_pu := v_pu || jsonb_build_object('unit_id', v_uid, 'factor', v_factor, 'barcodes', v_bcs);
          end if;
        end;
      end loop;
      -- the unit list must carry the base unit (with factor 1)
      if v_base is not null and not (v_base = any (v_unit_ids)) then
        v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'base_unit_required');
      end if;
    end if;
  elsif p_item ? 'base_unit_id' and v_base is distinct from v_cur.base_unit_id then
    -- a new base unit needs the unit list that carries its factor 1
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  end if;

  -- ---------------------------------------------------------------- prices
  v_has_prices := p_item ? 'prices';
  if v_has_prices then
    v_prices := p_item -> 'prices';
    if jsonb_typeof(v_prices) <> 'array' or jsonb_array_length(v_prices) > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'prices', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_prices) with ordinality e loop
        declare
          v_pl uuid;
          v_unit_ref uuid;
          v_price numeric;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          if jsonb_typeof(v_e -> 'price_list_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'price_list_id')::uuid;
              if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_tmp) then
                v_pl := v_tmp;
              else
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'not_found');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
          end if;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              -- the price is of one of the item's units: the payload's unit list, else the stored one
              if v_has_units then
                if v_tmp = any (v_unit_ids) then v_unit_ref := v_tmp; end if;
              elsif not v_new and exists (select 1 from public.item_units iu
                                           where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                v_unit_ref := v_tmp;
              end if;
              if v_unit_ref is null then
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'not_in_item');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- numeric(20,4), not negative
          if jsonb_typeof(v_e -> 'price') = 'number' then
            v_num := (v_e ->> 'price')::numeric;
            if v_num < 0 or v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
            else
              v_price := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
          end if;
          if v_pl is not null and v_unit_ref is not null and v_price is not null then
            if exists (select 1 from jsonb_array_elements(v_pp) x
                        where (x ->> 'price_list_id')::uuid = v_pl and (x ->> 'unit_id')::uuid = v_unit_ref) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'duplicate');
            else
              v_pp := v_pp || jsonb_build_object('price_list_id', v_pl, 'unit_id', v_unit_ref, 'price', v_price);
            end if;
          end if;
        end;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- uniqueness with a clear message
  if exists (select 1 from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_code)
                and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  if v_scale is not null and exists (select 1 from public.items i where i.company_id = p_company_id
                                       and i.scale_code = v_scale and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'scale_code')::text;
  end if;
  if cardinality(v_all_barcodes) > 0 then
    select b.barcode into v_dup
      from public.item_barcodes b
     where b.company_id = p_company_id and b.barcode = any (v_all_barcodes) and b.item_id is distinct from v_id
     limit 1;
    if v_dup is not null then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'barcode', 'barcode', v_dup)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- prices through item_upsert need inventory.prices.manage
  if v_has_prices then
    if v_new then
      v_prices_change := jsonb_array_length(v_pp) > 0;
    else
      v_prices_change :=
        exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                 where not exists (select 1 from public.item_prices ip
                                     join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                                    where ip.company_id = p_company_id and ip.item_id = v_id
                                      and ip.price_list_id = x.price_list_id and iu.unit_id = x.unit_id and ip.price = x.price))
        or exists (select 1 from public.item_prices ip
                    join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                   where ip.company_id = p_company_id and ip.item_id = v_id
                     and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                                      where x.price_list_id = ip.price_list_id and x.unit_id = iu.unit_id));
    end if;
    if v_prices_change then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
    end if;
  end if;

  -- ---------------------------------------------------------------- dropping a unit that has prices needs inventory.prices.manage
  if not v_new and v_has_units then
    if exists (select 1 from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                  and (exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_unit_id = iu.id)
                       or exists (select 1 from public.branch_item_prices b where b.company_id = p_company_id and b.item_unit_id = iu.id))) then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      -- branch prices of the dropped units: every branch they sit in must be in the caller's scope (BRANCH_OUT_OF_SCOPE)
      for r in select distinct b.branch_id
                 from public.branch_item_prices b
                 join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by b.branch_id loop
        perform private.authorize(p_company_id, 'inventory.prices.manage', r.branch_id);
      end loop;
    end if;
  end if;

  -- ---------------------------------------------------------------- a currency change must not reinterpret stored prices
  if not v_new and v_currency is distinct from v_cur.price_currency then
    if exists (select 1 from public.branch_item_prices b join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_branch_prices')::text;
    end if;
    if exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_id = v_id) then
      -- the stored prices are in the old currency: only a holder of prices.manage may replace them, and every one must change
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      if not v_has_prices then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_prices')::text;
      end if;
      if exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                  join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                  join public.item_prices ip on ip.company_id = p_company_id and ip.item_unit_id = iu.id
                                            and ip.price_list_id = x.price_list_id
                 where ip.price = x.price and ip.price <> 0) then   -- 0 means the same in both currencies
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'prices_unchanged')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- items with stock moves keep their stock identity
  if not v_new then
    -- quantities are stored in base units, so the factor of a non-base unit may change; track_batches and the base unit may not
    -- (T003 Task 3 review I3: the kind may not leave 'stock' either, it would strand the item's stock and its ledger value)
    -- final fix wave (M-1): nor may is_weighed be cleared: a weighed item on a whole-only base legitimately holds up to 3 decimals
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') or (v_cur.is_weighed and not v_weighed) then
      v_field := case when v_track is distinct from v_cur.track_batches then 'track_batches'
                      when v_base is distinct from v_cur.base_unit_id then 'base_unit_id'
                      when v_cur.is_weighed and not v_weighed then 'is_weighed' else 'kind' end;
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'has_moves')::text;
      end if;
      -- final fix wave (I-1): an OPEN document holds quantities of the item in its current base unit (a transfer draft or a sent transfer, a
      -- write-off draft, a count in progress or submitted, which holds its items in stock_count_open_items), so it holds the stock identity
      -- like a move: a new base would re-scale them, and the other three would change how they post. The item row is locked FOR UPDATE above
      -- (the item first, as everywhere); every document writer takes the item row FOR KEY SHARE when it reads the item (and the line insert
      -- references it), so a save either committed before this check (and is seen here) or waits for this answer and reads the new row.
      select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
        from (select distinct x.doc from (
                select t.number as doc
                  from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
                 where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.item_id = v_id
                union all
                select a.number
                  from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
                 where a.company_id = p_company_id and a.status = 'draft' and l.item_id = v_id
                union all
                select v.number                                                                                      -- SV-a
                  from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
                 where v.company_id = p_company_id and v.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8))                                         -- T004: a draft sales invoice
                  from public.sales_invoices si join public.sales_invoice_lines l on l.company_id = si.company_id and l.invoice_id = si.id
                 where si.company_id = p_company_id and si.status = 'draft' and l.item_id = v_id
                union all
                select coalesce(pi.number, 'DRAFT-' || left(pi.id::text, 8))                                         -- T5-4: a draft purchase invoice
                  from public.purchase_invoices pi join public.purchase_invoice_lines l on l.company_id = pi.company_id and l.invoice_id = pi.id
                 where pi.company_id = p_company_id and pi.status = 'draft' and l.item_id = v_id
                union all
                select po.number                                                                                      -- T5-4: an open purchase order
                  from public.purchase_orders po join public.purchase_order_lines l on l.company_id = po.company_id and l.order_id = po.id
                 where po.company_id = p_company_id and po.status in ('draft', 'sent', 'partly_received') and l.item_id = v_id
                union all
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where i.company_id = p_company_id and i.id = v_id;
      if v_currency is distinct from v_cur.price_currency then
        perform private.audit_event(p_company_id, 'price_currency_change', 'items', v_id, v_code,
          jsonb_build_object('from', v_cur.price_currency, 'to', v_currency));
      end if;
    end if;

    if v_has_units then
      -- units that are no longer listed go, with their barcodes and prices; a unit a document still uses => IN_USE
      for r in select iu.id from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by iu.id loop
        begin
          delete from public.item_barcodes where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.branch_item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_units where company_id = p_company_id and id = r.id;
        exception when foreign_key_violation then
          raise exception using errcode = 'P0001', message = 'IN_USE',
            detail = jsonb_build_object('field', 'units', 'reason', 'referenced')::text;
        end;
      end loop;

      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, v_id, x.unit_id, x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric)
      on conflict (company_id, item_id, unit_id) do update
        set factor = excluded.factor, updated_at = now(), updated_by = auth.uid()
        where public.item_units.factor is distinct from excluded.factor;

      -- barcodes of the units that carry the key: drop what is no longer listed, add what is new
      delete from public.item_barcodes b
       using jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb),
             public.item_units iu
       where x.barcodes is not null and jsonb_typeof(x.barcodes) = 'array'
         and iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
         and b.company_id = p_company_id and b.item_unit_id = iu.id
         and not (b.barcode in (select jsonb_array_elements_text(x.barcodes)));
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      select p_company_id, v_id, iu.id, bc.barcode, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(x.barcodes) = 'array' then x.barcodes else '[]'::jsonb end) as bc(barcode)
       where not exists (select 1 from public.item_barcodes b
                          where b.company_id = p_company_id and b.item_unit_id = iu.id and b.barcode = bc.barcode);
    end if;

    if v_has_prices then
      delete from public.item_prices ip
       where ip.company_id = p_company_id and ip.item_id = v_id
         and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                           join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                          where x.price_list_id = ip.price_list_id and iu.id = ip.item_unit_id);
      insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
      select p_company_id, x.price_list_id, v_id, iu.id, x.price, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
      on conflict (company_id, price_list_id, item_unit_id) do update
        set price = excluded.price, updated_at = now(), updated_by = auth.uid()
        where public.item_prices.price is distinct from excluded.price;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  select jsonb_build_object(
           'id', v_id, 'code', v_code, 'created', v_new,
           'units', coalesce((select jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb))
                        order by iu.factor, iu.id)
                       from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id), '[]'::jsonb),
           'warnings', '[]'::jsonb)
    into v_result;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/v_result/*rq>*/, array['id', 'code', 'created'])/*<rq*/;
end $mz12_item_upsert$;

-- ================================================================ public.unit_upsert (body of 20261219000001_inv_manual_vouchers.sql + the marked lines)
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mz12_unit_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_frac boolean;                                   -- T003 9c (O22)
  v_docs jsonb;                                     -- T003 9c (O22)
  v_bal int;                                        -- T003 9c (O22)
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_unit is null or jsonb_typeof(p_unit) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'unit', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'unit_upsert', p_unit);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_unit := p_unit - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_unit -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_unit -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_unit ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- the row lock: an item_upsert that adds the unit waits for this answer
    select * into v_cur from public.units u where u.company_id = p_company_id and u.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;
  if v_new then
    v_active := true;
    v_frac := false;                                -- T003 9c (O22)
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
    v_frac := v_cur.allows_fractions;               -- T003 9c (O22)
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_unit ->> 'name_en'), '');
      if char_length(v_name_en) > 60 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_unit -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'is_active' then
    if jsonb_typeof(p_unit -> 'is_active') = 'boolean' then
      v_active := (p_unit ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- T003 9c (O22)
  if p_unit ? 'allows_fractions' then
    if jsonb_typeof(p_unit -> 'allows_fractions') = 'boolean' then
      v_frac := (p_unit ->> 'allows_fractions')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'allows_fractions', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and lower(private.trim_ws(u.name_ar)) = lower(v_name_ar) and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;
  -- T003 9c (O22): turning fractions off is refused while a fractional quantity of the unit is open: a line of an open document (transfer draft or
  -- sent, write-off draft, count in progress or submitted; a count is in the item's base unit) or a balance of an item whose base unit it is.
  -- The unit row is locked above (for update) and every quantity path reads the flags through private.qty_fraction_check, which takes the row
  -- for share before it accepts a fraction, so a save that is adding a fraction either committed before this check (and is seen) or waits
  -- and then sees the flag off. The O22/R54 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, GUARD T003-12 and here (the
  -- set-based ones cannot call the helper per row cheaply): a change to the rule is made in all four.
  if not v_new and v_cur.allows_fractions and not v_frac then
    with q as (
      select t.number as doc, l.item_id, l.unit_id, l.qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.unit_id = v_id

      union all
      select a.number, l.item_id, l.unit_id, l.qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
       where a.company_id = p_company_id and a.status = 'draft' and l.unit_id = v_id
      union all
      select v.number, l.item_id, l.unit_id, l.qty                                                                   -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
       where v.company_id = p_company_id and v.status = 'draft' and l.unit_id = v_id
      -- R54: the BASE quantity of open lines of items based on this unit, whatever unit the line was entered in
      union all
      select t.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select a.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where a.company_id = p_company_id and a.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select v.number, l.item_id, i.base_unit_id, l.base_qty                                                         -- SV-a
        from public.stock_vouchers v join public.stock_voucher_lines l on l.company_id = v.company_id and l.voucher_id = v.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where v.company_id = p_company_id and v.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select k.number, l.item_id, i.base_unit_id, l.counted_qty
        from public.stock_counts k join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and i.base_unit_id = v_id and l.counted_qty is not null
      union all
      select null, sb.item_id, i.base_unit_id, sb.qty
        from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0),
    f as (
      select q.* from q join public.items i on i.company_id = p_company_id and i.id = q.item_id
       where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
    select (select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) from (select distinct f.doc from f where f.doc is not null order by f.doc limit 20) d),
           (select count(distinct f.item_id)::int from f where f.doc is null)
      into v_docs, v_bal;
    if jsonb_array_length(v_docs) > 0 or v_bal > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'documents', v_docs, 'balances', v_bal)::text;
    end if;
    -- T003 9c (R52): nor while the unit is the base of an item with a non-integer factor (that item's balance in the unit may be fractional);
    -- item_upsert takes this row FOR SHARE before it accepts such a factor, so the two never pass each other
    select coalesce(jsonb_agg(x.code order by x.code), '[]'::jsonb) into v_docs
      from (select distinct i.code from public.items i
              join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
             where i.company_id = p_company_id and i.base_unit_id = v_id and iu.factor <> trunc(iu.factor)
             order by i.code limit 20) x;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractional_factors', 'items', v_docs)::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, allows_fractions, created_by, updated_by)   -- T003 9c (O22): allows_fractions
      values (p_company_id, v_name_ar, v_name_en, v_active, v_frac, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, allows_fractions = v_frac,   -- T003 9c (O22)
             updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'allows_fractions', v_frac,   -- T003 9c (O22)
                            'created', v_new)/*rq>*/)/*<rq*/;
end $mz12_unit_upsert$;

-- ================================================================ public.stock_voucher_reason_upsert (body of 20261219000001_inv_manual_vouchers.sql + the marked lines)
create or replace function public.stock_voucher_reason_upsert(p_company_id uuid, p_reason jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsv_reason_upsert$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_new boolean;
  v_cur public.stock_voucher_reasons%rowtype;
  v_dir text;
  v_name_ar text;
  v_name_en text;
  v_acc uuid;
  v_active boolean;
  v_code text;
begin
  perform private.authorize(p_company_id, 'accounting.settings.manage');
  if p_reason is null or jsonb_typeof(p_reason) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'stock_voucher_reason_upsert', p_reason);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_reason := p_reason - 'request_id';
/*<rq*/
  for v_k in select k from jsonb_object_keys(p_reason) k loop
    if v_k not in ('id', 'direction', 'name_ar', 'name_en', 'account_id', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_reason -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'id') = 'string' and (p_reason ->> 'id') ~* c_uuid then
      v_id := (p_reason ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_new := v_id is null;
  if not v_new then
    select * into v_cur from public.stock_voucher_reasons r where r.company_id = p_company_id and r.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- direction
  if p_reason ? 'direction' and coalesce(jsonb_typeof(p_reason -> 'direction'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'direction') = 'string' and (p_reason ->> 'direction') in ('issue', 'receipt') then
      v_dir := p_reason ->> 'direction';
      if not v_new and v_dir <> v_cur.direction then
        v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'invalid');
    end if;
  elsif v_new then
    v_errors := v_errors || jsonb_build_object('field', 'direction', 'code', 'required');
  end if;
  v_dir := coalesce(v_dir, v_cur.direction);
  -- names
  if p_reason ? 'name_ar' and coalesce(jsonb_typeof(p_reason -> 'name_ar'), 'null') <> 'null' then
    if jsonb_typeof(p_reason -> 'name_ar') = 'string' and btrim(p_reason ->> 'name_ar') <> '' and char_length(btrim(p_reason ->> 'name_ar')) <= 80 then
      v_name_ar := btrim(p_reason ->> 'name_ar');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  elsif v_new or p_reason ? 'name_ar' then
    v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
  else
    v_name_ar := v_cur.name_ar;
  end if;
  if not p_reason ? 'name_en' then
    v_name_en := v_cur.name_en;
  elsif coalesce(jsonb_typeof(p_reason -> 'name_en'), 'null') = 'null' then
    v_name_en := null;
  elsif jsonb_typeof(p_reason -> 'name_en') = 'string' and char_length(btrim(p_reason ->> 'name_en')) <= 80 then
    v_name_en := nullif(btrim(p_reason ->> 'name_en'), '');
  else
    v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
  end if;
  -- active
  if not p_reason ? 'is_active' or coalesce(jsonb_typeof(p_reason -> 'is_active'), 'null') = 'null' then
    v_active := coalesce(v_cur.is_active, true);
  elsif jsonb_typeof(p_reason -> 'is_active') = 'boolean' then
    v_active := (p_reason -> 'is_active')::text = 'true';
  else
    v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
  end if;
  -- the account: absent keeps it, null clears it
  if not p_reason ? 'account_id' then
    v_acc := v_cur.account_id;
  elsif coalesce(jsonb_typeof(p_reason -> 'account_id'), 'null') = 'null' then
    v_acc := null;
  elsif jsonb_typeof(p_reason -> 'account_id') <> 'string' or (p_reason ->> 'account_id') !~* c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid');
  else
    v_acc := (p_reason ->> 'account_id')::uuid;
    perform 1 from public.accounts a where a.company_id = p_company_id and a.id = v_acc for share;   -- account_deactivate / account_upsert (FOR UPDATE) cannot pass between the check and the write
    v_code := private.stock_voucher_account_check(p_company_id, v_acc);
    if v_code is not null and (v_new or v_acc is distinct from v_cur.account_id) then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', v_code);
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_new then
      insert into public.stock_voucher_reasons (company_id, direction, name_ar, name_en, account_id, is_active, created_by, updated_by)
      values (p_company_id, v_dir, v_name_ar, v_name_en, v_acc, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.stock_voucher_reasons r
         set name_ar = v_name_ar, name_en = v_name_en, account_id = v_acc, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where r.company_id = p_company_id and r.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'direction', v_dir, 'name_ar', v_name_ar, 'name_en', v_name_en, 'account_id', v_acc,
                            'is_active', v_active, 'created', v_new)/*rq>*/)/*<rq*/;
end $mzsv_reason_upsert$;

-- ================================================================ public.item_category_upsert (body of 20261218000011_inv_imports_reports.sql + the marked lines)
create or replace function public.item_category_upsert(p_company_id uuid, p_category jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.item_categories%rowtype;
  v_name_ar text;
  v_name_en text;
  v_parent uuid;
  v_parent_active boolean;
  v_active boolean;
  v_tmp uuid;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_category is null or jsonb_typeof(p_category) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'category', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'item_category_upsert', p_category);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_category := p_category - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_category -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_category -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_category ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;
  v_new := v_id is null;

  -- one writer at a time per company: two moves cannot race into a cycle, nor two creations into the same name
  perform pg_advisory_xact_lock(hashtextextended('item_categories:' || p_company_id::text, 0));
  if not v_new then
    select * into v_cur from public.item_categories c where c.company_id = p_company_id and c.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_parent := v_cur.parent_id; v_active := v_cur.is_active;
  else
    v_active := true;
  end if;

  if v_new or p_category ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_category -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_category ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_category -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_category ->> 'name_en'), '');
      if char_length(v_name_en) > 120 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_category -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'is_active' then
    if jsonb_typeof(p_category -> 'is_active') = 'boolean' then
      v_active := (p_category ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_category ? 'parent_id' then
    v_tmp := null;
    if jsonb_typeof(p_category -> 'parent_id') = 'string' then
      begin
        v_tmp := (p_category ->> 'parent_id')::uuid;
        select c.is_active into v_parent_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_found');
        elsif not v_new and exists (
                with recursive d as (
                  select c.id from public.item_categories c where c.company_id = p_company_id and c.id = v_id
                  union          -- not union all: a corrupted tree with a cycle ends once every node was seen (R39 I-2)
                  select c.id from public.item_categories c join d on c.parent_id = d.id where c.company_id = p_company_id)
                select 1 from d where d.id = v_tmp) then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'cycle');
        elsif v_tmp is distinct from v_parent and not v_parent_active then
          v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'inactive');
        else
          v_parent := v_tmp;
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_category -> 'parent_id') = 'null' then
      v_parent := null;
    else
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
    end if;
  end if;
  -- reactivating a category under an inactive parent
  if not v_new and v_active and not v_cur.is_active and v_parent is not null and jsonb_array_length(v_errors) = 0 then
    if not exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_parent and c.is_active) then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'parent_inactive');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.parent_id is not distinct from v_parent
               and c.name_ar = v_name_ar and c.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  -- a category that active items or active sub-categories use stays active
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.items i where i.company_id = p_company_id and i.category_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
    if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.parent_id = v_id and c.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_children')::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.item_categories (company_id, parent_id, name_ar, name_en, is_active, created_by, updated_by)
      values (p_company_id, v_parent, v_name_ar, v_name_en, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.item_categories c
         set parent_id = v_parent, name_ar = v_name_ar, name_en = v_name_en, is_active = v_active,
             updated_at = now(), updated_by = auth.uid()
       where c.company_id = p_company_id and c.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'parent_id', v_parent, 'is_active', v_active,
                            'created', v_new)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.price_list_upsert (body of 20261218000001_inv_catalog.sql + the marked lines)
create or replace function public.price_list_upsert(p_company_id uuid, p_price_list jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.price_lists%rowtype;
  v_name_ar text;
  v_name_en text;
  v_default boolean;
  v_active boolean;
begin
  perform private.authorize(p_company_id, 'inventory.prices.manage');

  if p_price_list is null or jsonb_typeof(p_price_list) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'price_list', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'price_list_upsert', p_price_list);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_price_list := p_price_list - 'request_id';
/*<rq*/

  -- the company's lists are locked in one order so two calls that move the default cannot deadlock or both win
  perform 1 from public.price_lists l where l.company_id = p_company_id order by l.id for update;

  if coalesce(jsonb_typeof(p_price_list -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_price_list -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_price_list ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.price_lists l where l.company_id = p_company_id and l.id = v_id;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_default := v_cur.is_default; v_active := v_cur.is_active;
  else
    v_default := false; v_active := true;
  end if;

  if v_id is null or p_price_list ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_price_list -> 'name_ar') = 'string' then v_name_ar := btrim(p_price_list ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_price_list -> 'name_en') = 'string' then
      v_name_en := nullif(btrim(p_price_list ->> 'name_en'), '');
      if char_length(v_name_en) > 120 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_price_list -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'is_default' then
    if jsonb_typeof(p_price_list -> 'is_default') = 'boolean' then
      v_default := (p_price_list ->> 'is_default')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default', 'code', 'invalid');
    end if;
  end if;
  if p_price_list ? 'is_active' then
    if jsonb_typeof(p_price_list -> 'is_active') = 'boolean' then
      v_active := (p_price_list ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if v_id is not null and v_cur.is_default and not v_default then
    v_errors := v_errors || jsonb_build_object('field', 'is_default', 'code', 'last_default');
  end if;
  if v_default and not v_active then
    v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'default_list');
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.name_ar = v_name_ar
               and l.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  if v_default then
    update public.price_lists l set is_default = false, updated_at = now(), updated_by = auth.uid()
     where l.company_id = p_company_id and l.is_default and l.id is distinct from v_id;
  end if;

  if v_id is null then
    insert into public.price_lists (company_id, name_ar, name_en, is_default, is_active, created_by, updated_by)
    values (p_company_id, v_name_ar, v_name_en, v_default, v_active, auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.price_lists l
       set name_ar = v_name_ar, name_en = v_name_en, is_default = v_default, is_active = v_active,
           updated_at = now(), updated_by = auth.uid()
     where l.company_id = p_company_id and l.id = v_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'is_default', v_default, 'is_active', v_active)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.account_upsert (body of 20261218000002_acc_control_accounts.sql + the marked lines)
create or replace function public.account_upsert(p_company_id uuid, p_account jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.accounts%rowtype;
  v_par public.accounts%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_type text;
  v_group boolean;
  v_currency text;
  v_normal text;
  v_parent uuid;
  v_activity text;
  v_ecode text;
  v_eparent uuid;
  v_pcode text;
  v_in_use boolean := false;
  v_etype text;
  v_ptype text;
  v_tgroup boolean := false;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  if p_account is null or jsonb_typeof(p_account) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'account_upsert', p_account);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_account := p_account - 'request_id';
/*<rq*/

  if p_account ? 'id' then
    begin
      if jsonb_typeof(p_account -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_account ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;

  -- one writer at a time per company's tree: parent/cycle checks below cannot be raced
  perform pg_advisory_xact_lock(hashtextextended('accounts:' || p_company_id::text, 0));

  if v_id is not null then
    select * into v_cur from public.accounts a where a.id = v_id and a.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  if p_account ? 'code' or v_id is null then
    if jsonb_typeof(p_account -> 'code') = 'string' and (p_account ->> 'code') ~ '^[A-Za-z0-9._-]{1,20}$' then
      v_code := p_account ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_account -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_account ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'name_en' then
    if jsonb_typeof(p_account -> 'name_en') = 'string' and char_length(p_account ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_account ->> 'name_en'), '');
    elsif jsonb_typeof(p_account -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'type' or v_id is null then
    if jsonb_typeof(p_account -> 'type') = 'string'
       and (p_account ->> 'type') in ('asset', 'liability', 'equity', 'revenue', 'expense') then
      v_type := p_account ->> 'type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'is_group' then
    if jsonb_typeof(p_account -> 'is_group') = 'boolean' then
      v_group := (p_account ->> 'is_group')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'currency' then
    if jsonb_typeof(p_account -> 'currency') = 'string' and (p_account ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_account ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'normal_balance' then
    if jsonb_typeof(p_account -> 'normal_balance') = 'string' and (p_account ->> 'normal_balance') in ('debit', 'credit') then
      v_normal := p_account ->> 'normal_balance';
    else
      v_errors := v_errors || jsonb_build_object('field', 'normal_balance', 'code', 'invalid');
    end if;
  end if;
  if p_account ? 'parent_id' and jsonb_typeof(p_account -> 'parent_id') <> 'null' then
    begin
      if jsonb_typeof(p_account -> 'parent_id') <> 'string' then raise exception 'x'; end if;
      v_parent := (p_account ->> 'parent_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'invalid');
    end;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- parent: same company, a group account, and (on update) not the account itself or one of its descendants
  if v_parent is not null then
    select * into v_par from public.accounts a where a.id = v_parent and a.company_id = p_company_id for share;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_found');
    elsif not v_par.is_group or v_par.is_control then   -- CA: a control account never gets children
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'not_group');
    elsif v_id is not null and exists (
            with recursive anc as (
              select a.id, a.parent_id from public.accounts a where a.id = v_parent and a.company_id = p_company_id
              union all
              select a.id, a.parent_id from public.accounts a join anc on a.id = anc.parent_id
               where a.company_id = p_company_id)
            select 1 from anc where anc.id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'parent_id', 'code', 'cycle');
    end if;
  end if;

  select case when c.activity_type = 'wholesale' then 'wholesale' else 'supermarket' end into v_activity
    from public.companies c where c.id = p_company_id;

  -- reserved codes: a code that only another activity's template uses (e.g. 1133 / 4123 for a non-wholesale company)
  -- cannot be created or renamed into here, so a later switch of template never collides with a user account
  if v_code is not null and (v_id is null or v_code is distinct from v_cur.code) then
    if exists (select 1 from private.coa_templates t where t.code = v_code and t.activity_type <> v_activity)
       and not exists (select 1 from private.coa_templates t where t.code = v_code and t.activity_type = v_activity) then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'reserved');
    end if;
  end if;

  -- code = level: digits only, the parent's code plus exactly one digit (a root has one digit);
  -- checked whenever the code or the parent changes (a parent that failed above is not re-reported)
  if v_code is not null or p_account ? 'parent_id' then
    v_ecode := coalesce(v_code, v_cur.code);
    v_eparent := case when p_account ? 'parent_id' then v_parent else v_cur.parent_id end;
    if v_eparent is not null then
      select a.code into v_pcode from public.accounts a where a.id = v_eparent and a.company_id = p_company_id;
    end if;
    if v_ecode is not null and not (v_eparent is not null and v_pcode is null)
       and not (v_ecode ~ '^[0-9]+$'
                and ((v_pcode is null and char_length(v_ecode) = 1)
                     or (v_pcode is not null and char_length(v_ecode) = char_length(v_pcode) + 1
                         and left(v_ecode, char_length(v_pcode)) = v_pcode))) then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'level_mismatch');
    end if;
  end if;

  -- a group with children keeps its code and parent: children's codes extend it, so re-coding or moving it
  -- would silently break the code = level rule below it (no cascade)
  if v_id is not null
     and (v_code is distinct from v_cur.code and v_code is not null
          or (p_account ? 'parent_id' and v_parent is distinct from v_cur.parent_id))
     and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
    v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'has_children');
  end if;

  -- final review I2: the reports and the engine read the chart by code (roll-up by code prefix, cost of sales = '51',
  -- 1155 under '21', boxes under '111' / '112'), so its shape must hold:
  --  (a) a child has its parent's type (assets roll up into assets only)
  v_etype := coalesce(v_type, v_cur.type);
  v_eparent := case when p_account ? 'parent_id' then v_parent else v_cur.parent_id end;
  if v_eparent is not null and (v_type is not null or p_account ? 'parent_id') then
    select a.type into v_ptype from public.accounts a where a.company_id = p_company_id and a.id = v_eparent;
    if v_ptype is not null and v_etype is not null and v_etype <> v_ptype then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'parent_mismatch');
    end if;
  end if;
  if v_id is not null and v_type is not null and v_type <> v_cur.type
     and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'has_children');
  end if;
  --  (S2) revenue and expense accounts are SDG: the year close nets them in SDG only
  if coalesce(v_currency, v_cur.currency, 'SDG') = 'USD' and v_etype in ('revenue', 'expense') then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'not_allowed');
  end if;

  if v_id is not null then
    --  (b) a system account keeps its code and parent (its name stays editable);
    --  (c) so does every group of the company's template (1, 11, 111, 112, 115, 2, 21, 5, 51, ...), even emptied, and
    --      it keeps its type and stays a group
    v_tgroup := v_cur.is_group and exists (select 1 from private.coa_templates t
                                            where t.activity_type = v_activity and t.code = v_cur.code and t.is_group);
    if v_cur.system_key is not null or v_cur.is_control or v_tgroup then   -- CA
      if (v_code is not null and v_code <> v_cur.code)
         or (p_account ? 'parent_id' and v_parent is distinct from v_cur.parent_id) then
        v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'system');
      end if;
    end if;
    if v_tgroup then
      if v_type is not null and v_type <> v_cur.type then
        v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'system');
      end if;
      if v_group is false then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'system');
      end if;
    end if;
    -- system accounts keep their nature: the engine posts to them with a fixed meaning (CA: so do control accounts)
    if v_cur.system_key is not null or v_cur.is_control then
      if v_type is not null and v_type <> v_cur.type then
        v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
      end if;
      if v_group is not null and v_group <> v_cur.is_group then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'immutable');
      end if;
      if v_currency is not null and v_currency <> v_cur.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'immutable');
      end if;
      if v_normal is not null and v_normal <> v_cur.normal_balance then
        v_errors := v_errors || jsonb_build_object('field', 'normal_balance', 'code', 'immutable');
      end if;
    end if;
    if v_group is false and v_cur.is_group
       and exists (select 1 from public.accounts c where c.company_id = p_company_id and c.parent_id = v_id) then
      v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'has_children');
    end if;
    -- leaf -> group: a mapped account, or one with entries, would let postings land on a group
    if v_group is true and not v_cur.is_group then
      if exists (select 1 from public.account_mappings m where m.company_id = p_company_id and m.account_id = v_id) then
        v_in_use := true;
      elsif exists (select 1 from public.journal_lines l where l.company_id = p_company_id and l.account_id = v_id) then
        v_in_use := true;
      end if;
      if v_in_use then
        v_errors := v_errors || jsonb_build_object('field', 'is_group', 'code', 'in_use');
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  begin
    if v_id is null then
      v_id := gen_random_uuid();
      -- absent normal_balance: the parent's, else the natural side of the type
      insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, currency,
                                   normal_balance, created_by)
      values (v_id, p_company_id, v_parent, v_code, v_name_ar, v_name_en, v_type,
              coalesce(v_group, false), coalesce(v_currency, 'SDG'),
              coalesce(v_normal, v_par.normal_balance,
                       case when v_type in ('asset', 'expense') then 'debit' else 'credit' end),
              auth.uid());
    else
      update public.accounts a
         set code = coalesce(v_code, a.code),
             name_ar = coalesce(v_name_ar, a.name_ar),
             name_en = case when p_account ? 'name_en' then v_name_en else a.name_en end,
             type = coalesce(v_type, a.type),
             is_group = coalesce(v_group, a.is_group),
             currency = coalesce(v_currency, a.currency),
             normal_balance = coalesce(v_normal, a.normal_balance),
             parent_id = case when p_account ? 'parent_id' then v_parent else a.parent_id end,
             updated_at = now(), updated_by = auth.uid()
       where a.id = v_id and a.company_id = p_company_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.cash_account_upsert (body of 20261215000005_acc_cash_vouchers.sql + the marked lines)
create or replace function public.cash_account_upsert(p_company_id uuid, p_cash_account jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.cash_accounts%rowtype;
  v_kind text;
  v_branch uuid;
  v_currency text;
  v_name text;
  v_name_en text;
  v_active boolean;
  v_b_active boolean;
  v_box uuid;
  v_base numeric;
  v_cur_bal numeric;
begin
  perform private.authorize(p_company_id, 'accounting.accounts.manage');

  if p_cash_account is null or jsonb_typeof(p_cash_account) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'cash_account_upsert', p_cash_account, 'accounting.accounts.manage', p_cash_account -> 'branch_id');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_cash_account := p_cash_account - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_cash_account -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_cash_account -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_cash_account ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.cash_accounts c where c.company_id = p_company_id and c.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'accounting.accounts.manage', v_cur.branch_id);
  end if;

  -- kind
  if coalesce(jsonb_typeof(p_cash_account -> 'kind'), 'null') <> 'null' or v_id is null then
    if jsonb_typeof(p_cash_account -> 'kind') = 'string' and (p_cash_account ->> 'kind') in ('cash', 'bank') then
      v_kind := p_cash_account ->> 'kind';
      if v_id is not null and v_kind <> v_cur.kind then
        v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  -- currency
  if coalesce(jsonb_typeof(p_cash_account -> 'currency'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'currency') = 'string' and (p_cash_account ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_cash_account ->> 'currency';
      if v_id is not null and v_currency <> v_cur.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'immutable');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  v_currency := coalesce(v_currency, v_cur.currency, 'SDG');
  -- name
  if coalesce(jsonb_typeof(p_cash_account -> 'name'), 'null') <> 'null' or v_id is null then
    if jsonb_typeof(p_cash_account -> 'name') = 'string' then
      v_name := btrim(p_cash_account ->> 'name');
    end if;
    if v_name is null or v_name = '' or char_length(v_name) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_cash_account ? 'name_en' then
    if jsonb_typeof(p_cash_account -> 'name_en') = 'string' and char_length(p_cash_account ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_cash_account ->> 'name_en'), '');
    elsif jsonb_typeof(p_cash_account -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_cash_account -> 'is_active'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'is_active') = 'boolean' then
      v_active := (p_cash_account ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- branch: required on create, immutable afterwards
  if v_id is null then
    begin
      if jsonb_typeof(p_cash_account -> 'branch_id') is distinct from 'string' then raise exception 'x'; end if;
      v_branch := (p_cash_account ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  elsif coalesce(jsonb_typeof(p_cash_account -> 'branch_id'), 'null') <> 'null' then
    if jsonb_typeof(p_cash_account -> 'branch_id') = 'string' and (p_cash_account ->> 'branch_id') = v_cur.branch_id::text then
      null;
    else
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'immutable');
    end if;
  end if;

  if jsonb_array_length(v_errors) = 0 and v_id is null then
    select b.is_active into v_b_active from public.branches b where b.company_id = p_company_id and b.id = v_branch;
    if v_b_active is null then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
    else
      perform private.authorize(p_company_id, 'accounting.accounts.manage', v_branch);
      if not v_b_active then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
      end if;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    v_box := private.create_cash_account(p_company_id, v_branch, v_kind, v_currency, v_name, v_name_en, false);
    v_id := v_box;
  else
    if v_active is false and v_cur.is_active then
      select coalesce(sum(l.debit - l.credit), 0),
             coalesce(sum(case when l.debit > 0 then l.amount_currency else -l.amount_currency end), 0)
        into v_base, v_cur_bal
        from public.journal_lines l where l.company_id = p_company_id and l.account_id = v_cur.account_id;
      if v_base <> 0 or v_cur_bal <> 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'balance')::text;
      end if;
    end if;
    update public.cash_accounts c
       set name = coalesce(v_name, c.name), is_active = coalesce(v_active, c.is_active),
           updated_at = now(), updated_by = auth.uid()
     where c.company_id = p_company_id and c.id = v_id;
    if v_name is not null or p_cash_account ? 'name_en' then
      update public.accounts a
         set name_ar = coalesce(v_name, a.name_ar),
             name_en = case when p_cash_account ? 'name_en' then v_name_en else a.name_en end,
             updated_at = now(), updated_by = auth.uid()
       where a.company_id = p_company_id and a.id = v_cur.account_id;
    end if;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id,
    'account_id', (select c.account_id from public.cash_accounts c where c.company_id = p_company_id and c.id = v_id))/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.tax_upsert (body of 20270121000001_acc_tax_kind.sql + the marked lines)
create or replace function public.tax_upsert(p_company_id uuid, p_tax jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.taxes%rowtype;
  v_name text;
  v_rate numeric;
  v_incl boolean;
  v_active boolean;
  v_kind text;   -- M1
  v_out uuid;
  v_in uuid;
  v_key text;
  v_type text;
  v_found boolean;
  v_box boolean;
  v_acc public.accounts%rowtype;
begin
  perform private.authorize(p_company_id, 'accounting.settings.manage');

  if p_tax is null or jsonb_typeof(p_tax) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'tax', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'tax_upsert', p_tax);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_tax := p_tax - 'request_id';
/*<rq*/

  if coalesce(jsonb_typeof(p_tax -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_tax -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_tax ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.taxes t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- name_ar
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'name_ar'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'name_ar') = 'string' then
      v_name := btrim(p_tax ->> 'name_ar');
    end if;
    if v_name is null or v_name = '' or char_length(v_name) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- rate: a JSON number, 0 <= rate <= 100, numeric(7,4)
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'rate'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'rate') = 'number' then
      v_rate := (p_tax ->> 'rate')::numeric;
    end if;
    if v_rate is null or v_rate < 0 or v_rate > 100 or v_rate <> round(v_rate, 4) then
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  -- flags
  if coalesce(jsonb_typeof(p_tax -> 'is_inclusive'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_inclusive') = 'boolean' then
      v_incl := (p_tax ->> 'is_inclusive')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_inclusive', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_tax -> 'is_active'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_active') = 'boolean' then
      v_active := (p_tax ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- kind (M1, decision B): 'standard' | 'zero' | 'exempt'; absent or json null = unchanged (create: 'standard')
  if coalesce(jsonb_typeof(p_tax -> 'kind'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'kind') = 'string' and (p_tax ->> 'kind') in ('standard', 'zero', 'exempt') then
      v_kind := p_tax ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  -- M1 fix round 1 (decision D): the kind of a tax that a document names does not change (the same kind sent again is no change)
  if v_kind is not null and v_id is not null and v_kind <> v_cur.kind
     and (exists (select 1 from public.sales_invoice_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.sales_return_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_return_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_returns r where r.company_id = p_company_id and r.tax_id = v_id)) then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'in_use');
  end if;
  -- M1: a zero-rated or exempt tax carries the rate 0, judged on the values the row will hold, once kind and rate are each valid; the
  -- error names the rate when a rate was sent (always on create), else the kind that was changed
  if not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' in ('rate', 'kind'))
     and coalesce(v_kind, v_cur.kind, 'standard') <> 'standard' and coalesce(v_rate, v_cur.rate) <> 0 then
    if v_rate is not null then
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'kind_not_zero');
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'rate_not_zero');
    end if;
  end if;
  -- accounts: an active leaf account of this company
  foreach v_key in array array['account_out', 'account_in'] loop
    if coalesce(jsonb_typeof(p_tax -> v_key), 'null') = 'null' then
      continue;
    end if;
    begin
      if jsonb_typeof(p_tax -> v_key) <> 'string' then raise exception 'x'; end if;
      select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = (p_tax ->> v_key)::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      continue;
    end;
    v_found := found;
    v_type := 'asset';
    if v_key = 'account_out' then
      v_type := 'liability';
    end if;
    v_box := v_found and exists (select 1 from public.cash_accounts c
                                  where c.company_id = p_company_id and c.account_id = v_acc.id);
    if not v_found then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_found');
    elsif v_acc.is_group then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'group');
    elsif not v_acc.is_active then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'inactive');
    elsif v_acc.currency <> 'SDG' or v_acc.type <> v_type or v_box or v_acc.is_control   -- CA
          or v_acc.is_cost_sensitive   -- CC (fix round 3): no cost account (the role would hide every document that carries the tax)
          or (v_acc.system_key is not null
              and v_acc.system_key <> case when v_key = 'account_out' then 'tax_output' else 'tax_input' end) then
      -- final review I3: no control account (AR 1131, AP 2111, inter-branch 1155, ...): of the system accounts only the
      -- default tax account of the same direction may be named
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_allowed');
    elsif v_key = 'account_out' then
      v_out := v_acc.id;
    else
      v_in := v_acc.id;
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into public.taxes (company_id, name_ar, rate, is_inclusive, account_out, account_in, is_active, kind, created_by, updated_by)   -- M1: kind
    values (p_company_id, v_name, v_rate, coalesce(v_incl, false), v_out, v_in, coalesce(v_active, true), coalesce(v_kind, 'standard'),
            auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.taxes t
       set name_ar = coalesce(v_name, t.name_ar),
           rate = coalesce(v_rate, t.rate),
           is_inclusive = coalesce(v_incl, t.is_inclusive),
           account_out = case when p_tax ? 'account_out' then v_out else t.account_out end,
           account_in = case when p_tax ? 'account_in' then v_in else t.account_in end,
           is_active = coalesce(v_active, t.is_active),
           kind = coalesce(v_kind, t.kind),   -- M1
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = v_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.branch_upsert (body of 20270113000003_platform_branch_discount_limit.sql + the marked lines)
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
  v_phone text;
  v_active boolean;
  v_max int;
  v_disc numeric;              -- N5: settings.max_discount_pct
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'branch_upsert', p_branch);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_branch := p_branch - 'request_id';
/*<rq*/

  if p_branch ? 'id' then
    begin
      if jsonb_typeof(p_branch -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_branch ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.branches b where b.id = v_id and b.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- code
  if p_branch ? 'code' or v_id is null then
    if jsonb_typeof(p_branch -> 'code') = 'string'
       and (p_branch ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_branch ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  -- name_ar
  if p_branch ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_branch -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_branch ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- optional text fields (json null clears)
  if p_branch ? 'name_en' then
    if jsonb_typeof(p_branch -> 'name_en') = 'string' and char_length(p_branch ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_branch ->> 'name_en'), '');
    elsif jsonb_typeof(p_branch -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'address' then
    if jsonb_typeof(p_branch -> 'address') = 'string' and char_length(p_branch ->> 'address') <= 300 then
      v_address := nullif(btrim(p_branch ->> 'address'), '');
    elsif jsonb_typeof(p_branch -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'phone' then
    if jsonb_typeof(p_branch -> 'phone') = 'string' and char_length(p_branch ->> 'phone') <= 40 then
      v_phone := nullif(btrim(p_branch ->> 'phone'), '');
    elsif jsonb_typeof(p_branch -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'is_active' then
    if jsonb_typeof(p_branch -> 'is_active') = 'boolean' then
      v_active := (p_branch ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- N5: the branch discount limit (percent, 0..100, at most 2 decimals; json null removes it = 0, every discount needs approval)
  if p_branch ? 'max_discount_pct' and jsonb_typeof(p_branch -> 'max_discount_pct') <> 'null' then
    if jsonb_typeof(p_branch -> 'max_discount_pct') = 'number'
       and (p_branch ->> 'max_discount_pct')::numeric between 0 and 100
       and (p_branch ->> 'max_discount_pct')::numeric = round((p_branch ->> 'max_discount_pct')::numeric, 2) then
      v_disc := trim_scale((p_branch ->> 'max_discount_pct')::numeric);   -- review m-3: 5.0000000 is stored as 5 (the readers' pattern)
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_discount_pct', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise branch creation/activation per company so the limit cannot be raced.
  -- FOR NO KEY UPDATE (final review I7): create_cash_account below takes the per-company accounts advisory lock, while
  -- account_upsert holds that lock and then needs FOR KEY SHARE on this companies row (the accounts -> companies FK).
  -- FOR UPDATE would conflict with KEY SHARE and the two orders would deadlock; NO KEY UPDATE still serialises
  -- branch_upsert calls among themselves but lets the FK checks of account_upsert / create_cash_account through.
  select c.max_branches into v_max from public.companies c where c.id = p_company_id for no key update;

  if v_code is not null
     and exists (select 1 from public.branches b
                  where b.company_id = p_company_id and b.code = v_code and b.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if v_id is null then
    -- the branch's default sales warehouse reuses the code, and warehouse codes are company-unique
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.code = v_code) then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'code')::text;
    end if;
    if coalesce(v_active, true)
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;

    v_id := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar, name_en, address, phone, is_active, settings, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address, v_phone, coalesce(v_active, true),
            case when v_disc is not null then jsonb_build_object('max_discount_pct', v_disc) else '{}'::jsonb end, auth.uid());   -- N5
    insert into public.warehouses (company_id, branch_id, code, name_ar, name_en, kind, is_default_sales, created_by)
    values (p_company_id, v_id, v_code, v_name_ar, v_name_en, 'normal', true, auth.uid());

    -- T002 Task 5: a cash box per branch (a leaf under 111 with its own branch-level 'cash' mapping). Every company has
    -- a chart (onboarding, or the backfill 20261215000008 for older companies); a company without group 111 is a
    -- broken setup and the branch is refused (create_cash_account: VALIDATION_FAILED {field: chart, code: missing_group}).
    perform private.create_cash_account(p_company_id, v_id, 'cash', 'SDG', left('خزينة ' || v_name_ar, 120),
                                        left('Cash Box – ' || coalesce(v_name_en, v_name_ar), 120), true);
    -- end T002 Task 5
  else
    if v_active is true and not v_cur.is_active
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           -- N5: only the key named; every other branch setting is kept
           settings = case when not (p_branch ? 'max_discount_pct') then b.settings
                           when v_disc is null then b.settings - 'max_discount_pct'
                           else b.settings || jsonb_build_object('max_discount_pct', v_disc) end,
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.warehouse_upsert (body of 20270112000002_sales_invoices.sql + the marked lines)
create or replace function public.warehouse_upsert(p_company_id uuid, p_warehouse jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_cur public.warehouses%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_default boolean;
  v_active boolean;
  v_stopping boolean;
  v_docs jsonb;
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_warehouse is null or jsonb_typeof(p_warehouse) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'warehouse', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'warehouse_upsert', p_warehouse, 'settings.manage', p_warehouse -> 'branch_id');
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_warehouse := p_warehouse - 'request_id';
/*<rq*/

  if p_warehouse ? 'id' then
    begin
      if jsonb_typeof(p_warehouse -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_warehouse ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if p_warehouse ? 'branch_id' or v_id is null then
    begin
      if jsonb_typeof(p_warehouse -> 'branch_id') <> 'string' then raise exception 'x'; end if;
      v_branch := (p_warehouse ->> 'branch_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
    end;
  end if;

  if p_warehouse ? 'code' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'code') = 'string'
       and (p_warehouse ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_warehouse ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_warehouse -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_warehouse ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'name_en' then
    if jsonb_typeof(p_warehouse -> 'name_en') = 'string' and char_length(p_warehouse ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_warehouse ->> 'name_en'), '');
    elsif jsonb_typeof(p_warehouse -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_default_sales' then
    if jsonb_typeof(p_warehouse -> 'is_default_sales') = 'boolean' then
      v_default := (p_warehouse ->> 'is_default_sales')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_default_sales', 'code', 'invalid');
    end if;
  end if;
  if p_warehouse ? 'is_active' then
    if jsonb_typeof(p_warehouse -> 'is_active') = 'boolean' then
      v_active := (p_warehouse ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is not null then
    select * into v_cur from public.warehouses w where w.id = v_id and w.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.kind <> 'normal' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'kind', 'code', 'transit')))::text;
    end if;
    if v_branch is null and not (p_warehouse ? 'branch_id') then
      v_branch := v_cur.branch_id;
    end if;
    if v_branch is distinct from v_cur.branch_id then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'branch_id', 'code', 'immutable')))::text;
    end if;
  end if;

  -- branch scope (BRANCH_OUT_OF_SCOPE also covers a branch of another company)
  perform private.authorize(p_company_id, 'settings.manage', v_branch);

  if v_code is not null
     and exists (select 1 from public.warehouses w
                  where w.company_id = p_company_id and w.code = v_code and w.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if coalesce(v_active, case when v_id is null then true else v_cur.is_active end) is false
     and coalesce(v_default, case when v_id is null then false else v_cur.is_default_sales end) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'inactive')))::text;
  end if;

  -- O30 (owner decision 2026-12-04): a branch never ends up without a default sales warehouse. One call edits one warehouse, so the default
  -- moves only by ticking another active warehouse of the branch (the block below clears the old one); un-ticking the current default is refused.
  if v_id is not null and v_cur.is_default_sales and v_default is false then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'is_default_sales', 'code', 'required')))::text;
  end if;

  -- O29 (owner decision 2026-12-04; controller ruling S12 for the documents): a warehouse that still holds stock, or that an open stock document
  -- references, cannot be stopped. The row is locked FOR UPDATE above; a posting that wrote a move before that lock is seen by the checks below
  -- (the checks are separate statements, their snapshots are taken after the lock was granted), and a posting that comes after waits for this
  -- transaction on the move's foreign key to the warehouse and then meets private.apply_stock_move, which locks the row FOR KEY SHARE and refuses
  -- an inbound move into an inactive warehouse (so a stopped warehouse never receives stock).
  v_stopping := v_id is not null and v_cur.is_active and v_active is false;
  if v_stopping then
    if exists (select 1 from public.stock_balances sb where sb.company_id = p_company_id and sb.warehouse_id = v_id and sb.qty <> 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'has_stock')::text;
    end if;
    select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
      from (select distinct x.doc from (
              select t.number as doc from public.stock_transfers t
               where t.company_id = p_company_id and t.status in ('draft', 'sent') and (t.source_warehouse_id = v_id or t.dest_warehouse_id = v_id)
              union all
              select a.number from public.stock_adjustments a
               where a.company_id = p_company_id and a.status = 'draft' and a.warehouse_id = v_id
              union all
              select k.number from public.stock_counts k
               where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and k.warehouse_id = v_id
              union all
              select sv.number from public.stock_vouchers sv
               where sv.company_id = p_company_id and sv.status = 'draft' and sv.warehouse_id = v_id
              union all
              select coalesce(si.number, 'DRAFT-' || left(si.id::text, 8)) from public.sales_invoices si        -- T004: a draft sales invoice
               where si.company_id = p_company_id and si.status = 'draft' and si.warehouse_id = v_id) x
            order by x.doc limit 20) d;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'documents', v_docs)::text;
    end if;
  end if;

  if v_default is true then
    update public.warehouses w
       set is_default_sales = false, updated_at = now(), updated_by = auth.uid()
     where w.company_id = p_company_id and w.branch_id = v_branch and w.is_default_sales
       and w.id is distinct from v_id;
  end if;

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.warehouses (id, company_id, branch_id, code, name_ar, name_en, kind,
                                   is_default_sales, is_active, created_by)
    values (v_id, p_company_id, v_branch, v_code, v_name_ar, v_name_en, 'normal',
            coalesce(v_default, false), coalesce(v_active, true), auth.uid());
  else
    update public.warehouses w
       set code = coalesce(v_code, w.code),
           name_ar = coalesce(v_name_ar, w.name_ar),
           name_en = case when p_warehouse ? 'name_en' then v_name_en else w.name_en end,
           is_default_sales = coalesce(v_default, w.is_default_sales),
           is_active = coalesce(v_active, w.is_active),
           updated_at = now(), updated_by = auth.uid()
     where w.id = v_id and w.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.department_upsert (body of 20270120000012_hr_settings_admin.sql + the marked lines)
create or replace function public.department_upsert(p_company_id uuid, p_department jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_new boolean;
  v_id uuid;
  v_cur public.departments%rowtype;
  v_k text;
  v_name text;
  v_active boolean := true;
  v_cname text;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_department is null or jsonb_typeof(p_department) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'department', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'department_upsert', p_department);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_department := p_department - 'request_id';
/*<rq*/
  if coalesce(jsonb_typeof(p_department -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_department -> 'id') <> 'string' or (p_department ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_department ->> 'id')::uuid;
    select d.* into v_cur from public.departments d where d.company_id = p_company_id and d.id = v_id for update of d;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_name := v_cur.name_ar; v_active := v_cur.is_active;
  else
    v_new := true;
  end if;

  for v_k in select k from jsonb_object_keys(p_department) k loop
    if v_k not in ('id', 'name_ar', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_department ? 'name_ar' then
    v_name := case when jsonb_typeof(p_department -> 'name_ar') = 'string' then btrim(p_department ->> 'name_ar') end;
    if v_name is null or v_name = '' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
    elsif char_length(v_name) > 120 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_department ? 'is_active' then
    if jsonb_typeof(p_department -> 'is_active') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    else
      v_active := (p_department ->> 'is_active')::boolean;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if exists (select 1 from public.departments d where d.company_id = p_company_id and lower(btrim(d.name_ar)) = lower(v_name) and d.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;

  begin
    if v_new then
      insert into public.departments (company_id, name_ar, is_active, created_by, updated_by)
      values (p_company_id, v_name, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.departments d
         set name_ar = v_name, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where d.company_id = p_company_id and d.id = v_id and (d.name_ar, d.is_active) is distinct from (v_name, v_active);
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'departments_company_name_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'created', v_new, 'is_active', v_active)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.leave_type_upsert (body of 20270120000012_hr_settings_admin.sql + the marked lines)
create or replace function public.leave_type_upsert(p_company_id uuid, p_leave_type jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_new boolean;
  v_id uuid;
  v_cur public.leave_types%rowtype;
  v_k text;
  v_code text;
  v_name text;
  v_name_en text;
  v_paid boolean := true;
  v_days int;
  v_active boolean := true;
  v_t text;
  v_n bigint;
  v_cname text;
  v_year int;
  v_used numeric;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
  if p_leave_type is null or jsonb_typeof(p_leave_type) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'leave_type', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'leave_type_upsert', p_leave_type, case when p_leave_type -> 'paid' = 'false'::jsonb then 'hr.payroll.view' end);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_leave_type := p_leave_type - 'request_id';
/*<rq*/
  if coalesce(jsonb_typeof(p_leave_type -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_leave_type -> 'id') <> 'string' or (p_leave_type ->> 'id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end if;
    v_id := (p_leave_type ->> 'id')::uuid;
    select t.* into v_cur from public.leave_types t where t.company_id = p_company_id and t.id = v_id for update of t;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name_ar; v_name_en := v_cur.name_en; v_paid := v_cur.paid; v_days := v_cur.annual_days;
    v_active := v_cur.is_active;
  else
    v_new := true;
  end if;

  for v_k in select k from jsonb_object_keys(p_leave_type) k loop
    if v_k not in ('id', 'code', 'name_ar', 'name_en', 'paid', 'annual_days', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_leave_type ? 'name_ar' then
    v_name := case when jsonb_typeof(p_leave_type -> 'name_ar') = 'string' then btrim(p_leave_type ->> 'name_ar') end;
    if v_name is null or v_name = '' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'required');
    elsif char_length(v_name) > 120 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'name_en' then
    if jsonb_typeof(p_leave_type -> 'name_en') = 'null' then
      v_name_en := null;
    elsif jsonb_typeof(p_leave_type -> 'name_en') = 'string' and char_length(btrim(p_leave_type ->> 'name_en')) <= 120 then
      v_name_en := nullif(btrim(p_leave_type ->> 'name_en'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'code' and coalesce(jsonb_typeof(p_leave_type -> 'code'), 'null') <> 'null' then
    v_code := case when jsonb_typeof(p_leave_type -> 'code') = 'string' then btrim(p_leave_type ->> 'code') end;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_leave_type ? 'annual_days' then
    v_t := p_leave_type ->> 'annual_days';
    if jsonb_typeof(p_leave_type -> 'annual_days') = 'null' then
      v_days := null;
    elsif jsonb_typeof(p_leave_type -> 'annual_days') <> 'number' or v_t !~ '^[0-9]{1,3}$' or v_t::int > 366 then
      v_errors := v_errors || jsonb_build_object('field', 'annual_days', 'code', 'invalid');
    else
      v_days := v_t::int;
    end if;
  end if;
  if p_leave_type ? 'paid' then
    if jsonb_typeof(p_leave_type -> 'paid') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'paid', 'code', 'invalid');
    else
      v_paid := (p_leave_type ->> 'paid')::boolean;
    end if;
  end if;
  if p_leave_type ? 'is_active' then
    if jsonb_typeof(p_leave_type -> 'is_active') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    else
      v_active := (p_leave_type ->> 'is_active')::boolean;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- A: whether a leave is paid enters the pay (an unpaid day is deducted)
  if v_paid is distinct from (case when v_new then true else v_cur.paid end) then
    perform private.authorize(p_company_id, 'hr.payroll.view');
  end if;

  if v_new or (p_leave_type ? 'code' and coalesce(jsonb_typeof(p_leave_type -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('leave_type_code:' || p_company_id::text, 0));
  end if;
  if v_new and v_code is null then
    select coalesce(max(substr(t.code, 2)::bigint), 0) + 1 into v_n
      from public.leave_types t where t.company_id = p_company_id and t.code ~* '^L[0-9]{1,15}$';
    v_code := 'L' || lpad(v_n::text, 3, '0');
  end if;
  if exists (select 1 from public.leave_types t where t.company_id = p_company_id and lower(t.code) = lower(v_code) and t.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- D: this year's (and later) balances follow a new entitlement; never below what is used
  if not v_new and v_days is not null and v_days is distinct from v_cur.annual_days then
    select extract(year from (now() at time zone c.timezone))::int into v_year from public.companies c where c.id = p_company_id;
    perform 1 from public.leave_balances b
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year
     order by b.id for update of b;
    select max(b.used) into v_used from public.leave_balances b
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year and b.used > v_days;
    if v_used is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'annual_days', 'code', 'below_used', 'used', v_used)))::text;
    end if;
    update public.leave_balances b set entitled = v_days, updated_at = now(), updated_by = auth.uid()
     where b.company_id = p_company_id and b.leave_type_id = v_id and b.year >= v_year and b.entitled <> v_days;
  end if;

  begin
    if v_new then
      insert into public.leave_types (company_id, code, name_ar, name_en, annual_days, paid, is_active, created_by, updated_by)
      values (p_company_id, v_code, v_name, v_name_en, v_days, v_paid, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.leave_types t
         set code = v_code, name_ar = v_name, name_en = v_name_en, annual_days = v_days, paid = v_paid, is_active = v_active,
             updated_at = now(), updated_by = auth.uid()
       where t.company_id = p_company_id and t.id = v_id
         and (t.code, t.name_ar, t.name_en, t.annual_days, t.paid, t.is_active) is distinct from (v_code, v_name, v_name_en, v_days, v_paid, v_active);
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'leave_types_company_code_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.payroll_line_adjust (body of 20270120000008_hr_payroll.sql + the marked lines)
create or replace function public.payroll_line_adjust(p_company_id uuid, p_line_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_line public.payroll_lines%rowtype;
  v_run public.payroll_runs%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_remove boolean := false;
  v_kind text;
  v_amount numeric;
  v_reason text;
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'hr.payroll.prepare');
  perform private.authorize(p_company_id, 'hr.payroll.view');
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  select l.* into v_line from public.payroll_lines l where l.company_id = p_company_id and l.id = p_line_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'hr.payroll.prepare', v_line.branch_id);
/*rq>*/  v_rq := private.create_claim(p_company_id, 'payroll_line_adjust', p_adjustment || jsonb_build_object('line_id', p_line_id));
  if v_rq ? 'response' then
    -- an addition removed since is said (`gone`), never given as recorded
    return (v_rq -> 'response') || case when exists (select 1 from public.payroll_adjustments a
                                                      where a.company_id = p_company_id and a.id = (v_rq -> 'response' ->> 'adjustment_id')::uuid)
                                        then '{}'::jsonb else '{"gone": true}'::jsonb end;
  end if;
  p_adjustment := p_adjustment - 'request_id';
/*<rq*/
  select * into v_run from public.payroll_runs r where r.company_id = p_company_id and r.id = v_line.run_id for update;
  if v_run.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_run.status)::text;
  end if;

  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('id', 'kind', 'amount', 'reason', 'remove') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'id') <> 'string' or (p_adjustment ->> 'id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    else
      select a.id into v_id from public.payroll_adjustments a
       where a.company_id = p_company_id and a.id = (p_adjustment ->> 'id')::uuid and a.line_id = v_line.id;
      if v_id is null then
        v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'not_found');
      end if;
    end if;
  end if;
  if coalesce(jsonb_typeof(p_adjustment -> 'remove'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'remove') <> 'boolean' then
      v_errors := v_errors || jsonb_build_object('field', 'remove', 'code', 'invalid');
    else
      v_remove := (p_adjustment ->> 'remove')::boolean;
      if v_remove and coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'required');
      end if;
    end if;
  end if;
  if not v_remove then
    if jsonb_typeof(p_adjustment -> 'kind') = 'string' and (p_adjustment ->> 'kind') in ('bonus', 'penalty', 'end_of_service', 'other') then
      v_kind := p_adjustment ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind',
                                                 'code', case when coalesce(jsonb_typeof(p_adjustment -> 'kind'), 'null') = 'null' then 'required' else 'invalid' end);
    end if;
    -- I: positive on a regular run; signed (not 0) on a correction run
    if coalesce(jsonb_typeof(p_adjustment -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'amount') <> 'number'
          or (p_adjustment ->> 'amount')::numeric <> round((p_adjustment ->> 'amount')::numeric, 2)
          or abs((p_adjustment ->> 'amount')::numeric) >= 1000000000000
          or (p_adjustment ->> 'amount')::numeric = 0
          or (v_run.kind = 'regular' and (p_adjustment ->> 'amount')::numeric < 0) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_adjustment ->> 'amount')::numeric;
    end if;
    if jsonb_typeof(p_adjustment -> 'reason') = 'string' and btrim(p_adjustment ->> 'reason') <> '' and char_length(btrim(p_adjustment ->> 'reason')) <= 400 then
      v_reason := btrim(p_adjustment ->> 'reason');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reason',
                                                 'code', case when coalesce(jsonb_typeof(p_adjustment -> 'reason'), 'null') = 'null'
                                                                   or btrim(p_adjustment ->> 'reason') = '' then 'required' else 'invalid' end);
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_remove then
    delete from public.payroll_adjustments a where a.company_id = p_company_id and a.id = v_id;
  elsif v_id is not null then
    update public.payroll_adjustments a set kind = v_kind, amount = v_amount, reason = v_reason, updated_at = now(), updated_by = auth.uid()
     where a.company_id = p_company_id and a.id = v_id;
  else
    insert into public.payroll_adjustments (company_id, line_id, kind, amount, reason, created_by, updated_by)
    values (p_company_id, v_line.id, v_kind, v_amount, v_reason, auth.uid(), auth.uid())
    returning id into v_id;
  end if;
  v_res := private.payroll_run_compute(p_company_id, v_run.id, clock_timestamp());
  perform private.audit_event(p_company_id, 'payroll_line_adjust', 'payroll_adjustments', v_id, v_run.number,
    jsonb_build_object('run_id', v_run.id, 'line_id', v_line.id, 'employee_id', v_line.employee_id, 'kind', v_kind, 'amount', v_amount,
                       'reason', v_reason, 'removed', v_remove));
  return /*rq>*/private.create_keep(v_rq, /*<rq*/v_res || jsonb_build_object('adjustment_id', v_id, 'line_id', v_line.id, 'removed', v_remove)/*rq>*/, array['id', 'adjustment_id', 'line_id'])/*<rq*/;
end $$;

-- ================================================================ public.admin_plan_upsert (body of 20270120000013_platform_admin_mfa.sql + the marked lines)
create or replace function public.admin_plan_upsert(p_plan jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_p jsonb := coalesce(p_plan, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_old public.plans%rowtype;
  v_new public.plans%rowtype;
  v_code text;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'plan', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(null, 'admin_plan_upsert', v_p);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  v_p := v_p - 'request_id';
/*<rq*/
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('code', 'name', 'name_en', 'max_branches', 'max_terminals', 'max_users', 'price_monthly', 'price_yearly',
                     'extra_branch_monthly', 'extra_user_monthly', 'currency', 'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;

  v_code := case when jsonb_typeof(v_p -> 'code') = 'string' then v_p ->> 'code' end;
  if v_code is null or v_code !~ '^[a-z][a-z0-9_]{1,29}$' then
    v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
  end if;
  select p.* into v_old from public.plans p where p.code = v_code for update;
  v_new := v_old;
  v_new.code := v_code;

  if v_p ? 'name' or v_old.code is null then
    if jsonb_typeof(v_p -> 'name') = 'string' and char_length(btrim(v_p ->> 'name')) between 1 and 120 then
      v_new.name := btrim(v_p ->> 'name');
    else
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'name_en' then
    if jsonb_typeof(v_p -> 'name_en') = 'null' or (v_p ->> 'name_en') = '' then v_new.name_en := null;
    elsif jsonb_typeof(v_p -> 'name_en') = 'string' and char_length(v_p ->> 'name_en') <= 120 then v_new.name_en := btrim(v_p ->> 'name_en');
    else v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'max_branches' or v_old.code is null then
    if jsonb_typeof(v_p -> 'max_branches') = 'number' and (v_p ->> 'max_branches')::numeric = trunc((v_p ->> 'max_branches')::numeric)
       and (v_p ->> 'max_branches')::numeric between 1 and 1000 then
      v_new.max_branches := (v_p ->> 'max_branches')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_branches', 'code', 'invalid');
    end if;
  end if;
  -- optional counts: json null = unlimited
  foreach v_key in array array['max_terminals', 'max_users'] loop
    if v_p ? v_key then
      if jsonb_typeof(v_p -> v_key) = 'null' then
        if v_key = 'max_terminals' then v_new.max_terminals := null; else v_new.max_users := null; end if;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric = trunc((v_p ->> v_key)::numeric)
            and (v_p ->> v_key)::numeric between 1 and 100000 then
        if v_key = 'max_terminals' then v_new.max_terminals := (v_p ->> v_key)::int; else v_new.max_users := (v_p ->> v_key)::int; end if;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  -- prices: >= 0, < 1e9, at most 2 decimals; price_monthly required, the others json null = unset
  foreach v_key in array array['price_monthly', 'price_yearly', 'extra_branch_monthly', 'extra_user_monthly'] loop
    if v_p ? v_key or (v_key = 'price_monthly' and v_old.code is null) then
      if jsonb_typeof(v_p -> v_key) = 'null' and v_key <> 'price_monthly' then
        case v_key when 'price_yearly' then v_new.price_yearly := null;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := null;
                   else v_new.extra_user_monthly := null; end case;
      elsif jsonb_typeof(v_p -> v_key) = 'number' and (v_p ->> v_key)::numeric >= 0 and (v_p ->> v_key)::numeric < 1000000000
            and (v_p ->> v_key)::numeric = round((v_p ->> v_key)::numeric, 2) then
        case v_key when 'price_monthly' then v_new.price_monthly := (v_p ->> v_key)::numeric;
                   when 'price_yearly' then v_new.price_yearly := (v_p ->> v_key)::numeric;
                   when 'extra_branch_monthly' then v_new.extra_branch_monthly := (v_p ->> v_key)::numeric;
                   else v_new.extra_user_monthly := (v_p ->> v_key)::numeric; end case;
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      end if;
    end if;
  end loop;
  if v_p ? 'currency' or v_old.code is null then
    if coalesce(v_p ->> 'currency', 'USD') in ('USD', 'SDG') and coalesce(jsonb_typeof(v_p -> 'currency'), 'string') = 'string' then
      v_new.currency := coalesce(v_p ->> 'currency', 'USD');
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_old.code is null then
    insert into public.plans (code, name, name_en, max_branches, max_terminals, max_users, price_monthly, price_yearly,
                              extra_branch_monthly, extra_user_monthly, currency, is_active, sort)
    values (v_new.code, v_new.name, v_new.name_en, v_new.max_branches, v_new.max_terminals, v_new.max_users, v_new.price_monthly,
            v_new.price_yearly, v_new.extra_branch_monthly, v_new.extra_user_monthly, v_new.currency, coalesce(v_new.is_active, true),
            coalesce(v_new.sort, 0));
  else
    update public.plans p
       set name = v_new.name, name_en = v_new.name_en, max_branches = v_new.max_branches, max_terminals = v_new.max_terminals,
           max_users = v_new.max_users, price_monthly = v_new.price_monthly, price_yearly = v_new.price_yearly,
           extra_branch_monthly = v_new.extra_branch_monthly, extra_user_monthly = v_new.extra_user_monthly, currency = v_new.currency,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now()
     where p.code = v_code;
  end if;
  select p.* into v_new from public.plans p where p.code = v_code;
  perform private.audit_event(null, 'plan_upsert', 'plans', null, v_code,
    jsonb_build_object('old', case when v_old.code is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return /*rq>*/private.create_keep(v_rq, /*<rq*/to_jsonb(v_new)/*rq>*/, array['code', 'name'])/*<rq*/;
end $$;

-- ================================================================ public.admin_payment_method_upsert (body of 20270120000013_platform_admin_mfa.sql + the marked lines)
create or replace function public.admin_payment_method_upsert(p_method jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_p jsonb := coalesce(p_method, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_key text;
  v_id uuid;
  v_old private.payment_methods%rowtype;
  v_new private.payment_methods%rowtype;
  v_txt text;
  v_max int;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  -- T13b: CHANGED (MFA) a platform admin acts only from a two-step session (aal2); an admin signed in with the password alone is told
  -- MFA_REQUIRED (the app sends him to /two-step). Checked after the admin test so a non-admin still gets INSUFFICIENT_PERMISSION.
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception using errcode = 'P0001', message = 'MFA_REQUIRED';
  end if;
  if jsonb_typeof(v_p) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'method', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(null, 'admin_payment_method_upsert', v_p);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  v_p := v_p - 'request_id';
/*<rq*/
  for v_key in select k from jsonb_object_keys(v_p) k order by k collate "C" loop
    if v_key not in ('id', 'name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en',
                     'is_active', 'sort') then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_p -> 'id'), 'null') <> 'null' then
    begin
      v_id := (v_p ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select m.* into v_old from private.payment_methods m where m.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'id')::text;
    end if;
  end if;
  v_new := v_old;

  foreach v_key in array array['name_ar', 'name_en', 'bank_name', 'account_holder', 'account_number', 'instructions_ar', 'instructions_en'] loop
    if v_p ? v_key or (v_key = 'name_ar' and v_id is null) then
      v_max := case when v_key like 'instructions%' then 1000 when v_key = 'account_number' then 60 else 120 end;
      if coalesce(jsonb_typeof(v_p -> v_key), 'null') = 'null' then
        v_txt := null;
      elsif jsonb_typeof(v_p -> v_key) = 'string' then
        v_txt := nullif(private.trim_ws(v_p ->> v_key), '');
      else
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
        continue;
      end if;
      if (v_key = 'name_ar' and v_txt is null) or char_length(coalesce(v_txt, '')) > v_max then
        v_errors := v_errors || jsonb_build_object('field', v_key, 'code', case when v_txt is null then 'required' else 'too_long' end);
        continue;
      end if;
      case v_key when 'name_ar' then v_new.name_ar := v_txt; when 'name_en' then v_new.name_en := v_txt;
                 when 'bank_name' then v_new.bank_name := v_txt; when 'account_holder' then v_new.account_holder := v_txt;
                 when 'account_number' then v_new.account_number := v_txt; when 'instructions_ar' then v_new.instructions_ar := v_txt;
                 else v_new.instructions_en := v_txt; end case;
    end if;
  end loop;
  if v_p ? 'is_active' then
    if jsonb_typeof(v_p -> 'is_active') = 'boolean' then v_new.is_active := (v_p ->> 'is_active')::boolean;
    else v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid'); end if;
  end if;
  if v_p ? 'sort' then
    if jsonb_typeof(v_p -> 'sort') = 'number' and (v_p ->> 'sort')::numeric = trunc((v_p ->> 'sort')::numeric)
       and (v_p ->> 'sort')::numeric between 0 and 1000 then
      v_new.sort := (v_p ->> 'sort')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'sort', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into private.payment_methods (name_ar, name_en, bank_name, account_holder, account_number, instructions_ar, instructions_en,
                                         is_active, sort, created_by, updated_by)
    values (v_new.name_ar, v_new.name_en, v_new.bank_name, v_new.account_holder, v_new.account_number, v_new.instructions_ar,
            v_new.instructions_en, coalesce(v_new.is_active, true), coalesce(v_new.sort, 0), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update private.payment_methods m
       set name_ar = v_new.name_ar, name_en = v_new.name_en, bank_name = v_new.bank_name, account_holder = v_new.account_holder,
           account_number = v_new.account_number, instructions_ar = v_new.instructions_ar, instructions_en = v_new.instructions_en,
           is_active = v_new.is_active, sort = v_new.sort, updated_at = now(), updated_by = auth.uid()
     where m.id = v_id;
  end if;
  select m.* into v_new from private.payment_methods m where m.id = v_id;
  perform private.audit_event(null, 'payment_method_upsert', 'payment_methods', v_id, null,
    jsonb_build_object('old', case when v_old.id is null then null else to_jsonb(v_old) end, 'new', to_jsonb(v_new)));
  return /*rq>*/private.create_keep(v_rq, /*<rq*/to_jsonb(v_new) - 'created_by' - 'updated_by'/*rq>*/, array['id', 'name_ar'])/*<rq*/;
end $$;
