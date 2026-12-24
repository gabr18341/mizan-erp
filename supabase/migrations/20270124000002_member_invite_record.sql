-- T010, 2: the four functions of an invitation write the record of its link (20270124000001).
-- Every change of a copied body stands between /*T10>*/ and /*<T10*/; without the marked parts a body is its latest earlier one
-- (scripts/__tests__/t10-bodies.test.mjs). Signatures, conditions, refusals, limits, security, search_path and grants are as they were.
--
-- Decisions
--   A. A new link starts the invite's progress again: no e-mail yet, not opened. The link before it says «replaced», also when it had expired.
--   B. member_accept_invite keeps its one condition: a session whose CONFIRMED e-mail is the invited one. Added: the record, accepted_at, and
--      branch_id in the answer: the member's one active branch, null when he has several.
--   C. The name an invited person types when he makes his account reaches the system here: profiles.full_name (the till and its receipts already
--      read it), only when he has none. It is his own text: cut to 120 characters, without control or direction characters.
-- Redefined: public.member_invite, public.member_invite_reissue, public.member_invite_cancel, public.member_accept_invite.
set local lock_timeout = '5s';

-- ================================================================ public.member_invite (latest earlier body: 20261201000014_platform_plan_limits.sql)
create or replace function public.member_invite(
  p_company_id uuid, p_email text, p_role text, p_branch_ids uuid[])
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_email text;
  v_branches uuid[];
  v_all boolean;
  v_token text;
  v_exp timestamptz := now() + interval '7 days';
  v_open public.company_members%rowtype;
  v_member uuid;
  v_has_open boolean;
  v_max_users int;
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform private.hit('c:' || p_company_id::text || ':invite', 30, 3600);

  v_email := lower(btrim(coalesce(p_email, '')));
  if char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    v_errors := v_errors || jsonb_build_object('field', 'email', 'code', 'invalid');
  end if;

  if p_role is null or p_role = 'owner'
     or not exists (select 1 from public.roles r where r.code = p_role) then
    v_errors := v_errors || jsonb_build_object('field', 'role', 'code', 'invalid');
  end if;

  select coalesce(array_agg(distinct x), '{}'::uuid[]) into v_branches
    from unnest(coalesce(p_branch_ids, '{}'::uuid[])) x;
  if cardinality(v_branches) > 0
     and (select count(*) from public.branches b
           where b.company_id = p_company_id and b.id = any (v_branches)) <> cardinality(v_branches) then
    v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
  elsif cardinality(v_branches) = 0
        and p_role is not null and p_role not in ('owner', 'accountant', 'external_accountant', 'hr') then
    v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'required');
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  v_all := cardinality(v_branches) = 0;

  -- Lock order is companies, then company_members (as member_update and member_suspend do), so a re-issue
  -- of an expired invite cannot deadlock with them. FOR NO KEY UPDATE serialises concurrent invites (it
  -- conflicts with itself and with the other functions' FOR UPDATE, which keeps the ordering guarantee) without
  -- blocking the FOR KEY SHARE that inserts of child rows (company_id foreign keys) take.
  select c.max_users into v_max_users from public.companies c where c.id = p_company_id for no key update;

  -- already a member (active or suspended)
  if exists (select 1 from public.company_members m join auth.users u on u.id = m.user_id
              where m.company_id = p_company_id and lower(u.email) = v_email
                and m.status in ('active', 'suspended')) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end if;

  select * into v_open from public.company_members m
   where m.company_id = p_company_id and m.user_id is null and lower(m.invited_email) = v_email
   for update;
  v_has_open := found;
  if v_has_open and v_open.invite_expires_at > now() then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end if;

  -- plan limits: seats = active members + open (unexpired) invites. An expired invite is not counted, so
  -- re-issuing it to the same email (same row) never double counts.
  -- (An 'invited' row with user_id set cannot normally exist, since accept sets status and user_id together;
  -- the user_id test is only a safeguard.)
  if v_max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = p_company_id and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) >= v_max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'max_users', 'code', 'limit')))::text;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');

  begin
  if v_has_open then
    -- an expired invite is re-issued in place (the unique index allows one open row per email)
    v_member := v_open.id;
    update public.company_members m
       set role = p_role, all_branches = v_all, status = 'invited',
           invite_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'),
           invite_expires_at = v_exp, /*T10>*/invite_email_status = 'none', invite_email_at = null, invite_opened_at = null, /*<T10*/updated_at = now(), updated_by = auth.uid()
     where m.id = v_member and m.company_id = p_company_id;
    delete from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_member;
  else
    v_member := gen_random_uuid();
    insert into public.company_members (id, company_id, user_id, invited_email, role, all_branches, status,
                                        invite_token_hash, invite_expires_at, created_by)
    values (v_member, p_company_id, null, v_email, p_role, v_all, 'invited',
            encode(extensions.digest(v_token, 'sha256'), 'hex'), v_exp, auth.uid());
  end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'email')::text;
  end;

  insert into public.member_branches (company_id, member_id, branch_id)
  select p_company_id, v_member, x from unnest(v_branches) x;

/*T10>*/
  perform private.invite_token_open(v_token, p_company_id, v_member);   -- an expired invite's old link answers «replaced»
/*<T10*/
  return jsonb_build_object('member_id', v_member, 'invite_token', v_token, 'expires_at', v_exp);
end $$;
revoke execute on function public.member_invite(uuid, text, text, uuid[]) from public, anon;
grant execute on function public.member_invite(uuid, text, text, uuid[]) to authenticated;

