-- T009 PR C (migration 20270123000023): the files attached to a sales invoice, a quote and a purchase invoice: the bucket, who uploads, adds, sees, opens
-- and removes, for every role, another branch, another company, no session, no cost right and a two-step account; the limits; the audit.
-- Fixtures: tests.po_new, tests.sinv_* (sales), tests.pin_* (purchases_invoices), tests.logo_try (platform_logo), tests.po_fp.

-- a file as Storage writes it (the caller's own insert, under the bucket's policy): 'ok' or the refusal
create or replace function tests.t9c_put(p_user uuid, p_name text, p_mime text default 'image/webp', p_size bigint default 1000)
returns text language plpgsql as $$
begin
  if p_user is null then perform tests.as_anon(); else perform tests.as_user(p_user); end if;
  insert into storage.objects (bucket_id, name, metadata) values ('document-attachments', p_name, jsonb_build_object('mimetype', p_mime, 'size', p_size));
  perform tests.as_postgres();
  return 'ok';
exception when others then
  perform tests.as_postgres();
  return sqlstate;
end $$;
-- how many of the files and of the rows of a path a user reads: 'files/rows'
create or replace function tests.t9c_sees(p_user uuid, p_name text)
returns text language plpgsql as $$
declare a int; b int;
begin
  if p_user is null then perform tests.as_anon(); else perform tests.as_user(p_user); end if;
  select count(*) into a from storage.objects where bucket_id = 'document-attachments' and name = p_name;
  if p_user is null then b := 0; else select count(*) into b from public.document_attachments where path = p_name; end if;
  perform tests.as_postgres();
  return a || '/' || b;
end $$;
create or replace function tests.t9c_path(c uuid, p_type text, p_id uuid, p_ext text default 'webp')
returns text language sql volatile as $$ select c || '/' || p_type || '/' || p_id || '/' || gen_random_uuid() || '.' || p_ext $$;
-- document_attachment_add / _remove as a user: the answer, or {code, e: 'field:code ...'}
create or replace function tests.t9c_call(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb; d text; m text;
begin
  if p_user is null then perform tests.as_anon(); else perform tests.as_user(p_user); end if;
  begin
    execute p_sql into v;
  exception when others then
    get stacked diagnostics d = pg_exception_detail, m = message_text;
    v := jsonb_build_object('code', m, 'e', case when d like '{%' then (select string_agg((x ->> 'field') || ':' || (x ->> 'code'), ' ') from jsonb_array_elements(d::jsonb -> 'errors') x) end);
  end;
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.t9c_add(p_user uuid, c uuid, p_type text, p_id uuid, p_path text, p_name text default 'صورة الفاتورة.webp')
returns jsonb language sql as $$ select tests.t9c_call(p_user, format('select public.document_attachment_add(%L, %L, %L, %L, %L)', c, p_type, p_id, p_path, p_name)) $$;
create or replace function tests.t9c_rm(p_user uuid, c uuid, p_id uuid)
returns jsonb language sql as $$ select tests.t9c_call(p_user, format('select public.document_attachment_remove(%L, %L)', c, p_id)) $$;
-- a file put and attached by one user: the row's id
create or replace function tests.t9c_new(p_user uuid, c uuid, p_type text, p_id uuid)
returns uuid language plpgsql as $$
declare k text := tests.t9c_path(c, p_type, p_id); v jsonb; e text;
begin
  e := tests.t9c_put(p_user, k); v := tests.t9c_add(p_user, c, p_type, p_id, k);
  if not v ? 'id' then raise exception 'not attached: % %', e, v; end if;
  return (v ->> 'id')::uuid;
end $$;
-- the fixture: a posted and a draft invoice, a quote, a posted and a draft purchase invoice, in MAIN, made by the owner
create or replace function tests.t9c_docs(r jsonb)
returns jsonb language plpgsql as $$
declare l jsonb := jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 25)); p jsonb := jsonb_build_array(tests.sinv_p('cash', 25)); d jsonb; v uuid;
begin
  v := tests.sinv_draft(r, 'user', tests.sinv_pl(r, l, p)); perform tests.sinv_post(r, 'user', v);
  d := jsonb_build_object('si', v, 'sd', tests.sinv_draft(r, 'user', tests.sinv_pl(r, l, p)), 'sq', tests.sinv_qsave(r, 'user', tests.sinv_qp(r, l)) ->> 'id');
  v := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 1, 10)))); perform tests.pin_post(r, 'user', v);
  d := d || jsonb_build_object('pi', v, 'pd', tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 1, 10)))));
  perform tests.as_postgres();
  return d;
