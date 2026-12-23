-- T009 PR C, 4: files attached to a sales invoice, a quote and a purchase invoice (مرفقات المستندات).
--
-- Decisions
--   A. ONE table public.document_attachments. document_type is sales_invoice | sales_quote | purchase_invoice. A row is written by the two RPCs alone and is
--      never deleted: a removal stamps removed_at / removed_by, the file stays in the bucket and nobody reads it through the API any more.
--   B. Who sees: whoever sees the document. The table's policy asks for the document's own row, which its own policy answers for the caller (the branch;
--      for a purchase invoice inventory.cost.view and a purchases right too), so the two rules cannot part. The app reads the table: no read RPC.
--   C. The PRIVATE bucket document-attachments: 2 MB (2097152 bytes) a file; image/webp, image/jpeg, image/png and application/pdf; no SVG (it can carry a
--      script). An object is <company_id>/<document_type>/<document_id>/<uuid>.(webp|jpg|png|pdf). Insert: who may add to that document (D). Select: who sees
--      a LIVE row that names it; an upload whose row was not written is read by nobody. No update and no delete policy, as the other buckets.
--      mfa_aal2 (20270121000008) covers storage.objects; the table gets its own.
--   D. Who adds: who may write the document. Sales: sales.invoice.create in its branch; a draft invoice of another member needs sales.invoice.cancel too
--      (DRAFT_NOT_OWN, as sales_invoice_save_draft). Purchases: inventory.cost.view and purchases.invoice.post, or purchases.order.create (a buyer; on
--      another member's draft DRAFT_NOT_OWN, as purchase_invoice_save_draft). After the post too: the supplier's paper often comes later. A cancelled
--      document takes none.
--   E. Who removes: from an open document (a draft; a quote not answered: draft or sent) who may add. From a closed one, who may cancel it:
--      sales.invoice.cancel, or purchases.invoice.post with inventory.cost.view. A quote has no cancel of its own, so an accepted, rejected or converted one
--      asks for sales.invoice.cancel. From a cancelled document nothing is removed: its papers stay as they were.
--   F. The file is judged by what storage holds (its size and type in storage.objects.metadata), never by what the caller says. At most 5 live ones a document;
--      the document's row is locked, so two additions at once cannot make six, and the status judged is the status at the end.
--   G. Lost answers: adding a path that is attached already answers its row (replayed); removing a removed one answers the same.
--   H. Audit: document_attachment_add / document_attachment_remove name the document, the size and the type; the row's own trigger as every table.
-- New: table document_attachments, bucket document-attachments and two policies, public.document_attachment_add(uuid, text, uuid, text, text),
--      public.document_attachment_remove(uuid, uuid) (scripts/rpc-signatures.json). No new permission, no new error code, no body redefined.
set local lock_timeout = '5s';

create table public.document_attachments (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete restrict,
  document_type text not null check (document_type in ('sales_invoice', 'sales_quote', 'purchase_invoice')),
  document_id   uuid not null,
  path          text not null unique,
  file_name     text not null check (char_length(file_name) between 1 and 200 and file_name !~ '^[[:space:]\u00a0]|[[:space:]\u00a0]$'
                                     and file_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'),
  mime_type     text not null check (mime_type in ('image/webp', 'image/jpeg', 'image/png', 'application/pdf')),
  size_bytes    integer not null check (size_bytes between 1 and 2097152),
  created_at    timestamptz not null default now(),
  created_by    uuid not null,
  removed_at    timestamptz,
  removed_by    uuid,
  unique (company_id, id),
  check ((removed_at is null) = (removed_by is null)),
  check (path like company_id::text || '/' || document_type || '/' || document_id::text || '/%')
);
create index document_attachments_document_idx on public.document_attachments (company_id, document_type, document_id);
comment on table public.document_attachments is 'T009: files attached to a document (bucket document-attachments). Written by document_attachment_add / _remove only; never on a share link.';

alter table public.document_attachments enable row level security;
alter table public.document_attachments force row level security;
revoke all on public.document_attachments from public, anon, authenticated;
grant select on public.document_attachments to authenticated;
create trigger audit_document_attachments after insert or update or delete on public.document_attachments
  for each row execute function private.audit_trigger();
-- B: the inner select runs as the caller, under the document's own policy
create policy document_attachments_select on public.document_attachments for select to authenticated
  using ((document_type = 'sales_invoice' and exists (select 1 from public.sales_invoices d
                                                       where d.company_id = document_attachments.company_id and d.id = document_attachments.document_id))
         or (document_type = 'sales_quote' and exists (select 1 from public.sales_quotes d
                                                        where d.company_id = document_attachments.company_id and d.id = document_attachments.document_id))
         or (document_type = 'purchase_invoice' and exists (select 1 from public.purchase_invoices d
                                                             where d.company_id = document_attachments.company_id and d.id = document_attachments.document_id)));
create policy mfa_aal2 on public.document_attachments as restrictive for select to authenticated using ((select private.mfa_satisfied()));

-- ================================================================ the bucket (C)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('document-attachments', 'document-attachments', false, 2097152, array['image/webp', 'image/jpeg', 'image/png', 'application/pdf'])
on conflict (id) do nothing;

-- the documents are read under the caller's own policies (branch, cost); the case keeps the casts from being tried on another shape of name
drop policy if exists document_attachments_insert on storage.objects;
create policy document_attachments_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'document-attachments' and (
        case when name !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(sales_invoice|sales_quote|purchase_invoice)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webp|jpg|png|pdf)$' then false
             when (storage.foldername(name))[2] = 'sales_invoice'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.create')
                  and exists (select 1 from public.sales_invoices d
                               where d.company_id = ((storage.foldername(name))[1])::uuid and d.id = ((storage.foldername(name))[3])::uuid and d.status <> 'cancelled'
                                 and (d.status <> 'draft' or d.created_by = (select auth.uid()) or private.has_permission(d.company_id, 'sales.invoice.cancel')))
             when (storage.foldername(name))[2] = 'sales_quote'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.create')
                  and exists (select 1 from public.sales_quotes d where d.company_id = ((storage.foldername(name))[1])::uuid and d.id = ((storage.foldername(name))[3])::uuid)
             else exists (select 1 from public.purchase_invoices d     -- its policy: the branch, the cost right and a purchases right
                           where d.company_id = ((storage.foldername(name))[1])::uuid and d.id = ((storage.foldername(name))[3])::uuid and d.status <> 'cancelled'
                             and (d.status <> 'draft' or d.created_by = (select auth.uid()) or private.has_permission(d.company_id, 'purchases.invoice.post')))
             end));

