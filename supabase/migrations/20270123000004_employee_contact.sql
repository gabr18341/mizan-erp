-- T009 PR A, 4: an employee's e-mail, address and emergency contact (بيانات تواصل الموظف).
-- Marks as 20270123000002: a copied body without its /*T9-A>*/ ... /*<T9-A*/ parts is its latest earlier one.
--
-- Decisions
--   A. A table of its own, employee_contact (one row per employee), not columns of employees: the owner, HR and the accountants see these data and nobody
--      else, and employees_select also lets the attendance and advances rights (a branch manager) read every column of the employee. The pattern of
--      employee_salary and employee_identity.
--   B. Who reads: hr.view, hr.employees.manage or hr.payroll.view (by default the owner, HR, the accountants), at the employee's current branch; the audit
--      rows too (audit_log_list, 20270123000002). Who writes: hr.employees.manage, through employee_upsert, the row it already saves.
--   C. employee_upsert: email, address (1..500), emergency_contact {name (200), relation (60), phone} | null; {field, code:'invalid' | 'unknown'}, the
--      parts as emergency_contact.<part>. The row is written only when a value changes.
--   D. Import: email, address, emergency_name, emergency_relation, emergency_phone; in the preview only when the row has a value.
-- New: employee_contact. Redefined (same signatures, volatility, security, settings and grants): public.employee_upsert,
--   public.import_employees_validate, public.import_employees_apply.
set local lock_timeout = '5s';

create table public.employee_contact (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  employee_id        uuid not null,
  email              text check (email is null or (char_length(email) <= 254 and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' and email !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  address            text check (address is null or (btrim(address) <> '' and char_length(address) <= 500 and address !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  emergency_name     text check (emergency_name is null or (btrim(emergency_name) <> '' and char_length(emergency_name) <= 200 and emergency_name !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  emergency_relation text check (emergency_relation is null or (btrim(emergency_relation) <> '' and char_length(emergency_relation) <= 60 and emergency_relation !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]')),
  emergency_phone    text check (emergency_phone is null or emergency_phone ~ '^[+0-9][0-9 ()+-]{3,29}$'),
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, id),
  unique (company_id, employee_id),
  foreign key (company_id, employee_id) references public.employees (company_id, id) on delete restrict
);
alter table public.employee_contact enable row level security;
alter table public.employee_contact force row level security;
revoke all on public.employee_contact from public, anon, authenticated;
grant select on public.employee_contact to authenticated;
create trigger audit_employee_contact after insert or update or delete on public.employee_contact
  for each row execute function private.audit_trigger();
create policy employee_contact_select on public.employee_contact for select to authenticated
  using (((select private.has_permission(company_id, 'hr.view')) or (select private.has_permission(company_id, 'hr.employees.manage'))
          or (select private.has_permission(company_id, 'hr.payroll.view')))
         and exists (select 1 from public.employees e
                      where e.company_id = employee_contact.company_id and e.id = employee_contact.employee_id
                        and private.can_access_branch(e.company_id, e.branch_id)));
-- a two-step account reads it from a two-step session only (20270121000008; every table with RLS has it)
create policy mfa_aal2 on public.employee_contact as restrictive for select to authenticated using ((select private.mfa_satisfied()));