end $$;

-- ------------------------------------------------------------------ 01 the bucket and the table; every role
create or replace function tests.test_t9c_att_01_roles()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9ca01@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); d jsonb := tests.t9c_docs(r); k text; k2 text; rl text; u uuid; t text; doc uuid; dk text;
  can_add boolean; can_see boolean; can_rm boolean; v jsonb; v_id uuid; g text; sees text;
begin
  return next is((select (public::text) || ' ' || file_size_limit || ' ' || array_to_string(allowed_mime_types, ',') from storage.buckets where id = 'document-attachments'),
                 'false 2097152 image/webp,image/jpeg,image/png,application/pdf', 'the bucket: private, 2 MB, three kinds of picture and PDF, no SVG');
  foreach rl in array array['owner', 'branch_manager', 'cashier', 'storekeeper', 'accountant', 'external_accountant', 'hr'] loop
    if rl = 'owner' then u := o; else u := tests.create_user(rl || '.t9ca01@x.test'); perform tests.add_member(c, u, rl, null); end if;
    foreach dk in array array['si', 'sd', 'sq', 'pi', 'pd'] loop
      t := case left(dk, 1) when 'p' then 'purchase_invoice' else case dk when 'sq' then 'sales_quote' else 'sales_invoice' end end;
      doc := (d ->> dk)::uuid;
      -- the rights as the role table gives them today
      if t = 'purchase_invoice' then
        can_add := private.role_grants(c, rl, 'inventory.cost.view') and (private.role_grants(c, rl, 'purchases.invoice.post') or (dk = 'pi' and private.role_grants(c, rl, 'purchases.order.create')));
        can_rm := private.role_grants(c, rl, 'inventory.cost.view') and private.role_grants(c, rl, 'purchases.invoice.post');
      else
        can_add := private.role_grants(c, rl, 'sales.invoice.create') and (dk <> 'sd' or rl = 'owner' or private.role_grants(c, rl, 'sales.invoice.cancel'));
        can_rm := case when dk = 'si' then private.role_grants(c, rl, 'sales.invoice.cancel') else can_add end;
      end if;
      -- who sees the document sees its files: asked of the document's own table
      perform tests.as_user(u);
      execute format('select exists (select 1 from public.%I where id = %L)', case t when 'purchase_invoice' then 'purchase_invoices' when 'sales_quote' then 'sales_quotes' else 'sales_invoices' end, doc) into can_see;
      perform tests.as_postgres();
      g := rl || ' / ' || dk || ': ';
      k := tests.t9c_path(c, t, doc);
      return next is(tests.t9c_put(u, k), case when can_add then 'ok' else '42501' end, g || case when can_add then 'uploads' else 'no upload' end);
      return next is(tests.t9c_sees(u, k), '0/0', g || 'a file no row names is read by nobody');
      if not can_add then perform tests.t9c_put(o, k); end if;
      v := tests.t9c_add(u, c, t, doc, k);
      return next is(case when v ? 'id' then 'ok' else v ->> 'code' end,
                     case when can_add then 'ok' when dk = 'sd' and private.role_grants(c, rl, 'sales.invoice.create') then 'DRAFT_NOT_OWN'
                          when dk = 'pd' and private.role_grants(c, rl, 'purchases.order.create') and private.role_grants(c, rl, 'inventory.cost.view') then 'DRAFT_NOT_OWN' else 'INSUFFICIENT_PERMISSION' end, g || 'adds or is refused');
      if not can_add then v := tests.t9c_add(o, c, t, doc, k); end if;
      v_id := (v ->> 'id')::uuid;
      sees := case when can_see then '1/1' else '0/0' end;
      return next is(tests.t9c_sees(u, k), sees, g || case when can_see then 'sees the document, so its file' else 'does not see the document, nor its file' end);
      return next is(tests.logo_try(u, format('update storage.objects set name = %L where bucket_id = ''document-attachments'' and name = %L', k || 'x', k)), 'rows:0', g || 'changes no file');
      return next is(tests.logo_try(u, format('delete from storage.objects where bucket_id = ''document-attachments'' and name = %L', k)), '42501', g || 'deletes none');
      return next is(tests.logo_try(u, format('update public.document_attachments set removed_at = now() where id = %L', v_id)), '42501', g || 'nor a row, but by the RPC');
      v := tests.t9c_rm(u, c, v_id);
      return next is((v ->> 'removed') is not null, can_rm, g || case when can_rm then 'removes it' else 'does not remove it: ' || (v ->> 'code') end);
      if not can_rm then v := tests.t9c_rm(o, c, v_id); end if;
      return next is(tests.t9c_sees(o, k), '0/1', g || 'removed: the row stays, the file is opened by nobody');
    end loop;
  end loop;
  return next is((select count(*)::int from storage.objects where bucket_id = 'document-attachments'), 35, 'every file is still in the bucket');