drop policy if exists document_attachments_object_select on storage.objects;
create policy document_attachments_object_select on storage.objects for select to authenticated
  using (bucket_id = 'document-attachments'
         and exists (select 1 from public.document_attachments a where a.path = name and a.removed_at is null));

-- ================================================================ document_attachment_add (new)
create or replace function public.document_attachment_add(p_company_id uuid, p_document_type text, p_document_id uuid, p_path text, p_file_name text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_max constant int := 5;
  v_uid uuid := auth.uid();
  v_type text := p_document_type;
  v_doc uuid := p_document_id;
  v_perm text := 'sales.invoice.create';
  v_branch uuid;
  v_status text;
  v_by uuid;
  v_number text;
  v_name text := private.trim_ws(coalesce(p_file_name, ''));
  v_errors jsonb := '[]'::jsonb;
  v_meta jsonb;
  v_row public.document_attachments%rowtype;
  v_replay boolean := false;
begin
  if v_type = 'purchase_invoice' and (private.has_permission(p_company_id, 'purchases.invoice.post') or not private.has_permission(p_company_id, 'purchases.order.create')) then
    v_perm := 'purchases.invoice.post';
  elsif v_type = 'purchase_invoice' then
    v_perm := 'purchases.order.create';
  end if;
  perform private.authorize(p_company_id, v_perm);
  if v_type = 'purchase_invoice' then
    perform private.authorize(p_company_id, 'inventory.cost.view');
  end if;
  if v_type is null or v_type not in ('sales_invoice', 'sales_quote', 'purchase_invoice') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'document_type', 'code', 'invalid')))::text;
  end if;

  -- the document, locked: its status and the count below hold to the end
  if v_type = 'sales_invoice' then
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.sales_invoices d where d.company_id = p_company_id and d.id = v_doc for no key update;
  elsif v_type = 'sales_quote' then
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.sales_quotes d where d.company_id = p_company_id and d.id = v_doc for no key update;
  else
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.purchase_invoices d where d.company_id = p_company_id and d.id = v_doc for no key update;
  end if;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, v_perm, v_branch);
  if v_status = 'draft' and v_by is distinct from v_uid
     and ((v_type = 'sales_invoice' and not private.has_permission(p_company_id, 'sales.invoice.cancel'))
          or (v_type = 'purchase_invoice' and v_perm <> 'purchases.invoice.post')) then
    raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
  end if;

  if p_path is null or p_path !~ ('^' || p_company_id::text || '/' || v_type || '/' || v_doc::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(webp|jpg|png|pdf)$') then
    v_errors := v_errors || jsonb_build_object('field', 'path', 'code', 'invalid');
  else
    select * into v_row from public.document_attachments a where a.path = p_path;
    v_replay := found;
    if v_replay and v_row.removed_at is not null then
      v_errors := v_errors || jsonb_build_object('field', 'path', 'code', 'removed');
    end if;
  end if;
  if not v_replay then
    if v_status = 'cancelled' then
      v_errors := v_errors || jsonb_build_object('field', 'document_id', 'code', 'cancelled');
    end if;
    if v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
      v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid', 'max', 200);
    end if;
    if jsonb_array_length(v_errors) = 0 then
      -- what storage holds, not what the caller says (F)
      select coalesce(o.metadata, '{}'::jsonb) into v_meta from storage.objects o where o.bucket_id = 'document-attachments' and o.name = p_path;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'path', 'code', 'not_found');
      else
        if (v_meta ->> 'mimetype') is distinct from (case substring(p_path from '[a-z]+$') when 'webp' then 'image/webp' when 'jpg' then 'image/jpeg'
                                                                                             when 'png' then 'image/png' else 'application/pdf' end) then
          v_errors := v_errors || jsonb_build_object('field', 'file', 'code', 'type');
        end if;
        if coalesce(v_meta ->> 'size', '') !~ '^[0-9]{1,12}$' or (v_meta ->> 'size')::bigint not between 1 and 2097152 then
          v_errors := v_errors || jsonb_build_object('field', 'file', 'code', 'size', 'max', 2097152);
        end if;
      end if;
    end if;
    if (select count(*) from public.document_attachments a
         where a.company_id = p_company_id and a.document_type = v_type and a.document_id = v_doc and a.removed_at is null) >= c_max then
      v_errors := v_errors || jsonb_build_object('field', 'attachments', 'code', 'too_many', 'max', c_max);
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if not v_replay then
    insert into public.document_attachments (company_id, document_type, document_id, path, file_name, mime_type, size_bytes, created_by)
    values (p_company_id, v_type, v_doc, p_path, v_name, v_meta ->> 'mimetype', (v_meta ->> 'size')::int, v_uid)
    returning * into v_row;
    perform private.audit_event(p_company_id, 'document_attachment_add', 'document_attachments', v_row.id, v_number,
      jsonb_build_object('document_type', v_type, 'document_id', v_doc, 'document_status', v_status, 'mime_type', v_row.mime_type, 'size_bytes', v_row.size_bytes));
  end if;
  return jsonb_build_object('id', v_row.id, 'document_type', v_type, 'document_id', v_doc, 'path', v_row.path, 'file_name', v_row.file_name,
                            'mime_type', v_row.mime_type, 'size_bytes', v_row.size_bytes, 'created_at', v_row.created_at)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
