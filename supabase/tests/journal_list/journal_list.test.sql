-- Migration 20270122000010 (T8-2): public.journal_list shows exactly what the table's policy shows, by branch, a page at a time.
-- Helpers: accounting/cost_confidentiality.test.sql (tests.cc_*), accounting/journals.test.sql (tests.jv_*), hr_reports (tests.hrr_*).

-- what the policies give this user: the definition the RPC is held to (an entry of the branch, or with a posted or drafted line on it)
create or replace function tests.jls_truth(p_u uuid, p_c uuid, p_b uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(p_u);
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'total', case when e.status <> 'draft' then
           (select sum(l.debit) from public.journal_lines l where l.company_id = p_c and l.entry_id = e.id) end)
           order by e.entry_date desc, e.created_at desc, e.id desc), '[]')
    into v from public.journal_entries e
   where e.company_id = p_c
     and (p_b is null or e.branch_id = p_b
          or exists (select 1 from public.journal_lines l where l.company_id = p_c and l.entry_id = e.id and l.branch_id = p_b)
          or (e.status = 'draft' and exists (select 1 from jsonb_array_elements(e.draft_lines) x where (x ->> 'branch_id')::uuid = p_b)));
  perform tests.as_postgres();
  return v;
end $$;

-- the RPC's, read page by page of p_limit to the end
create or replace function tests.jls_all(p_u uuid, p_c uuid, p_b uuid, p_limit int)
returns jsonb language plpgsql as $$
declare j jsonb; v jsonb := '[]'; f jsonb := jsonb_build_object('limit', p_limit, 'branch_id', p_b); k int := 0;
begin
  perform tests.as_user(p_u);
  loop
    j := public.journal_list(p_c, f);
    v := v || coalesce((select jsonb_agg(jsonb_build_object('id', x -> 'id', 'total', x -> 'total') order by n) from jsonb_array_elements(j -> 'rows') with ordinality z(x, n)), '[]');
    k := k + 1;
    exit when not (j ->> 'has_more')::boolean or k > 200;
    f := f || jsonb_build_object('before', (select jsonb_build_object('entry_date', x -> 'entry_date', 'created_at', x -> 'created_at', 'id', x -> 'id') from (select j -> 'rows' -> -1 as x) q));
  end loop;
  perform tests.as_postgres();
  return v;
end $$;

-- cc_new's books, two more branches, entries of one with lines on another, drafts, a restricted entry between branches and members of one branch
create or replace function tests.jls_new()
returns jsonb language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := tests.cc_u(f, 'c'); o uuid := tests.cc_u(f, 'owner'); b2 uuid; b3 uuid; u2 uuid; u3 uuid; i int; d uuid; dr uuid;
begin
  perform tests.set_claims(o);
  b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}') ->> 'id')::uuid;
  b3 := (public.branch_upsert(c, '{"code":"B3","name_ar":"فرع 3"}') ->> 'id')::uuid;
  -- B3: one entry of its own (old), many lines under the main branch's entries
  perform private.post_journal(c, b3, tests.cc_year('jan1'), 'test', gen_random_uuid(), 'x', jsonb_build_array(
    tests.jv_line(tests.rp_acc(c, '5222'), 'debit', 5), tests.jv_line(tests.rp_acc(c, '2122'), 'credit', 5)));
  for i in 1..12 loop
    perform tests.jv_post(c, jsonb_build_array(tests.jv_line(tests.rp_acc(c, '5222'), 'debit', i, jsonb_build_object('branch_id', b3)),
                                               tests.jv_line(tests.rp_acc(c, '2122'), 'credit', i)), tests.cc_year('jan1') + (i % 4));
    perform private.post_journal(c, b2, tests.cc_year('jan1') + (i % 3), 'test', gen_random_uuid(), 'x', jsonb_build_array(
      tests.jv_line(tests.rp_acc(c, '5222'), 'debit', i), tests.jv_line(tests.rp_acc(c, '2122'), 'credit', i)));
  end loop;
  -- a cost between branches
  perform tests.jv_post(c, jsonb_build_array(tests.jv_line(tests.cc_u(f, 'cogs'), 'debit', 9, jsonb_build_object('branch_id', b3)),
                                             tests.jv_line(tests.cc_u(f, 'inv'), 'credit', 9)), tests.cc_year('jan1') + 2);
  d := (public.journal_save_draft(c, jsonb_build_object('branch_id', tests.cc_u(f, 'b'), 'entry_date', tests.cc_year('jan1') + 1,
         'lines', jsonb_build_array(tests.jv_line(tests.rp_acc(c, '5222'), 'debit', 3, jsonb_build_object('branch_id', upper(b3::text)))))) ->> 'id')::uuid;
  perform tests.as_postgres();
  u2 := tests.create_user('jls2-' || gen_random_uuid() || '@x.test'); u3 := tests.create_user('jls3-' || gen_random_uuid() || '@x.test');
  perform tests.add_member(c, u2, 'branch_manager', array['B2', 'B3']), tests.add_member(c, u3, 'external_accountant', array['B3']);
  -- a member without cost view saved this one himself
  dr := (tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.journal_save_draft(%L, %L)', c, jsonb_build_object('branch_id', b2, 'entry_date', tests.cc_year('jan1'),
         'lines', jsonb_build_array(tests.jv_line(tests.cc_u(f, 'cogs'), 'debit', 4), tests.jv_line(tests.cc_u(f, 'cash'), 'credit', 4, jsonb_build_object('branch_id', f ->> 'b')))))) ->> 'id')::uuid;
  return f || jsonb_build_object('b2', b2, 'b3', b3, 'u2', u2, 'u3', u3, 'd3', d, 'own_d', dr);
