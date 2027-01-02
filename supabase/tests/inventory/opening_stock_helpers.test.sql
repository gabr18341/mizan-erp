-- The ten helpers of opening_stock.test.sql, moved here unchanged: the groups that use one of them carry this file, not that file's tests (a bundle has a size limit).
-- It is read after opening_stock.test.sql: its tests are plpgsql, so they find these when they run.

-- a company with: items A1 (piece), B1 (piece + carton of 12), T1 (batch-tracked), S1 (a service); {…stk_new…, carton, whcode, a, b, t, s}
create or replace function tests.os_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.stk_new(p_email);
  c uuid := (r ->> 'company')::uuid; u uuid := (r ->> 'user')::uuid; p uuid := (r ->> 'piece')::uuid;
  v_carton uuid; v_a uuid; v_b uuid; v_t uuid; v_s uuid;
begin
  select id into v_carton from public.units where company_id = c and name_ar = 'كرتونة';
  v_a := tests.stk_item(c, u, p, 'A1');
  v_b := (public.item_upsert(c, tests.inv_item('B1', p, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', '[]'::jsonb),
            jsonb_build_object('unit_id', v_carton, 'factor', 12, 'barcodes', '[]'::jsonb))))) ->> 'id')::uuid;
  v_t := tests.stk_item(c, u, p, 'T1', true);
  v_s := (public.item_upsert(c, tests.inv_item('S1', p, jsonb_build_object('kind', 'service'))) ->> 'id')::uuid;
  return r || jsonb_build_object('carton', v_carton, 'a', v_a, 'b', v_b, 't', v_t, 's', v_s,
    'whcode', (select code from public.warehouses where company_id = c and kind = 'normal'));
end $$;

-- one row of the payload
create or replace function tests.os_row(p_wh text, p_item text, p_unit text, p_qty numeric, p_cost numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_code', p_wh, 'item_code', p_item, 'unit', p_unit, 'qty', p_qty, 'unit_cost', p_cost)
         || coalesce(p_extra, '{}'::jsonb) $$;

-- the three rows of the happy path (non-round numbers): 10 x 12.345, 5 cartons (x12) x 30.55, 7.25 x 3.3333 in batch L-7
create or replace function tests.os_rows3(p_wh text)
returns jsonb language sql immutable as $$
  select jsonb_build_array(
    tests.os_row(p_wh, 'A1', 'حبة', 10, 12.345),
    tests.os_row(p_wh, 'B1', 'كرتونة', 5, 30.55),
    tests.os_row(p_wh, 'T1', 'حبة', 7.25, 3.3333, jsonb_build_object('batch_no', 'L-7', 'expiry_date', '2027-06-30'))) $$;

create or replace function tests.os_apply(p_company uuid, p_rows jsonb)
returns jsonb language sql as $$ select public.opening_stock_apply(p_company, p_rows) $$;

-- the number of everything the document writes: moves, balances, batches, headers, journal entries of source 'opening_stock'
create or replace function tests.os_written(p_company uuid)
returns text language sql stable as $$
  select (select count(*) from public.stock_moves where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_balances where company_id = p_company)::text || '/'
      || (select count(*) from public.batches where company_id = p_company)::text || '/'
      || (select count(*) from public.stock_openings where company_id = p_company)::text || '/'
      || (select count(*) from public.journal_entries where company_id = p_company and source_type = 'opening_stock')::text $$;

-- the cost state and the balances of every item of a company, as text (an item that was never moved counts as average 0, no last cost, value 0)
create or replace function tests.os_snap(p_company uuid)
returns text language sql stable as $$
  select coalesce((select string_agg(i.code || ':' || coalesce(ic.avg_cost_base, 0::numeric)::numeric(30,10)::text || ':' || coalesce(ic.last_cost_base::text, '-') || ':' || coalesce(ic.stock_value_base, 0::numeric)::numeric(20,2)::text, ',' order by i.code collate "C")
                     from public.items i left join public.item_costs ic on ic.item_id = i.id where i.company_id = p_company and i.kind = 'stock'), '')
         || '|' ||
         coalesce((select string_agg(w.code || ':' || i.code || ':' || coalesce(b.batch_no, '-') || ':' || sb.qty::text, ',' order by w.code collate "C", i.code collate "C", b.batch_no collate "C")
                     from public.stock_balances sb join public.warehouses w on w.id = sb.warehouse_id join public.items i on i.id = sb.item_id
                     left join public.batches b on b.id = sb.batch_id where sb.company_id = p_company and sb.qty <> 0), '') $$;

-- every plan node on public.stock_moves of a statement (EXPLAIN, with ANALYZE when p_analyze), as a jsonb array (the helper of test 31)
create or replace function tests.os_sm_nodes(p_sql text, p_analyze boolean)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  execute 'explain (format json' || case when p_analyze then ', analyze' else '' end || ') ' || p_sql into v;
  return coalesce((select jsonb_agg(n) from jsonb_path_query(v, 'strict $.** ? (exists (@."Node Type"))') n
                    where n ->> 'Relation Name' = 'stock_moves'), '[]'::jsonb);
end $$;

-- a plan as jsonb (the helper of test 31)
create or replace function tests.os_explain(p_sql text)
returns text language plpgsql as $$
declare v text;
begin
  execute 'explain (format json) ' || p_sql into v;
  return v;
end $$;

-- an opening document of the PREVIOUS fiscal year, written the way opening_stock_apply writes it (now() cannot be moved inside a test,
-- see opening_cross_year.test.sql): that year with 12 open months, one engine 'opening' move per item at 1 January of it (company time),
-- one entry Dr inventory / Cr opening_balance on that date with source 'opening_stock', and the header; returns the document id
create or replace function tests.os_prev_doc(p_company uuid, p_user uuid, p_branch uuid, p_wh uuid, p_items uuid[], p_qty numeric[], p_cost numeric[])
returns uuid language plpgsql as $$
declare
  v_fy uuid := tests.obc_prev_year(p_company); v_date date; v_tz text; v_doc uuid := gen_random_uuid(); v_tot numeric := 0; v_entry uuid; k int;
begin
  select f.start_date into v_date from public.fiscal_years f where f.id = v_fy;
  select co.timezone into v_tz from public.companies co where co.id = p_company;
  perform tests.set_claims(p_user);
  for k in 1 .. cardinality(p_items) loop
    v_tot := v_tot + (private.apply_stock_move(p_company, p_branch, p_wh, p_items[k], null, p_qty[k], p_cost[k], 'opening', 'opening_stock',
                        v_doc, null, v_date::timestamp at time zone v_tz) ->> 'cost_amount')::numeric;
  end loop;
  v_entry := private.post_journal(p_company, p_branch, v_date, 'opening_stock', v_doc, 'المخزون الافتتاحي', jsonb_build_array(
      jsonb_build_object('account_key', 'inventory', 'branch_id', p_branch, 'debit', v_tot),
      jsonb_build_object('account_key', 'opening_balance', 'branch_id', p_branch, 'credit', v_tot)));
  perform tests.as_postgres();
  insert into public.stock_openings (id, company_id, entry_date, row_count, rows_hash, branch_ids, journal_entry_id, created_by)
  values (v_doc, p_company, v_date, cardinality(p_items), md5(v_doc::text), array[p_branch], v_entry, p_user);
  return v_doc;
end $$;

-- the balance of an account (by system key) in the posted journals up to a date
create or replace function tests.os_bal(p_company uuid, p_key text, p_upto date)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.system_key = p_key and l.entry_date <= p_upto $$;