-- ================================================================ public.employee_upsert (latest earlier body: 20270122000007_create_request_id.sql)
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
/*T9-A>*/  c_ctl constant text := '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]';
  v_ec public.employee_contact%rowtype;   -- the employee's e-mail, address and emergency contact (a table of its own: who reads it is narrower)
  v_ec_old public.employee_contact%rowtype;
  v_ecj jsonb;
  v_txt text;/*<T9-A*/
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
/*T9-A>*/    select x.* into v_ec from public.employee_contact x where x.company_id = p_company_id and x.employee_id = v_id for update of x;
    v_ec_old := v_ec;/*<T9-A*/
  else
    v_new := true;
    v_pay := 'cash';
  end if;

  -- ---------------------------------------------------------------- fields (only the keys present change; a json null clears a nullable one)
  for v_k in select k from jsonb_object_keys(p_employee) k loop
    if v_k not in ('id', 'code', 'full_name', 'phone', 'branch_id', 'department_id', 'department_name', 'job_title', 'member_id', 'pay_method',
                   'bank_account_display', 'hired_on', 'ended_on', 'notes'/*T9-A>*/, 'email', 'address', 'emergency_contact'/*<T9-A*/) then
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
/*T9-A>*/  -- the contact data: absent = unchanged, null or blank = cleared; emergency_contact {name?, relation?, phone?} replaces the three, null clears them
  if p_employee ? 'emergency_contact' then
    v_ecj := p_employee -> 'emergency_contact';
    if jsonb_typeof(v_ecj) = 'null' then v_ecj := '{}'::jsonb; end if;
    if jsonb_typeof(v_ecj) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'emergency_contact', 'code', 'invalid');
      v_ecj := null;
    else
      for v_k in select k from jsonb_object_keys(v_ecj) k order by k collate "C" loop
        if v_k not in ('name', 'relation', 'phone') then
          v_errors := v_errors || jsonb_build_object('field', 'emergency_contact.' || v_k, 'code', 'unknown');
        end if;
      end loop;
      v_ecj := jsonb_build_object('emergency_contact.name', v_ecj -> 'name', 'emergency_contact.relation', v_ecj -> 'relation', 'emergency_contact.phone', v_ecj -> 'phone');
    end if;
  end if;
  v_ecj := coalesce(v_ecj, '{}'::jsonb) || case when p_employee ? 'email' then jsonb_build_object('email', p_employee -> 'email') else '{}'::jsonb end
                                        || case when p_employee ? 'address' then jsonb_build_object('address', p_employee -> 'address') else '{}'::jsonb end;
  foreach v_k in array array['email', 'address', 'emergency_contact.name', 'emergency_contact.relation', 'emergency_contact.phone'] loop
    continue when not v_ecj ? v_k;
    v_txt := case when jsonb_typeof(v_ecj -> v_k) = 'string' then nullif(private.trim_ws(v_ecj ->> v_k), '') end;
    if v_k = 'emergency_contact.phone' then v_txt := private.customer_number_text(v_txt); end if;
    if coalesce(jsonb_typeof(v_ecj -> v_k), 'null') not in ('string', 'null') or v_txt ~ c_ctl
       or not coalesce(case v_k when 'email' then char_length(v_txt) <= 254 and v_txt ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
                                when 'emergency_contact.phone' then v_txt ~ '^[+0-9][0-9 ()+-]{3,29}$'
                                else char_length(v_txt) <= case v_k when 'address' then 500 when 'emergency_contact.name' then 200 else 60 end end, true) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif v_k = 'email' then v_ec.email := v_txt;
    elsif v_k = 'address' then v_ec.address := v_txt;
    elsif v_k = 'emergency_contact.name' then v_ec.emergency_name := v_txt;
    elsif v_k = 'emergency_contact.relation' then v_ec.emergency_relation := v_txt;
    else v_ec.emergency_phone := v_txt;
    end if;
  end loop;/*<T9-A*/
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
/*T9-A>*/  if (v_ec.email, v_ec.address, v_ec.emergency_name, v_ec.emergency_relation, v_ec.emergency_phone)
     is distinct from (v_ec_old.email, v_ec_old.address, v_ec_old.emergency_name, v_ec_old.emergency_relation, v_ec_old.emergency_phone) then
    insert into public.employee_contact as x (company_id, employee_id, email, address, emergency_name, emergency_relation, emergency_phone, created_by, updated_by)
    values (p_company_id, v_id, v_ec.email, v_ec.address, v_ec.emergency_name, v_ec.emergency_relation, v_ec.emergency_phone, auth.uid(), auth.uid())
    on conflict (company_id, employee_id) do update
       set email = excluded.email, address = excluded.address, emergency_name = excluded.emergency_name, emergency_relation = excluded.emergency_relation,
           emergency_phone = excluded.emergency_phone, updated_at = now(), updated_by = auth.uid();
  end if;/*<T9-A*/
  if not v_new and v_cur.ended_on is distinct from v_ended then
    perform private.audit_event(p_company_id, case when v_ended is null then 'employee_reactivate' else 'employee_end' end, 'employees', v_id, v_code,
      jsonb_build_object('ended_on', v_ended, 'was', v_cur.ended_on));
  end if;
  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new, 'status', case when v_ended is null then 'active' else 'ended' end)/*rq>*/)/*<rq*/;