end $$;

create or replace function tests.test_jls_01_the_policys_rows()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); w text; b text; lim int; t jsonb; n int := 0;
begin
  foreach w in array array['owner', 'acc', 'ext', 'bm', 'u2', 'u3'] loop
    foreach b in array array['', 'b', 'b2', 'b3'] loop
      continue when (w = 'u2' and b = 'b') or (w = 'u3' and b in ('b', 'b2'));
      t := tests.jls_truth(tests.cc_u(f, w), c, tests.cc_u(f, nullif(b, '')));
      n := n + jsonb_array_length(t);
      foreach lim in array array[1, 5, 200] loop
        return next is(tests.jls_all(tests.cc_u(f, w), c, tests.cc_u(f, nullif(b, '')), lim), t,
                       format('jls_01: %s, %s, pages of %s: the policy''s %s rows, their order and totals', w, coalesce(nullif(b, ''), 'all'), lim, jsonb_array_length(t)));
      end loop;
    end loop;
  end loop;
  return next ok(n > 200, 'jls_01: ... over lists that are not empty');
  t := tests.jls_truth(tests.cc_u(f, 'owner'), c, tests.cc_u(f, 'b3'));
  return next is(jsonb_array_length(t), 15, 'jls_01: the branch of one entry of its own: 1 + 12 + the cost between branches + the draft with a line on it');
  return next ok(t @> jsonb_build_array(jsonb_build_object('id', f -> 'd3')), 'jls_01: ... that draft''s branch id was typed in capitals');
  return next ok(tests.jls_truth(tests.cc_u(f, 'ext'), c, tests.cc_u(f, 'b2')) @> jsonb_build_array(jsonb_build_object('id', f -> 'own_d')), 'jls_01: a cost draft he saved himself is his to see');
end $$;

-- the rule written inline for posted entries and private.entry_cost_restricted: the same answer on every entry
create or replace function tests.test_jls_02_the_inline_cost_rule_agrees()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); n int; m int; k int;
begin
  -- an account made cost-sensitive afterwards too (cogs mapped to 5119)
  update public.accounts set is_cost_sensitive = true where id = tests.cc_u(f, 'a5119');
  perform tests.set_claims(tests.cc_u(f, 'ext'));
  select count(*), count(*) filter (where i.r), count(*) filter (where i.r is distinct from private.entry_cost_restricted(c, e.id, e.draft_lines))
    into n, m, k
    from public.journal_entries e
    cross join lateral (select exists (select 1 from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                                        where l.company_id = c and l.entry_id = e.id and a.is_cost_sensitive) as r) i
   where e.company_id = c and e.status <> 'draft';
  return next ok(n > 25 and m >= 4 and m < n, format('jls_02: %s posted entries, %s of them restricted', n, m));
  return next is(k, 0, 'jls_02: the inline rule and the function differ on none');
  return next is(tests.jls_all(tests.cc_u(f, 'ext'), c, null, 7), tests.jls_truth(tests.cc_u(f, 'ext'), c, null), 'jls_02: ... and the list agrees with the policy on them');
  return next is((select count(*)::int from public.journal_entries where status <> 'draft' and draft_lines is not null), 0, 'jls_02: a posted entry holds no draft lines');
  -- the body carries the rule this test repeats, in both places it is used
  return next is((select (length(p.prosrc) - length(replace(p.prosrc, 'l.entry_id = e.id and a.is_cost_sensitive', ''))) / length('l.entry_id = e.id and a.is_cost_sensitive')
                    from pg_proc p where p.proname = 'journal_list'), 2, 'jls_02: the rule is written in two places, the same');
