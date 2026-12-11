-- T005 Task 2: platform gaps before launch (plan-T005 task-2 brief; owner decisions of 2026-12-11).
-- Redefined (same signatures, security definer, search_path and grants; changes marked "T5-2"):
--   public.pos_sync (latest earlier body: 20270112000006_pos_server.sql. The brief names 20270113000012, which redefines pos_doc_sync,
--   pos_doc_apply, pos_shift_apply, pos_shift_close and sync_issue_resolve but not pos_sync itself; none of those is redefined here).
-- New RPCs (added to scripts/rpc-signatures.json): admin_member_clear_pins, admin_member_find (fix round 1, I4), import_customers_validate,
-- import_customers_apply.
-- Changed policy: import_jobs_select (a customers import job is read with sales.customers.manage, every other kind as before).
-- No new table, column or private helper.
-- Decisions:
--  A. OFFLINE SALES AFTER EXPIRY (owner, rule q7). pos_sync authorizes pos.use with p_write => false (the terminal, the member, the branch and the
--     rate limit are checked as before). When the company may still write (private.company_write_allowed) nothing changes. Otherwise:
--      * the write window ends at W = (trial: trial_ends_at; active / past_due / read_only: coalesce(subscription_ends_at, trial_ends_at)) + 3 days,
--        the same instant private.company_write_allowed uses;
--      * the whole request is refused SUBSCRIPTION_READ_ONLY (as before this file) when the company is suspended (a platform decision, not an
--        expiry), when the batch carries no document (the device's empty probe: the till stays blocked) or when W is more than 30 days ago
--        (owner: uploads are accepted up to 30 days after the window closed, later ones refused);
--      * W is capped at now() (fix round 1, m2: a read_only company with a subscription_ends_at set in the future by hand gains nothing);
--      * otherwise each document is judged on its own device time (invoice client_created_at, shift opened_at, cash_movement created_at,
--        shift_close closed_at): it goes through the unchanged pipeline (pos_doc_sync) when that time is <= U = least(W, R + 3 days), where
--        R (fix round 1, I2) is the terminal's last UPLOAD at or before W (max sync_batches.received_at; the till uploads after every sale
--        while it is online), else its approval time. Not pos_terminals.last_seen_at: a bootstrap / delta (reads, allowed on a read-only
--        company) refreshes it to now before every upload, which made U = W. So a device that went quiet more than 3 days before W cannot
--        claim sales up to W by setting its clock back; the till itself also refuses to sell with a clock earlier than the last server
--        time it holds (client-service assertCanSell, CLOCK_BEHIND). A document past U is held: it is NOT in `results` (fix round 1, I1)
--        but in the top-level list held:[{kind, seq, client_uuid, status:'rejected', error_code:'SUBSCRIPTION_READ_ONLY', error_detail:{field,
--        at, accepted_until, window_ends_at, retryable:true}}], WITHOUT a sync_issue and without any write: it is not a refusal for the back
--        office, it stays in the device queue and uploads when the subscription is renewed. A till older than this file finds no result for
--        it and keeps it in place (its NO_RESULT stop), so nothing is lost during the rollout. The other documents of the batch are still
--        processed (an older sale in the same batch posts);
--      * never held: a document the server already knows (posted, or an earlier rejected / discarded issue: pos_doc_sync gives its usual
--        duplicate / rejected / discarded answer, so a lost reply never strands a posted sale on the device), and the CLOSE of a shift the
--        server holds (closing a drawer opened inside the window is the tail of earlier sales). A NEW shift dated past U is held, so no shift
--        is opened after the window (the online pos_shift_open keeps its write authorization and is refused SUBSCRIPTION_READ_ONLY);
--      * a document whose time cannot be read is left to its own validation (rejected VALIDATION_FAILED with an issue, as before);
--      * the answer carries read_only:true, held, window_ends_at and accepted_until, and the audit event pos_sync_after_expiry (one per
--        request, on sync_batches) names the terminal, W, U, R and the posted / held counts.
--     Limit (said, not hidden): a device that uploaded within the last 3 days before W can still date a sale anywhere up to W by setting
--     its clock back after W (times alone cannot tell); the till's own clock check stops a clock set earlier than a server time it holds.
--  B. SUPPORT PIN RESET (owner: the sole owner who forgot their PINs). admin_member_clear_pins(p_company_id, p_member_id, p_reason) - platform
--     admins only (platform_admins, exactly as admin_subscription_extend; anyone else INSUFFICIENT_PERMISSION, nothing read first). Clears the
--     member's approval PIN and POS PIN and both lock counters (pin_hash, pin_failed_count, pin_locked_until, pos_pin_hash, pos_pin_failed_count,
--     pos_pin_locked_until). p_reason: 1..400 characters after trimming (reason/required | reason/too_long). Unknown company or member of that
--     company = NOT_FOUND. Audit: ONE event 'support_pin_clear' in the company's log {member_id, had_pin, had_pos_pin, reason} (the row trigger
--     of company_members records the update as usual, without the hashes). Result {ok, member_id, had_pin, had_pos_pin}: no balance, no
--     subscription figure, no other member. The member then sets new PINs from their own settings (member_set_pin / pos_pin_set, a first
--     set needs only their session). A write by the platform, so it works on a read-only company.
--  B2. (fix round 1, I4) admin_member_find(p_company_id, p_query): how support finds the member to reset (no page shows a member id).
--     Platform admins only (as B). p_query = ONE exact e-mail (contains '@'; compared case-insensitively with the account's e-mail or the
--     invitation's) or ONE exact phone (its digits, at least 6, compared with the digits of profiles.phone): no partial search, so the RPC
--     cannot list a company's members. VALIDATION_FAILED {field:'query', code:'invalid'} otherwise; NOT_FOUND for an unknown company.
--     Result {members:[{member_id, role, status, full_name, email, has_pin, has_pos_pin}]} (at most 5, by name): nothing financial.
--     An audited read: ONE event 'support_member_lookup' in the company's log {query_kind, query, matches}.
--  C. CUSTOMER IMPORT (the import_items pattern, 20261218000011 C/D). import_customers_validate(p_company_id, p_rows) and
--     import_customers_apply(p_company_id, p_rows). p_rows = the array of rows or {rows, request_id?, file_name?}. 1..1000 rows
--     ({field:'rows', code:'invalid' | 'too_many_rows', max}); at most 500 of them may carry an opening balance ({field:'rows',
--     code:'too_many_openings', max:500}; fix round 1, I3: each opening posts a journal entry - measured on the harness, 5,000 existing
--     customers: 1000 rows all with openings 4.8 s, 1000 rows of which 500 with openings 2.9 s, 1000 rows without 1.0 s; the cap
--     keeps one call well under the ~8 s statement timeout of the authenticated role). Row keys: name (required), phone, currency, credit_limit, payment_terms_days,
--     branches, opening_balance; any other key {row, field:<key>, code:'unknown'}. Values are JSON strings or numbers (a spreadsheet cell);
--     blanks are absent; Arabic-Indic / Persian digits and the Arabic decimal separator are read as ASCII; every value is trimmed with
--     private.trim_ws.
--      * name 1..200, no control character; phone as customer_upsert (^[+0-9][0-9 ()+-]{3,29}$); currency SDG (default) | USD (also «جنيه»,
--        «دولار»); credit_limit >= 0 with at most 2 decimals (SDG) or 4 (USD); payment_terms_days an integer 0..3650;
--      * branches: names (name_ar, else code, else name_en, case-insensitive) separated by ; or ؛ - blank = all branches (a branch-limited
--        caller's new customer gets his own branches, as customer_upsert does). Per token: not_found | inactive | duplicate | out_of_scope
--        (a branch the caller does not cover);
--      * opening_balance: blank or 0 = none; negative = credit_not_supported (owner O40); > 0 with at most 2 decimals and below 1e12, in the
--        customer's currency. It is posted at the FIRST listed branch, else the caller's only branch, else the company's only active branch,
--        else {field:'opening_balance', code:'branch_required'}. A USD opening needs a USD rate (no_exchange_rate). A file with a balance also
--        needs accounting.opening (INSUFFICIENT_PERMISSION {permission}), checked before anything else is read;
--      * the same name and phone twice in the file = duplicate_row (the later row); an existing customer with the same name and phone =
--        {field:'name', code:'duplicate'} (an import run twice without a request id never doubles the customers). The key is lower(trimmed
--        name) | the phone's digits and '+' (fix round 1, I3 / m6: spaces, dashes and brackets, which customer_upsert accepts and stores as
--        typed, do not make another customer); the existing customers' keys are read ONCE before the rows (no scan per row).
--     Errors {row, field, code[, value]} ordered by row, at most 500 (truncated). validate (sales.customers.manage, p_write false) answers
--     {valid, errors, truncated, rows, customers, openings, preview:[{row, name, phone, currency, credit_limit, payment_terms_days, branch_ids,
--     opening_balance, opening_branch_id}] (empty when invalid), warnings}.
--     apply (sales.customers.manage, writing; accounting.opening when a row has a balance): ONE transaction under the advisory lock
--     'import_customers:<company>'; replay by request_id exactly as import_items_apply (same user + same rows = the stored result with
--     replayed:true and nothing written; another user = DUPLICATE {field:'request_id'}; other rows = request_id/conflict); 10 applications per
--     hour per company (private.hit); then validate (any error = VALIDATION_FAILED {errors, truncated}, nothing written); then, per row in
--     order, public.customer_upsert and, for a balance, public.customer_opening_set with the request id md5(job:row) (the O38 / O39 / O40 rules,
--     the opening date, the rate, the entry on 3214 are that function's, unchanged). A refusal of either for a row is raised with its own
--     code and detail plus {row} and rolls the whole import back. One import_jobs row (kind 'customers'); audit 'import_customers_apply'
--     {rows, customers, openings}. Result {id, status:'applied', rows, customers, openings, warnings} (+ replayed:true).
--  D. import_jobs_select: the policy of 20261218000011 D allowed inventory.items.manage for every kind; a customers job is now read with
--     sales.customers.manage instead (an item manager does not read customer imports), any other kind keeps inventory.items.manage.
set local lock_timeout = '5s';

-- ================================================================ import_jobs_select (decision D)
drop policy import_jobs_select on public.import_jobs;
create policy import_jobs_select on public.import_jobs for select to authenticated
  using (case when kind = 'customers' then (select private.has_permission(company_id, 'sales.customers.manage'))
              else (select private.has_permission(company_id, 'inventory.items.manage')) end);

-- ================================================================ pos_sync (latest earlier body: 20270112000006)
-- Same envelope, order, locks and result; T5-2 (decision A): authorized without the write check; after the write window each document is
-- judged on its own device time.
create or replace function public.pos_sync(p_company_id uuid, p_terminal_id uuid, p_batch jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_t public.pos_terminals%rowtype;
  v_rule record;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_n int := 0;
  v_i int := 0;
  v_seq bigint;
  v_prev bigint;
  v_bid uuid;
  v_res jsonb := '[]'::jsonb;
  v_r jsonb;
  v_d jsonb;
  v_items uuid[];
  -- T5-2
  v_late boolean;
  v_status text;
  v_end timestamptz;       -- W: the end of the write window
  v_until timestamptz;     -- U: the latest device time accepted
  v_field text;
  v_at timestamptz;
  v_cu uuid;
  v_known boolean;
  v_held int := 0;
  v_hold jsonb := '[]'::jsonb;   -- the held documents (fix round 1, I1: outside `results`)
  v_ref timestamptz;       -- the terminal's last contact at or before W (fix round 1, I2)
begin
  -- T5-2: a read (p_write false): the subscription is judged per document below
  v_member := private.authorize(p_company_id, 'pos.use', null, false);
  v_t := private.pos_terminal(p_company_id, p_terminal_id);
  perform private.authorize(p_company_id, 'pos.use', v_t.branch_id, false);
  -- T5-2 (A): the write window
  v_late := not private.company_write_allowed(p_company_id);
  if v_late then
    select c.status, case when c.status = 'trial' then c.trial_ends_at else coalesce(c.subscription_ends_at, c.trial_ends_at) end + interval '3 days'
      into v_status, v_end
      from public.companies c where c.id = p_company_id;
    -- fix round 1 (m2): a window end in the future (a subscription_ends_at set by hand on a read_only company) never extends sales
    v_end := least(v_end, now());
    if v_status = 'suspended' or v_end is null or v_end < now() - interval '30 days' then
      raise exception using errcode = 'P0001', message = 'SUBSCRIPTION_READ_ONLY';
    end if;
    -- fix round 1 (I2): the reference is the terminal's last upload at or before W (sync_batches.received_at; the till uploads after
    -- every sale while online), else its approval: never last_seen_at, which a bootstrap / delta refreshes to "now" before every upload
    select max(b.received_at) into v_ref from public.sync_batches b
     where b.company_id = p_company_id and b.terminal_id = v_t.id and b.received_at <= v_end;
    v_ref := coalesce(v_ref, v_t.approved_at, v_t.created_at);
    v_until := least(v_end, v_ref + interval '3 days');
  end if;
  select * into v_rule from private.rate_limit_rules r where r.scope = 'rpc:pos_sync';
  if found then
    perform private.hit('term:' || v_t.id::text || ':pos_sync', v_rule.max_hits, v_rule.window_seconds);
  end if;
  -- the envelope (a device programming error refuses the whole request: nothing is processed)
  if jsonb_typeof(p_batch) is distinct from 'object' then
    v_errors := v_errors || jsonb_build_object('field', 'batch', 'code', 'invalid');
  else
    for v_k in select k from jsonb_object_keys(p_batch) k loop
      if v_k <> 'docs' then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if jsonb_typeof(p_batch -> 'docs') is distinct from 'array' then
      v_errors := v_errors || jsonb_build_object('field', 'docs', 'code', case when p_batch ? 'docs' then 'invalid' else 'required' end);
    elsif jsonb_array_length(p_batch -> 'docs') > 50 then
      v_errors := v_errors || jsonb_build_object('field', 'batch', 'code', 'too_large');
    else
      for v_d in select e from jsonb_array_elements(p_batch -> 'docs') e loop
        v_i := v_i + 1;
        if jsonb_typeof(v_d) is distinct from 'object'
           or exists (select 1 from jsonb_object_keys(v_d) k where k not in ('kind', 'seq', 'payload'))
           or jsonb_typeof(v_d -> 'kind') is distinct from 'string' or (v_d ->> 'kind') not in ('shift', 'cash_movement', 'invoice', 'shift_close')
           or jsonb_typeof(v_d -> 'payload') is distinct from 'object'
           or jsonb_typeof(v_d -> 'seq') is distinct from 'number' or (v_d ->> 'seq') !~ '^[0-9]{1,15}$' then
          v_errors := v_errors || jsonb_build_object('field', 'docs', 'line', v_i, 'code', 'invalid');
        else
          v_seq := (v_d ->> 'seq')::bigint;
          if v_prev is not null and v_seq <= v_prev then
            v_errors := v_errors || jsonb_build_object('field', 'docs', 'line', v_i, 'code', 'not_ordered');   -- seq strictly increasing
          end if;
          v_prev := v_seq;
        end if;
      end loop;
      v_n := v_i;
    end if;
  end if;
  perform private.pos_fail(v_errors);
  -- T5-2 (A): after the window, the empty probe is refused whole (the till stays blocked until a renewal)
  if v_late and v_n = 0 then
    raise exception using errcode = 'P0001', message = 'SUBSCRIPTION_READ_ONLY';
  end if;

  insert into public.sync_batches (company_id, branch_id, terminal_id, member_id, documents)
  values (p_company_id, v_t.branch_id, v_t.id, v_member, v_n) returning id into v_bid;
  -- the locks of the whole batch up front, ascending (customers of a credit payment first, then the items; only this company's rows)
  perform 1 from public.customers c
   where c.company_id = p_company_id
     and c.id in (select case when (d -> 'payload' ->> 'customer_id') ~ c_uuid then (d -> 'payload' ->> 'customer_id')::uuid end
                    from jsonb_array_elements(p_batch -> 'docs') d
                   where d ->> 'kind' = 'invoice'
                     and jsonb_typeof(d -> 'payload' -> 'payments') = 'array'
                     and exists (select 1 from jsonb_array_elements(d -> 'payload' -> 'payments') p where jsonb_typeof(p) = 'object' and p ->> 'method' = 'credit'))
   order by c.id for no key update;
  select array_agg(i.id order by i.id) into v_items from public.items i
   where i.company_id = p_company_id
     and i.id in (select case when jsonb_typeof(l) = 'object' and (l ->> 'item_id') ~ c_uuid then (l ->> 'item_id')::uuid end
                    from jsonb_array_elements(p_batch -> 'docs') d,
                         jsonb_array_elements(case when jsonb_typeof(d -> 'payload' -> 'lines') = 'array' then d -> 'payload' -> 'lines' else '[]'::jsonb end) l
                   where d ->> 'kind' = 'invoice');
  perform private.lock_items(v_items);

  for v_d in select e from jsonb_array_elements(p_batch -> 'docs') with ordinality a(e, n) order by a.n loop
    -- T5-2 (A): after the window, a document dated past U is held on the device (no issue, no write), unless the server knows it already
    -- or it closes a shift the server holds
    if v_late then
      v_field := case v_d ->> 'kind' when 'invoice' then 'client_created_at' when 'shift' then 'opened_at'
                                     when 'cash_movement' then 'created_at' else 'closed_at' end;
      v_at := private.pos_ts(v_d -> 'payload' -> v_field);
      v_cu := private.pos_uuid(case when v_d ->> 'kind' = 'shift_close' then v_d -> 'payload' -> 'shift_client_uuid' else v_d -> 'payload' -> 'client_uuid' end);
      if v_at is not null and v_at > v_until then
        v_known := v_cu is not null and (
             (v_d ->> 'kind' = 'invoice' and exists (select 1 from public.sales_invoices i where i.company_id = p_company_id and i.id = v_cu))
          or (v_d ->> 'kind' in ('shift', 'shift_close') and exists (select 1 from public.pos_shifts s where s.company_id = p_company_id and s.id = v_cu))
          or (v_d ->> 'kind' = 'cash_movement' and exists (select 1 from public.pos_cash_movements m where m.company_id = p_company_id and m.id = v_cu))
          or exists (select 1 from public.sync_issues x where x.company_id = p_company_id and x.doc_type = v_d ->> 'kind' and x.client_uuid = v_cu
                                                       and x.kind = 'rejected' and x.status in ('open', 'discarded')));
        if not v_known then
          v_held := v_held + 1;
          v_hold := v_hold || jsonb_build_array(jsonb_build_object('kind', v_d ->> 'kind', 'seq', (v_d ->> 'seq')::bigint,
            'client_uuid', coalesce(to_jsonb(v_cu), v_d -> 'payload' -> 'client_uuid', v_d -> 'payload' -> 'shift_client_uuid'),
            'status', 'rejected', 'error_code', 'SUBSCRIPTION_READ_ONLY',
            'error_detail', jsonb_build_object('field', v_field, 'at', v_at, 'accepted_until', v_until, 'window_ends_at', v_end, 'retryable', true)));
          continue;
        end if;
      end if;
    end if;
    v_r := private.pos_doc_sync(p_company_id, v_t, v_d ->> 'kind', v_d -> 'payload', v_bid, v_member);
    v_res := v_res || jsonb_build_array(jsonb_build_object('kind', v_d ->> 'kind', 'seq', (v_d ->> 'seq')::bigint) || v_r);
  end loop;
  update public.sync_batches b
     set posted = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' = 'posted'),
         duplicates = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' = 'duplicate'),
         rejected = (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' in ('rejected', 'discarded'))
   where b.company_id = p_company_id and b.id = v_bid;
  update public.pos_terminals t set last_sync_at = clock_timestamp(), last_seen_at = clock_timestamp() where t.company_id = p_company_id and t.id = v_t.id;
  if v_late then
    -- T5-2 (A): one event per request after the window
    perform private.audit_event(p_company_id, 'pos_sync_after_expiry', 'sync_batches', v_bid, v_t.code,
      jsonb_build_object('terminal_id', v_t.id, 'window_ends_at', v_end, 'accepted_until', v_until, 'last_contact_at', v_ref,
                         'documents', v_n, 'held', v_held,
                         'posted', (select count(*) from jsonb_array_elements(v_res) x where x ->> 'status' = 'posted')));
    return jsonb_build_object('results', v_res, 'held', v_hold, 'server_time', clock_timestamp(), 'read_only', true, 'window_ends_at', v_end,
                              'accepted_until', v_until);
  end if;
  return jsonb_build_object('results', v_res, 'server_time', clock_timestamp());
end $$;
revoke execute on function public.pos_sync(uuid, uuid, jsonb) from public, anon;
grant execute on function public.pos_sync(uuid, uuid, jsonb) to authenticated;

-- ================================================================ admin_member_clear_pins (decision B)
create or replace function public.admin_member_clear_pins(p_company_id uuid, p_member_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := private.trim_ws(coalesce(p_reason, ''));
  v_m public.company_members%rowtype;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  if v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', case when v_reason = '' then 'required' else 'too_long' end)))::text;
  end if;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'member_id')::text;
  end if;
  update public.company_members m
     set pin_hash = null, pin_failed_count = 0, pin_locked_until = null,
         pos_pin_hash = null, pos_pin_failed_count = 0, pos_pin_locked_until = null,
         updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'support_pin_clear', 'company_members', p_member_id, null,
    jsonb_build_object('member_id', p_member_id, 'had_pin', v_m.pin_hash is not null, 'had_pos_pin', v_m.pos_pin_hash is not null, 'reason', v_reason));
  return jsonb_build_object('ok', true, 'member_id', p_member_id, 'had_pin', v_m.pin_hash is not null, 'had_pos_pin', v_m.pos_pin_hash is not null);
end $$;
revoke execute on function public.admin_member_clear_pins(uuid, uuid, text) from public, anon;
grant execute on function public.admin_member_clear_pins(uuid, uuid, text) to authenticated;

-- ================================================================ admin_member_find (decision B2)
create or replace function public.admin_member_find(p_company_id uuid, p_query text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_q text := private.trim_ws(coalesce(p_query, ''));
  v_kind text;
  v_digits text;
  v_res jsonb;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;
  if not exists (select 1 from public.platform_admins a where a.user_id = auth.uid()) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  v_q := translate(v_q, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  if v_q ~ '^[^@[:space:]]+@[^@[:space:]]+$' and char_length(v_q) <= 254 then
    v_kind := 'email';
  else
    v_digits := regexp_replace(v_q, '[^0-9]', '', 'g');
    if v_q ~ '^[+0-9][0-9 ()+-]{3,29}$' and char_length(v_digits) >= 6 then
      v_kind := 'phone';
    end if;
  end if;
  if v_kind is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'query', 'code', 'invalid')))::text;
  end if;
  if not exists (select 1 from public.companies c where c.id = p_company_id) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND', detail = jsonb_build_object('field', 'company_id')::text;
  end if;
  select coalesce(jsonb_agg(x.j order by x.n, x.id), '[]'::jsonb) into v_res
    from (select m.id, coalesce(p.full_name, '') as n,
                 jsonb_build_object('member_id', m.id, 'role', m.role, 'status', m.status, 'full_name', p.full_name,
                                    'email', coalesce(u.email, m.invited_email), 'has_pin', m.pin_hash is not null,
                                    'has_pos_pin', m.pos_pin_hash is not null) as j
            from public.company_members m
            left join auth.users u on u.id = m.user_id
            left join public.profiles p on p.user_id = m.user_id
           where m.company_id = p_company_id
             and case when v_kind = 'email' then lower(u.email) = lower(v_q) or lower(m.invited_email) = lower(v_q)
                      else regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_digits end
           order by 2, 1
           limit 5) x;
  perform private.audit_event(p_company_id, 'support_member_lookup', 'company_members', null, null,
    jsonb_build_object('query_kind', v_kind, 'query', v_q, 'matches', jsonb_array_length(v_res)));
  return jsonb_build_object('members', v_res);
end $$;
revoke execute on function public.admin_member_find(uuid, text) from public, anon;
grant execute on function public.admin_member_find(uuid, text) to authenticated;

-- ================================================================ import_customers_validate (decision C)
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

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_name := null; v_phone := null; v_cur := 'SDG'; v_limit := null; v_terms := null; v_bids := '{}'; v_open := null; v_obranch := null;
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('name', 'phone', 'currency', 'credit_limit', 'payment_terms_days', 'branches', 'opening_balance') then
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
        'payment_terms_days', v_terms, 'branch_ids', to_jsonb(v_bids), 'opening_balance', v_open, 'opening_branch_id', v_obranch));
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
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end, 'warnings', '[]'::jsonb);
end $$;
revoke execute on function public.import_customers_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_customers_validate(uuid, jsonb) to authenticated;

-- ================================================================ import_customers_apply (decision C)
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
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      v_next := v_next + 1;
      v_c := public.customer_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object('code', 'C' || lpad(v_next::text, 5, '0'), 'name', v_p -> 'name', 'phone', v_p -> 'phone',
               'currency', v_p -> 'currency', 'credit_limit', v_p -> 'credit_limit', 'payment_terms_days', v_p -> 'payment_terms_days'))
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

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'customers', v_n, 'openings', v_open,
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'customers', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_customers_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'customers', v_n, 'openings', v_open));
  return v_result;
end $$;
revoke execute on function public.import_customers_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_customers_apply(uuid, jsonb) to authenticated;