end $$;

-- ================================================================ public.import_employees_validate (latest earlier body: 20270121000004_hr_employee_identity.sql)
create or replace function public.import_employees_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_max constant int := 1000;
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
  v_n0 int;
  v_txt text;
  v_code text;
  v_name text;
  v_phone text;
  v_dept text;
  v_job text;
  v_hired date;
  v_pay text;
  v_bank text;
  v_basic numeric;
  v_scur text;
  v_tok text;
  v_b jsonb;
  v_bid uuid;
  v_bbad boolean;
  v_single uuid;
  v_nactive int;
  v_branches jsonb;
  v_have jsonb;
  v_codes jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_seen_code jsonb := '{}'::jsonb;
  v_key text;
  v_salaries int := 0;
  v_valid boolean;
  v_today date;                              -- M4
  v_itype text; v_inum text; v_iexp date; v_inat text; v_idob date; v_igen text; v_isi text;   -- M4
  v_ibad text[];                             -- M4: the identity fields refused for their shape
  v_have_id jsonb; v_have_si jsonb;          -- M4
  v_seen_id jsonb := '{}'::jsonb;            -- M4
  v_seen_si jsonb := '{}'::jsonb;            -- M4
  v_identities int := 0;                     -- M4
  v_warn jsonb[] := '{}';                    -- M4: ID_EXPIRED of the rows that pass
  v_cover boolean;                           -- M4 (H): the caller covers every branch of the company
