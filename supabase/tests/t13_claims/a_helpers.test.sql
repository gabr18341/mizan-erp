-- T013 PR 3: helpers of the tests of claims, of the value functions and of returns on a purchase received later (t13_claims, t13_later_returns, t13_value); no test here. (The files are read in
-- the order of their names: this one before those that use it.)
-- ---------------------------------------------------------------- the RPCs
-- a claim's payload: [[invoice line number, quantity, {more keys}?], ...], missing unless it says otherwise
create or replace function tests.clm_pl(p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv,
    'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', tests.rcp_line(p_inv, (e ->> 0)::int), 'qty', e -> 1, 'reason', 'missing') || coalesce(e -> 2, '{}'::jsonb) order by o) from jsonb_array_elements(p_lines) with ordinality q(e, o))) || p_extra;
end $$;
create or replace function tests.clm_post(r jsonb, p_claim jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.purchase_claim_post(tests.tr_k(r, 'company'), p_claim); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_err(r jsonb, p_claim jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.purchase_claim_post(%L, %L::jsonb)', r ->> 'company', p_claim)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_new(r jsonb, p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$ begin return (tests.clm_post(r, tests.clm_pl(p_inv, p_lines, p_extra)) ->> 'id')::uuid; end $$;
-- a settlement's payload; the amount null = all that is open
create or replace function tests.clm_spl(p_claim uuid, p_outcome text, p_amount numeric default null, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$ select jsonb_build_object('request_id', gen_random_uuid(), 'claim_id', p_claim, 'outcome', p_outcome) || case when p_amount is null then '{}'::jsonb else jsonb_build_object('amount', p_amount) end || p_extra $$;
create or replace function tests.clm_settle(r jsonb, p_settle jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.purchase_claim_settle(tests.tr_k(r, 'company'), p_settle); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_serr(r jsonb, p_settle jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.purchase_claim_settle(%L, %L::jsonb)', r ->> 'company', p_settle)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_cancel(r jsonb, p_claim uuid, p_user text default 'user', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.purchase_claim_cancel(tests.tr_k(r, 'company'), p_claim, 'وصلت البضاعة', p_req); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_cerr(r jsonb, p_claim uuid, p_user text default 'user', p_reason text default 'وصلت البضاعة', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.purchase_claim_cancel(%L, %L, %L, %L)', r ->> 'company', p_claim, p_reason, p_req)); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_scancel(r jsonb, p_settlement uuid, p_user text default 'user', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.purchase_claim_settlement_cancel(tests.tr_k(r, 'company'), p_settlement, 'وافق المورد', p_req); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_scerr(r jsonb, p_settlement uuid, p_user text default 'user', p_reason text default 'وافق المورد', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.purchase_claim_settlement_cancel(%L, %L, %L, %L)', r ->> 'company', p_settlement, p_reason, p_req)); perform tests.as_postgres(); return v; end $$;

-- purchase_return_post; its refusal
create or replace function tests.clm_ret(r jsonb, p_return jsonb, p_user text default 'user', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := public.purchase_return_post(tests.tr_k(r, 'company'), p_return, p_req); perform tests.as_postgres(); return v; end $$;
create or replace function tests.clm_rerr(r jsonb, p_return jsonb, p_user text default 'user', p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$ declare v jsonb; begin perform tests.as_user(tests.tr_k(r, p_user)); v := tests.inv_err(format('select public.purchase_return_post(%L, %L::jsonb, %L)', r ->> 'company', p_return, p_req)); perform tests.as_postgres(); return v; end $$;
-- a return's payload: [[invoice line number, quantity, {more keys}?], ...]
create or replace function tests.clm_rl(p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return jsonb_build_object('invoice_id', p_inv, 'lines', (select jsonb_agg(jsonb_build_object('original_line_id', tests.rcp_line(p_inv, (e ->> 0)::int), 'qty', e -> 1) || coalesce(e -> 2, '{}'::jsonb) order by o) from jsonb_array_elements(p_lines) with ordinality q(e, o))) || p_extra;
end $$;

-- the lines of ONE entry: code:debit:credit[:currency amount], in their order
create or replace function tests.clm_entry(p_entry uuid)
returns text language sql stable as $$
  select string_agg(a.code || ':' || l.debit::numeric(20, 2) || ':' || l.credit::numeric(20, 2) || case when l.currency <> 'SDG' then ':' || l.currency || ' ' || l.amount_currency::numeric(20, 2) else '' end, ',' order by l.line_no)
    from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = p_entry $$;
create or replace function tests.clm_bal(r jsonb, p_key text) returns numeric language sql stable as $$ select trim_scale(tests.stk_key_balance(tests.tr_k(r, 'company'), p_key)) $$;
-- the room of an invoice, as a price credit of an impossible sum is told it
create or replace function tests.clm_room(r jsonb, p_inv uuid)
returns numeric language plpgsql as $$
declare v jsonb := tests.clm_rerr(r, jsonb_build_object('invoice_id', p_inv, 'kind', 'price_credit', 'amount', 900000000));
begin perform tests.as_postgres(); return trim_scale((v #>> '{detail,errors,0,max}')::numeric); end $$;

-- ---------------------------------------------------------------- the invariants of the design (§4.6): lat_broken, which stands for 1, 2, 3, 6, 8 and 9, and those of PR 3
create or replace function tests.clm_broken(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v text;
begin
  v := tests.lat_broken(r);
  if v is not null then return v; end if;
  if tests.stk_key_balance(c, 'supplier_claims') <> (select coalesce(sum(open_base), 0) from public.purchase_claims where company_id = c and status = 'open') then return '4: 1156 ' || tests.stk_key_balance(c, 'supplier_claims'); end if;
  if exists (select 1 from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = c and a.system_key = 'supplier_claims' and (l.party_id is not null or l.currency <> 'SDG')) then return '4: a party on 1156'; end if;
  if exists (select 1 from public.purchase_line_receipts x where x.company_id = c and x.short_qty <> coalesce((select sum(l.base_qty) from public.purchase_claim_lines l join public.purchase_claims k on k.id = l.claim_id where l.invoice_line_id = x.line_id and k.status <> 'cancelled'), 0)) then return '1: short and the claims'; end if;
  -- the figures of a claim = its lines; what is open = the claim less its settlements that stand; its lines never give more than they have
  if exists (select 1 from public.purchase_claims k where k.company_id = c and ((k.goods_amount, k.tax_amount) <> (select sum(net), sum(tax_amount) from public.purchase_claim_lines where claim_id = k.id)
              or (k.status <> 'cancelled' and k.goods_amount + k.freight_amount > 0 and (k.open_amount, k.open_tax, k.open_base, k.open_freight) <> (select k.goods_amount + k.freight_amount - coalesce(sum(amount), 0), k.tax_amount - coalesce(sum(tax_amount), 0), k.amount_base - coalesce(sum(amount_base), 0), k.freight_amount - coalesce(sum(freight_amount), 0)
                                                                                                                       from public.purchase_claim_settlements s where s.claim_id = k.id and s.status = 'posted')))) then return '7: a claim and its parts'; end if;
  if exists (select 1 from public.purchase_claims k where k.company_id = c and k.freight_amount <> case when k.includes_expenses then (select round(sum(l.expense_base) / k.exchange_rate, 2) from public.purchase_claim_lines l where l.claim_id = k.id) else 0 end) then return '7: a claim and its freight'; end if;
  if exists (select 1 from public.purchase_claim_settlements s where s.company_id = c and ((s.amount - s.freight_amount, s.tax_amount) <> (select sum((y ->> 'net')::numeric), sum((y ->> 'tax')::numeric) from jsonb_array_elements(s.line_shares) y))) then return '7: a settlement and its lines'; end if;
  if exists (select 1 from public.purchase_returns x join public.purchase_claim_settlements s on s.id = x.claim_settlement_id where x.company_id = c and x.freight_amount <> s.freight_amount) then return '7: a credit note and its freight'; end if;
  if exists (select 1 from public.purchase_claim_lines l join public.purchase_claims k on k.id = l.claim_id cross join lateral (select coalesce(sum((y ->> 'net')::numeric), 0) as n, coalesce(sum((y ->> 'tax')::numeric), 0) as t
               from public.purchase_claim_settlements s cross join lateral jsonb_array_elements(s.line_shares) y where s.claim_id = k.id and s.status = 'posted' and y ->> 'claim_line_id' = l.id::text) q
              where l.company_id = c and (q.n > l.net or q.t > l.tax_amount or (k.status = 'settled' and k.goods_amount > 0 and (q.n, q.t) <> (l.net, l.tax_amount)))) then return '7: a line of a claim gave too much'; end if;
  -- what a document shared adds up, line by line and item by item; each undo is of the whole
  if exists (select 1 from public.purchase_cost_spreads s where s.company_id = c group by s.source_type, s.source_id, s.undo
              having (sum(s.received_amount), sum(s.cogs_amount)) <> (select coalesce(sum(h.received_amount), 0), coalesce(sum(h.cogs_amount), 0) from public.item_value_shifts h where (h.source_type, h.source_id, h.undo) = (s.source_type, s.source_id, s.undo))) then return '7: the lines and the items of a spread'; end if;
  if exists (select 1 from public.purchase_cost_spreads u join public.purchase_cost_spreads s on (s.source_type, s.source_id, s.line_id) = (u.source_type, u.source_id, u.line_id) and not s.undo where u.company_id = c and u.undo and u.amount <> - s.amount) then return '7: an undo of a part'; end if;
  if exists (select 1 from public.purchase_claims k where k.company_id = c and (k.status = 'cancelled') <> exists (select 1 from public.purchase_cost_spreads s where s.source_id = k.id and s.undo) and exists (select 1 from public.purchase_cost_spreads s where s.source_id = k.id)) then return '7: a cancelled claim and its trace'; end if;
  -- returns, credits and claims never above the invoice; all of it when no unit is held any more
  select '10: ' || i.number || ' ' || q.used || ' of ' || i.total into v
    from public.purchase_invoices i cross join lateral (
      select coalesce((select sum(x.total) from public.purchase_returns x where x.original_invoice_id = i.id and x.kind in ('goods', 'price_credit')), 0)
             + coalesce((select sum(k.goods_amount + k.tax_amount) from public.purchase_claims k where k.invoice_id = i.id and k.status <> 'cancelled'), 0) as used,
             (select sum(x.open_qty + x.received_qty) - coalesce((select sum(b.base_qty) from public.purchase_return_lines b join public.purchase_line_receipts y on y.line_id = b.original_line_id where y.invoice_id = i.id), 0)
                from public.purchase_line_receipts x where x.invoice_id = i.id) as held) q
   where i.company_id = c and i.receipt_mode = 'later' and i.status = 'posted' and (q.used > i.total or (q.held = 0 and q.used <> i.total)) limit 1;
  if v is not null then return v; end if;
  -- the supplier's account = what the documents say he is owed
  select '5: ' || s.name || ' ' || q.led || ' <> ' || q.doc into v from public.suppliers s cross join lateral (
      select coalesce((select sum(case when l.credit > 0 then l.amount_currency else - l.amount_currency end) from public.journal_lines l where l.company_id = c and l.party_type = 'supplier' and l.party_id = s.id), 0) as led,
             coalesce((select sum(p.amount) from public.document_payments p join public.purchase_invoices i on i.id = p.document_id where p.document_type = 'purchase_invoice' and p.method = 'credit' and i.supplier_id = s.id and i.status = 'posted'), 0)
             - coalesce((select sum(p.amount) from public.document_payments p join public.purchase_returns x on x.id = p.document_id where p.document_type = 'purchase_return' and x.supplier_id = s.id and x.status = 'posted'), 0)
             + coalesce((select sum(b.amount + b.tax_amount) from public.purchase_expenses b where b.supplier_id = s.id and b.status = 'posted'), 0) as doc) q
   where s.company_id = c and q.led <> q.doc and not exists (select 1 from public.vouchers v where v.company_id = c and v.party_id = s.id) limit 1;
  return v;
end $$;

-- ---------------------------------------------------------------- a history: one purchase received later, and what a shop does around it
-- h = {r, inv, x: [item, ..], the balances before it, docs: [{k, id, q, i}, ..]}. p_lines [[item number, quantity, price], ..]; p_stock [quantity, price] of the first item, older
create or replace function tests.his_new(r jsonb, p_lines jsonb, p_carriage numeric, p_stock jsonb default null, p_items int default 1)
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); x jsonb := '[]'::jsonb; i int; v uuid; b jsonb;
begin
  for i in 1 .. p_items loop x := x || to_jsonb(tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'H' || left(md5(random()::text || clock_timestamp()::text), 12))); end loop;
  perform tests.as_postgres();
  b := jsonb_build_object('r', r, 'x', x, 'docs', '[]'::jsonb, 'c0', tests.clm_bal(r, 'cogs'), 'l0', tests.clm_bal(r, 'inventory_loss'), 't0', tests.clm_bal(r, 'purchases_in_transit'), 'g0', tests.clm_bal(r, 'goods_in_transit'));
  if p_stock is not null then perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), (x ->> 0)::uuid, (p_stock ->> 0)::numeric, (p_stock ->> 1)::numeric); end if;
  v := tests.lat_buy(r, (select jsonb_agg(tests.pin_l((x ->> (l ->> 0)::int)::uuid, (l ->> 1)::numeric, (l ->> 2)::numeric) order by n) from jsonb_array_elements(p_lines) with ordinality q(l, n)),
         case when p_carriage > 0 then jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', p_carriage, 'paid_by', 'supplier'))) else '{}'::jsonb end);
  return b || jsonb_build_object('inv', v);
end $$;
-- a posted sale of one item, all on credit, handed over at once or later; and the goods (or the rest not handed over yet) back on the customer's balance
create or replace function tests.his_sell(r jsonb, p_item uuid, p_q numeric, p_mode text)
returns uuid language plpgsql as $$
declare v jsonb;
begin
  v := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(p_item, p_q, 500)), jsonb_build_array(tests.sinv_p('credit', p_q * 500)), jsonb_build_object('customer_id', r ->> 'cc', 'delivery_mode', p_mode))));
  perform tests.as_postgres();
  return (v ->> 'id')::uuid;
end $$;
create or replace function tests.his_back(r jsonb, p_inv uuid, p_q numeric, p_rest boolean)
returns void language plpgsql as $$
begin
  perform tests.sret_post(r, 'user', tests.sret_pl(p_inv, jsonb_build_array(tests.sret_l(tests.sret_lid(p_inv), p_q)), jsonb_build_array(tests.sinv_p('credit', p_q * 500)), case when p_rest then '{"undelivered": true}'::jsonb else '{}'::jsonb end));
  perform tests.as_postgres();
end $$;
-- one document: ["R", line, qty, ..] receive (one note), ["S"|"U"|"W"|"T", item, qty] sell, sell undelivered, write off, send by our own truck, ["B", item, qty, price] buy elsewhere,
-- ["C", line, qty, ..] claim, ["P", line, qty] back to our supplier, ["D", amount] price credit, ["N", item, +-qty] count; of an earlier document k (from 0): ["X", k] cancel the claim,
-- ["G", k, qty] the goods come back (of a sale, a reservation, a write-off), ["K", k] cancel the purchase, ["V", k] reverse the note, ["I", k] the truck arrives
create or replace function tests.his_do(h jsonb, op jsonb)
returns jsonb language plpgsql as $$
declare r jsonb := h -> 'r'; c uuid := tests.tr_k(r, 'company'); a text := op ->> 0; v uuid; d jsonb; k jsonb; it uuid; q numeric; inv uuid := (h ->> 'inv')::uuid; pairs jsonb;
begin
  if a in ('S', 'U', 'W', 'T', 'B', 'N') then it := (h -> 'x' ->> (op ->> 1)::int)::uuid; q := (op ->> 2)::numeric; end if;
  if a in ('R', 'C') then select jsonb_agg(jsonb_build_array(op -> g, op -> (g + 1)) order by g) into pairs from generate_series(1, jsonb_array_length(op) - 2, 2) g; end if;
  if a in ('X', 'G', 'K', 'V', 'I') then d := h -> 'docs' -> (op ->> 1)::int; end if;
  case a
    when 'R' then v := tests.lat_note(r, inv, pairs);
    when 'C' then v := tests.clm_new(r, inv, pairs);
    when 'X' then perform tests.clm_cancel(r, (d ->> 'id')::uuid);
    when 'V' then perform tests.lat_rev(r, (d ->> 'id')::uuid);
    when 'S' then v := tests.his_sell(r, it, q, 'immediate');
    when 'U' then v := tests.his_sell(r, it, q, 'later');
    when 'W' then v := (tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(it, tests.tr_k(r, 'piece'), q)))) ->> 'id')::uuid;
    when 'B' then v := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(it, q, (op ->> 3)::numeric)))) ->> 'id')::uuid;
    when 'K' then perform tests.pin_cancel(r, 'user', (d ->> 'id')::uuid);
    when 'T' then v := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(it, tests.tr_k(r, 'piece'), q))); perform public.stock_transfer_send(c, v);
    when 'I' then perform tests.dd_recv(r, 'user', (d ->> 'id')::uuid, jsonb_build_array(tests.tr_rl((d ->> 'id')::uuid, 1, (d ->> 'q')::numeric)));
    when 'G' then
      if d ->> 'k' = 'W' then perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_adjustment_reverse(c, (d ->> 'id')::uuid, 'وُجدت');
      else perform tests.his_back(r, (d ->> 'id')::uuid, (op ->> 2)::numeric, d ->> 'k' = 'U'); end if;
    when 'P' then v := (tests.clm_ret(r, jsonb_build_object('invoice_id', inv, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', tests.rcp_line(inv, (op ->> 1)::int), 'qty', op -> 2)))) ->> 'id')::uuid;
    when 'D' then v := (tests.clm_ret(r, jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', op -> 1)) ->> 'id')::uuid;
    when 'N' then perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), it, q, null, null, 'count_adjust');
  end case;
  perform tests.as_postgres();
  return jsonb_set(h, '{docs}', (h -> 'docs') || jsonb_build_array(jsonb_build_object('k', a, 'id', v, 'q', q, 'i', op -> 1)));
end $$;
-- the whole history, without the document p_skip and its cancel when one is named (a document keeps its number)
create or replace function tests.his_run(h jsonb, p_ops jsonb, p_skip int default null)
returns jsonb language plpgsql as $$
declare o record;
begin
  for o in select e, (n - 1)::int as n from jsonb_array_elements(p_ops) with ordinality q(e, n) order by n loop
    if o.n = p_skip or (o.e ->> 0 = 'X' and (o.e ->> 1)::int = p_skip) then h := jsonb_set(h, '{docs}', (h -> 'docs') || '[{}]'::jsonb);
    else h := tests.his_do(h, o.e); end if;
  end loop;
  return h;
end $$;
-- «stock / 5111» of the first item (what is in our own truck is ours) and what the history moved
create or replace function tests.his_fig(h jsonb)
returns text language sql stable as $$
  select trim_scale(k.stock_value_base + tests.clm_bal(h -> 'r', 'goods_in_transit') - (h ->> 'g0')::numeric) || ' / ' || trim_scale(tests.clm_bal(h -> 'r', 'cogs') - (h ->> 'c0')::numeric) from public.item_costs k where k.item_id = (h -> 'x' ->> 0)::uuid $$;
create or replace function tests.his_1144(h jsonb) returns numeric language sql stable as $$ select trim_scale(tests.clm_bal(h -> 'r', 'purchases_in_transit') - (h ->> 't0')::numeric) $$;
-- the company of histories: rcp_new, stock never below zero, a customer whose limit is never met
create or replace function tests.his_co(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.rcp_new(p_email); c uuid := tests.tr_k(r, 'company');
begin
  perform tests.as_postgres();
  perform tests.stk_neg_off(c, 'false'); perform tests.as_postgres();
  update public.customers set credit_limit = 1000000000 where id = tests.tr_k(r, 'cc');
  return r;
end $$;
-- the whole of what a refusal must leave as it was: lat_print and the tables of claims
create or replace function tests.clm_print(r jsonb)
returns text language plpgsql as $$
declare t text; o text := tests.lat_print(r); v text;
begin
  foreach t in array array['purchase_claims', 'purchase_claim_lines', 'purchase_claim_settlements', 'purchase_cost_spreads', 'item_value_shifts', 'purchase_return_lines', 'document_payments', 'vouchers'] loop
    execute format('select count(*) || md5(coalesce(string_agg(x::text, '','' order by x::text), '''')) from public.%I x where company_id = $1', t) into v using tests.tr_k(r, 'company');
    o := o || ' ' || t || ':' || v;
  end loop;
  return o;
end $$;
