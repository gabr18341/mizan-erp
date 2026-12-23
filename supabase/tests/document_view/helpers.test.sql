-- Helpers of document_view and document_view_hr (migration 20270122000013).

-- document_view as a user: {ok: <answer>} or {code, detail}
create or replace function tests.dvw(p_company uuid, p_user uuid, p_type text, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb; d text; m text;
begin
  perform tests.as_user(p_user);
  begin
    v := jsonb_build_object('ok', public.document_view(p_company, p_type, p_id));
  exception when others then
    get stacked diagnostics d = pg_exception_detail, m = message_text;
    v := jsonb_build_object('code', m, 'detail', coalesce(nullif(d, '')::jsonb, 'null'::jsonb));
  end;
  perform tests.as_postgres();
  return v;
end $$;

-- the same document through a link the same user makes and an anonymous visitor opens: {ok: <answer>} or the refusal of share_link_create
create or replace function tests.dvw_link(p_company uuid, p_user uuid, p_type text, p_id uuid)
returns jsonb language plpgsql as $$
declare t text; v jsonb; d text; m text;
begin
  perform tests.as_user(p_user);
  begin
    t := public.share_link_create(p_company, p_type, p_id);
  exception when others then
    get stacked diagnostics d = pg_exception_detail, m = message_text;
    v := jsonb_build_object('code', m, 'detail', coalesce(nullif(d, '')::jsonb, 'null'::jsonb));
  end;
  if t is not null then
    perform tests.as_anon();
    v := jsonb_build_object('ok', public.public_document_view(t));
  end if;
  perform tests.as_postgres();
  return v;
end $$;
