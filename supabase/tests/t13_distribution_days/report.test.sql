-- T013 PR 4a: the report and the days.   dsw_05 the report as of a day      dsw_06 its filters, pages and totals      dsw_08 no past day goes wrong: random days
create or replace function tests.test_dsw_05_as_of_a_day()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw05@x.test'); c uuid := tests.tr_k(r, 'company'); t date := tests.dd_today(); v uuid := tests.dsr_ship(r, 12); a uuid := tests.dst_exp(r, '5121', 100, t - 10); b uuid := tests.dst_exp(r, '5122', 50, t - 8); d uuid;
begin
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(a, 60, 'value')), jsonb_build_object('distribution_date', t - 5));
  return next is((select string_agg(tests.dst_tot(tests.dst_rep(r, jsonb_build_object('date_to', t - q.n))), ' | ' order by q.n desc) from unnest(array[11, 10, 8, 6, 5, 0]) q(n)), '0 0 0 | 100 0 100 | 150 0 150 | 150 0 150 | 90 0 90 | 90 0 90', 'the day before a distribution it is not there yet');
  perform tests.dst_cancel(r, d); perform tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', c, (select entry_id from public.journal_lines where id = b)));
  return next is((tests.dst_tot(tests.dst_rep(r, jsonb_build_object('date_to', t - 1))), tests.dst_tot(tests.dst_rep(r))), ('90 0 90'::text, '100 0 100'::text), 'cancelled and reversed today: yesterday they stood, today not');
  return next is(tests.dst_tot(tests.dst_rep(r, jsonb_build_object('date_from', t - 9))), '0 0 0', 'from nine days ago: the older expense is not of the span');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(a, 30, 'value')));
  return next is(tests.dst_tot(tests.dst_rep(r, jsonb_build_object('date_from', t - 9))), '0 -30 -30', '... what was taken from it in the span is «other»');
  return next is((select string_agg(coalesce(tests.dst_proof(r, t - f, t - g), '-'), '') from generate_series(0, 12) f, generate_series(0, 12) g where f >= g), repeat('-', 91), 'the proof, for every pair of days');
end $$;

create or replace function tests.test_dsw_06_the_report()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw06@x.test'); c text := r ->> 'company'; t date := tests.dd_today(); i int; z jsonb; q record; a text; one uuid;
begin
  for i in 1 .. 7 loop perform tests.dst_exp(r, case when i % 2 = 0 then '5122' else '5121' end, i * 10, t - i); end loop;
  z := tests.dst_rep(r, '{"limit": 3}');
  return next is((select jsonb_agg(x -> 'remaining') from jsonb_array_elements(z -> 'rows') x), '[10, 20, 30]'::jsonb, 'the newest first');
  return next is((z -> 'count', z -> 'found', tests.dst_tot(z)), ('7'::jsonb, '7'::jsonb, '280 0 280'::text), '... and the totals of all');
  return next is((select jsonb_agg(x -> 'remaining') from jsonb_array_elements(tests.dst_rep(r, '{"limit": 3, "offset": 6}') -> 'rows') x), '[70]'::jsonb, 'the last page');
  return next is((select jsonb_agg(x -> 'remaining') from jsonb_array_elements(tests.dst_rep(r, '{"limit": 2, "order": "oldest"}') -> 'rows') x), '[70, 60]'::jsonb, 'the oldest first');
  z := tests.dst_rep(r, '{"search": "شحن"}');
  return next is((z -> 'count', z -> 'found', jsonb_array_length(z -> 'rows'), tests.dst_tot(z)), ('7'::jsonb, '3'::jsonb, 3, '280 0 280'::text), 'a search by the account''s name: the totals stay of all');
  return next is((tests.dst_rep(r, '{"search": "5121"}') -> 'found', tests.dst_rep(r, '{"search": "%"}') -> 'found', tests.dst_rep(r, jsonb_build_object('search', (select number from public.journal_entries where company_id = c::uuid and source_type = 'manual' order by entry_date limit 1))) -> 'found'), ('4'::jsonb, '0'::jsonb, '1'::jsonb), 'by code, by number; a sign is a sign');
  z := tests.dst_rep(r, jsonb_build_object('account_id', tests.dst_acc(r, '5122')));
  return next is((z -> 'count', tests.dst_tot(z)), ('3'::jsonb, '120 0 120'::text), 'one account: its own totals');
  z := tests.dst_rep(r) -> 'rows' -> 0;
  return next is(z - array['journal_line_id', 'entry_id', 'source_id', 'account_id', 'branch_id', 'number', 'branch'], jsonb_build_object('date', t - 1, 'source_type', 'manual', 'code', '5121', 'name_ar', 'جمارك', 'name_en', 'Customs Duties', 'basis', 'value', 'description', 'مصروف', 'currency', 'SDG', 'amount_currency', 10, 'amount', 10, 'distributed', 0, 'remaining', 10, 'available', 10, 'tax', 0), 'a row');
  -- what cannot be distributed from here is «other»
  perform tests.jv_post(c::uuid, jsonb_build_array(tests.jv_line(tests.dst_acc(r, '5121'), 'debit', 5), tests.jv_line(tests.dst_acc(r, '1111'), 'credit', 5)));
  return next is(tests.dst_tot(tests.dst_rep(r)), '280 5 285', 'a debit of another kind of document is «other»');
  for q in select * from (values ('{"date_from": "x"}', 'date_from/invalid'), ('{"date_to": "2027-02-31"}', 'date_to/invalid'), ('{"account_id": "x"}', 'account_id/invalid'), ('{"order": "big"}', 'order/invalid'), ('{"limit": 0}', 'limit/invalid'), ('{"limit": 201}', 'limit/invalid'), ('{"limit": "ten"}', 'limit/invalid'), ('{"offset": -1}', 'offset/invalid'), ('{"search": 5}', 'search/invalid'), ('{"branch": 1}', 'branch/unknown'), ('[]', 'filters/invalid')) w(f, want) loop
    return next is(tests.lat_errs(tests.dst_call(r, 'user', format('select public.report_unallocated_import_expenses(%L, %L::jsonb)', c, q.f))), 'VALIDATION_FAILED ' || q.want, q.want);
  end loop;
