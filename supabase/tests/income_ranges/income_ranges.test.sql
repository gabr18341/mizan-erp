-- Migration 20270122000011 (T8-3): public.report_income_ranges gives, for each range, what report_income_statement gives.
-- Helpers: accounting/reports.test.sql (tests.rp_*), accounting/cost_confidentiality.test.sql (tests.cc_*).

-- the three figures of the statement itself, as one range of the answer
create or replace function tests.irg_one(p_c uuid, p_from text, p_to text, p_branches jsonb default null)
returns jsonb language plpgsql as $$
declare t jsonb := public.report_income_statement(p_c, jsonb_strip_nulls(jsonb_build_object('from', p_from, 'to', p_to, 'branch_ids', p_branches))) -> 'totals';
begin
  return jsonb_build_object('from', p_from, 'to', p_to, 'revenue', t -> 'revenue', 'expense', t -> 'expense', 'net_income', t -> 'net_income');
end $$;

create or replace function tests.test_irg_01_equal_to_the_statement()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.rp_fixture('irg1@x.test'); c uuid := (f ->> 'company')::uuid; y int := (f ->> 'y')::int; v_u uuid; m uuid;
  rs jsonb; b jsonb; j jsonb; w jsonb;
begin
  select jsonb_agg(jsonb_build_object('from', make_date(y, n, 1), 'to', (make_date(y, n, 1) + interval '1 month - 1 day')::date) order by n)
    into rs from generate_series(1, 10) n;
  rs := rs || jsonb_build_array(jsonb_build_object('from', tests.rp_d(y, 1, 1), 'to', tests.rp_d(y, 12, 31)),
                                jsonb_build_object('from', tests.rp_d(y, 6, 16), 'to', tests.rp_d(y, 6, 16)));
  foreach b in array array[null::jsonb, jsonb_build_array(f ->> 'b1'), jsonb_build_array(f ->> 'b2'), jsonb_build_array(f ->> 'b1', f ->> 'b2')] loop
    j := public.report_income_ranges(c, jsonb_strip_nulls(jsonb_build_object('ranges', rs, 'branch_ids', b)));
    select jsonb_agg(tests.irg_one(c, x ->> 'from', x ->> 'to', b) order by n) into w from jsonb_array_elements(rs) with ordinality z(x, n);
    return next is(j -> 'ranges', w, 'irg_01: twelve ranges, in order, each the statement''s own figures: ' || coalesce(b::text, 'every branch'));
  end loop;
  return next is(j #> '{ranges,10,net_income}', '33100'::jsonb, 'irg_01: ... and the year is the known 33,100');
  -- a member of one branch: that branch's figures, whatever he asks
  perform tests.as_postgres();
  v_u := tests.create_user('irg1b@x.test');
  m := tests.add_member(c, v_u, 'branch_manager', array['B2']);
  perform tests.set_claims(v_u);
  j := public.report_income_ranges(c, jsonb_build_object('ranges', jsonb_build_array(rs -> 10)));
  return next is(j #> '{ranges,0}', tests.irg_one(c, tests.rp_d(y, 1, 1), tests.rp_d(y, 12, 31)), 'irg_01: a member of one branch: his branch''s');
  return next is(j #> '{ranges,0,net_income}', '17600'::jsonb, 'irg_01: ... 17,600');
  j := public.report_income_ranges(c, jsonb_build_object('ranges', jsonb_build_array(rs -> 10), 'branch_ids', jsonb_build_array(f ->> 'b1')));
  return next is(j #> '{ranges,0,revenue}', '0'::jsonb, 'irg_01: ... and nothing of a branch he does not cover, as the statement');
end $$;

create or replace function tests.test_irg_02_rights()
returns setof text language plpgsql as $$
declare f jsonb := tests.cc_new(); c uuid := tests.cc_u(f, 'c'); q text; j jsonb; d1 date := tests.cc_year('jan1'); d2 date := tests.cc_year('dec31'); v_e jsonb;
begin
  q := format('select public.report_income_ranges(%L, %L)', c, jsonb_build_object('ranges', jsonb_build_array(
         jsonb_build_object('from', d1, 'to', d1), jsonb_build_object('from', d2, 'to', d2))));
  j := tests.cc_rpc(tests.cc_u(f, 'ext'), q);
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.report_income_statement(%L, %L)', c, jsonb_build_object('from', d2, 'to', d2))),
                 tests.cc_restricted_err(), 'irg_02: the statement refuses a day that holds a cost he may not see');
  return next is(j #> '{ranges,1}', jsonb_build_object('from', d2, 'to', d2, 'restricted', true), 'irg_02: ... the range says restricted and no figure');
  return next is(j #> '{ranges,0,revenue}', '200'::jsonb, 'irg_02: ... and the other day stands');
  return next is(tests.cc_err(tests.cc_u(f, 'cashier'), q) ->> 'message', 'INSUFFICIENT_PERMISSION', 'irg_02: a cashier: refused');
  return next is(tests.cc_err(tests.cc_u(f, 'other'), q) ->> 'message', 'NOT_A_MEMBER', 'irg_02: another company''s owner: refused');
  insert into auth.mfa_factors (id, user_id, factor_type, status, created_at, updated_at)
    values (gen_random_uuid(), tests.cc_u(f, 'owner'), 'totp', 'verified', now(), now());
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), q) ->> 'message', 'MFA_REQUIRED', 'irg_02: a second factor not given: refused');
  return next ok(not has_function_privilege('anon', 'public.report_income_ranges(uuid, jsonb)', 'execute'), 'irg_02: not for anon');
end $$;

create or replace function tests.test_irg_03_shape_and_allowance()
returns setof text language plpgsql as $$
declare f jsonb := tests.cc_new(false); c uuid := tests.cc_u(f, 'c'); o uuid := tests.cc_u(f, 'owner'); p text; k int; ok1 jsonb := '{"from":"2026-01-01","to":"2026-01-31"}';
begin
  foreach p in array array['{}', '[]', '{"ranges":[]}', '{"ranges":{}}', '{"ranges":[1]}', '{"ranges":[{"from":"2026-01-01"}]}', '{"ranges":[{"from":"x","to":"2026-01-01"}]}',
    '{"ranges":[{"from":"2026-02-01","to":"2026-01-01"}]}', '{"ranges":[{"from":"2026-01-01","to":"2026-01-02"}],"level":1}',
    jsonb_build_object('ranges', (select jsonb_agg(ok1) from generate_series(1, 13)))::text] loop
    return next is(tests.cc_err(o, format('select public.report_income_ranges(%L, %L)', c, p)) ->> 'message', 'VALIDATION_FAILED', 'irg_03: refused: ' || left(p, 60));
  end loop;
  -- its own allowance
  perform tests.as_postgres();
  return next is((select max_hits || '/' || window_seconds from private.rate_limit_rules where scope = 'rpc:report_income_ranges'), '30/60', 'irg_03: thirty a minute');
  delete from private.rate_hits;
  perform set_config('request.method', 'POST', true), set_config('request.path', '/rpc/report_income_ranges', true);
  perform tests.set_claims(o);
  for k in 1..30 loop perform private.check_request(); end loop;
  return next throws_ok('select private.check_request()', 'PT429', 'RATE_LIMITED', 'irg_03: the thirty-first is refused');
  perform set_config('request.path', '/rpc/report_income_statement', true);
  return next lives_ok('select private.check_request()', 'irg_03: ... and the report''s own allowance is untouched');
  return next is((select provolatile::text from pg_proc where proname = 'report_income_ranges'), 'v', 'irg_03: volatile, or nothing would be counted');
  perform set_config('request.method', '', true), set_config('request.path', '', true);
end $$;
