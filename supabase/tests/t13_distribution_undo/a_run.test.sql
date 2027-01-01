-- T013 PR 4a: histories with distributions in them; no test here.
-- ["E", amount, basis, {days back}?] distribute an expense; ["X", k] cancels the claim or the distribution k; ["Q", item, +-qty] a real stock count
create or replace function tests.dsh_do(h jsonb, op jsonb)
returns jsonb language plpgsql as $$
declare r jsonb := h -> 'r'; a text := op ->> 0; v uuid; d jsonb := case when op ->> 0 = 'X' then h -> 'docs' -> (op ->> 1)::int end;
begin
  if a = '-' then null;
  elsif a = 'E' then v := tests.dst_new(r, (h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', (op ->> 1)::numeric), null, op -> 2)));
  elsif a = 'Q' then perform tests.dsh_count(r, (h -> 'x' ->> (op ->> 1)::int)::uuid, (op ->> 2)::numeric);
  elsif a = 'X' and d ->> 'k' = 'E' then perform tests.dst_cancel(r, (d ->> 'id')::uuid);
  else return tests.his_do(h, op); end if;
  return jsonb_set(h, '{docs}', (h -> 'docs') || jsonb_build_array(jsonb_build_object('k', a, 'id', v, 'q', op -> 2, 'i', op -> 1)));
end $$;
create or replace function tests.dsh_run(h jsonb, p_ops jsonb, p_skip int default null)
returns jsonb language plpgsql as $$
declare o record;
begin
  for o in select e, (n - 1)::int as n from jsonb_array_elements(p_ops) with ordinality q(e, n) order by n loop
    if o.n = p_skip or (o.e ->> 0 = 'X' and (o.e ->> 1)::int = p_skip) then h := jsonb_set(h, '{docs}', (h -> 'docs') || '[{}]'::jsonb);
    else h := tests.dsh_do(h, o.e); end if;
  end loop;
  return h;
end $$;
-- a real stock count of one item that finds p_diff more or less than the books say
create or replace function tests.dsh_count(r jsonb, p_item uuid, p_diff numeric)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); n uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  n := (public.stock_count_start(c, tests.tr_k(r, 'w'), jsonb_build_object('item_ids', jsonb_build_array(p_item))) ->> 'id')::uuid;
  perform public.stock_count_record(c, n, jsonb_build_array(jsonb_build_object('item_id', p_item, 'counted_qty', tests.stk_qty(c, p_item) + p_diff)));
  perform public.stock_count_submit(c, n); perform public.stock_count_post(c, n); perform tests.as_postgres();
end $$;
