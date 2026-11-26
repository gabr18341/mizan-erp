-- Convention: trailing revokes target only this migration's functions; never blanket-revoke private
-- (it would remove the RLS helper grants from Task 4).
-- Task 5: audit log (TRD 01 §7, PRD 01 §9). Append-only: audit.log has no grants for any API role
-- and schema audit has no USAGE for them; rows are written by security definer functions only and
-- read through public.audit_log_list (permission audit.view).

create table audit.log (
  id              bigint generated always as identity primary key,
  company_id      uuid,                       -- null for rows with no tenant (profiles, platform_admins)
  occurred_at     timestamptz not null default now(),
  user_id         uuid,
  member_id       uuid,
  branch_id       uuid,
  terminal_id     uuid,
  action          text not null,              -- insert/update/delete/post/cancel/approve/login...
  table_name      text,
  record_id       uuid,
  document_number text,
  old_data        jsonb,
  new_data        jsonb,
  approved_by     uuid,
  context         jsonb
);
-- No foreign keys on purpose: the log must outlive the rows it describes.
create index log_company_occurred_idx on audit.log (company_id, occurred_at desc, id desc);
create index log_company_table_record_idx on audit.log (company_id, table_name, record_id);

revoke all on audit.log from public, anon, authenticated;
revoke all on sequence audit.log_id_seq from public, anon, authenticated;
alter table audit.log enable row level security;
alter table audit.log force row level security;   -- no policies: nothing but definer functions (BYPASSRLS owner)

-- ------------------------------------------------------------------ helpers

-- Removes secrets from a row image: pin_hash, pin_failed_count, pin_locked_until and any *_hash key.
create or replace function private.audit_strip(p_row jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  select case when p_row is null then null else
    coalesce((select jsonb_object_agg(e.key, e.value)
                from jsonb_each(p_row) e
               where e.key not in ('pin_hash', 'pin_failed_count', 'pin_locked_until')
                 and e.key not like '%\_hash'), '{}'::jsonb) end;
$$;

create or replace function private.audit_ctx(p_name text)
returns uuid
language sql stable set search_path = ''
as $$ select nullif(current_setting(p_name, true), '')::uuid $$;

-- ------------------------------------------------------------------ row trigger

create or replace function private.audit_trigger()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then private.audit_strip(to_jsonb(old)) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then private.audit_strip(to_jsonb(new)) end;
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_company uuid;
begin
  if tg_op = 'UPDATE' and v_old = v_new then
    return null;                                   -- no-op update (after stripping secrets)
  end if;

  -- companies carries its own id; every other tenant table carries company_id
  v_company := case when tg_table_name = 'companies' then (v_row ->> 'id')::uuid
                    else (v_row ->> 'company_id')::uuid end;

  insert into audit.log (company_id, user_id, member_id, branch_id, terminal_id, action,
                         table_name, record_id, old_data, new_data, approved_by)
  values (v_company, auth.uid(), private.audit_ctx('mizan.member_id'),
          case when tg_table_name = 'branches' then (v_row ->> 'id')::uuid
               else (v_row ->> 'branch_id')::uuid end,
          private.audit_ctx('mizan.terminal_id'), lower(tg_op), tg_table_name,
          (v_row ->> 'id')::uuid, v_old, v_new, private.audit_ctx('mizan.approver_id'));
  return null;
end $$;

-- ------------------------------------------------------------------ semantic events

create or replace function private.audit_event(
  p_company uuid, p_action text, p_table text, p_record uuid, p_number text, p_data jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  insert into audit.log (company_id, user_id, member_id, terminal_id, action, table_name,
                         record_id, document_number, new_data, approved_by)
  values (p_company, auth.uid(), private.audit_ctx('mizan.member_id'),
          private.audit_ctx('mizan.terminal_id'), p_action, p_table, p_record, p_number,
          p_data, private.audit_ctx('mizan.approver_id'));
end $$;

-- ------------------------------------------------------------------ attach to existing tables
-- Static reference tables are exempt. Later migrations attach the trigger to their own tables.
do $$
declare r record;
begin
  for r in
    select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p')
       and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e')
       and c.relname not in ('roles', 'role_permissions', 'plans')
  loop
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I '
                   'for each row execute function private.audit_trigger()', r.relname);
  end loop;
end $$;

-- ------------------------------------------------------------------ list RPC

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
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);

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

  select coalesce(jsonb_agg(to_jsonb(t) order by t.occurred_at desc, t.id desc), '[]'::jsonb), count(*)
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
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;

revoke execute on function private.audit_strip(jsonb), private.audit_ctx(text), private.audit_trigger(),
  private.audit_event(uuid, text, text, uuid, text, jsonb) from public, anon, authenticated;
revoke execute on function public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.audit_log_list(uuid, jsonb) to authenticated;