end $$;

-- ------------------------------------------------------------------ 02 another branch, another company, no session, no cost right, a stopped member, two steps
create or replace function tests.test_t9c_att_02_outsiders()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9ca02@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); d jsonb := tests.t9c_docs(r); r2 jsonb := tests.po_new('t9ca02b@x.test'); o2 uuid := tests.tr_k(r2, 'user');
  bm uuid := tests.tr_k(r, 'bm_u'); mm uuid; dk text; t text; doc uuid; k text; k2 text; v_id uuid; v jsonb;
begin
  mm := tests.create_user('mm.t9ca02@x.test'); perform tests.add_member(c, mm, 'branch_manager', array['MAIN']);
  foreach dk in array array['si', 'sq', 'pi'] loop
    t := case dk when 'si' then 'sales_invoice' when 'sq' then 'sales_quote' else 'purchase_invoice' end; doc := (d ->> dk)::uuid;
    k := tests.t9c_path(c, t, doc); perform tests.t9c_put(o, k); v_id := (tests.t9c_add(o, c, t, doc, k) ->> 'id')::uuid;
    k2 := tests.t9c_path(c, t, doc);
    -- another branch
    return next is(tests.t9c_put(bm, k2), '42501', dk || ': the manager of another branch uploads none');
    perform tests.t9c_put(o, k2);
    return next is(tests.t9c_add(bm, c, t, doc, k2) ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... adds none');
    return next is(tests.t9c_sees(bm, k), '0/0', '... sees none');
    return next is(tests.t9c_rm(bm, c, v_id) ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... removes none');
    -- another company
    return next is(tests.t9c_put(o2, tests.t9c_path(c, t, doc)), '42501', dk || ': another company''s owner uploads none here');
    return next is(tests.t9c_put(o2, tests.t9c_path(tests.tr_k(r2, 'company'), t, doc)), '42501', '... nor under his own company for a document that is not his');
    return next is(tests.t9c_add(o2, c, t, doc, k2) ->> 'code', 'NOT_A_MEMBER', '... adds none');
    return next is(tests.t9c_add(o2, tests.tr_k(r2, 'company'), t, doc, k2) ->> 'code', 'NOT_FOUND', '... nor by naming his own company');
    return next is(tests.t9c_sees(o2, k), '0/0', '... sees none');
    return next is(tests.t9c_rm(o2, c, v_id) ->> 'code', 'NOT_A_MEMBER', '... removes none');
    return next is(tests.t9c_rm(o2, tests.tr_k(r2, 'company'), v_id) ->> 'code', 'NOT_FOUND', '... nor by naming his own company');
    -- no session
    return next is(tests.t9c_put(null, tests.t9c_path(c, t, doc)), '42501', dk || ': without a session no upload');
    return next is(tests.t9c_sees(null, k), '0/0', '... no file');
    return next ok(tests.t9c_add(null, c, t, doc, k2) ->> 'code' like 'permission denied%', '... no RPC to add');
    return next ok(tests.t9c_rm(null, c, v_id) ->> 'code' like 'permission denied%', '... none to remove');
  end loop;
  return next ok(not has_table_privilege('anon', 'public.document_attachments', 'select'), 'and no table');
  -- the cost right taken from the branch managers: the purchase invoice and its file go together, the sales ones stay
  k := (select path from public.document_attachments where company_id = c and document_type = 'purchase_invoice'); v_id := (select id from public.document_attachments where path = k);
  return next is(tests.t9c_sees(mm, k), '1/1', 'a manager of the branch with the cost right sees the purchase''s file');
  perform tests.as_user(o);
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  perform tests.as_postgres();
  return next is(tests.t9c_sees(mm, k), '0/0', 'without the cost right: neither the file nor its row');
  k2 := tests.t9c_path(c, 'purchase_invoice', (d ->> 'pi')::uuid);
  return next is(tests.t9c_put(mm, k2), '42501', '... no upload');
  perform tests.t9c_put(o, k2);
  return next is(tests.t9c_add(mm, c, 'purchase_invoice', (d ->> 'pi')::uuid, k2) ->> 'code', 'INSUFFICIENT_PERMISSION', '... no adding');
  return next is(tests.t9c_rm(mm, c, v_id) ->> 'code', 'INSUFFICIENT_PERMISSION', '... no removing');
  return next is(tests.t9c_sees(mm, (select path from public.document_attachments where company_id = c and document_type = 'sales_invoice')), '1/1', '... and the sales invoice''s as before');
  -- an account with two steps, from a session of one
  perform tests.add_mfa_factor(mm);
  k := (select path from public.document_attachments where company_id = c and document_type = 'sales_invoice');
  return next is(tests.t9c_sees(mm, k), '0/0', 'a two-step account from a one-step session: no file, no row');
  k2 := tests.t9c_path(c, 'sales_invoice', (d ->> 'si')::uuid);
  return next is(tests.t9c_put(mm, k2), '42501', '... no upload');
  perform tests.t9c_put(o, k2);
  return next is(tests.t9c_add(mm, c, 'sales_invoice', (d ->> 'si')::uuid, k2) ->> 'code', 'MFA_REQUIRED', '... no adding');
  return next is(tests.t9c_rm(mm, c, (select id from public.document_attachments where path = k)) ->> 'code', 'MFA_REQUIRED', '... no removing');
  -- a stopped member
  update public.company_members set status = 'suspended' where company_id = c and user_id = tests.tr_k(r, 'mgr_u');
  return next is(tests.t9c_sees(tests.tr_k(r, 'mgr_u'), k), '0/0', 'a member who was stopped: none');
  return next is(tests.t9c_add(tests.tr_k(r, 'mgr_u'), c, 'sales_invoice', (d ->> 'si')::uuid, k2) ->> 'code', 'NOT_A_MEMBER', '... and adds none');
  -- a company whose subscription ended reads and does not write
  update public.companies set status = 'suspended' where id = c;
  return next is(tests.t9c_add(o, c, 'sales_invoice', (d ->> 'si')::uuid, k2) ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a company that is read only adds none');
  return next is(tests.t9c_sees(o, k), '1/1', '... and still opens what it has');
end $$;

-- ------------------------------------------------------------------ 03 what is taken: the path, the file, the name, five
create or replace function tests.test_t9c_att_03_limits()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9ca03@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); d jsonb := tests.t9c_docs(r); si uuid := (d ->> 'si')::uuid; base text; k text; v jsonb; n int; fp text := tests.po_fp(c); u text; v_id uuid;
begin
  base := c || '/sales_invoice/' || si || '/'; u := gen_random_uuid()::text;
  foreach k in array array[base || 'x.webp', base || u || '.svg', base || u || '.html', base || u || '.jpeg', base || u || '.webp/x', upper(base) || u || '.webp', c || '/sales_return/' || si || '/' || u || '.webp',
                           c || '/sales_quote/' || si || '/' || u || '.webp', c || '/purchase_invoice/' || si || '/' || u || '.webp', c || '/sales_invoice/' || gen_random_uuid() || '/' || u || '.webp', 'x/sales_invoice/' || si || '/' || u || '.webp'] loop
    return next is(tests.t9c_put(o, k), '42501', 'no file named ' || regexp_replace(k, '[0-9a-fA-F-]{36}', '#', 'g'));
    v := tests.t9c_add(o, c, 'sales_invoice', si, k);
    return next is(v ->> 'e', 'path:invalid', '... nor a row');
  end loop;
  k := tests.t9c_path(c, 'sales_invoice', si);
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'path:not_found', 'a file that is not in the bucket');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, null) ->> 'e', 'path:invalid', 'no path');
  -- another document's file
  k := tests.t9c_path(c, 'sales_invoice', (d ->> 'sd')::uuid); perform tests.t9c_put(o, k);
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'path:invalid', 'a file uploaded for another document');
  return next is(tests.t9c_add(o, c, 'sales_return', si, k) ->> 'e', 'document_type:invalid', 'a type that takes none');
  return next is(tests.t9c_add(o, c, null, si, k) ->> 'e', 'document_type:invalid', 'no type');
  return next is(tests.t9c_add(o, c, 'sales_invoice', gen_random_uuid(), k) ->> 'code', 'NOT_FOUND', 'a document that is not there');
  return next is(tests.t9c_add(o, c, 'sales_invoice', null, k) ->> 'code', 'NOT_FOUND', 'no document');
  -- the file must be in THIS bucket
  k := tests.t9c_path(c, 'sales_invoice', si);
  insert into storage.objects (bucket_id, name, metadata) values ('item-images', k, '{"mimetype":"image/webp","size":1000}');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'path:not_found', 'the same path in another bucket is no file');
  -- what storage holds is judged, whatever the name says
  k := tests.t9c_path(c, 'sales_invoice', si, 'pdf'); perform tests.t9c_put(o, k, 'text/html');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'file:type', 'a page named .pdf');
  k := tests.t9c_path(c, 'sales_invoice', si, 'jpg'); perform tests.t9c_put(o, k, 'image/png');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'file:type', 'a type that is not its extension''s');
  k := tests.t9c_path(c, 'sales_invoice', si, 'pdf'); perform tests.t9c_put(o, k, 'application/pdf', 2097153);
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'file:size', 'a byte over 2 MB');
  k := tests.t9c_path(c, 'sales_invoice', si); perform tests.t9c_put(o, k, 'image/webp', 0);
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'file:size', 'an empty file');
  k := tests.t9c_path(c, 'sales_invoice', si); perform tests.t9c_put(o, k); update storage.objects set metadata = null where name = k;
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'file:type file:size', 'a file storage knows nothing about');
  -- the name
  k := tests.t9c_path(c, 'sales_invoice', si, 'pdf'); perform tests.t9c_put(o, k, 'application/pdf', 2097152);
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k, '  ') ->> 'e', 'file_name:invalid', 'no name');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k, repeat('x', 201)) ->> 'e', 'file_name:invalid', '201 characters');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k, 'a' || chr(8238) || 'fdp.exe') ->> 'e', 'file_name:invalid', 'a character that turns the name around');
  v := tests.t9c_add(o, c, 'sales_invoice', si, k, ' فاتورة المورد.pdf ');
  return next is(v - array['id', 'path', 'created_at', 'document_id'], '{"document_type":"sales_invoice","file_name":"فاتورة المورد.pdf","mime_type":"application/pdf","size_bytes":2097152}'::jsonb, 'exactly 2 MB, its name trimmed: taken');
  -- the same press twice
  v_id := (v ->> 'id')::uuid;
  v := tests.t9c_add(o, c, 'sales_invoice', si, k);
  return next is((v ->> 'id', v ->> 'replayed'), (v_id::text, 'true'::text), 'the same file again: the same row');
  -- five
  for n in 2..5 loop perform tests.t9c_new(o, c, 'sales_invoice', si); end loop;
  k := tests.t9c_path(c, 'sales_invoice', si, 'png'); perform tests.t9c_put(o, k, 'image/png');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, k) ->> 'e', 'attachments:too_many', 'a sixth: refused');
  return next is(tests.t9c_rm(o, c, v_id) ->> 'removed', 'true', 'one removed');
  return next is((tests.t9c_rm(o, c, v_id) ->> 'replayed'), 'true', '... removed again: the same answer');
  return next is((select removed_by from public.document_attachments where id = v_id), o, '... who removed it is written');
  return next is(tests.t9c_add(o, c, 'sales_invoice', si, (select path from public.document_attachments where id = v_id)) ->> 'e', 'path:removed', 'a removed one does not come back');
  return next ok(tests.t9c_add(o, c, 'sales_invoice', si, k) ? 'id', 'and there is room for one more');
  return next is(tests.t9c_rm(o, c, gen_random_uuid()) ->> 'code', 'NOT_FOUND', 'a row that is not there');
  -- the audit, and nothing else
  return next is((select string_agg(action || ':' || document_number || ':' || (new_data ->> 'document_type') || ':' || coalesce(new_data ->> 'mime_type', '-') || ':' || (user_id = o)::text, ' ' order by id)
                    from audit.log where company_id = c and record_id = v_id and action like 'document\_attachment\_%'),
                 (select format('document_attachment_add:%s:sales_invoice:application/pdf:true document_attachment_remove:%s:sales_invoice:-:true', number, number) from public.sales_invoices where id = si), 'adding and removing are audited with the document''s number');
  return next is((select string_agg(action, ' ' order by id) from audit.log where company_id = c and record_id = v_id and table_name = 'document_attachments' and action in ('insert', 'update')), 'insert update', '... and the row''s own images');
  return next is(tests.po_fp(c), fp, 'no stock moved and no entry was written');