revoke all on function public.document_attachment_add(uuid, text, uuid, text, text) from public, anon;
grant execute on function public.document_attachment_add(uuid, text, uuid, text, text) to authenticated;

-- ================================================================ document_attachment_remove (new)
create or replace function public.document_attachment_remove(p_company_id uuid, p_attachment_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.document_attachments%rowtype;
  v_type text;
  v_doc uuid;
  v_perm text;
  v_branch uuid;
  v_status text;
  v_by uuid;
  v_number text;
begin
  perform private.authorize(p_company_id, null);
  select * into v_row from public.document_attachments a where a.company_id = p_company_id and a.id = p_attachment_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_type := v_row.document_type;
  v_doc := v_row.document_id;
  if v_type = 'sales_invoice' then
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.sales_invoices d where d.company_id = p_company_id and d.id = v_doc for no key update;
  elsif v_type = 'sales_quote' then
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.sales_quotes d where d.company_id = p_company_id and d.id = v_doc for no key update;
  else
    select d.branch_id, d.status, d.created_by, d.number into v_branch, v_status, v_by, v_number
      from public.purchase_invoices d where d.company_id = p_company_id and d.id = v_doc for no key update;
  end if;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- decision E
  if v_type = 'purchase_invoice' then
    perform private.authorize(p_company_id, 'inventory.cost.view');
    v_perm := case when v_status = 'draft' and not private.has_permission(p_company_id, 'purchases.invoice.post')
                        and private.has_permission(p_company_id, 'purchases.order.create') then 'purchases.order.create' else 'purchases.invoice.post' end;
  else
    v_perm := case when v_status = 'draft' or (v_type = 'sales_quote' and v_status = 'sent') then 'sales.invoice.create' else 'sales.invoice.cancel' end;
  end if;
  perform private.authorize(p_company_id, v_perm, v_branch);
  if v_status = 'draft' and v_by is distinct from v_uid
     and ((v_type = 'sales_invoice' and not private.has_permission(p_company_id, 'sales.invoice.cancel'))
          or (v_type = 'purchase_invoice' and v_perm <> 'purchases.invoice.post')) then
    raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
  end if;
  if v_status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'document_id', 'code', 'cancelled')))::text;
  end if;

  update public.document_attachments a set removed_at = clock_timestamp(), removed_by = v_uid
   where a.company_id = p_company_id and a.id = v_row.id and a.removed_at is null;
  if not found then      -- removed already (a second press, a lost answer)
    return jsonb_build_object('id', v_row.id, 'removed', true, 'replayed', true);
  end if;
  perform private.audit_event(p_company_id, 'document_attachment_remove', 'document_attachments', v_row.id, v_number,
    jsonb_build_object('document_type', v_type, 'document_id', v_doc, 'document_status', v_status));
  return jsonb_build_object('id', v_row.id, 'removed', true);
end $$;
revoke all on function public.document_attachment_remove(uuid, uuid) from public, anon;
grant execute on function public.document_attachment_remove(uuid, uuid) to authenticated;