/*T9-A>*/  v_ect jsonb;                               -- the row's email, address, emergency_name, emergency_relation, emergency_phone (those with a value)/*<T9-A*/
begin
  v_member := private.authorize(p_company_id, 'hr.employees.manage', null, false);

  -- ---------------------------------------------------------------- shape (as import_suppliers_validate)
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
  -- a salary needs hr.payroll.view (asked before anything is read)
  if exists (select 1 from jsonb_array_elements(v_rows) r
              where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'basic_salary') in ('string', 'number')
                and private.trim_ws(r ->> 'basic_salary') <> '') then
    perform private.authorize(p_company_id, 'hr.payroll.view', null, false);
  end if;

  -- ---------------------------------------------------------------- reference data, read ONCE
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
  select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have
    from (select distinct lower(private.trim_ws(e.full_name)) || '|' || regexp_replace(coalesce(e.phone, ''), '[^0-9+]', '', 'g') as k
            from public.employees e where e.company_id = p_company_id) x;
  select coalesce(jsonb_object_agg(lower(e.code), true), '{}'::jsonb) into v_codes from public.employees e where e.company_id = p_company_id;
  -- M4: the company's day, and the documents and insurance numbers already held (the unique indexes' keys: private.identity_doc_key, the
  -- insurance number's letters and digits). (H) Read only for a caller who covers every branch of the company (who reads every identity):
  -- for anyone else the id_number and social_insurance_no columns are refused (out_of_scope), so nothing they send is compared.
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_cover := not exists (select 1 from public.branches b where b.company_id = p_company_id and not private.can_access_branch(p_company_id, b.id));
  v_have_id := '{}'::jsonb;
  v_have_si := '{}'::jsonb;
  if v_cover then
    select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have_id
      from (select distinct private.identity_doc_key(i.id_type, i.id_number, i.nationality) as k
              from public.employee_identity i where i.company_id = p_company_id
               and private.identity_doc_key(i.id_type, i.id_number, i.nationality) is not null) x;
    select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have_si
      from (select distinct regexp_replace(i.social_insurance_no, '[^0-9A-Z]', '', 'g') as k
              from public.employee_identity i where i.company_id = p_company_id and i.social_insurance_no is not null) x;
  end if;

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_code := null; v_name := null; v_phone := null; v_dept := null; v_job := null; v_hired := null; v_pay := 'cash'; v_bank := null;
    v_basic := null; v_scur := 'SDG'; v_bid := null; v_bbad := false;
    v_itype := null; v_inum := null; v_iexp := null; v_inat := null; v_idob := null; v_igen := null; v_isi := null; v_ibad := '{}';   -- M4
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('code', 'full_name', 'phone', 'branch', 'department', 'job_title', 'hired_on', 'pay_method', 'bank_account',
                     'basic_salary', 'salary_currency',
                     'id_type', 'id_number', 'id_expiry', 'nationality', 'date_of_birth', 'gender', 'social_insurance_no'/*T9-A>*/, 'email', 'address', 'emergency_name', 'emergency_relation', 'emergency_phone'/*<T9-A*/) then   -- M4
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      elsif jsonb_typeof(v_row -> v_k) in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
      end if;
    end loop;
    -- code (optional: E00001.. at apply)
    if jsonb_typeof(v_row -> 'code') in ('string', 'number') then
      v_code := nullif(translate(private.trim_ws(v_row ->> 'code'), c_from, c_to), '');
      if v_code is not null and (char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
        v_code := null;
      elsif v_code is not null then
        if v_seen_code ? lower(v_code) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'duplicate_row', 'value', (v_seen_code ->> lower(v_code))::int));
        else
          v_seen_code := v_seen_code || jsonb_build_object(lower(v_code), v_i);
          if v_codes ? lower(v_code) then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'duplicate'));
          end if;
        end if;
      end if;
    end if;
    -- full_name
    v_name := case when jsonb_typeof(v_row -> 'full_name') in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'full_name'), '') end;
    if v_name is null then
      if coalesce(jsonb_typeof(v_row -> 'full_name'), 'null') not in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'required'));
      end if;
    elsif char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'invalid'));
    end if;
    -- phone
    if jsonb_typeof(v_row -> 'phone') in ('string', 'number') then
      v_phone := nullif(translate(private.trim_ws(v_row ->> 'phone'), c_from, c_to), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'phone', 'code', 'invalid'));
        v_phone := null;
      end if;
    end if;
    -- department, job_title, bank_account
    if jsonb_typeof(v_row -> 'department') in ('string', 'number') then
      v_dept := nullif(private.trim_ws(v_row ->> 'department'), '');
      if char_length(v_dept) > 120 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'department', 'code', 'invalid')); end if;
    end if;
    if jsonb_typeof(v_row -> 'job_title') in ('string', 'number') then
      v_job := nullif(private.trim_ws(v_row ->> 'job_title'), '');
      if char_length(v_job) > 120 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'job_title', 'code', 'invalid')); end if;
    end if;
    if jsonb_typeof(v_row -> 'bank_account') in ('string', 'number') then
      v_bank := nullif(translate(private.trim_ws(v_row ->> 'bank_account'), c_from, c_to), '');
      if char_length(v_bank) > 60 then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'bank_account', 'code', 'invalid')); end if;
    end if;
    -- pay_method
    if jsonb_typeof(v_row -> 'pay_method') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'pay_method')), '');
      v_pay := case when v_txt is null or v_txt in ('cash', 'نقد', 'نقدا', 'نقداً', 'كاش') then 'cash'
                    when v_txt in ('bank', 'بنك', 'بنكك') then 'bank' end;
      if v_pay is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'pay_method', 'code', 'invalid'));
        v_pay := 'cash';
      end if;
    end if;
    -- hired_on (required): YYYY-MM-DD or DD/MM/YYYY
    v_txt := case when jsonb_typeof(v_row -> 'hired_on') in ('string', 'number') then nullif(translate(private.trim_ws(v_row ->> 'hired_on'), c_from, c_to), '') end;
    if v_txt is null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'hired_on', 'code', 'required'));
    else
      begin
        if v_txt ~ '^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$' then
          v_hired := to_date(v_txt, 'YYYY-MM-DD');
          if to_char(v_hired, 'YYYY-FMMM-FMDD') <> regexp_replace(v_txt, '-0', '-', 'g') then raise exception 'x'; end if;
        elsif v_txt ~ '^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$' then
          v_hired := to_date(v_txt, 'DD/MM/YYYY');
          if to_char(v_hired, 'FMDD/FMMM/YYYY') <> regexp_replace(regexp_replace(v_txt, '^0', ''), '/0', '/', 'g') then raise exception 'x'; end if;
        else
          raise exception 'x';
        end if;
        if v_hired < date '1950-01-01' or v_hired > current_date + 366 then raise exception 'x'; end if;
      exception when others then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'hired_on', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_hired := null;
      end;
    end if;
    -- basic_salary, salary_currency
    if jsonb_typeof(v_row -> 'salary_currency') in ('string', 'number') then
      v_txt := nullif(upper(private.trim_ws(v_row ->> 'salary_currency')), '');
      v_scur := case when v_txt is null or v_txt in ('SDG', 'جنيه') then 'SDG' when v_txt in ('USD', 'دولار') then 'USD' end;
      if v_scur is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'salary_currency', 'code', 'invalid'));
        v_scur := 'SDG';
      end if;
    end if;
    if jsonb_typeof(v_row -> 'basic_salary') in ('string', 'number') then
      v_txt := nullif(replace(translate(private.trim_ws(v_row ->> 'basic_salary'), c_from, c_to), ',', ''), '');
      if v_txt is not null then
        if v_txt ~ '^[0-9]{1,12}(\.[0-9]+)?$' and v_txt::numeric < 1000000000000 and v_txt::numeric = round(v_txt::numeric, 2) then
          v_basic := v_txt::numeric;
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'basic_salary', 'code', 'invalid'));
        end if;
      end if;
    end if;
    -- branch: given (name_ar, code or name_en), else the caller's only branch, else the company's only active branch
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
    if v_bid is null and not v_bbad then
      v_bid := coalesce(case when not v_all and cardinality(v_mine) = 1 then v_mine[1] end, case when v_nactive = 1 then v_single end);
      if v_bid is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'required'));
      end if;
    end if;