end $$;

create or replace function tests.test_jls_03_rights_and_shape()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); o uuid := tests.cc_u(f, 'owner'); p text; q text := format('select public.journal_list(%L, ', c); v_b uuid;
begin
  return next is(tests.cc_err(tests.cc_u(f, 'cashier'), q || '''{}'')') ->> 'message', 'INSUFFICIENT_PERMISSION', 'jls_03: a cashier: refused');
  return next is(tests.cc_err(tests.cc_u(f, 'other'), q || '''{}'')') ->> 'message', 'NOT_A_MEMBER', 'jls_03: another company''s owner: refused');
  return next is(tests.cc_err(tests.cc_u(f, 'u3'), q || quote_literal(jsonb_build_object('branch_id', f -> 'b')) || ')') ->> 'message', 'NOT_FOUND', 'jls_03: a branch he does not cover: NOT_FOUND');
  select id into v_b from public.branches where company_id = tests.cc_u(f, 'other_c') limit 1;
  return next is(tests.cc_err(o, q || quote_literal(jsonb_build_object('branch_id', v_b)) || ')') ->> 'message', 'NOT_FOUND', 'jls_03: another company''s branch: NOT_FOUND');
  foreach p in array array['[]', '{"branch":"x"}', '{"branch_id":"x"}', '{"branch_id":5}', '{"limit":0}', '{"limit":201}', '{"limit":1.5}', '{"limit":"5"}', '{"before":"x"}',
      '{"before":{"entry_date":"2026-01-01"}}', '{"before":{"entry_date":"2026-13-01","created_at":"2026-01-01T00:00:00Z","id":"00000000-0000-4000-8000-000000000001"}}'] loop
    return next is(tests.cc_err(o, q || quote_literal(p) || ')') ->> 'message', 'VALIDATION_FAILED', 'jls_03: refused: ' || p);
  end loop;
  return next is(tests.cc_err(o, q || '''{"nope":1}'')') #> '{detail,errors}', '[{"field":"nope","code":"unknown"}]'::jsonb, 'jls_03: an unknown key is named');
  return next is(tests.cc_err(o, q || 'null)'), null, 'jls_03: no filters: the first page');
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at) values (gen_random_uuid(), o, 'totp', 'verified', now(), now());
  return next is(tests.cc_err(o, q || '''{}'')') ->> 'message', 'MFA_REQUIRED', 'jls_03: a second factor not given: refused');
  return next ok(not has_function_privilege('anon', 'public.journal_list(uuid, jsonb)', 'execute'), 'jls_03: not for anon');
end $$;

-- a payroll or advance voucher's entry he may not read is not in his list
create or replace function tests.test_jls_04_payroll_entries()
returns setof text language plpgsql as $$
declare r jsonb := tests.po_new('jls04@x.test'); c uuid := tests.tr_k(r, 'company'); v_e uuid; v_u uuid; t jsonb;
begin
  t := tests.psn_advance(r);
  select v.journal_entry_id into v_e from public.vouchers v where v.id = (t ->> 'voucher_id')::uuid;
  perform tests.as_postgres();
  v_u := tests.create_user('jls04b@x.test');
  perform tests.add_member(c, v_u, 'external_accountant');
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
    select c, 'external_accountant', x, false from unnest(array['hr.payroll.view', 'hr.advances.manage']) x;
  t := tests.jls_all(v_u, c, null, 200);
  return next is(t, tests.jls_truth(v_u, c, null), 'jls_04: a member without the payroll permissions: the policy''s rows');
  return next ok(v_e is not null and not t @> jsonb_build_array(jsonb_build_object('id', v_e)), 'jls_04: ... without the advance''s entry');
  return next ok(tests.jls_all(tests.tr_k(r, 'user'), c, null, 200) @> jsonb_build_array(jsonb_build_object('id', v_e)), 'jls_04: ... which the owner sees');
end $$;

-- the page's edge: a day that both halves of a branch's list share, and an older entry of another branch under a page the branch's own entries fill
create or replace function tests.test_jls_05_the_pages_edge()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := tests.cc_u(f, 'c'); o uuid := tests.cc_u(f, 'owner'); b2 uuid; t jsonb; n int; lim int; j jsonb; d date := tests.cc_year('jan1'); r record;
begin
  perform tests.set_claims(o);
  b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}') ->> 'id')::uuid;
  -- of B2 itself: two on the 5th. Of the main branch, with a line on B2: one on the 5th written after them, one on the 2nd
  for r in select * from (values ('own 1', 5, true), ('own 2', 5, true), ('line, same day', 5, false), ('line, older', 2, false)) x(k, day, own) loop
    perform private.post_journal(c, case when r.own then b2 else tests.jv_main(c) end, d + r.day - 1, 'test', gen_random_uuid(), r.k, jsonb_build_array(
      tests.jv_line(tests.rp_acc(c, '5222'), 'debit', 5, jsonb_build_object('branch_id', b2)), tests.jv_line(tests.rp_acc(c, '2122'), 'credit', 5)));
  end loop;
  perform tests.as_postgres();
  -- one transaction gives them all one created_at: set apart, as they are in life
  set constraints public.journal_lines_balanced, public.journal_entries_balanced immediate;
  alter table public.journal_entries disable trigger user;
  update public.journal_entries set created_at = d + case description when 'own 1' then interval '10 days' when 'own 2' then interval '11 days' when 'line, same day' then interval '12 days' else interval '13 days' end
   where company_id = c and description in ('own 1', 'own 2', 'line, same day', 'line, older');
  alter table public.journal_entries enable trigger user;
  set constraints public.journal_lines_balanced, public.journal_entries_balanced deferred;
  t := tests.jls_truth(o, c, b2);
  n := jsonb_array_length(t);
  return next is((select string_agg(e.description, ' > ' order by x.o) from jsonb_array_elements(t) with ordinality x(v, o) join public.journal_entries e on e.id = (x.v ->> 'id')::uuid),
                 'line, same day > own 2 > own 1 > line, older', 'jls_05: the branch''s list, the other branch''s entries among its own');
  for lim in 1 .. n + 1 loop
    return next is(tests.jls_all(o, c, b2, lim), t, format('jls_05: pages of %s: the same list', lim));
    perform tests.as_user(o);
    j := public.journal_list(c, jsonb_build_object('branch_id', b2, 'limit', lim));
    perform tests.as_postgres();
    return next is(j -> 'has_more', to_jsonb(lim < n), format('jls_05: %s of %s: %s', lim, n, case when lim < n then 'there are more' else 'no more is promised' end));
  end loop;
end $$;

-- a member of one branch: the total of an entry shared with another branch is of his own lines alone
create or replace function tests.test_jls_06_the_total_of_his_branches()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); u uuid := tests.create_user('jls06@x.test'); t jsonb; w jsonb; n int;
begin
  perform tests.add_member(c, u, 'accountant', array[(select code from public.branches where id = tests.cc_u(f, 'b'))]);
  t := tests.jls_truth(u, c, null);
  w := tests.jls_truth(tests.cc_u(f, 'owner'), c, tests.cc_u(f, 'b'));
  select count(*) into n from jsonb_array_elements(t) x join jsonb_array_elements(w) y on y -> 'id' = x -> 'id' where x -> 'total' is distinct from y -> 'total';
  return next ok(n >= 12, format('jls_06: (%s entries whose lines are partly another branch''s)', n));
  return next is(tests.jls_all(u, c, null, 200), t, 'jls_06: his totals leave the other branch''s lines out');
  return next is(tests.jls_all(u, c, tests.cc_u(f, 'b'), 3), t, 'jls_06: ... with his branch chosen too');
