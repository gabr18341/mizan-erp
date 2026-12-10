-- N6 item 3 (migration 20270113000013): member_clear_pin refuses the caller's own approval PIN; terminal_reinstate refuses a terminal whose branch
-- is not active. Helpers: n5_members.test.sql (tests.n5p_*).

create or replace function tests.test_n6_05_clear_own_pin_and_inactive_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5p_new('n605'); c uuid := tests.n5p_k(r, 'c'); b1 uuid := tests.n5p_k(r, 'b1'); t jsonb; e jsonb;
begin
  -- the owner's own approval PIN: never cleared by members.manage
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.member_set_pin(c, '2468');
  e := tests.n5p_err(format($q$select public.member_clear_pin(%L, %L)$q$, c, r ->> 'o_m'));
  return next is(e ->> 'code' || ':' || (e -> 'detail' -> 'errors')::text, 'VALIDATION_FAILED:[{"code": "self", "field": "member_id"}]',
                 'the owner cannot clear his own approval PIN (member_id/self: change it with the current PIN)');
  perform tests.as_postgres();
  return next ok((select pin_hash from public.company_members where id = tests.n5p_k(r, 'o_m')) is not null, '... it is kept');
  perform tests.set_claims(tests.n5p_k(r, 'bm'));
  perform public.member_set_pin(c, '1357');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.member_clear_pin(c, tests.n5p_k(r, 'bm_m')) ->> 'had_pin', 'true', 'another member''s PIN is still cleared');
  -- fix round 1 (parity): nor his own POS PIN
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.pos_pin_set(c, '9753');
  e := tests.n5p_err(format($q$select public.member_clear_pos_pin(%L, %L)$q$, c, r ->> 'o_m'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"member_id","code":"self"}]'::jsonb, 'nor his own POS PIN (member_clear_pos_pin member_id/self)');
  perform tests.as_postgres();
  return next ok((select pos_pin_hash from public.company_members where id = tests.n5p_k(r, 'o_m')) is not null, '... it is kept');
  -- a revoked terminal of a branch made inactive
  perform tests.set_claims(tests.n5p_k(r, 'cs'));
  t := public.terminal_register(c, b1, 'fp-n605', 'جهاز');
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  perform public.terminal_approve(c, (t ->> 'id')::uuid);
  perform public.terminal_revoke(c, (t ->> 'id')::uuid);
  perform tests.as_postgres();
  update public.branches set is_active = false where id = b1;
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  e := tests.n5p_err(format($q$select public.terminal_reinstate(%L, %L)$q$, c, t ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"inactive"}]'::jsonb, 'reinstating into an inactive branch: branch_id/inactive');
  perform tests.as_postgres();
  return next is((select status from public.pos_terminals where id = (t ->> 'id')::uuid), 'revoked', '... the terminal stays revoked');
  update public.branches set is_active = true where id = b1;
  perform tests.set_claims(tests.n5p_k(r, 'o'));
  return next is(public.terminal_reinstate(c, (t ->> 'id')::uuid) ->> 'status', 'active', 'the branch active again: reinstated');
end $$;