/*T9-A>*/    -- the contact data, as employee_upsert checks it (no value is echoed)
    v_ect := '{}'::jsonb;
    foreach v_k in array array['email', 'address', 'emergency_name', 'emergency_relation', 'emergency_phone'] loop
      continue when coalesce(jsonb_typeof(v_row -> v_k), 'null') not in ('string', 'number');
      v_txt := nullif(private.trim_ws(v_row ->> v_k), '');
      if v_k = 'emergency_phone' then v_txt := private.customer_number_text(v_txt); end if;
      continue when v_txt is null;
      if v_txt !~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]'
         and (case v_k when 'email' then char_length(v_txt) <= 254 and v_txt ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
                      when 'emergency_phone' then v_txt ~ '^[+0-9][0-9 ()+-]{3,29}$'
                      else char_length(v_txt) <= case v_k when 'address' then 500 when 'emergency_name' then 200 else 60 end end) then
        v_ect := v_ect || jsonb_build_object(v_k, v_txt);
      else
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
      end if;
    end loop;/*<T9-A*/
    -- M4: the identity (written after the employee by employee_identity_set, whose rules - private.employee_identity_errors - are
    -- applied here too, on the row's own hire date). Words a sheet may use for the type and the gender; digits in any script.
    if jsonb_typeof(v_row -> 'id_type') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'id_type')), '');
      v_itype := case when v_txt is null then null
                      when v_txt in ('national_id', 'national id', 'رقم وطني', 'الرقم الوطني', 'رقم قومي', 'الرقم القومي', 'بطاقة قومية',
                                     'البطاقة القومية', 'هوية', 'الهوية') then 'national_id'
                      when v_txt in ('passport', 'جواز', 'جواز سفر', 'جواز السفر') then 'passport'
                      when v_txt in ('residence', 'residence permit', 'إقامة', 'اقامة', 'الإقامة', 'الاقامة') then 'residence' end;
      if v_txt is not null and v_itype is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_type', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'id_type'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'id_number') in ('string', 'number') then
      v_inum := private.identity_code(v_row ->> 'id_number');
    end if;
    if jsonb_typeof(v_row -> 'social_insurance_no') in ('string', 'number') then
      v_isi := private.identity_code(v_row ->> 'social_insurance_no');
    end if;
    -- (H) a caller who does not cover every branch may not import a document or insurance number: whether it is held elsewhere would be
    -- the answer (a bulk test of numbers held at branches they cannot read). Refused whatever it is, never compared.
    if not v_cover and v_inum is not null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'out_of_scope'));
      v_ibad := v_ibad || 'id_number'::text;
    end if;
    if not v_cover and v_isi is not null then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'out_of_scope'));
      v_ibad := v_ibad || 'social_insurance_no'::text;
    end if;
    if jsonb_typeof(v_row -> 'nationality') in ('string', 'number') then
      v_inat := nullif(private.trim_ws(v_row ->> 'nationality'), '');
    end if;
    if jsonb_typeof(v_row -> 'gender') in ('string', 'number') then
      v_txt := nullif(lower(private.trim_ws(v_row ->> 'gender')), '');
      v_igen := case when v_txt is null then null when v_txt in ('male', 'm', 'ذكر') then 'male' when v_txt in ('female', 'f', 'أنثى', 'انثى') then 'female' end;
      if v_txt is not null and v_igen is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'gender', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'gender'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'id_expiry') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'id_expiry'), c_from, c_to), '');
      v_iexp := private.identity_import_day(v_txt);
      if v_txt is not null and v_iexp is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_expiry', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'id_expiry'::text;
      end if;
    end if;
    if jsonb_typeof(v_row -> 'date_of_birth') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'date_of_birth'), c_from, c_to), '');
      v_idob := private.identity_import_day(v_txt);
      if v_txt is not null and v_idob is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'date_of_birth', 'code', 'invalid', 'value', left(v_txt, 30)));
        v_ibad := v_ibad || 'date_of_birth'::text;
      end if;
    end if;
    select v_errs || coalesce(array_agg(x.e || jsonb_build_object('row', v_i) order by x.n), '{}'::jsonb[]) into v_errs
      from jsonb_array_elements(private.employee_identity_errors(v_hired, v_today, v_itype, v_inum, v_iexp, v_inat, v_idob, v_igen, v_isi))
           with ordinality x(e, n)
     where not (x.e ->> 'field') = any (v_ibad);
    -- one person per document and per insurance number: twice in the file, or already in the company
    v_key := case when v_cover then private.identity_doc_key(v_itype, v_inum, v_inat) end;   -- null: no number, a passport without a
                                                                                              -- nationality, or not compared (H)
    if v_key is not null then
      if v_seen_id ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'duplicate_row', 'value', (v_seen_id ->> v_key)::int));
      else
        v_seen_id := v_seen_id || jsonb_build_object(v_key, v_i);
        if v_have_id ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'id_number', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if v_cover and v_isi is not null then   -- (H)
      v_key := regexp_replace(v_isi, '[^0-9A-Z]', '', 'g');
      if v_seen_si ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'duplicate_row', 'value', (v_seen_si ->> v_key)::int));
      else
        v_seen_si := v_seen_si || jsonb_build_object(v_key, v_i);
        if v_have_si ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'social_insurance_no', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    -- the same person twice in the file, or already in the company (lower(trimmed name) | the phone's digits and +)
    if v_name is not null then
      v_key := lower(v_name) || '|' || regexp_replace(coalesce(v_phone, ''), '[^0-9+]', '', 'g');
      if v_seen ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'duplicate_row', 'value', (v_seen ->> v_key)::int));
      else
        v_seen := v_seen || jsonb_build_object(v_key, v_i);
        if v_have ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'full_name', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if cardinality(v_errs) = v_n0 then
      v_prev := array_append(v_prev, jsonb_build_object('row', v_i, 'code', v_code, 'full_name', v_name, 'phone', v_phone, 'branch_id', v_bid,
        'department', v_dept, 'job_title', v_job, 'hired_on', v_hired, 'pay_method', v_pay, 'bank_account', v_bank,
        'basic_salary', v_basic, 'salary_currency', case when v_basic is not null then v_scur end)
        -- M4
        || jsonb_build_object('id_type', v_itype, 'id_number', v_inum, 'id_expiry', v_iexp, 'nationality', v_inat, 'date_of_birth', v_idob,
                              'gender', v_igen, 'social_insurance_no', v_isi)/*T9-A>*/ || v_ect/*<T9-A*/);
      if v_basic is not null then v_salaries := v_salaries + 1; end if;
      if num_nonnulls(v_itype, v_inum, v_iexp, v_inat, v_idob, v_igen, v_isi) > 0 then v_identities := v_identities + 1; end if;   -- M4
      if v_iexp is not null and v_iexp < v_today then   -- M4: employee_identity_set's warning, with the row (stored all the same)
        v_warn := array_append(v_warn, jsonb_build_object('code', 'ID_EXPIRED', 'row', v_i, 'id_expiry', v_iexp));
      end if;
    end if;
  end loop;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors from unnest(v_errs) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;
  v_valid := jsonb_array_length(v_errors) = 0 and not v_trunc;
  return jsonb_build_object('valid', v_valid, 'errors', v_errors, 'truncated', v_trunc, 'rows', jsonb_array_length(v_rows),
    'employees', case when v_valid then cardinality(v_prev) else 0 end, 'salaries', case when v_valid then v_salaries else 0 end,
    'identities', case when v_valid then v_identities else 0 end,   -- M4
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end,
    'warnings', case when v_valid then to_jsonb(v_warn) else '[]'::jsonb end);   -- M4: ID_EXPIRED {row, id_expiry}
