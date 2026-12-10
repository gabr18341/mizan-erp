-- N6 item 1, owner decision O41 (2026-12-10 13:48): "selling under cashier rotation is forbidden, so that a sale or a shortage can never be booked in a
-- colleague's or a forged name." The till sells only as the account signed in on the device; another cashier = sign out / sign in (online), after the
-- queue is uploaded and the shift closed. The POS PIN stays for re-unlocking the SAME cashier and for a supervisor's offline approval.
-- This REPLACES ruling A of fix wave 2 round 1 (20270112000006: a document could name another active member with pos.use as its cashier, posted under
-- that member with the privileges of the minimum of both). Now:
--  A. Every device document must have as its cashier the member whose session uploads it (p_uploader; on a resolver retry the ORIGINAL uploader,
--     sync_issues.uploader_member_id, ruling B unchanged). Checked once, in private.pos_doc_apply, the one entry of pos_sync (through pos_doc_sync)
--     and of a resolver retry, before the document is applied:
--       invoice:        cashier_member_id = uploader, and the shift it names (when the server knows it) is the uploader's;
--       shift:          cashier_member_id = uploader;
--       cash_movement:  the shift it names (when known) is the uploader's;
--       shift_close:    the shift it closes (when known) is the uploader's.
--     Otherwise the document is refused whole: P0001 CASHIER_NOT_UPLOADER {field:'cashier_member_id'|'shift_client_uuid', member_id (the cashier it
--     names or the shift's), uploader_member_id}; pos_doc_sync turns it into status 'rejected' and an open sync_issue of kind 'rejected' holding the
--     payload, as every refusal. Nothing is posted under the named member. A drawer movement whose shift the server does not know yet keeps the
--     released rule (it posts on the uploader with a SHIFT_UNKNOWN review).
--  B. The minimum-of-both path of the engine (private.sales_invoice_post_core, pos_invoice_apply's price override) is not redefined: with A the
--     named cashier IS the uploader, so "the minimum of both" is that one member's rights; the code path is unreachable with two members.
--     The comments of 20270112000006 that describe ruling A (the pos_shift_apply / pos_invoice_apply / sales_invoice_post_core / sync_issue_resolve
--     headers: "may differ from the signed-in uploader", "minimum of both") are superseded by this file; that migration is frozen.
--     A supervisor's offline approval (approver_member_id <> cashier, POS PIN) is unchanged: device-approved => always a review issue.
--  C. pos_shift_apply (latest body 20270112000006): a shift that arrives late adopts only the SHIFT_UNKNOWN sales and drawer movements of ITS
--     cashier; another member's document never joins this cashier's drawer (it stays on its member with its review open).
--  D. pos_shift_close (online; latest body 20270112000006): the shift's own cashier closes it; another member needs pos.sync.resolve at the branch
--     (owner ruling: a supervisor closing a shift its cashier left open; closed_by_member_id and the audit name him, the over / short stays on the
--     shift, whose cashier held the drawer); anyone else = CASHIER_NOT_UPLOADER {field:'shift_id'}. A device close by a supervisor of a colleague's
--     shift is refused (A): the supervisor closes it online.
--  E. sync_issue_resolve (latest body 20270113000002): a CASHIER_NOT_UPLOADER issue is not retryable (action/not_retryable; the retry would be
--     judged as the same uploader and the cashier is not editable), and its discard needs a reason (reason/required) for every document kind: the
--     money, if any was taken, is then entered by the manager as a normal back-office sale or voucher.
--  F. pos_doc_sync (latest body 20270112000006), for a SHIFT CLOSE only (its key is the shift id, which a colleague on the same device knows): an
--     OPEN CASHIER_NOT_UPLOADER issue raised by another uploader's close of this shift no longer answers 'rejected' for the shift cashier's own close:
--     his close is applied, and when it posts the colleague's issue is closed in the same transaction (status 'resolved', NEW resolution
--     'superseded', resolved_by = the uploader, a note naming the shift; audit event 'sync_issue_superseded'), so no resolver acts on it. A closed
--     shift cannot be closed twice. The online pos_shift_close (D) supersedes such an issue the same way. Every other document kind, and a
--     DISCARDED issue of any kind, keeps the released answer: a discarded document stays discarded for good (its client uuid never posts), so a
--     sale the manager re-entered in the back office is never booked twice. sync_issues.resolution accepts 'superseded' (rejected issues only).
--  G. Order: a sale, a drawer movement or a close that names a shift the server does not know yet takes the terminal row lock (the lock under which
--     pos_shift_apply opens a shift) and reads the shift again, so a shift committed meanwhile by another member is seen and the document refused,
--     never posted into that member's drawer.
-- Documents already queued on devices when this ships: the released till (58afc84) signs cashiers in by POS PIN and sends that member as
-- cashier_member_id. A queued document of a PIN-switched cashier uploaded under another member's session is now rejected CASHIER_NOT_UPLOADER (before:
-- posted under the named cashier with the minimum privileges); one uploaded by its own cashier posts exactly as before.
-- Same signatures, security definer, search_path and grants; changes marked "N6".
set local lock_timeout = '5s';

-- ================================================================ sync_issues.resolution (F): + 'superseded', for a rejected issue only
alter table public.sync_issues drop constraint sync_issues_resolution_check;
alter table public.sync_issues add constraint sync_issues_resolution_check
  check (resolution in ('retry', 'discard', 'attached', 'reviewed', 'superseded'));
alter table public.sync_issues add constraint sync_issues_superseded_ck check (kind = 'rejected' or resolution is distinct from 'superseded');

-- ================================================================ private.pos_doc_apply (latest earlier body: 20270113000002)
-- Same dispatch and the N5 NEGATIVE_STOCK_SOLD step; N6: the cashier check (A) first.
create or replace function private.pos_doc_apply(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid, p_uploader uuid,
                                                 p_resolver uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_r jsonb;
  v_neg jsonb;
  v_w jsonb;
  v_id uuid;
  v_issue uuid;
  v_named uuid;
  v_sid uuid;
  v_owner uuid;
begin
  -- N6 (owner O41): the cashier of every device document is the member whose session uploads it (on a resolver retry: the ORIGINAL uploader, so a
  -- retry cannot change it). The cashier an invoice or a shift names, and the cashier of the known shift a sale, a drawer movement or a close
  -- belongs to, must be p_uploader; otherwise the document is refused whole (CASHIER_NOT_UPLOADER, a rejected issue), never posted under the
  -- named member. A malformed id is left to the document's own validation.
  if p_type in ('invoice', 'shift') then
    v_named := private.pos_uuid(p_doc -> 'cashier_member_id');
    if v_named is not null and v_named is distinct from p_uploader then
      raise exception using errcode = 'P0001', message = 'CASHIER_NOT_UPLOADER',
        detail = jsonb_build_object('field', 'cashier_member_id', 'member_id', v_named, 'uploader_member_id', p_uploader)::text;
    end if;
  end if;
  if p_type in ('invoice', 'cash_movement', 'shift_close') then
    v_sid := private.pos_uuid(p_doc -> 'shift_client_uuid');
    if v_sid is not null then
      select s.cashier_member_id into v_owner from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id;
      if v_owner is null then
        -- (G) not known yet: wait for any shift being opened on this terminal (pos_shift_apply holds this row lock) and read again
        perform 1 from public.pos_terminals t where t.company_id = p_company and t.id = p_term.id for update;
        select s.cashier_member_id into v_owner from public.pos_shifts s where s.company_id = p_company and s.id = v_sid and s.terminal_id = p_term.id;
      end if;
      if v_owner is not null and v_owner is distinct from p_uploader then
        raise exception using errcode = 'P0001', message = 'CASHIER_NOT_UPLOADER',
          detail = jsonb_build_object('field', 'shift_client_uuid', 'member_id', v_owner, 'uploader_member_id', p_uploader)::text;
      end if;
    end if;
  end if;
  if p_type = 'invoice' then
    perform set_config('mizan.pos_sale_override', coalesce(private.pos_uuid(p_doc -> 'client_uuid')::text, ''), true);
    v_r := private.pos_invoice_apply(p_company, p_term, p_doc, p_batch, p_uploader, p_resolver);
    perform set_config('mizan.pos_sale_override', '', true);
    if exists (select 1 from public.companies c where c.id = p_company and c.settings -> 'allow_negative_stock' = 'false'::jsonb) then
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('line', w -> 'line', 'item_id', w -> 'detail' -> 'item_id',
                                                            'warehouse_id', w -> 'detail' -> 'warehouse_id', 'batch_id', w -> 'detail' -> 'batch_id',
                                                            'balance', w -> 'detail' -> 'balance')) order by n)
        into v_neg
        from jsonb_array_elements(coalesce(v_r -> 'warnings', '[]'::jsonb)) with ordinality x(w, n)
       where w ->> 'code' = 'NEGATIVE_STOCK';
      if v_neg is not null then
        v_w := jsonb_build_object('code', 'NEGATIVE_STOCK_SOLD', 'detail', jsonb_build_object('lines', v_neg));
        v_id := (v_r ->> 'id')::uuid;
        v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, 'invoice', v_id, 'review', 'NEGATIVE_STOCK_SOLD',
                                          jsonb_build_object('warnings', jsonb_build_array(v_w)), p_doc, v_id, p_uploader);
        -- the document's review issue already opened for another code: the warning joins it
        update public.sync_issues i
           set error_detail = jsonb_set(coalesce(i.error_detail, '{}'::jsonb), '{warnings}',
                                        coalesce(i.error_detail -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w))
         where i.company_id = p_company and i.id = v_issue
           and not (coalesce(i.error_detail -> 'warnings', '[]'::jsonb) @> '[{"code": "NEGATIVE_STOCK_SOLD"}]'::jsonb);
        v_r := v_r || jsonb_build_object('warnings', coalesce(v_r -> 'warnings', '[]'::jsonb) || jsonb_build_array(v_w), 'issue_id', v_issue);
      end if;
    end if;
    return v_r;
  elsif p_type = 'shift' then
    return private.pos_shift_apply(p_company, p_term, p_doc, p_uploader, p_resolver);
  elsif p_type = 'cash_movement' then
    return private.pos_cash_move_apply(p_company, p_term, p_doc, p_uploader, p_batch, p_resolver);
  elsif p_type = 'shift_close' then
    return private.pos_shift_close_sync(p_company, p_term, p_doc, p_uploader, p_resolver);
  end if;
  raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED';