end $$;

-- ------------------------------------------------------------------ 04 the document's states: a buyer's own draft, the post, the cancel, the quote
create or replace function tests.test_t9c_att_04_states()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9ca04@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); d jsonb := tests.t9c_docs(r); ac uuid; a1 uuid; a2 uuid; a3 uuid; k text; v uuid; q uuid := (d ->> 'sq')::uuid; bm uuid;
begin
  -- attached to a draft, it stays with the document when it is posted
  a1 := tests.t9c_new(o, c, 'sales_invoice', (d ->> 'sd')::uuid);
  a2 := tests.t9c_new(o, c, 'purchase_invoice', (d ->> 'pd')::uuid);
  perform tests.sinv_post(r, 'user', (d ->> 'sd')::uuid); perform tests.pin_post(r, 'user', (d ->> 'pd')::uuid); perform tests.as_postgres();
  return next is((select count(*)::int from public.document_attachments where id in (a1, a2) and removed_at is null), 2, 'a draft''s files stay when it is posted');
  -- cancelled: seen, not added to, not removed from
  perform tests.sinv_cancel(r, 'user', (d ->> 'sd')::uuid); perform tests.pin_cancel(r, 'user', (d ->> 'pd')::uuid); perform tests.as_postgres();
  return next is(tests.t9c_put(o, tests.t9c_path(c, 'purchase_invoice', (d ->> 'pd')::uuid)), '42501', 'a cancelled purchase invoice: no upload');
  k := tests.t9c_path(c, 'sales_invoice', (d ->> 'sd')::uuid);
  return next is(tests.t9c_put(o, k), '42501', 'a cancelled invoice takes no upload');
  insert into storage.objects (bucket_id, name, metadata) values ('document-attachments', k, '{"mimetype":"image/webp","size":10}');
  return next is(tests.t9c_add(o, c, 'sales_invoice', (d ->> 'sd')::uuid, k) ->> 'e', 'document_id:cancelled', '... and no row');
  return next is(tests.t9c_rm(o, c, a1) ->> 'e', 'document_id:cancelled', '... and keeps what it has');
  return next is(tests.t9c_rm(o, c, a2) ->> 'e', 'document_id:cancelled', 'the purchase invoice too');
  return next is(tests.t9c_sees(o, (select path from public.document_attachments where id = a1)), '1/1', '... which is still opened');
  -- a quote: open while not answered, then the right to cancel. The right to create without the right to cancel: whoever the roles give it to
  a1 := tests.t9c_new(o, c, 'sales_quote', q); a2 := tests.t9c_new(o, c, 'sales_quote', q);
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', q, 'status', 'sent')); perform tests.as_postgres();
  return next is(tests.t9c_rm(o, c, a1) ->> 'removed', 'true', 'a quote that was sent is still open');
  perform tests.as_user(o); v := public.sales_quote_to_invoice(c, q); perform tests.as_postgres();
  a3 := tests.t9c_new(o, c, 'sales_quote', q);
  return next ok(a3 is not null, 'a converted quote still takes a file (the customer''s order often comes later)');
  return next is((select count(*)::int from public.document_attachments where document_id = v), 0, 'the quote''s files stay on the quote');
  -- a member who may write and may not cancel, made for this test (no role has the two rights apart today for purchases or sales)
  delete from public.role_permissions where role_code = 'branch_manager' and permission in ('sales.invoice.cancel', 'purchases.invoice.post');
  bm := tests.create_user('bmx.t9ca04@x.test'); perform tests.add_member(c, bm, 'branch_manager', null);
  return next is(tests.t9c_rm(bm, c, a3) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a converted quote: removing asks for the right to cancel');
  a1 := tests.t9c_new(bm, c, 'sales_invoice', (d ->> 'si')::uuid);
  return next is(tests.t9c_rm(bm, c, a1) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a posted invoice: he adds, and does not remove, his own file either');
  a1 := tests.t9c_new(bm, c, 'purchase_invoice', (d ->> 'pi')::uuid);
  return next is(tests.t9c_rm(bm, c, a1) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a posted purchase invoice: a buyer adds, and does not remove');
  v := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'a'), 1, 10)))); perform tests.as_postgres();
  a1 := tests.t9c_new(o, c, 'purchase_invoice', v);
  k := tests.t9c_path(c, 'purchase_invoice', v);
  return next is(tests.t9c_put(bm, k), '42501', 'another''s purchase draft: a buyer uploads none');
  perform tests.t9c_put(o, k);
  return next is(tests.t9c_add(bm, c, 'purchase_invoice', v, k) ->> 'code', 'DRAFT_NOT_OWN', '... adds none');
  return next is(tests.t9c_rm(bm, c, a1) ->> 'code', 'DRAFT_NOT_OWN', '... removes none');
  update public.purchase_invoices set created_by = bm where id = v;
  return next is(tests.t9c_rm(bm, c, a1) ->> 'removed', 'true', 'his own: he does');
  v := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 25)))); perform tests.as_postgres();
  a1 := tests.t9c_new(o, c, 'sales_invoice', v);
  k := tests.t9c_path(c, 'sales_invoice', v);
  return next is(tests.t9c_put(bm, k), '42501', 'another''s sales draft: no upload');
  return next is(tests.t9c_rm(bm, c, a1) ->> 'code', 'DRAFT_NOT_OWN', '... no removing');
  update public.sales_invoices set created_by = bm where id = v;
  return next is(tests.t9c_put(bm, k), 'ok', 'his own: he uploads');
  return next ok(tests.t9c_add(bm, c, 'sales_invoice', v, k) ? 'id', '... adds');
  return next is(tests.t9c_rm(bm, c, a1) ->> 'removed', 'true', '... and removes');
end $$;

-- ------------------------------------------------------------------ 05 never on a link
create or replace function tests.test_t9c_att_05_link()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9ca05@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); d jsonb := tests.t9c_docs(r); t text; b jsonb; a jsonb; dk text; ty text;
begin
  foreach dk in array array['si', 'sq'] loop
    ty := case dk when 'si' then 'sales_invoice' else 'sales_quote' end;
    perform tests.as_user(o); t := public.share_link_create(c, ty, (d ->> dk)::uuid);
    perform tests.as_anon(); b := public.public_document_view(t); perform tests.as_postgres();
    perform tests.t9c_new(o, c, ty, (d ->> dk)::uuid);
    perform tests.as_anon(); a := public.public_document_view(t); perform tests.as_postgres();
    return next is(a, b, ty || ': its link answers the same with a file attached');
    return next ok(a::text !~ 'attach|صورة الفاتورة', '... and names none');
  end loop;
end $$;