end $$;

-- ================================================================ public.import_employees_apply (latest earlier body: 20270121000004_hr_employee_identity.sql)
create or replace function public.import_employees_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_rows jsonb;
  v_req uuid;
  v_file text;
  v_md5 text;
  v_prev public.import_jobs%rowtype;
  v_val jsonb;
  v_job uuid := gen_random_uuid();
  v_p jsonb;
  v_e jsonb;
  v_n int := 0;
  v_sal int := 0;
  v_idn int := 0;   -- M4
  v_ir jsonb;       -- M4 (H): employee_identity_set's answer
  v_next bigint;
  v_state text;
  v_msg text;
  v_det text;
  v_detail jsonb;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'hr.employees.manage');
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
  -- a salary needs hr.payroll.view, as a write (before the replay, so a replay never shows what the caller may not write)
  if jsonb_typeof(v_rows) = 'array'
     and exists (select 1 from jsonb_array_elements(v_rows) r
                  where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'basic_salary') in ('string', 'number')
                    and private.trim_ws(r ->> 'basic_salary') <> '') then
    perform private.authorize(p_company_id, 'hr.payroll.view');
  end if;

  -- ---------------------------------------------------------------- the import lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('import_employees:' || p_company_id::text, 0));
  if v_req is not null and jsonb_typeof(v_rows) = 'array' then
    v_md5 := md5(v_rows::text);
    select * into v_prev from public.import_jobs j where j.company_id = p_company_id and j.kind = 'employees' and j.client_request_id = v_req;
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
  perform private.hit('c:' || p_company_id::text || ':import_employees_apply', 10, 3600);

  v_val := public.import_employees_validate(p_company_id, p_rows);
  if not (v_val ->> 'valid')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_val -> 'errors', 'truncated', (v_val ->> 'truncated')::boolean)::text;
  end if;
  v_md5 := md5(v_rows::text);

  -- ---------------------------------------------------------------- write: each row through employee_upsert (+ employee_salary_set)
  -- the E00001 codes: employee_upsert's rule, read once under the code lock and passed explicitly (no code scan per row)
  perform pg_advisory_xact_lock(hashtextextended('employee_code:' || p_company_id::text, 0));
  select coalesce(max(substr(e.code, 2)::bigint), 0) into v_next
    from public.employees e where e.company_id = p_company_id and e.code ~* '^E[0-9]{1,15}$';
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      if coalesce(jsonb_typeof(v_p -> 'code'), 'null') = 'null' then
        loop
          v_next := v_next + 1;
          exit when not exists (select 1 from public.employees e where e.company_id = p_company_id and lower(e.code) = lower('E' || lpad(v_next::text, 5, '0')))
                and not exists (select 1 from jsonb_array_elements(v_val -> 'preview') x where lower(x ->> 'code') = lower('E' || lpad(v_next::text, 5, '0')));
        end loop;
        v_p := v_p || jsonb_build_object('code', 'E' || lpad(v_next::text, 5, '0'));
      end if;
      v_e := public.employee_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object(
               'code', v_p -> 'code', 'full_name', v_p -> 'full_name', 'phone', v_p -> 'phone', 'branch_id', v_p -> 'branch_id',
               'department_name', v_p -> 'department', 'job_title', v_p -> 'job_title', 'hired_on', v_p -> 'hired_on',
               'pay_method', v_p -> 'pay_method', 'bank_account_display', v_p -> 'bank_account'/*T9-A>*/,
               'email', v_p -> 'email', 'address', v_p -> 'address',
               'emergency_contact', nullif(jsonb_strip_nulls(jsonb_build_object('name', v_p -> 'emergency_name', 'relation', v_p -> 'emergency_relation',
                                                                                'phone', v_p -> 'emergency_phone')), '{}'::jsonb)/*<T9-A*/)));
      v_n := v_n + 1;
      if coalesce(jsonb_typeof(v_p -> 'basic_salary'), 'null') <> 'null' then
        perform public.employee_salary_set(p_company_id, (v_e ->> 'id')::uuid, jsonb_build_object(
          'effective_from', v_p -> 'hired_on', 'basic', v_p -> 'basic_salary', 'currency', v_p -> 'salary_currency'));
        v_sal := v_sal + 1;
      end if;
      -- M4: the row's identity, by employee_identity_set (hr.employees.manage at the employee's branch; its rules again)
      if num_nonnulls(v_p ->> 'id_type', v_p ->> 'id_number', v_p ->> 'id_expiry', v_p ->> 'nationality', v_p ->> 'date_of_birth',
                      v_p ->> 'gender', v_p ->> 'social_insurance_no') > 0 then
        v_ir := public.employee_identity_set(p_company_id, jsonb_strip_nulls(jsonb_build_object(
          'employee_id', v_e -> 'id', 'id_type', v_p -> 'id_type', 'id_number', v_p -> 'id_number', 'id_expiry', v_p -> 'id_expiry',
          'nationality', v_p -> 'nationality', 'date_of_birth', v_p -> 'date_of_birth', 'gender', v_p -> 'gender',
          'social_insurance_no', v_p -> 'social_insurance_no')));
        -- (H) the unraised collision answer of a caller who does not cover every branch: never reached from here (validate refuses their
        -- id_number / social_insurance_no columns, so no row of theirs carries a number), raised all the same if it ever is
        if (v_ir ->> 'ok') = 'false' then
          raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', v_ir ->> 'field')::text;
        end if;
        v_idn := v_idn + 1;
      end if;
    exception when others then
      -- the row's own refusal, with its row number; the whole import rolls back
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if v_state <> 'P0001' then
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

  -- M4: the stored result (import_jobs, its audit row) keeps 'warnings' [] as before M4 - an ID_EXPIRED warning carries a document's
  -- expiry and its row, identity data that import_jobs' readers (hr.employees.manage of any branch) and audit.view may not see; only the
  -- live answer carries validate's warnings, and a replay answers [] (the job's result)
  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal,
                                 'identities', v_idn,   -- M4
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'employees', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_employees_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'employees', v_n, 'salaries', v_sal, 'identities', v_idn));   -- M4
  return v_result || jsonb_build_object('warnings', coalesce(v_val -> 'warnings', '[]'::jsonb));   -- M4: validate's ID_EXPIRED {row, id_expiry}
end $$;