end $$;
revoke execute on function private.pos_doc_apply(uuid, public.pos_terminals, text, jsonb, uuid, uuid, uuid) from public, anon, authenticated;

-- ================================================================ private.pos_doc_sync (latest earlier body: 20270112000006)
-- Same locks, duplicate / earlier-rejection answers, subtransaction and issue; N6 (F): for a shift close only, an OPEN CASHIER_NOT_UPLOADER issue
-- that ANOTHER member's upload created for the same shift does not answer for this uploader's close (it is applied, and superseded when it posts);
-- without this a colleague could block a cashier's own close by sending a close of his shift first. If this close fails too, the result carries its
-- own code and the earlier issue's id (one rejected issue per document and kind).
create or replace function private.pos_doc_sync(p_company uuid, p_term public.pos_terminals, p_type text, p_doc jsonb, p_batch uuid, p_uploader uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cu uuid := private.pos_uuid(case when p_type = 'shift_close' then p_doc -> 'shift_client_uuid' else p_doc -> 'client_uuid' end);
  v_id uuid;
  v_no text;
  v_mine boolean;
  v_iss public.sync_issues%rowtype;
  v_state text;
  v_msg text;
  v_det text;
  v_con text;
  v_code text;
  v_detail jsonb;
  v_issue uuid;
  v_stale uuid;     -- N6 (F): the colleague's open CASHIER_NOT_UPLOADER close this close supersedes
  v_r jsonb;
begin
  if v_cu is not null then
    perform pg_advisory_xact_lock(hashtextextended('pos:' || p_company::text || ':' || v_cu::text, 0));
    if p_type = 'invoice' then
      select i.id, i.number, i.origin = 'pos' and i.terminal_id is not distinct from p_term.id into v_id, v_no, v_mine
        from public.sales_invoices i where i.company_id = p_company and i.id = v_cu;
    elsif p_type = 'shift' then
      select s.id, s.terminal_id = p_term.id into v_id, v_mine from public.pos_shifts s where s.company_id = p_company and s.id = v_cu;
    elsif p_type = 'cash_movement' then
      select m.id, m.terminal_id = p_term.id into v_id, v_mine                  -- round 2 (R-1): no join, a SHIFT_UNKNOWN movement has no shift yet
        from public.pos_cash_movements m where m.company_id = p_company and m.id = v_cu;
    else
      select s.id, s.terminal_id = p_term.id into v_id, v_mine from public.pos_shifts s where s.company_id = p_company and s.id = v_cu and s.status = 'closed';
    end if;
    if v_id is not null and v_mine then
      return jsonb_build_object('client_uuid', v_cu, 'status', 'duplicate', 'id', v_id)
             || case when v_no is not null then jsonb_build_object('number', v_no) else '{}'::jsonb end;
    end if;
    if v_id is null then
      select * into v_iss from public.sync_issues i
       where i.company_id = p_company and i.doc_type = p_type and i.client_uuid = v_cu and i.kind = 'rejected';
      -- N6 (F): a colleague's OPEN CASHIER_NOT_UPLOADER close of this shift never stands in for this uploader's own close: it is applied
      if found and p_type = 'shift_close' and v_iss.status = 'open' and v_iss.error_code = 'CASHIER_NOT_UPLOADER'
         and v_iss.uploader_member_id is distinct from p_uploader then
        v_stale := v_iss.id;
      elsif found and v_iss.status = 'open' then
        return jsonb_build_object('client_uuid', v_cu, 'status', 'rejected', 'issue_id', v_iss.id, 'error_code', v_iss.error_code);
      elsif found and v_iss.status = 'discarded' then
        return jsonb_build_object('client_uuid', v_cu, 'status', 'discarded', 'issue_id', v_iss.id);
      end if;
    end if;
  end if;

  begin
    if v_id is not null then
      raise exception using errcode = 'P0001', message = 'CLIENT_UUID_CONFLICT';
    end if;
    v_r := private.pos_doc_apply(p_company, p_term, p_type, p_doc, p_batch, p_uploader);
    if v_stale is not null then
      -- N6 (F): the shift is closed by its cashier; the colleague's refused close of it needs no decision any more
      update public.sync_issues i
         set status = 'resolved', resolution = 'superseded', resolved_at = clock_timestamp(), resolved_by_member_id = p_uploader,
             resolution_note = 'superseded: shift ' || v_cu::text || ' closed by its cashier'
       where i.company_id = p_company and i.id = v_stale and i.status = 'open';
      perform private.audit_event(p_company, 'sync_issue_superseded', 'sync_issues', v_stale, p_term.code,
        jsonb_build_object('client_uuid', v_cu, 'doc_type', p_type, 'by_uploader_member_id', p_uploader, 'online', false));
    end if;
    return v_r;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail, v_con = constraint_name;
    if v_state like '40%' or v_state in ('55P03', '57014', '53100', '53200', '53300') then
      raise;
    end if;
  end;
  v_code := case when v_state = 'P0001' and v_msg ~ '^[A-Z][A-Z_]{0,63}$' then v_msg
                 when v_state = '23505' and v_con = 'sales_invoices_number_uq' then 'DUPLICATE_NUMBER'
                 else 'VALIDATION_FAILED' end;
  begin
    v_detail := case when v_state = 'P0001' then nullif(v_det, '')::jsonb else jsonb_build_object('sqlstate', v_state, 'constraint', v_con) end;
  exception when others then
    v_detail := jsonb_build_object('message', v_det);
  end;
  if v_cu is null then
    return jsonb_build_object('client_uuid', coalesce(p_doc -> 'client_uuid', p_doc -> 'shift_client_uuid'), 'status', 'rejected', 'error_code', v_code, 'error_detail', v_detail);
  end if;
  v_issue := private.pos_issue_open(p_company, p_term.branch_id, p_term.id, p_batch, p_type, v_cu, 'rejected', v_code, v_detail, p_doc, null, p_uploader);
  return jsonb_build_object('client_uuid', v_cu, 'status', 'rejected', 'issue_id', v_issue, 'error_code', v_code, 'error_detail', v_detail);
end $$;
revoke execute on function private.pos_doc_sync(uuid, public.pos_terminals, text, jsonb, uuid, uuid) from public, anon, authenticated;

-- ================================================================ private.pos_shift_apply (latest earlier body: 20270112000006)
-- Same shape, checks and result; N6: the late attachment takes only the shift cashier's documents (C).
create or replace function private.pos_shift_apply(p_company uuid, p_term public.pos_terminals, p_doc jsonb, p_uploader uuid, p_resolver uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid := private.pos_uuid(p_doc -> 'client_uuid');
  v_cashier uuid := private.pos_uuid(p_doc -> 'cashier_member_id');
  v_at timestamptz := private.pos_ts(p_doc -> 'opened_at');
  v_open numeric := private.pos_money(p_doc -> 'opening_cash');
  v_floor timestamptz := coalesce(p_term.approved_at, p_term.created_at);
  v_warn jsonb := '[]'::jsonb;
  v_box uuid;
  v_ni int;
  v_nm int;
  v_nr int;
  v_docs uuid[];
begin
  for v_k in select k from jsonb_object_keys(p_doc) k loop
    if v_k not in ('client_uuid', 'cashier_member_id', 'opened_at', 'opening_cash') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_id is null then v_errors := v_errors || jsonb_build_object('field', 'client_uuid', 'code', 'invalid'); end if;
  if v_cashier is null then v_errors := v_errors || jsonb_build_object('field', 'cashier_member_id', 'code', 'invalid'); end if;
  if v_at is null then v_errors := v_errors || jsonb_build_object('field', 'opened_at', 'code', 'invalid'); end if;
  if v_open is null then v_errors := v_errors || jsonb_build_object('field', 'opening_cash', 'code', 'invalid'); end if;
  perform private.pos_fail(v_errors);
  if not private.pos_member_grants(p_company, v_cashier, p_term.branch_id, 'pos.use') then
    raise exception using errcode = 'P0001', message = 'CASHIER_NOT_ALLOWED', detail = jsonb_build_object('member_id', v_cashier)::text;
  end if;
  if v_at < v_floor then
    v_warn := v_warn || jsonb_build_object('code', 'CLOCK_SKEW', 'detail', jsonb_build_object('field', 'opened_at', 'device', v_at, 'used', v_floor));
    v_at := v_floor;
  end if;
  perform 1 from public.pos_terminals t where t.company_id = p_company and t.id = p_term.id for update;          -- one opening at a time per terminal
  if exists (select 1 from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open') then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'terminal_id', 'code', 'shift_open')));
  end if;
  v_box := private.pos_drawer_box(p_company, p_term.branch_id);
  if v_box is null then
    perform private.pos_fail(jsonb_build_array(jsonb_build_object('field', 'cash_account_id', 'code', 'required')));
  end if;
  insert into public.pos_shifts (id, company_id, branch_id, terminal_id, cash_account_id, cashier_member_id, opened_at, opening_cash, created_by, updated_by)
  values (v_id, p_company, p_term.branch_id, p_term.id, v_box, v_cashier, v_at, v_open, auth.uid(), auth.uid());
  -- round 1 (D): the sales and drawer movements of this shift that arrived before it (posted with SHIFT_UNKNOWN) join it now, so its close counts them.
  -- N6 (O41): only those of THIS shift's cashier: a document another member uploaded never moves into this cashier's drawer (it stays on its own
  -- member with its SHIFT_UNKNOWN review open for a resolver)
  with u as (update public.sales_invoices i set shift_id = v_id
               where i.company_id = p_company and i.terminal_id = p_term.id and i.pos_shift_client_uuid = v_id and i.shift_id is null
                 and i.cashier_member_id = v_cashier returning i.id)
  select count(*)::int, coalesce(array_agg(u.id), '{}') into v_ni, v_docs from u;
  -- round 2 (r-m2): matched by THIS terminal; N6: only the cashier's own movements, so member_id is already his
  with u as (update public.pos_cash_movements m set shift_id = v_id, member_id = v_cashier
               where m.company_id = p_company and m.terminal_id = p_term.id and m.shift_client_uuid = v_id and m.shift_id is null
                 and m.member_id = v_cashier returning m.id)
  select count(*)::int, v_docs || coalesce(array_agg(u.id), '{}') into v_nm, v_docs from u;
  -- round 2: the SHIFT_UNKNOWN reviews of the attached documents need no decision any more: a review whose only code is SHIFT_UNKNOWN is closed
  -- ('attached', by the uploader); a review with other codes stays open and records the attachment
  update public.sync_issues i
     set error_detail = coalesce(i.error_detail, '{}'::jsonb) || jsonb_build_object('attached_to_shift', v_id),
         status = case when x.only_shift then 'resolved' else i.status end,
         resolution = case when x.only_shift then 'attached' else i.resolution end,
         resolved_at = case when x.only_shift then clock_timestamp() else i.resolved_at end,
         resolved_by_member_id = case when x.only_shift then p_uploader else i.resolved_by_member_id end,
         resolution_note = case when x.only_shift then 'attached to shift ' || v_id::text else i.resolution_note end
    from (select j.id, not exists (select 1 from jsonb_array_elements(coalesce(j.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' <> 'SHIFT_UNKNOWN') as only_shift
            from public.sync_issues j
           where j.company_id = p_company and j.terminal_id = p_term.id and j.kind = 'review' and j.status = 'open'
             and j.doc_type in ('invoice', 'cash_movement') and j.client_uuid = any (v_docs)) x
   where i.company_id = p_company and i.id = x.id;
  get diagnostics v_nr = row_count;
  perform private.audit_event(p_company, 'pos_shift_open', 'pos_shifts', v_id, p_term.code,
    jsonb_build_object('cashier_member_id', v_cashier, 'uploader_member_id', p_uploader, 'resolver_member_id', p_resolver, 'opening_cash', v_open,
                       'attached_invoices', v_ni, 'attached_movements', v_nm, 'attached_reviews', v_nr));
  return jsonb_build_object('client_uuid', v_id, 'status', 'posted', 'id', v_id, 'warnings', v_warn)
         || case when v_ni + v_nm > 0 then jsonb_build_object('attached_invoices', v_ni, 'attached_movements', v_nm) else '{}'::jsonb end;
end $$;
revoke execute on function private.pos_shift_apply(uuid, public.pos_terminals, jsonb, uuid, uuid) from public, anon, authenticated;

-- ================================================================ pos_shift_close (latest earlier body: 20270112000006)
create or replace function public.pos_shift_close(p_company_id uuid, p_shift_id uuid, p_counted_cash numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_s public.pos_shifts%rowtype;
  v_r jsonb;
  v_x uuid;
begin
  v_member := private.authorize(p_company_id, 'pos.use');
  select * into v_s from public.pos_shifts s where s.company_id = p_company_id and s.id = p_shift_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.use', v_s.branch_id);
  -- N6 (O41): the shift's own cashier closes it; another member only with pos.sync.resolve at the branch (a supervisor closing a shift its cashier
  -- left open; the closer is closed_by_member_id and in the audit event; the difference stays on the shift, whose cashier held the drawer). A plain
  -- colleague never closes it.
  if v_s.cashier_member_id is distinct from v_member and not private.pos_member_grants(p_company_id, v_member, v_s.branch_id, 'pos.sync.resolve') then
    raise exception using errcode = 'P0001', message = 'CASHIER_NOT_UPLOADER',
      detail = jsonb_build_object('field', 'shift_id', 'member_id', v_s.cashier_member_id, 'uploader_member_id', v_member)::text;
  end if;
  v_r := private.pos_shift_close_apply(p_company_id, p_shift_id, p_counted_cash, now(), v_member, null);
  -- N6 (F): a colleague's refused device close of this shift is superseded by this close
  for v_x in
    update public.sync_issues i
       set status = 'resolved', resolution = 'superseded', resolved_at = clock_timestamp(), resolved_by_member_id = v_member,
           resolution_note = 'superseded: shift ' || p_shift_id::text || ' closed online'
     where i.company_id = p_company_id and i.doc_type = 'shift_close' and i.client_uuid = p_shift_id and i.kind = 'rejected' and i.status = 'open'
       and i.error_code = 'CASHIER_NOT_UPLOADER'
    returning i.id
  loop
    perform private.audit_event(p_company_id, 'sync_issue_superseded', 'sync_issues', v_x, null,
      jsonb_build_object('client_uuid', p_shift_id, 'doc_type', 'shift_close', 'by_uploader_member_id', v_member, 'online', true));
  end loop;
  perform private.audit_event(p_company_id, 'pos_shift_close', 'pos_shifts', p_shift_id, null,
    jsonb_build_object('cashier_member_id', v_s.cashier_member_id, 'uploader_member_id', v_member, 'online', true,
                       'expected_cash', v_r -> 'expected_cash', 'counted_cash', p_counted_cash, 'refund_cash', v_r -> 'refund_cash'));
  return v_r;
end $$;
revoke execute on function public.pos_shift_close(uuid, uuid, numeric) from public, anon;
grant execute on function public.pos_shift_close(uuid, uuid, numeric) to authenticated;

-- ================================================================ sync_issue_resolve (latest earlier body: 20270113000002)
-- Same signature, rules and result; N6: CASHIER_NOT_UPLOADER is not retryable and its discard needs a reason (E).
create or replace function public.sync_issue_resolve(p_company_id uuid, p_issue_id uuid, p_action text, p_payload jsonb default null, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_i public.sync_issues%rowtype;
  v_t public.pos_terminals%rowtype;
  v_errors jsonb := '[]'::jsonb;
  v_doc jsonb;
  v_r jsonb;
  v_inv uuid;
  v_reason text := nullif(btrim(p_reason), '');
  v_upl uuid;
  v_items uuid[];
begin
  v_member := private.authorize(p_company_id, 'pos.sync.resolve');
  select * into v_i from public.sync_issues i where i.company_id = p_company_id and i.id = p_issue_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'pos.sync.resolve', v_i.branch_id);
  if p_action is null or p_action not in ('retry', 'discard', 'accept') then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_discardable');
  elsif p_action = 'accept' and v_i.kind <> 'review' then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_applicable');
  end if;
  if v_i.status <> 'open' then
    v_errors := v_errors || jsonb_build_object('field', 'issue_id', 'code', 'not_open');
  end if;
  -- N6 (O41): a CASHIER_NOT_UPLOADER document is judged as its original uploader whoever retries it and its cashier cannot be edited: not retryable
  if p_action = 'retry' and (v_i.kind = 'review' or v_i.error_code in ('CLIENT_UUID_CONFLICT', 'CASHIER_NOT_UPLOADER')) then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'not_retryable');
  end if;
  if v_reason is not null and char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  elsif p_action = 'discard' and v_i.kind = 'rejected' and (v_i.doc_type = 'invoice' or v_i.error_code = 'CASHIER_NOT_UPLOADER') and v_reason is null then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
  end if;
  if p_payload is not null then
    if p_action is distinct from 'retry' or jsonb_typeof(p_payload) <> 'object'
       or private.pos_uuid(case when v_i.doc_type = 'shift_close' then p_payload -> 'shift_client_uuid' else p_payload -> 'client_uuid' end) is distinct from v_i.client_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'invalid');
    elsif v_i.doc_type <> 'invoice'
       or (p_payload - array['customer_id', 'number', 'lines']) is distinct from (v_i.device_payload - array['customer_id', 'number', 'lines'])
       or jsonb_typeof(p_payload -> 'lines') is distinct from jsonb_typeof(v_i.device_payload -> 'lines')
       or (jsonb_typeof(p_payload -> 'lines') = 'array'
           and exists (select 1
                         from jsonb_array_elements(v_i.device_payload -> 'lines') with ordinality o(e, n)
                         full join jsonb_array_elements(p_payload -> 'lines') with ordinality q(e, n) on q.n = o.n
                        where case when jsonb_typeof(o.e) = 'object' then o.e - array['item_id', 'item_unit_id', 'batch_id'] else o.e end
                              is distinct from case when jsonb_typeof(q.e) = 'object' then q.e - array['item_id', 'item_unit_id', 'batch_id'] else q.e end))
       or (jsonb_typeof(p_payload -> 'lines') is distinct from 'array' and p_payload -> 'lines' is distinct from v_i.device_payload -> 'lines') then
      v_errors := v_errors || jsonb_build_object('field', 'payload', 'code', 'edit_not_allowed');
    end if;
  end if;
  perform private.pos_fail(v_errors);

  if p_action = 'retry' then
    v_doc := coalesce(p_payload, v_i.payload);
    -- the locks in pos_sync's order (round 1, m5): the credit customer, then the items, then the document's advisory lock
    if v_i.doc_type = 'invoice' then
      perform 1 from public.customers c
       where c.company_id = p_company_id
         and c.id = case when (v_doc ->> 'customer_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (v_doc ->> 'customer_id')::uuid end
         and jsonb_typeof(v_doc -> 'payments') = 'array'
         and exists (select 1 from jsonb_array_elements(v_doc -> 'payments') p where jsonb_typeof(p) = 'object' and p ->> 'method' = 'credit')
       for no key update;
      select array_agg(i.id order by i.id) into v_items from public.items i
       where i.company_id = p_company_id
         and i.id in (select case when jsonb_typeof(l) = 'object' and (l ->> 'item_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                  then (l ->> 'item_id')::uuid end
                        from jsonb_array_elements(case when jsonb_typeof(v_doc -> 'lines') = 'array' then v_doc -> 'lines' else '[]'::jsonb end) l);
      perform private.lock_items(v_items);
    end if;
    perform pg_advisory_xact_lock(hashtextextended('pos:' || p_company_id::text || ':' || v_i.client_uuid::text, 0));   -- as pos_doc_sync (E2-I1)
    select * into v_t from public.pos_terminals t where t.company_id = p_company_id and t.id = v_i.terminal_id;
    v_upl := v_i.uploader_member_id;                                            -- not null (round 2, r-m3)
    v_r := private.pos_doc_apply(p_company_id, v_t, v_i.doc_type, v_doc, v_i.batch_id, v_upl, v_member);
    v_inv := case when v_i.doc_type = 'invoice' then (v_r ->> 'id')::uuid end;
    update public.sync_issues i
       set status = 'resolved', resolution = 'retry', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, invoice_id = v_inv,
           payload = v_doc, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'retry', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'uploader_member_id', v_upl,
                         'resolver_member_id', v_member, 'review_issue_id', v_r -> 'issue_id', 'review', v_r -> 'warnings', 'reason', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'retry', 'invoice_id', v_inv, 'invoice_number', v_r ->> 'number',
                              'warnings', coalesce(v_r -> 'warnings', '[]'::jsonb))
           || case when v_r ? 'issue_id' then jsonb_build_object('review_issue_id', v_r -> 'issue_id') else '{}'::jsonb end;
  end if;
  -- round 2 (R-3): accepting a review of a discount / credit / price needs the matching approval right at the branch, besides pos.sync.resolve
  if p_action = 'accept' then
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'DISCOUNT\_%') then
      perform private.authorize(p_company_id, 'sales.discount.approve', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' like 'CREDIT\_%') then
      perform private.authorize(p_company_id, 'sales.credit.override', v_i.branch_id);
    end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'PRICE_OVERRIDE_UNAPPROVED') then
      perform private.authorize(p_company_id, 'pos.price.override', v_i.branch_id);
    end if;
    -- N5: a device sale that took the stock below zero in a company that does not allow it is accepted by who may adjust stock at the branch
    if exists (select 1 from jsonb_array_elements(coalesce(v_i.error_detail -> 'warnings', '[]'::jsonb)) w where w ->> 'code' = 'NEGATIVE_STOCK_SOLD') then
      perform private.authorize(p_company_id, 'inventory.adjust', v_i.branch_id);
    end if;
  end if;
  if p_action = 'accept' then
    update public.sync_issues i
       set status = 'resolved', resolution = 'reviewed', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
     where i.company_id = p_company_id and i.id = v_i.id;
    perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
      jsonb_build_object('action', 'accept', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                         'warnings', v_i.error_detail -> 'warnings', 'resolver_member_id', v_member, 'note', v_reason));
    return jsonb_build_object('id', v_i.id, 'status', 'resolved', 'resolution', 'reviewed', 'invoice_id', v_i.invoice_id);
  end if;
  update public.sync_issues i
     set status = 'discarded', resolution = 'discard', resolved_at = clock_timestamp(), resolved_by_member_id = v_member, resolution_note = v_reason
   where i.company_id = p_company_id and i.id = v_i.id;
  perform private.audit_event(p_company_id, 'sync_issue_resolve', 'sync_issues', v_i.id, null,
    jsonb_build_object('action', 'discard', 'client_uuid', v_i.client_uuid, 'doc_type', v_i.doc_type, 'kind', v_i.kind, 'error_code', v_i.error_code,
                       'resolver_member_id', v_member, 'reason', v_reason));
  return jsonb_build_object('id', v_i.id, 'status', 'discarded', 'resolution', 'discard');
end $$;
revoke execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb, text) from public, anon;
grant execute on function public.sync_issue_resolve(uuid, uuid, text, jsonb, text) to authenticated;