-- ================================================================ public.member_invite_reissue (latest earlier body: 20270113000010_platform_invites_members.sql)
create or replace function public.member_invite_reissue(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
  v_max_users int;
  v_token text;
  v_exp timestamptz := now() + interval '7 days';
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform private.hit('c:' || p_company_id::text || ':invite', 30, 3600);
  -- lock order of member_invite: the company, then the member row
  select c.max_users into v_max_users from public.companies c where c.id = p_company_id for no key update;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_m.status <> 'invited' or v_m.user_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_invited')))::text;
  end if;
  if v_max_users is not null
     and (select count(*) from public.company_members m
           where m.company_id = p_company_id and m.id <> p_member_id and m.status in ('active', 'invited')
             and (m.user_id is not null or m.invite_expires_at > now())) >= v_max_users then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'max_users', 'code', 'limit')))::text;
  end if;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  update public.company_members m
     set invite_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'), invite_expires_at = v_exp,/*T10>*/ invite_email_status = 'none', invite_email_at = null, invite_opened_at = null,/*<T10*/
         updated_at = now(), updated_by = auth.uid()
   where m.company_id = p_company_id and m.id = p_member_id;
/*T10>*/
  perform private.invite_token_open(v_token, p_company_id, p_member_id);
/*<T10*/
  perform private.audit_event(p_company_id, 'member_invite_reissue', 'company_members', p_member_id, null, jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('member_id', p_member_id, 'invite_token', v_token, 'expires_at', v_exp);
end $$;
revoke execute on function public.member_invite_reissue(uuid, uuid) from public, anon;
grant execute on function public.member_invite_reissue(uuid, uuid) to authenticated;

-- ================================================================ public.member_invite_cancel (latest earlier body: 20270113000010_platform_invites_members.sql)
create or replace function public.member_invite_cancel(p_company_id uuid, p_member_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_m public.company_members%rowtype;
begin
  perform private.authorize(p_company_id, 'members.manage');
  perform 1 from public.companies c where c.id = p_company_id for no key update;
  select * into v_m from public.company_members m where m.company_id = p_company_id and m.id = p_member_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_m.status <> 'invited' or v_m.user_id is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'member_id', 'code', 'not_invited')))::text;
  end if;
/*T10>*/
  perform private.invite_token_close(p_company_id, p_member_id, 'cancelled');
/*<T10*/
  delete from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = p_member_id;
  delete from public.company_members m where m.company_id = p_company_id and m.id = p_member_id;
  perform private.audit_event(p_company_id, 'member_invite_cancel', 'company_members', p_member_id, null, jsonb_build_object('member_id', p_member_id));
  return jsonb_build_object('member_id', p_member_id, 'cancelled', true);
end $$;
revoke execute on function public.member_invite_cancel(uuid, uuid) from public, anon;
grant execute on function public.member_invite_cancel(uuid, uuid) to authenticated;

-- ================================================================ public.member_accept_invite (latest earlier body: 20261126100921_platform_rpc_members_branches.sql)
create or replace function public.member_accept_invite(p_token text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_m public.company_members%rowtype;
/*T10>*/
  v_name text;
  v_branch uuid;
/*<T10*/
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  select * into v_m from public.company_members m
   where p_token is not null
     and m.invite_token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     and m.status = 'invited' and m.user_id is null
     and m.invite_expires_at > now()
     and lower(m.invited_email) = lower((select u.email from auth.users u where u.id = v_uid and u.email_confirmed_at is not null))
   for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if exists (select 1 from public.company_members m
              where m.company_id = v_m.company_id and m.user_id = v_uid) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'user')::text;
  end if;

  perform set_config('mizan.member_id', v_m.id::text, true);
  update public.company_members m
     set user_id = v_uid, status = 'active', invite_token_hash = null, invite_expires_at = null,/*T10>*/ accepted_at = now(),/*<T10*/
         updated_at = now(), updated_by = v_uid
   where m.id = v_m.id and m.company_id = v_m.company_id;

/*T10>*/
  perform private.invite_token_close(v_m.company_id, v_m.id, 'accepted');
  -- the name typed on the invitation page (sign-up metadata, his own to write) becomes his name in the system when he has none yet
  select nullif(left(private.trim_ws(regexp_replace(coalesce(u.raw_user_meta_data ->> 'full_name', ''),
                  '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]', '', 'g')), 120), '')
    into v_name from auth.users u where u.id = v_uid;
  if v_name is not null then
    insert into public.profiles as p (user_id, full_name) values (v_uid, v_name)
    on conflict (user_id) do update set full_name = excluded.full_name, updated_at = now() where p.full_name is null;
  end if;
  -- where he goes: his one branch; null when he works in several (or all) of them
  select case when count(*) = 1 then min(b.id::text)::uuid end into v_branch
    from public.branches b
   where b.company_id = v_m.company_id and b.is_active
     and (v_m.all_branches or exists (select 1 from public.member_branches mb
                                       where mb.company_id = v_m.company_id and mb.member_id = v_m.id and mb.branch_id = b.id));
/*<T10*/
  return jsonb_build_object('company_id', v_m.company_id, 'member_id', v_m.id/*T10>*/, 'branch_id', v_branch/*<T10*/);
end $$;
revoke execute on function public.member_accept_invite(text) from public, anon;
grant execute on function public.member_accept_invite(text) to authenticated;
