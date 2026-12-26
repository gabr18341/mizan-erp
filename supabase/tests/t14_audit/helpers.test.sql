-- T014-5: helpers of the audit log's tests (t14_audit, t14_audit_hr); no test here.
-- the items without ids, hashes and instants: a figure looked for must not be found in four digits of one of those
create or replace function tests.aop_plain(p jsonb)
returns text language sql immutable as $$
  select regexp_replace((p -> 'items')::text, '[0-9a-f]{8}-[0-9a-f-]{27}|[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+-]+|"(id|first_id)": [0-9]+|"[a-z_]*hash": "[0-9a-f]+"', '#', 'g') $$;
-- every item of a view, page after page
create or replace function tests.aud_walk(p_user uuid, p_company uuid, p_filters jsonb)
returns setof jsonb language plpgsql as $$
declare v jsonb; f jsonb := p_filters;
begin
  perform tests.as_user(p_user);
  loop
    v := public.audit_log_list(p_company, f);
    return query select e from jsonb_array_elements(v -> 'items') e;
    exit when v -> 'next_cursor' = 'null'::jsonb;
    f := f || jsonb_build_object('cursor', v -> 'next_cursor');
  end loop;
end $$;
-- both views, whole, without ids, hashes and instants
create or replace function tests.aud_all(p_user uuid, p_company uuid)
returns text language sql as $$
  select coalesce(tests.aop_plain(jsonb_build_object('items', (select jsonb_agg(e) from tests.aud_walk(p_user, p_company, '{"limit": 200}') e))), '')
         || coalesce(tests.aop_plain(jsonb_build_object('items', (select jsonb_agg(e) from tests.aud_walk(p_user, p_company, '{"limit": 100, "view": "operations"}') e))), '') $$;
-- a member of the company with the audit log and without some rights
create or replace function tests.aud_reader(p_company uuid, p_email text, p_without text[])
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  v := tests.create_user(p_email); perform tests.add_member(p_company, v, 'external_accountant', null);
  delete from public.company_role_overrides where company_id = p_company and role_code = 'external_accountant';
  insert into public.company_role_overrides (company_id, role_code, permission, granted) select p_company, 'external_accountant', x, false from unnest(p_without) x;
  return v;
end $$;
