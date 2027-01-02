-- T013 PR 5b: helpers of the tests of the cost sheet, the report of import expenses, the late cost in item profitability and the changes of value on the item card (t13_import_cost); no test here.
create or replace function tests.ico(r jsonb, p_inv uuid, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_import_costs(tests.tr_k(r, 'company'), p_inv); perform tests.as_postgres(); return v; end $$;
create or replace function tests.ico_err(r jsonb, p_inv uuid, p_user text default 'user') returns jsonb language plpgsql as $$ begin return tests.dst_call(r, p_user, format('select public.report_import_costs(%L, %L)', r ->> 'company', p_inv)); end $$;
create or replace function tests.ixe(r jsonb, p_filters jsonb default '{}', p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_import_expenses(tests.tr_k(r, 'company'), p_filters); perform tests.as_postgres(); return v; end $$;
create or replace function tests.ixe_err(r jsonb, p_filters jsonb, p_user text default 'user') returns jsonb language plpgsql as $$ begin return tests.dst_call(r, p_user, format('select public.report_import_expenses(%L, %L::jsonb)', r ->> 'company', p_filters)); end $$;
create or replace function tests.ico_prof(r jsonb, p_filters jsonb default '{}', p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_item_profitability(tests.tr_k(r, 'company'), jsonb_build_object('from', tests.dd_today() - 60, 'to', tests.dd_today()) || p_filters); perform tests.as_postgres(); return v; end $$;
create or replace function tests.ico_card(r jsonb, p_item uuid, p_filters jsonb default '{}', p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.report_item_card(tests.tr_k(r, 'company'), jsonb_build_object('item_id', p_item, 'from', tests.dd_today() - 60, 'to', tests.dd_today()) || p_filters); perform tests.as_postgres(); return v; end $$;
-- the foot of a sheet, what is not 0: «key amount, ...»; one line of it: goods, expenses, left by a claim, total, units kept, one unit
create or replace function tests.ico_sums(v jsonb) returns text language sql immutable as $$
  select string_agg(k || ' ' || trim_scale((v -> 'sums' ->> k)::numeric), ', ' order by o) from unnest(array['goods', 'extra', 'distributed', 'all', 'kept', 'on_the_way', 'claims_open', 'claims_accepted', 'claims_refused', 'lost', 'credit', 'returned', 'cents']) with ordinality u(k, o) where (v -> 'sums' ->> k)::numeric <> 0 $$;
create or replace function tests.ico_line(v jsonb, p_no int) returns text language sql immutable as $$
  select concat_ws(' ', trim_scale((l ->> 'goods')::numeric), trim_scale((l ->> 'extra')::numeric + (select coalesce(sum((s ->> 'amount')::numeric), 0) from jsonb_array_elements(l -> 'shares') s) + (l ->> 'from_lost')::numeric),
    trim_scale((l ->> 'claimed')::numeric), trim_scale((l ->> 'total')::numeric), l ->> 'kept', coalesce(l ->> 'unit_cost', '-')) from jsonb_array_elements(v -> 'lines') l where (l ->> 'line_no')::int = p_no $$;
-- an item in the answer of item profitability: quantity, cost, late cost; the totals: cost, late cost («-»: the key is absent)
create or replace function tests.ico_p(v jsonb, p_item uuid) returns text language sql immutable as $$ select concat_ws(' ', trim_scale((x ->> 'qty')::numeric), trim_scale((x ->> 'cost')::numeric), coalesce(trim_scale((x ->> 'late_cost')::numeric)::text, '-')) from jsonb_array_elements(v -> 'rows') x where x ->> 'key' = p_item::text $$;
create or replace function tests.ico_pt(v jsonb) returns text language sql immutable as $$ select concat_ws(' ', trim_scale((v #>> '{totals,cost}')::numeric), coalesce(trim_scale((v #>> '{totals,late_cost}')::numeric)::text, '-')) $$;
-- the changes of value of a card: source, undo, amount on stock, average before and after; null when the key is absent
create or replace function tests.ico_ch(v jsonb) returns text language sql immutable as $$ select string_agg(format('%s%s %s: %s -> %s', x ->> 'source_type', case when (x ->> 'undo')::boolean then ' undone' else '' end, trim_scale((x ->> 'amount')::numeric), trim_scale(round((x ->> 'avg_before')::numeric, 4)), trim_scale(round((x ->> 'avg_after')::numeric, 4))), ' | ' order by o)
  from jsonb_array_elements(v -> 'value_changes') with ordinality u(x, o) $$;

-- SHEET = LEDGER: every entry of the invoice, its notes, distributions, claims, their answers and its returns, each reversal with its original. p_v: another answer than the function's (a planted one)
create or replace function tests.ico_broken(r jsonb, p_inv uuid, p_v jsonb default null)
returns text language plpgsql as $$
declare v jsonb := coalesce(p_v, tests.ico(r, p_inv)); s jsonb := v -> 'sums'; c uuid := tests.tr_k(r, 'company'); z record; w text; cred boolean;
begin
  perform tests.as_postgres();
  cred := exists (select 1 from public.purchase_returns x where x.original_invoice_id = p_inv and x.kind = 'price_credit');
  with doc as (select p_inv as id union all select id from public.receipt_notes where invoice_id = p_inv union all select id from private.expense_distributions where invoice_id = p_inv union all select id from public.purchase_claims where invoice_id = p_inv
      union all select x.id from public.purchase_claim_settlements x join public.purchase_claims k on k.id = x.claim_id where k.invoice_id = p_inv union all select id from public.purchase_returns where original_invoice_id = p_inv),
  l as (select coalesce(m.source_type, e.source_type) as t, case when x.id is not null then x.kind end as kind, case when a.id = i.transit_account_id then '1144' when a.system_key = 'supplier_claims' then '1156' when a.system_key = 'inventory_loss' then '5113' when a.system_key = 'rounding' then '5515'
               when a.system_key in ('inventory', 'cogs') then 'goods' end as acc, l.debit - l.credit as d
          from public.journal_entries e left join public.journal_entries m on m.id = e.reversal_of join public.journal_lines l on l.entry_id = e.id join public.accounts a on a.id = l.account_id join public.purchase_invoices i on i.id = p_inv
          left join public.purchase_returns x on x.id = coalesce(m.source_id, e.source_id) where e.company_id = c and coalesce(m.source_id, e.source_id) in (select id from doc))
  select coalesce(sum(d) filter (where acc = '1144'), 0) as way, coalesce(sum(d) filter (where acc = '1156'), 0) as open, - coalesce(sum(d) filter (where acc = '1156' and t = 'purchase_return'), 0) as yes, - coalesce(sum(d) filter (where acc = '1156' and t = 'purchase_claim_loss'), 0) as no,
         coalesce(sum(d) filter (where acc = '5113'), 0) as lost, coalesce(sum(d) filter (where acc = '5515' and t = 'purchase_claim'), 0) as cents,
         coalesce(sum(d) filter (where acc = 'goods' and t in ('receipt_note', 'receipt_note_adjust', 'expense_distribution', 'expense_distribution_adjust', 'purchase_claim', 'purchase_claim_adjust')), 0) as goods into z from l;
  select string_agg(format('%s: the sheet %s, the ledger %s', q.k, q.a, q.b), '; ') into w from (values ('on_the_way', (s ->> 'on_the_way')::numeric, z.way), ('open', (s ->> 'claims_open')::numeric, z.open), ('accepted', (s ->> 'claims_accepted')::numeric, z.yes),
      ('refused', (s ->> 'claims_refused')::numeric, z.no), ('lost', (s ->> 'lost')::numeric, z.lost), ('cents', case when cred then z.cents else (s ->> 'cents')::numeric end, z.cents),
      ('goods', case when cred then z.goods else (s ->> 'kept')::numeric - (s ->> 'on_the_way')::numeric + (s ->> 'returned')::numeric end, z.goods)) q(k, a, b) where q.a is distinct from q.b;
  if w is not null then return w; end if;
  if (s ->> 'all')::numeric <> (s ->> 'goods')::numeric + (s ->> 'extra')::numeric + (s ->> 'distributed')::numeric or (s ->> 'all')::numeric <> (s ->> 'kept')::numeric + (s ->> 'claims_open')::numeric + (s ->> 'claims_accepted')::numeric + (s ->> 'lost')::numeric
      + (s ->> 'credit')::numeric + (s ->> 'returned')::numeric + (s ->> 'cents')::numeric then return 'the foot does not add up: ' || s::text; end if;
  if exists (select 1 from jsonb_each_text(s) q(k, a) where q.a::numeric < 0 and q.k <> 'cents') then return 'below zero: ' || s::text; end if;
  if (select coalesce(sum((k ->> 'amount')::numeric), 0) from jsonb_array_elements(v -> 'kinds') k) <> (s ->> 'distributed')::numeric then return 'the kinds and their sum'; end if;
  if (select (sum((l ->> 'goods')::numeric), sum((l ->> 'extra')::numeric), sum((l ->> 'total')::numeric), sum((l ->> 'on_the_way')::numeric), - sum((l ->> 'credit')::numeric), - sum((l ->> 'left')::numeric)) from jsonb_array_elements(v -> 'lines') l)
     is distinct from ((s ->> 'goods')::numeric, (s ->> 'extra')::numeric, (s ->> 'kept')::numeric, (s ->> 'on_the_way')::numeric, (s ->> 'credit')::numeric, (s ->> 'returned')::numeric) then return 'the lines and the foot'; end if;
  select 'line ' || (l ->> 'line_no') || ': ' || l::text into w from jsonb_array_elements(v -> 'lines') l cross join lateral (select coalesce(sum((h ->> 'amount')::numeric), 0) as h from jsonb_array_elements(l -> 'shares') h) h
    where (l ->> 'total')::numeric <> (l ->> 'goods')::numeric + (l ->> 'extra')::numeric + h.h + (l ->> 'from_lost')::numeric + (l ->> 'claimed')::numeric + (l ->> 'credit')::numeric + (l ->> 'left')::numeric
       or greatest((l ->> 'claimed')::numeric, (l ->> 'credit')::numeric, (l ->> 'left')::numeric) > 0 or ((l ->> 'left')::numeric <> 0 and (l ->> 'returned')::numeric = 0) or ((l ->> 'claimed')::numeric <> 0 and (l ->> 'short')::numeric = 0)
       or (l ->> 'kept')::numeric <> (l ->> 'ordered')::numeric - (l ->> 'short')::numeric - (l ->> 'returned')::numeric or (l ->> 'open')::numeric <> (l ->> 'ordered')::numeric - (l ->> 'short')::numeric - (l ->> 'received')::numeric
       or (l ->> 'unit_cost')::numeric is distinct from round((l ->> 'total')::numeric / nullif((l ->> 'kept')::numeric, 0), 4) limit 1;
  return w;
end $$;
-- the report of import expenses: for three spans its «remaining» is that of report_unallocated_import_expenses; each grouping and the rows add up to the totals; open and distributed are all
create or replace function tests.ixe_broken(r jsonb)
returns text language plpgsql as $$
declare t date := tests.dd_today(); z record; v jsonb; g text; b jsonb; w jsonb;
begin
  for z in select * from (values (null::date, t), (t - 3, t), (null, t - 1)) q(a, b) loop
    b := jsonb_strip_nulls(jsonb_build_object('date_from', z.a, 'date_to', z.b, 'limit', 200));
    foreach g in array array['kind', 'supplier', 'invoice', 'month'] loop
      v := tests.ixe(r, b || jsonb_build_object('group_by', g));
      if (v #>> '{totals,remaining}')::numeric <> (tests.dst_rep(r, b) ->> 'remaining')::numeric then return format('%s .. %s: remaining %s, not %s', z.a, z.b, v #>> '{totals,remaining}', tests.dst_rep(r, b) ->> 'remaining'); end if;
      foreach w in array array[v -> 'groups'] || case when (v #>> '{totals,count}')::int <= 200 then array[v -> 'rows'] else '{}' end loop
        if (select row(coalesce(sum((x ->> 'amount')::numeric), 0), coalesce(sum((x ->> 'distributed')::numeric), 0), coalesce(sum((x ->> 'remaining')::numeric), 0))::text from jsonb_array_elements(w) x)
           <> row((v #>> '{totals,amount}')::numeric, (v #>> '{totals,distributed}')::numeric, (v #>> '{totals,remaining}')::numeric)::text then return format('by %s, %s .. %s: %s against %s', g, z.a, z.b, w, v -> 'totals'); end if;
      end loop;
      if exists (select 1 from jsonb_array_elements(v -> 'rows') x where (x ->> 'distributed')::numeric <> (select coalesce(sum((i ->> 'amount')::numeric), 0) from jsonb_array_elements(x -> 'invoices') i)) then return 'a row and its shipments'; end if;
    end loop;
    if (select sum((tests.ixe(r, b || jsonb_build_object('state', s)) #>> '{totals,amount}')::numeric) from unnest(array['open', 'distributed']) s) <> (v #>> '{totals,amount}')::numeric then return 'open and distributed are not all'; end if;
  end loop;
  return null;
end $$;