end $$;

-- random documents on random days: no distribution may take its account below zero on its day or a later one; 1144 and 1156 never are; 1141 is not asserted (a sale dated back leaves at today's average)
create or replace function tests.test_dsw_08_random_days()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw08@x.test'); t date := tests.dd_today(); inv uuid[] := '{}'; e uuid[] := '{}'; ds uuid[] := '{}'; i int; k int; v jsonb; n int := 0; no int := 0; bad text; day date; a text; c text;
begin
  perform setseed(0.4);
  for i in 1 .. 12 loop inv := inv || tests.dsr_ship(r, 20, 3); end loop;
  for i in 1 .. 150 loop
    day := t - tests.his_pick0(20); a := (array['e', 'e', 'd', 'd', 'd', 'd', 'x', 'u', 'h', 'r', 'c'])[1 + tests.his_pick0(11)]; c := (array['5121', '5122'])[1 + tests.his_pick0(2)];
    if a = 'e' then e := e || tests.dst_exp(r, c, 10 * (1 + tests.his_pick0(20)), day);
    elsif a = 'h' then perform tests.dst_jv(r, jsonb_build_array(jsonb_build_array('1111', 15), jsonb_build_array(c, -15)), day);
    else
      begin
        if a in ('d', 'u') and cardinality(e) > 0 then
          k := 1 + tests.his_pick0(12);
          v := tests.dst_post(r, tests.dst_pl(inv[k], jsonb_build_array(jsonb_build_array(e[1 + tests.his_pick0(cardinality(e))], case when random() < 0.5 then 10 end, 'value')),
                 case when a = 'u' and cardinality(ds) > 0 then jsonb_build_object('replaces', jsonb_build_object('distribution_id', ds[cardinality(ds)], 'reason', 'x')) else jsonb_build_object('distribution_date', greatest(day, t - tests.his_pick0(9))) end));
          ds := ds || (v ->> 'id')::uuid; n := n + 1; c := (select min(x.code) from private.expense_distribution_sources s join public.journal_lines l on l.id = s.journal_line_id join public.accounts x on x.id = l.account_id where s.distribution_id = (v ->> 'id')::uuid);
          if tests.dst_low(r, c, (v ->> 'distribution_date')::date) < 0 then bad := format('step %s: %s is %s', i, c, tests.dst_low(r, c, (v ->> 'distribution_date')::date)); end if;
        elsif a = 'x' and cardinality(ds) > 0 then perform tests.dst_cancel(r, ds[1 + tests.his_pick0(cardinality(ds))]);
        elsif a = 'r' then perform tests.lat_note(r, inv[1 + tests.his_pick0(12)], '[[1, 1]]', jsonb_build_object('note_date', day));
        elsif a = 'c' then perform tests.clm_new(r, inv[1 + tests.his_pick0(12)], '[[1, 1]]', jsonb_build_object('claim_date', day)); end if;
      exception when sqlstate 'P0001' then perform tests.as_postgres(); no := no + 1;
      end;
    end if;
    if bad is null and (tests.dst_low(r, '1144') < 0 or tests.dst_low(r, '1156') < 0) then bad := format('step %s: 1144 %s, 1156 %s', i, tests.dst_low(r, '1144'), tests.dst_low(r, '1156')); end if;
    bad := coalesce(bad, tests.dst_broken(r)); exit when bad is not null;
  end loop;
  return next is(bad, null, format('%s distributions, %s refusals: no day goes wrong', n, no));
  return next ok(n >= 12, 'enough of them were posted: ' || n);
end $$;
create or replace function tests.his_pick0(n int) returns int language sql volatile as $$ select floor(random() * n)::int $$;