end $$;

-- a cost draft is its writer's to see only while he is the one who saved it last
create or replace function tests.test_jls_07_a_draft_saved_by_another_since()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); u uuid := tests.cc_u(f, 'ext'); d uuid := tests.cc_u(f, 'own_d'); b text;
begin
  foreach b in array array['b2', 'b'] loop   -- its header's branch, and the branch of one of its lines
    return next ok(tests.jls_all(u, c, tests.cc_u(f, b), 200) @> jsonb_build_array(jsonb_build_object('id', d)), 'jls_07: ' || b || ': he sees the cost draft he saved');
  end loop;
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.journal_save_draft(c, jsonb_build_object('id', d, 'branch_id', f -> 'b2', 'entry_date', tests.cc_year('jan1'),
    'lines', jsonb_build_array(tests.jv_line(tests.cc_u(f, 'cogs'), 'debit', 6), tests.jv_line(tests.cc_u(f, 'cash'), 'credit', 6, jsonb_build_object('branch_id', f ->> 'b')))));
  perform tests.as_postgres();
  return next is((select created_by = u and updated_by = tests.cc_u(f, 'owner') from public.journal_entries where id = d), true, 'jls_07: (the owner wrote another cost into it)');
  foreach b in array array['b2', 'b'] loop
    return next ok(not tests.jls_all(u, c, tests.cc_u(f, b), 200) @> jsonb_build_array(jsonb_build_object('id', d)), 'jls_07: ' || b || ': ... and it is no longer his to see');
    return next is(tests.jls_all(u, c, tests.cc_u(f, b), 2), tests.jls_truth(u, c, tests.cc_u(f, b)), 'jls_07: ' || b || ': ... as the policy says');
  end loop;
