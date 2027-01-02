-- T013 PR 5b: the same answers as short texts, and their refusals; no test here. Apart from a_helpers, for the random histories need none of it and their bundle is near its limit.
create or replace function tests.ico_err(r jsonb, p_inv uuid, p_user text default 'user') returns jsonb language plpgsql as $$ begin return tests.dst_call(r, p_user, format('select public.report_import_costs(%L, %L)', r ->> 'company', p_inv)); end $$;
create or replace function tests.ixe_err(r jsonb, p_filters jsonb, p_user text default 'user') returns jsonb language plpgsql as $$ begin return tests.dst_call(r, p_user, format('select public.report_import_expenses(%L, %L::jsonb)', r ->> 'company', p_filters)); end $$;
-- the foot of a sheet, what is not 0: «key amount, ...»; one line of it: goods, expenses, left by a claim, total, units kept, one unit
create or replace function tests.ico_sums(v jsonb) returns text language sql immutable as $$
  select string_agg(k || ' ' || trim_scale((v -> 'sums' ->> k)::numeric), ', ' order by o) from unnest(array['goods', 'extra', 'distributed', 'all', 'kept', 'on_the_way', 'claims_open', 'claims_accepted', 'claims_refused', 'lost', 'credit', 'returned', 'cents']) with ordinality u(k, o) where (v -> 'sums' ->> k)::numeric <> 0 $$;
create or replace function tests.ico_line(v jsonb, p_no int) returns text language sql immutable as $$
  select concat_ws(' ', trim_scale((l ->> 'goods')::numeric), trim_scale((l ->> 'extra')::numeric + (select coalesce(sum((s ->> 'amount')::numeric), 0) from jsonb_array_elements(l -> 'shares') s) + (l ->> 'from_lost')::numeric),
    trim_scale((l ->> 'claimed')::numeric), trim_scale((l ->> 'total')::numeric), l ->> 'kept', coalesce(l ->> 'unit_cost', '-')) from jsonb_array_elements(v -> 'lines') l where (l ->> 'line_no')::int = p_no $$;
-- the changes of value of a card: source, undo, amount on stock, average before and after; null when the key is absent
create or replace function tests.ico_ch(v jsonb) returns text language sql immutable as $$ select string_agg(format('%s%s %s: %s -> %s', x ->> 'source_type', case when (x ->> 'undo')::boolean then ' undone' else '' end, trim_scale((x ->> 'amount')::numeric), trim_scale(round((x ->> 'avg_before')::numeric, 4)), trim_scale(round((x ->> 'avg_after')::numeric, 4))), ' | ' order by o)
  from jsonb_array_elements(v -> 'value_changes') with ordinality u(x, o) $$;