end $$;

-- either permission is enough, and neither is not
create or replace function tests.test_jls_08_either_permission()
returns setof text language plpgsql as $$
declare f jsonb := tests.jls_new(); c uuid := tests.cc_u(f, 'c'); u uuid := tests.cc_u(f, 'acc'); x text;
begin
  foreach x in array array['reports.profit.view', 'accounting.journal.post'] loop
    delete from public.company_role_overrides where company_id = c and role_code = 'accountant';
    insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', x, false);
    return next ok(jsonb_array_length(tests.jls_truth(u, c, null)) > 20 and tests.jls_all(u, c, null, 200) = tests.jls_truth(u, c, null), 'jls_08: without ' || x || ': the other one opens the list');
  end loop;
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'reports.profit.view', false);
  return next is(tests.cc_err(u, format('select public.journal_list(%L)', c)) ->> 'message', 'INSUFFICIENT_PERMISSION', 'jls_08: without both: refused');
end $$;

-- a payroll paid from the main branch, with a line on B: hidden in the list of either, and what stands under it is not lost with it
create or replace function tests.test_jls_09_a_payroll_over_two_branches()
returns setof text language plpgsql as $$
declare r jsonb := tests.hrr_slip('jls09@x.test'); c uuid := tests.hrr_k(r, 'company'); b uuid := tests.hrr_k(r, 'b'); u uuid; e uuid; i int; lim int; x uuid;
begin
  perform tests.set_claims(tests.hrr_k(r, 'user'));
  for i in 1 .. 3 loop
    perform private.post_journal(c, tests.hrr_k(r, 'main'), date_trunc('year', (r ->> 'today')::date)::date, 'test', gen_random_uuid(), 'x', jsonb_build_array(
      tests.jv_line(tests.rp_acc(c, '5222'), 'debit', i, jsonb_build_object('branch_id', b)), tests.jv_line(tests.rp_acc(c, '2122'), 'credit', i)));
  end loop;
  perform tests.as_postgres();
  e := (tests.hrr_as(r, 'user', format('public.payroll_run_pay(%L, %L, %L)', c, r ->> 'run', r ->> 'box')) ->> 'journal_entry_id')::uuid;
  perform tests.as_postgres();
  u := tests.create_user('jls09b@x.test');
  perform tests.add_member(c, u, 'external_accountant');
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
    select c, 'external_accountant', p, false from unnest(array['hr.payroll.view', 'hr.advances.manage']) p;
  return next is((select (branch_id = tests.hrr_k(r, 'main')) and exists (select 1 from public.journal_lines l where l.entry_id = e and l.branch_id = b) from public.journal_entries where id = e),
                 true, 'jls_09: (the entry is the main branch''s, with a line on B)');
  return next ok(tests.jls_all(tests.hrr_k(r, 'user'), c, b, 200) @> jsonb_build_array(jsonb_build_object('id', e)), 'jls_09: the owner sees it in B''s list');
  foreach x in array array[null, tests.hrr_k(r, 'main'), b] loop
    return next ok(jsonb_array_length(tests.jls_truth(u, c, x)) >= 3 and not tests.jls_truth(u, c, x) @> jsonb_build_array(jsonb_build_object('id', e)), 'jls_09: (a member without the payroll permissions has other entries, and not this one)');
    foreach lim in array array[1, 2, 200] loop
      return next is(tests.jls_all(u, c, x, lim), tests.jls_truth(u, c, x), format('jls_09: %s, pages of %s: the policy''s rows, to the last', case when x is null then 'all' when x = b then 'B' else 'main' end, lim));
    end loop;
  end loop;
end $$;
