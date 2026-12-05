-- T003 Task 7 (round 2, owner redesign O15 / O16): stock write-offs, migration 20261218000010: stock_adjustment_save_draft / _cancel / _post / _reverse.
-- draft -> posted -> reversed; a draft can be cancelled; a posted write-off is corrected by a SEPARATE reversal document. Posting and reversing are
-- approvals (maker-checker): the approver holds inventory.adjust, covers the warehouse's branch and is not a maker; the role owner may approve his own
-- (self_approved in the audit). The drafting permission is inventory.transfer (the permission of stock_transfer_save_draft; a storekeeper holds it).
-- Uses tests.tr_* (transfers.test.sql), tests.stk_* (stock_engine.test.sql), tests.inv_err / inv_item (catalog.test.sql), tests.ib_lines (interbranch.test.sql),
-- tests.cn_bulk / cn_sqlerr (counts.test.sql); every helper is created before any test runs; the helpers here are plpgsql so the file loads before the
-- functions exist (RED run).
--
-- Numbers (non round on purpose). A1 in W (tests.tr_stock_a): 7 x 12.3456 + 5.5 x 20.1234: Q 12.5, V 197.10, A 15.768; 2.5 of it cost round(2.5 x 15.768, 2) = 39.42.
-- T1 (batches): 5 x 3.3333 = 16.67 (A 3.334); 3 of it cost round(3 x 3.334, 2) = 10.00. B1 (carton = 12): 30 x 2.0333 + 18.5 x 2.7777: Q 48.5, V 112.39,
-- A 2.3173195876; one carton costs 27.81 and then 2.5 pieces cost 5.79.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.ad_pl(r jsonb, p_wh text, p_reason text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_id', r ->> p_wh, 'reason', p_reason, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

-- a line {item_id, unit_id, qty}
create or replace function tests.ad_l(p_item uuid, p_unit uuid, p_qty numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'unit_id', p_unit, 'qty', p_qty) || coalesce(p_extra, '{}'::jsonb) $$;

-- save a draft as a user key (stays that user); returns the id
create or replace function tests.ad_draft(r jsonb, p_user text, p_payload jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return (public.stock_adjustment_save_draft(tests.tr_k(r, 'company'), p_payload) ->> 'id')::uuid;
end $$;

create or replace function tests.ad_derr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_adjustment_save_draft(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

-- the current version of a draft (what the approver saw); every own-session post passes it unless a test names another approval
create or replace function tests.ad_ver(p_id uuid)
returns int language plpgsql as $$
declare v int;
begin
  perform tests.as_postgres();
  select version into v from public.stock_adjustments where id = p_id;
  return v;
end $$;

create or replace function tests.ad_postd(r jsonb, p_user text, p_id uuid, p_approval jsonb default null, p_req uuid default null)
returns jsonb language plpgsql as $$
declare v_a jsonb := coalesce(p_approval, jsonb_build_object('version', tests.ad_ver(p_id)));
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_adjustment_post(tests.tr_k(r, 'company'), p_id, v_a, p_req);
end $$;

create or replace function tests.ad_perr(r jsonb, p_user text, p_id uuid, p_approval jsonb default null, p_req uuid default null)
returns jsonb language plpgsql as $$
declare v_a jsonb := coalesce(p_approval, jsonb_build_object('version', tests.ad_ver(p_id)));
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L, %L::jsonb, %L::uuid)$q$, tests.tr_k(r, 'company'), p_id, v_a, p_req));
end $$;

create or replace function tests.ad_rev(r jsonb, p_user text, p_id uuid, p_reason text, p_approval jsonb default null, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_adjustment_reverse(tests.tr_k(r, 'company'), p_id, p_reason, p_approval, p_req);
end $$;

create or replace function tests.ad_rerr(r jsonb, p_user text, p_id uuid, p_reason text, p_approval jsonb default null, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_adjustment_reverse(%L, %L, %L, %L::jsonb, %L::uuid)$q$, tests.tr_k(r, 'company'), p_id, p_reason, p_approval, p_req));
end $$;

-- draft by the storekeeper, post by the manager (a different member holding inventory.adjust): the post result
create or replace function tests.ad_do(r jsonb, p_payload jsonb, p_drafter text default 'km_u', p_poster text default 'mgr_u')
returns jsonb language plpgsql as $$
declare v_id uuid := tests.ad_draft(r, p_drafter, p_payload);
begin
  return tests.ad_postd(r, p_poster, v_id);
end $$;

-- a token bound to a write-off: requested by a user, issued by an approver member with his PIN. Reason 'post' (the default) is the token a PIN
-- dialog requests for the version it DISPLAYS: context reason 'post-v<n>', n = p_version or the draft's current version (R38); 'post-legacy' is the old
-- unversioned reason 'post'; any other reason ('reverse') goes in as it is
create or replace function tests.ad_token(p_company uuid, p_requester uuid, p_approver_member uuid, p_pin text, p_doc uuid, p_reason text default 'post', p_version int default null)
returns text language plpgsql as $$
declare v_t text; v_r text := p_reason;
begin
  if p_reason = 'post' then v_r := 'post-v' || coalesce(p_version, tests.ad_ver(p_doc));
  elsif p_reason = 'post-legacy' then v_r := 'post';
  end if;
  perform tests.as_user(p_requester);
  v_t := public.approval_request_v2(p_company, p_approver_member, p_pin, 'inventory.adjust',
           jsonb_build_object('type', 'stock_write_off', 'id', p_doc, 'reason', v_r)) ->> 'approval_token';
  return v_t;
end $$;

create or replace function tests.ad_entry(p_company uuid, p_doc uuid, p_source text default 'stock_adjustment')
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_postgres();
  select e.id into v from public.journal_entries e where e.company_id = p_company and e.source_type = p_source and e.source_id = p_doc;
  return v;
end $$;

create or replace function tests.ad_count(p_company uuid)
returns int language plpgsql as $$
declare v int;
begin
  perform tests.as_postgres();
  select count(*)::int into v from public.stock_adjustments where company_id = p_company;
  return v;
end $$;

create or replace function tests.ad_status(p_id uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select status into v from public.stock_adjustments where id = p_id;
  return v;
end $$;

create or replace function tests.ad_codes(p_result jsonb)
returns text language sql immutable as
$$ select coalesce(string_agg(w ->> 'code', ',' order by w ->> 'code' collate "C"), '') from jsonb_array_elements(coalesce(p_result -> 'warnings', '[]'::jsonb)) w $$;

-- the new_data of the audit event of a document
create or replace function tests.ad_audit(p_company uuid, p_action text, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_postgres();
  select new_data into v from audit.log where company_id = p_company and action = p_action and record_id = p_id order by occurred_at desc, id desc limit 1;
  return v;
end $$;

-- true when any leaf of the json is a number equal to one of the amounts (or the exact text of one): structural, so a uuid or a timestamp can never match
create or replace function tests.ad_has_amount(p jsonb, p_amounts numeric[])
returns boolean language sql immutable as $$
  select exists (select 1 from jsonb_path_query(coalesce(p, 'null'::jsonb), '$.**') v
                  where (jsonb_typeof(v) = 'number' and (v #>> '{}')::numeric = any (p_amounts))
                     or (jsonb_typeof(v) = 'string' and (v #>> '{}') ~ '^-?[0-9]+(\.[0-9]+)?$' and (v #>> '{}')::numeric = any (p_amounts))) $$;

-- the money of a posted write-off (or reversal): the engine's cost_amounts of its moves against the lines of its entry
create or replace function tests.ad_money(p_company uuid, p_doc uuid, p_source text default 'stock_adjustment')
returns jsonb language plpgsql as $$
declare v_e uuid := tests.ad_entry(p_company, p_doc, p_source);
begin
  perform tests.as_postgres();
  return jsonb_build_object(
    'moves', (select count(*) from public.stock_moves m where m.company_id = p_company and m.source_type = p_source and m.source_id = p_doc),
    'engine', (select coalesce(abs(sum(k.cost_amount)), 0) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id
                where m.company_id = p_company and m.source_type = p_source and m.source_id = p_doc),
    'loss', (select coalesce(sum(l.debit + l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory_loss'),
    'inv', (select coalesce(sum(l.debit + l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory'),
    'lines', (select count(*) from public.journal_lines l where l.entry_id = v_e));
end $$;

-- ------------------------------------------------------------------ 01 the plan's example through draft and post
create or replace function tests.test_adj_01_plan_example()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't');
  w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); v_b uuid; d jsonb; res jsonb; x uuid; v_e uuid; v_ev jsonb;
begin
  v_b := tests.stk_batch(c, t, 'EXP1', tests.jv_today() - 10);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_b);
  perform tests.tr_stock_a(r);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  d := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(
         tests.ad_l(t, p, 3, jsonb_build_object('batch_id', v_b, 'note', 'منتهية')),
         tests.ad_l(a, p, 2.5, jsonb_build_object('reason', 'damaged')))));
  x := (d ->> 'id')::uuid;
  return next is(d ->> 'status', 'draft', 'a storekeeper saves a draft (inventory.transfer + the warehouse''s branch)');
  return next ok(d ->> 'number' ~ '^ADJ-MAIN-[0-9]{6}$', '... numbered ADJ-MAIN-nnnnnn');
  return next is((d ->> 'created')::boolean, true, '... created');
  return next is(jsonb_array_length(d -> 'lines'), 2, '... with its two lines');
  return next is(tests.tr_bal(c, w, t, v_b), 5::numeric, 'a draft moves no stock');
  return next is(tests.ad_entry(c, x), null::uuid, '... and posts no entry');
  return next is((select count(*)::int from public.stock_moves where source_id = x), 0, '... no move');
  res := tests.ad_postd(r, 'mgr_u', x);
  return next is(res ->> 'status', 'posted', 'posted by a manager (another member holding inventory.adjust)');
  return next is(res ->> 'number', d ->> 'number', '... the same number');
  return next is(res ->> 'reason', 'expired', '... the document reason');
  return next is(tests.ad_codes(res), '', 'no warning: an expired batch leaves through a write-off without EXPIRED_BATCH (warn policy), and stock was enough');
  return next is(tests.tr_bal(c, w, t, v_b), 2::numeric, 'the batch balance is 5 - 3 = 2');
  return next is(tests.tr_bal(c, w, a), 10::numeric, 'A1 balance is 12.5 - 2.5 = 10');
  v_e := tests.ad_entry(c, x);
  return next is(res ->> 'entry_id', v_e::text, 'the result names the entry');
  return next is(tests.ib_lines(v_e), '5113:D:49.42:MAIN 1141:C:49.42:MAIN', 'ONE aggregated entry: Dr inventory_loss 5113 / Cr inventory 1141 = 39.42 + 10.00');
  return next is(tests.stk_value(c), 164.35::numeric, 'the stock value: T1 6.67 + A1 157.68');
  return next is(tests.ad_money(c, x), jsonb_build_object('moves', 2, 'engine', 49.42, 'loss', 49.42, 'inv', 49.42, 'lines', 2),
                 'two write_off moves; the entry carries exactly the engine''s cost_amounts');
  perform tests.as_postgres();
  return next is((select string_agg(m.move_type || ':' || m.qty::text, ',' order by m.qty) from public.stock_moves m where m.source_type = 'stock_adjustment' and m.source_id = x),
                 'write_off:-3.000000,write_off:-2.500000', 'the moves are write_off, outbound, in base units');
  return next is((select count(*)::int from public.stock_moves m where m.source_type = 'stock_adjustment' and m.source_id = x
                    and m.source_line_id in (select l.id from public.stock_adjustment_lines l where l.adjustment_id = x)), 2, '... and refer to their document lines');
  return next is((select string_agg(l.line_no || ':' || l.reason || ':' || l.base_qty::text || ':' || coalesce(l.note, '-'), ',' order by l.line_no) from public.stock_adjustment_lines l where l.adjustment_id = x),
                 '1:expired:3.000000:منتهية,2:damaged:2.500000:-', 'the stored lines carry the effective reason of each line');
  return next is((select string_agg(k.cost_amount::text, ',' order by k.cost_amount) from public.stock_adjustment_line_costs k where k.adjustment_id = x), '10.00,39.42',
                 'the cost of each line is stored in the cost table (exactly the engine''s amount)');
  return next is((select status || ':' || kind || ':' || reason || ':' || branch_id::text from public.stock_adjustments where id = x), 'posted:write_off:expired:' || tests.tr_k(r, 'main')::text,
                 'the stored header: posted, a write-off, the reason, the warehouse''s branch');
  v_ev := tests.ad_audit(c, 'stock_adjustment_post', x);
  return next is(v_ev ->> 'self_approved', 'false', 'the audit event: not self approved');
  return next is(v_ev ->> 'approved_by_member', tests.tr_k(r, 'mgr_m')::text, '... the approver (a member)');
  return next is(v_ev -> 'made_by_users', jsonb_build_array(tests.tr_k(r, 'km_u')), '... and the makers (the storekeeper who drafted)');
  return query select * from tests.stk_ties(c, 'plan example: ');
end $$;

-- ------------------------------------------------------------------ 02 draft validation: every error code, nothing written
create or replace function tests.test_adj_02_draft_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); v_b uuid; v_s uuid; e jsonb; v_w text; x uuid;
begin
  v_b := tests.stk_batch(c, t, 'B-1', tests.jv_today() + 30);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_b);
  perform tests.tr_stock_a(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('SRV1', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(t, p, 1))));
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'batch_id', 'code', 'BATCH_REQUIRED')))),
                 'a tracked item without a batch: BATCH_REQUIRED on batch_id');
  e := tests.ad_derr(r, 'km_u', '[]'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"adjustment","code":"invalid"}]'::jsonb, 'a payload that is not an object');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'no lines: lines/invalid');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', (select jsonb_agg(tests.ad_l(a, p, 0.001)) from generate_series(1, 201))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"too_many_lines","max":200}]'::jsonb, '201 lines: too_many_lines {max: 200}, before any work');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), '{"foo":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"foo","code":"unknown"}]'::jsonb, 'an unknown key: foo/unknown');
  e := tests.ad_derr(r, 'km_u', jsonb_build_object('warehouse_id', w, 'lines', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"required"}]'::jsonb, 'no reason: reason/required');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'stolen', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a reason outside the list: reason/invalid');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), '{"note":12}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"note","code":"invalid"}]'::jsonb, 'a note that is not text: note/invalid');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), '{"id":"zz"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"id","code":"invalid"}]'::jsonb, 'an id that is not a uuid: id/invalid');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('id', gen_random_uuid())));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown draft id: NOT_FOUND');
  e := tests.ad_derr(r, 'km_u', jsonb_build_object('reason', 'lost', 'lines', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"required"}]'::jsonb, 'no warehouse: warehouse_id/required');
  e := tests.ad_derr(r, 'km_u', jsonb_build_object('warehouse_id', 'abc', 'reason', 'lost', 'lines', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"invalid"}]'::jsonb, 'a warehouse id that is not a uuid: warehouse_id/invalid');
  e := tests.ad_derr(r, 'km_u', jsonb_build_object('warehouse_id', gen_random_uuid(), 'reason', 'lost', 'lines', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'an unknown warehouse: warehouse_id/not_found');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'transit', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"transit"}]'::jsonb, 'the transit warehouse: warehouse_id/transit');
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = tests.tr_k(r, 'w2');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w2', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"inactive"}]'::jsonb, 'an inactive warehouse: warehouse_id/inactive');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = tests.tr_k(r, 'w2');
  v_w := tests.tr_written(c);
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(
         tests.ad_l(a, p, 0),                                                                   -- 1 qty
         tests.ad_l(t, p, 1),                                                                   -- 2 batch required
         tests.ad_l(a, p, 1, jsonb_build_object('batch_id', v_b)),                              -- 3 not tracked
         tests.ad_l(t, p, 1, jsonb_build_object('batch_id', gen_random_uuid())),                -- 4 batch not found
         tests.ad_l(a, k, 1),                                                                   -- 5 the unit is not the item's
         tests.ad_l(v_s, p, 1),                                                                 -- 6 a service
         tests.ad_l(gen_random_uuid(), p, 1),                                                   -- 7 unknown item
         tests.ad_l(a, p, 1, jsonb_build_object('reason', 'zzz')),                              -- 8 bad line reason
         tests.ad_l(a, p, 1, jsonb_build_object('foo', 1)),                                     -- 9 unknown key
         tests.ad_l(a, p, 1.1234567),                                                           -- 10 seven decimals
         tests.ad_l(a, p, -1),                                                                  -- 11 negative
         jsonb_build_object('unit_id', p, 'qty', 1),                                            -- 12 no item
         jsonb_build_object('item_id', a, 'qty', 1),                                            -- 13 no unit: the base unit (valid)
         jsonb_build_object('item_id', a, 'unit_id', p),                                        -- 14 no qty
         tests.ad_l(a, p, 1, jsonb_build_object('note', 5)),                                    -- 15 note
         '5'::jsonb,                                                                            -- 16 not an object
         tests.ad_l(a, p, 1, jsonb_build_object('reason', 'other')),                            -- 17 other needs a note
         tests.ad_l(a, p, 1, jsonb_build_object('reason', 'other', 'note', '  ')))));           -- 18 a blank note is no note
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(
    jsonb_build_object('line', 1, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 2, 'field', 'batch_id', 'code', 'BATCH_REQUIRED'),
    jsonb_build_object('line', 3, 'field', 'batch_id', 'code', 'not_tracked'),
    jsonb_build_object('line', 4, 'field', 'batch_id', 'code', 'not_found'),
    jsonb_build_object('line', 5, 'field', 'unit_id', 'code', 'not_found'),
    jsonb_build_object('line', 6, 'field', 'item_id', 'code', 'not_stock'),
    jsonb_build_object('line', 7, 'field', 'item_id', 'code', 'not_found'),
    jsonb_build_object('line', 8, 'field', 'reason', 'code', 'invalid'),
    jsonb_build_object('line', 9, 'field', 'foo', 'code', 'unknown'),
    jsonb_build_object('line', 10, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 11, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 12, 'field', 'item_id', 'code', 'required'),
    jsonb_build_object('line', 14, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 15, 'field', 'note', 'code', 'invalid'),
    jsonb_build_object('line', 16, 'field', 'line', 'code', 'invalid'),
    jsonb_build_object('line', 17, 'field', 'note', 'code', 'required'),
    jsonb_build_object('line', 18, 'field', 'note', 'code', 'required')), 'every line error with its line number and code (unit_id is optional: the base unit)');
  return next is(tests.tr_written(c), v_w, '... nothing written by any refused draft');
  -- the document note counts for a line of reason other
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.ad_l(a, p, 1)), '{"note":"سبب آخر"}'::jsonb));
  return next ok(x is not null, 'the document note satisfies reason other');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"note","code":"required"}]'::jsonb, 'reason other with no note anywhere: note/required on the line');
  -- no unit: the base unit
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 2))));
  perform tests.as_postgres();
  return next is((select l.unit_id::text || ':' || l.factor::text || ':' || l.base_qty::text from public.stock_adjustment_lines l where l.adjustment_id = x), p::text || ':1.000000:2.000000',
                 'a line without a unit takes the item''s base unit (factor 1)');
  return next is(tests.ad_count(c), 2, 'only the two valid drafts exist');
  return query select * from tests.stk_ties(c, 'validation: ');
end $$;

-- ------------------------------------------------------------------ 03 authorization and branch scope
create or replace function tests.test_adj_03_authorization_and_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); wb uuid := tests.tr_k(r, 'wb');
  p uuid := tests.tr_k(r, 'piece'); e jsonb; v_w text; v_u uuid; v_m uuid; res jsonb; v_pl jsonb; x uuid;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 5, 2.5);
  v_pl := tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)));
  v_w := tests.tr_written(c);
  e := tests.ad_derr(r, 'cash_u', v_pl);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.transfer')), 'a cashier cannot draft (the drafting permission is inventory.transfer)');
  e := tests.ad_derr(r, 'cash_u', '[]'::jsonb);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... the permission first, even for a broken payload');
  e := tests.ad_derr(r, 'kb_u', v_pl);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of branch B cannot draft a write-off of a MAIN warehouse');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  x := tests.ad_draft(r, 'km_u', v_pl);
  return next ok(x is not null, 'the storekeeper of MAIN drafts (inventory.transfer, no inventory.adjust, no cost view)');
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'cash_u', x);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot post');
  e := tests.ad_perr(r, 'kb_u', x);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of B cannot post a MAIN write-off');
  e := tests.ad_perr(r, 'user', gen_random_uuid());
  return next is(e ->> 'code', 'NOT_FOUND', 'post of an unknown draft: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_adjustment_cancel(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'cancel of an unknown document: NOT_FOUND');
  -- a manager of branch B only
  perform tests.as_postgres();
  v_u := tests.create_user('mb.adj03@x.test'); v_m := tests.add_member(c, v_u, 'branch_manager', array['B']);
  v_w := tests.tr_written(c);
  perform tests.as_user(v_u);
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of branch B cannot post a MAIN write-off');
  e := tests.inv_err(format($q$select public.stock_adjustment_cancel(%L, %L)$q$, c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor cancel it');
  e := tests.inv_err(format($q$select public.stock_adjustment_save_draft(%L, %L::jsonb)$q$, c, v_pl || jsonb_build_object('id', x)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor edit it');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  res := tests.ad_do(r, tests.ad_pl(r, 'wb', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2))), 'kb_u', 'mgr_u');
  return next is(res ->> 'number', 'ADJ-B-000001', 'a branch B draft posted by an all-branches manager (numbered with the branch code B)');
  return next is(tests.tr_bal(c, wb, a), 3::numeric, '... 5 - 2');
  -- not a member, anonymous
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('stranger.adj03@x.test'));
  e := tests.inv_err(format($q$select public.stock_adjustment_save_draft(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger: NOT_A_MEMBER');
  perform tests.as_anon();
  e := tests.inv_err(format($q$select public.stock_adjustment_save_draft(%L, %L::jsonb)$q$, c, v_pl));
  return next ok(e::text like '%permission denied%', 'anon cannot execute it');
  perform tests.as_postgres();
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'authenticated', true);
  e := tests.inv_err(format($q$select public.stock_adjustment_save_draft(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'NOT_AUTHENTICATED', 'no session: NOT_AUTHENTICATED');
  -- a suspended storekeeper
  perform tests.as_postgres();
  update public.company_members set status = 'suspended' where company_id = c and user_id = tests.tr_k(r, 'km_u');
  e := tests.ad_derr(r, 'km_u', v_pl);
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a suspended member: NOT_A_MEMBER');
  -- the subscription in read-only mode
  perform tests.as_postgres();
  update public.companies set trial_ends_at = now() - interval '4 days' where id = c;
  v_w := tests.tr_written(c);
  e := tests.ad_derr(r, 'user', v_pl);
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', 'a company in read-only mode: SUBSCRIPTION_READ_ONLY (draft)');
  e := tests.ad_perr(r, 'user', x);
  return next is(e ->> 'code', 'SUBSCRIPTION_READ_ONLY', '... (post)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return query select * from tests.stk_ties(c, 'authorization: ');
end $$;

-- ------------------------------------------------------------------ 04 units: converted to the base unit on the server
create or replace function tests.test_adj_04_units()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj04@x.test'); c uuid := tests.tr_k(r, 'company'); b uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); res jsonb; x uuid; e jsonb;
begin
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.tr_stock(r, 'w', 'bi', 18.5, 2.7777);
  return next is(tests.stk_value(c), 112.39::numeric, 'setup: B1 value 112.39 (Q 48.5)');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(b, k, 1), tests.ad_l(b, p, 2.5))));
  x := (res ->> 'id')::uuid;
  return next is(tests.tr_bal(c, w, b), 34::numeric, 'one carton (12) and 2.5 pieces: 48.5 - 14.5 = 34');
  return next is((select string_agg(l.line_no || ':' || l.qty::text || ':' || l.factor::text || ':' || l.base_qty::text, ',' order by l.line_no) from public.stock_adjustment_lines l where l.adjustment_id = x),
                 '1:1.000000:12.000000:12.000000,2:2.500000:1.000000:2.500000', 'the line keeps the unit, the factor at the time and the base quantity');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:33.6:MAIN 1141:C:33.6:MAIN', 'the loss: 27.81 + 5.79 = 33.60');
  return next is(tests.stk_value(c), 78.79::numeric, '... the stock value is 112.39 - 33.60');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(b, k, 0.5))));
  return next is(tests.tr_bal(c, w, b), 28::numeric, 'half a carton is 6 pieces: 34 - 6 = 28');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(b, k, 0.0000001))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"invalid"}]'::jsonb, 'a quantity with more than 6 decimals is refused');
  return query select * from tests.stk_ties(c, 'units: ');
end $$;

-- ------------------------------------------------------------------ 05 the stock is judged at POST time: negative stock, strict stock, expired batches
create or replace function tests.test_adj_05_negative_stock_default()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  res jsonb; x uuid;
begin
  perform tests.tr_stock_a(r);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 20))));
  x := (res ->> 'id')::uuid;
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK', 'more than the stock (setting absent): allowed with the NEGATIVE_STOCK warning');
  return next is((res -> 'warnings' -> 0 ->> 'line'), '1', '... naming the line');
  return next is(tests.tr_bal(c, w, a), -7.5::numeric, '... the balance is 12.5 - 20 = -7.5');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:315.36:MAIN 1141:C:315.36:MAIN', 'the loss is 20 x 15.768 = 315.36 (197.10 + 118.26)');
  return next is(tests.stk_value(c), -118.26::numeric, '... the value is -7.5 x 15.768');
  return next ok(not tests.ad_has_amount(res, array[315.36, 118.26, 15.768, 197.1]), 'no cost figure in the result');
  return query select * from tests.stk_ties(c, 'negative: ');
end $$;

create or replace function tests.test_adj_05b_stock_checked_at_post_time()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); res jsonb; e jsonb; v_w text; x uuid; y uuid;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 4, 1.1111);
  perform tests.stk_neg_off(c);
  -- a draft for more than the stock is fine: the stock is not judged at draft time
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 13))));
  return next ok(x is not null, 'allow_negative_stock = false: a draft for more than the stock is saved (stock is judged at post time)');
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', a, 'warehouse_id', w, 'available', 12.5, 'requested', 13)),
                 'the post: the engine''s INSUFFICIENT_STOCK passes through unchanged (quantities only)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.ad_status(x), 'draft', '... the draft stays a draft');
  -- a later line that fails refuses the whole document
  y := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(bi, p, 1), tests.ad_l(a, p, 13))));
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', y);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'a later line that fails refuses the whole document');
  return next is(tests.tr_written(c), v_w, '... the first line''s move is undone too');
  -- the draft was saved when stock existed; it is sold meanwhile
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 5))));
  perform tests.stk_neg_off(c, 'true');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, -10);
  perform tests.stk_neg_off(c);
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', a, 'warehouse_id', w, 'available', 2.5, 'requested', 5)),
                 'saved when stock existed, posted after it was sold (setting off): INSUFFICIENT_STOCK with the real available quantity');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.stk_neg_off(c, 'true');
  res := tests.ad_postd(r, 'mgr_u', x);
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK', 'the same draft with the setting on: posted with the NEGATIVE_STOCK warning');
  return next is(tests.tr_bal(c, w, a), -2.5::numeric, '... 12.5 - 10 - 5');
  -- exactly the stock is allowed under the strict setting: the item is emptied
  perform tests.tr_stock(r, 'w', 'a', 12.5, 15.768);
  perform tests.stk_neg_off(c);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 10))));
  return next is(tests.tr_bal(c, w, a), 0::numeric, 'the exact stock can be written off under the strict setting: balance 0');
  return next is((select stock_value_base from public.item_costs where item_id = a), 0::numeric, 'Q = 0 => value 0');
  return query select * from tests.stk_ties(c, 'strict: ');
end $$;

create or replace function tests.test_adj_05c_expired_batches_leave_under_both_policies()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj05c@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_old uuid; v_new uuid; res jsonb; e jsonb;
begin
  v_old := tests.stk_batch(c, t, 'OLD', tests.jv_today() - 3);
  v_new := tests.stk_batch(c, t, 'NEW', tests.jv_today() + 90);
  perform tests.tr_stock(r, 'w', 't', 6, 3.3333, v_old);
  perform tests.tr_stock(r, 'w', 't', 8, 4.4444, v_new);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(t, p, 2, jsonb_build_object('batch_id', v_old)))));
  return next is(tests.ad_codes(res), '', 'policy warn: the expired batch leaves by a write-off with no EXPIRED_BATCH warning');
  return next is(tests.tr_bal(c, w, t, v_old), 4::numeric, '... balance 6 - 2');
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  e := tests.inv_err(format($q$select tests.stk_move(%L, %L, %L, %L, %L, -1)$q$, c, tests.tr_k(r, 'main'), w, t, v_old));
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'control: with policy block a SALE of the expired batch is refused by the engine');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(t, p, 4, jsonb_build_object('batch_id', v_old)))));
  return next is(res ->> 'status', 'posted', 'policy block: the write-off of the expired batch still goes through');
  return next is(tests.ad_codes(res), '', '... without any warning');
  return next is(tests.tr_bal(c, w, t, v_old), 0::numeric, '... the expired batch is empty');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(t, p, 1, jsonb_build_object('batch_id', v_new)))));
  return next is(tests.tr_bal(c, w, t, v_new), 7::numeric, 'a fresh batch named on the line is the one that is reduced (8 - 1)');
  return next is(tests.tr_bal(c, w, t, v_old), 0::numeric, '... the other batch is untouched');
  return query select * from tests.stk_ties(c, 'expired: ');
end $$;

-- ------------------------------------------------------------------ 06 the aggregated entry, zero cost, emptying an item exactly across several lines
create or replace function tests.test_adj_06_aggregated_entry_and_money()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj06@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_ids uuid[]; res jsonb; x uuid; m jsonb;
begin
  v_ids := tests.cn_bulk(r, 'w', 'AJ', 150);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', (select jsonb_agg(tests.ad_l(v_ids[g], p, 1 + (g % 3) * 0.5 + 0.0007 * g)) from generate_series(1, 150) g)));
  x := (res ->> 'id')::uuid;
  m := tests.ad_money(c, x);
  return next is((m ->> 'moves')::int, 150, '150 lines: 150 write_off moves');
  return next is((m ->> 'lines')::int, 2, '... ONE entry of two lines, not two lines per document line');
  return next ok((m ->> 'loss')::numeric = (m ->> 'engine')::numeric and (m ->> 'inv')::numeric = (m ->> 'engine')::numeric and (m ->> 'engine')::numeric > 0,
                 '... Dr inventory_loss and Cr inventory are the exact sum of the engine''s cost_amounts');
  return next is((select count(distinct l.branch_id)::int from public.journal_lines l where l.entry_id = tests.ad_entry(c, x)), 1, '... on the warehouse''s branch');
  return next is((select count(*)::int from public.stock_adjustment_line_costs k where k.adjustment_id = x), 150, 'a cost row per line');
  return next is((select sum(k.cost_amount) from public.stock_adjustment_line_costs k where k.adjustment_id = x), (m ->> 'engine')::numeric, '... summing to the engine''s amounts');
  return query select * from tests.stk_ties(c, 'bulk: ');
end $$;

create or replace function tests.test_adj_06b_zero_cost_and_emptying_exactly()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj06b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); res jsonb; x uuid;
begin
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(ci, p, 2))));
  return next is(tests.ad_codes(res), 'NEGATIVE_STOCK,ZERO_COST', 'an item without a cost: ZERO_COST (and NEGATIVE_STOCK: there was none)');
  return next is(res ->> 'entry_id', null, '... no entry (entry_id null)');
  return next is(tests.ad_entry(c, (res ->> 'id')::uuid), null::uuid, '... none exists');
  return next is(tests.tr_bal(c, w, ci), -2::numeric, '... the quantity still leaves');
  perform tests.tr_stock_a(r);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(ci, p, 1), tests.ad_l(a, p, 2.5))));
  return next is(tests.ib_lines(tests.ad_entry(c, (res ->> 'id')::uuid)), '5113:D:39.42:MAIN 1141:C:39.42:MAIN', 'a mixed document posts the valued part only (2.5 x 15.768 = 39.42)');
  -- emptying exactly: 10 left of A1, written off through three lines of one document
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 4.5), tests.ad_l(a, p, 3.25), tests.ad_l(a, p, 2.25))));
  x := (res ->> 'id')::uuid;
  return next is(tests.tr_bal(c, w, a), 0::numeric, 'three lines of one item summing exactly to the stock empty it');
  return next is(tests.ad_codes(res), '', '... no warning');
  return next is((select stock_value_base from public.item_costs where item_id = a), 0::numeric, '... value 0 at quantity 0');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:157.68:MAIN 1141:C:157.68:MAIN', '... the whole remaining value 157.68 leaves in ONE entry');
  return next is(tests.ad_money(c, x) ->> 'engine', '157.68', '... exactly the sum of the engine''s amounts (incl. what the engine posts itself at Q = 0)');
  return query select * from tests.stk_ties(c, 'emptied: ');
end $$;

-- ------------------------------------------------------------------ 07 cost confidentiality
create or replace function tests.test_adj_07_cost_confidentiality()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  d jsonb; res jsonb; x uuid; v_amts numeric[] := array[39.42, 15.768, 197.1, 157.68, 12.3456, 20.1234];
begin
  perform tests.tr_stock_a(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  -- a storekeeper (no inventory.cost.view) drafts by quantity and reason
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  d := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 2.5, jsonb_build_object('note', 'سرقة')))));
  x := (d ->> 'id')::uuid;
  return next ok(not tests.ad_has_amount(d, v_amts), 'the draft result carries no cost figure');
  -- a manager WITHOUT inventory.cost.view posts it
  res := tests.ad_postd(r, 'mgr_u', x);
  return next is(res ->> 'status', 'posted', 'a member without inventory.cost.view posts a write-off');
  return next ok(not tests.ad_has_amount(res, v_amts), 'no cost figure in the post result');
  return next ok(res ? 'entry_id' and (res -> 'lines' -> 0) ? 'qty', '... the quantity and the entry id are there (not figures)');
  perform tests.stk_neg_off(c);
  d := tests.ad_perr(r, 'mgr_u', tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 99)))));
  return next ok(d is not null and not tests.ad_has_amount(d, v_amts), 'INSUFFICIENT_STOCK carries quantities only');
  perform tests.stk_neg_off(c, 'true');
  -- reads: documents and lines are quantities; the entry, the cost rows and the moves' costs are restricted
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_adjustments where id = x), 1, 'the storekeeper reads the write-off document');
  return next is((select count(*)::int from public.stock_adjustment_lines where adjustment_id = x), 1, '... and its lines');
  return next is((select count(*)::int from public.stock_adjustment_line_costs), 0, '... but not the cost rows');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment'), 0, 'the entry is restricted (5113 / 1141)');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.stock_adjustment_line_costs), 0, 'a manager without the permission reads no cost row');
  return next is((select count(*)::int from public.stock_move_costs where move_id in (select id from public.stock_moves where source_type = 'stock_adjustment')), 0, '... nor the cost rows of the moves');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment'), 1, 'the owner (with the permission) reads the entry');
  return next is((select sum(cost_amount) from public.stock_adjustment_line_costs where adjustment_id = x), 39.42::numeric, '... and the cost rows (39.42)');
  return next is(tests.ib_lines(tests.ad_entry(c, x)), '5113:D:39.42:MAIN 1141:C:39.42:MAIN', '... a loss of 2.5 x 15.768 = 39.42');
  perform tests.as_postgres();
  return next is((select coalesce(string_agg(table_name || '.' || column_name, ', '), '') from information_schema.columns
                   where table_schema = 'public' and table_name in ('stock_adjustments', 'stock_adjustment_lines') and column_name ~ 'cost|amount|value|price|rounding'),
                 '', 'no cost-bearing column in stock_adjustments or stock_adjustment_lines');
  return next ok(not exists (select 1 from audit.log
                              where company_id = c and (action like 'stock_adjustment%' or table_name in ('stock_adjustments', 'stock_adjustment_lines', 'stock_adjustment_line_costs'))
                                and (tests.ad_has_amount(new_data, v_amts) or tests.ad_has_amount(old_data, v_amts)
                                     or new_data ? 'cost_amount' or old_data ? 'cost_amount')),
                 'no audit row of the documents, their lines, their cost rows or their events holds an amount or a cost key (structural json-leaf check)');
  return query select * from tests.stk_ties(c, 'confidentiality: ');
end $$;

-- ------------------------------------------------------------------ 08 a closed fiscal period refuses the post and the reversal, nothing is written
create or replace function tests.test_adj_08_period_closed()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_today date := tests.jv_today(); e jsonb; v_w text; res jsonb; x uuid; y uuid;
begin
  perform tests.tr_stock_a(r);
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 2.5))));
  y := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1.5))));
  res := tests.ad_postd(r, 'mgr_u', y);
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date <= v_today and end_date >= v_today;
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_today)), 'the period of today is closed: the post is refused with PERIOD_CLOSED for that date');
  return next is(tests.tr_written(c), v_w, '... nothing written (no move, no balance, no entry, no audit)');
  return next is(tests.ad_status(x), 'draft', '... the draft is still a draft');
  e := tests.ad_rerr(r, 'mgr2_u', y, 'خطأ');
  return next is(e -> 'detail' ->> 'date', v_today::text, 'the reversal in a closed period: PERIOD_CLOSED too');
  return next is(tests.tr_written(c), v_w, '... nothing written (no reversal document, no number)');
  return next is(tests.ad_status(y), 'posted', '... the original is still posted');
  return next is(tests.tr_bal(c, w, a), 11::numeric, '... the balance is untouched (12.5 - 1.5)');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(public.stock_adjustment_cancel(c, x) ->> 'status', 'cancelled', 'a draft can be cancelled in a closed period (nothing is posted by a cancel)');
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'open', closed_at = null where company_id = c and status = 'closed';
  res := tests.ad_rev(r, 'mgr2_u', y, 'خطأ');
  return next is(res ->> 'status', 'posted', 'reopened: the reversal goes through');
  return query select * from tests.stk_ties(c, 'period: ');
end $$;

-- ------------------------------------------------------------------ 09 the lifecycle: edit, makers, cancel, double calls
create or replace function tests.test_adj_09_lifecycle()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); d jsonb; x uuid; e jsonb; res jsonb; v_n text;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'w', 'bi', 30, 2.0333);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  d := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  x := (d ->> 'id')::uuid; v_n := d ->> 'number';
  perform tests.as_postgres();
  return next is((select makers::text from public.stock_adjustments where id = x), '{' || tests.tr_k(r, 'km_u')::text || '}', 'the maker of a new draft: the drafter');
  return next is((select created_by from public.stock_adjustments where id = x), tests.tr_k(r, 'km_u'), 'created_by is the drafter');
  -- another member with the drafting permission edits it: he becomes a maker; created_by never changes
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  d := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2), tests.ad_l(bi, p, 3)), jsonb_build_object('id', x)));
  return next is(d ->> 'id', x::text, 'an edit with the id keeps the document');
  return next is(d ->> 'number', v_n, '... and its number');
  return next is((d ->> 'created')::boolean, false, '... not created');
  perform tests.as_postgres();
  return next is((select created_by from public.stock_adjustments where id = x), tests.tr_k(r, 'km_u'), 'created_by is unchanged');
  return next is((select updated_by from public.stock_adjustments where id = x), tests.tr_k(r, 'mgr_u'), '... updated_by is the editor');
  return next is((select cardinality(makers) from public.stock_adjustments where id = x), 2, 'the editor is a maker too (two makers)');
  return next ok((select tests.tr_k(r, 'mgr_u') = any (makers) and tests.tr_k(r, 'km_u') = any (makers) from public.stock_adjustments where id = x), '... the storekeeper and the manager');
  return next is((select string_agg(l.line_no || ':' || l.reason || ':' || l.base_qty::text, ',' order by l.line_no) from public.stock_adjustment_lines l where l.adjustment_id = x), '1:damaged:2.000000,2:damaged:3.000000',
                 'the lines were replaced');
  -- the editor (a maker) cannot post it; the other manager can
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'write_off')), 'a member who edited the draft is a maker: he cannot approve it (APPROVAL_REQUIRED write_off)');
  res := tests.ad_postd(r, 'mgr2_u', x);
  return next is(res ->> 'status', 'posted', 'the other manager posts it');
  -- posted: not editable, not cancellable, not postable again
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('id', x)));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a posted document is not editable: DOCUMENT_NOT_DRAFT {status}');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_adjustment_cancel(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'posted', '... nor cancellable');
  e := tests.ad_perr(r, 'mgr2_u', x);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'the second post: DOCUMENT_NOT_DRAFT {status: posted}');
  return next is(tests.ad_money(c, x) -> 'moves', '2'::jsonb, '... the stock moved once (two lines, two moves)');
  return next is((select count(*)::int from public.journal_entries where source_type = 'stock_adjustment' and source_id = x), 1, '... and one entry');
  -- cancel a draft: no stock effect; then not editable, not postable, not cancellable
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_adjustment_cancel(c, x, 'أُدخل بالخطأ');
  return next is(res ->> 'status', 'cancelled', 'cancel: draft -> cancelled');
  return next is(tests.ad_status(x), 'cancelled', '... stored');
  perform tests.as_postgres();
  return next is((select cancelled_by::text || ':' || cancel_reason from public.stock_adjustments where id = x), tests.tr_k(r, 'km_u')::text || ':أُدخل بالخطأ', '... who and why');
  return next is((select count(*)::int from public.stock_moves where source_id = x), 0, '... no stock effect');
  e := tests.ad_perr(r, 'mgr2_u', x);
  return next is(e -> 'detail' ->> 'status', 'cancelled', 'a cancelled draft cannot be posted: DOCUMENT_NOT_DRAFT {status: cancelled}');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('id', x)));
  return next is(e -> 'detail' ->> 'status', 'cancelled', '... nor edited');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_adjustment_cancel(%L, %L)$q$, c, x));
  return next is(e -> 'detail' ->> 'status', 'cancelled', '... nor cancelled again');
  e := tests.inv_err(format($q$select public.stock_adjustment_cancel(%L, %L, %L)$q$, c, tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)))), repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a cancel reason longer than 400: reason/invalid');
  return query select * from tests.stk_ties(c, 'lifecycle: ');
end $$;

-- ------------------------------------------------------------------ 10 the approval matrix of the post (maker-checker, owner exception)
create or replace function tests.test_adj_10_post_approval()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); x uuid; x2 uuid; e jsonb; res jsonb; tok text; v_w text; v_ac_m uuid; v_ac_u uuid; v_ev jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.as_postgres();
  v_ac_u := tests.create_user('ac.adj10@x.test'); v_ac_m := tests.add_member(c, v_ac_u, 'branch_manager', array['B']);
  update public.company_members set pin_hash = extensions.crypt('1111', extensions.gen_salt('bf')) where id = v_ac_m;
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  -- the drafter holds no inventory.adjust: no approval, no post
  e := tests.ad_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'write_off')), 'the storekeeper posting without an approval: APPROVAL_REQUIRED {reason: write_off}');
  e := tests.ad_perr(r, 'km_u', x, '{"token":"garbage"}'::jsonb);
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a token that is not valid: INVALID_APPROVER (no detail)');
  -- a token for ANOTHER document, a legacy context-less token, a token bound to the reversal: all INVALID_APPROVER
  x2 := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x2);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a token bound to another write-off: INVALID_APPROVER');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  tok := public.approval_request(c, tests.tr_k(r, 'mgr_m'), '4321', 'inventory.adjust') ->> 'approval_token';
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a legacy context-less token: INVALID_APPROVER');
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x, 'reverse');
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a token bound to the reason reverse: INVALID_APPROVER');
  -- an approver of an unrelated branch
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), v_ac_m, '1111', x);
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', jsonb_build_object('reason', 'approver_branch')), 'an approver of another branch: INVALID_APPROVER {reason: approver_branch}');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.ad_status(x), 'draft', '... still a draft');
  -- a manager edits the draft (1 -> 1.25, a real change; an identical save would not make him a maker): he is a maker; his token and his own session no longer approve it
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1.25)), jsonb_build_object('id', x)));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'write_off')), 'the token of a manager who edited the draft (a maker): APPROVAL_REQUIRED');
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a maker calling from his own session: APPROVAL_REQUIRED');
  return next is(tests.ad_status(x), 'draft', '... still a draft');
  -- the drafter with a bound token from a qualified member (a manager who is not a maker)
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x);
  res := tests.ad_postd(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'posted', 'the storekeeper posts with a token bound to this draft issued by a qualified manager');
  v_ev := tests.ad_audit(c, 'stock_adjustment_post', x);
  return next is(v_ev ->> 'approved_by_member', tests.tr_k(r, 'mgr2_m')::text, 'the audit event names the approver');
  return next is(v_ev ->> 'self_approved', 'false', '... not self approved');
  return next is(jsonb_array_length(v_ev -> 'made_by_users'), 2, '... and both makers (the storekeeper and the manager who edited)');
  return next is(tests.tr_bal(c, w, a), 11.25::numeric, '... the stock left: 12.5 - 1.25');
  -- the token is single use
  x2 := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x2);
  perform tests.ad_postd(r, 'km_u', x2, jsonb_build_object('token', tok));
  x2 := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'km_u', x2, jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a used token is refused');
  -- the manager who did NOT make the draft posts it from his own session (no token)
  res := tests.ad_postd(r, 'mgr_u', x2);
  return next is(res ->> 'status', 'posted', 'a non-maker manager posts from his own session without a token');
  return next is(tests.ad_audit(c, 'stock_adjustment_post', x2) ->> 'approved_by_member', tests.tr_k(r, 'mgr_m')::text, '... he is the approver');
  -- a manager who drafted and posts his own: not owner, so APPROVAL_REQUIRED
  x := tests.ad_draft(r, 'mgr_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'mgr_u', x);
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'write_off')), 'a branch manager never approves his own draft (only the role owner)');
  tok := tests.ad_token(c, tests.tr_k(r, 'mgr_u'), tests.tr_k(r, 'mgr_m'), '4321', x);
  e := tests.ad_perr(r, 'mgr_u', x, jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', '... not even with a token he obtained from himself');
  -- the owner exception: the owner drafts and posts his own, no other approver
  x := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1.5))));
  res := tests.ad_postd(r, 'user', x);
  return next is(res ->> 'status', 'posted', 'the owner posts his own draft with no other approver');
  v_ev := tests.ad_audit(c, 'stock_adjustment_post', x);
  return next is(v_ev ->> 'self_approved', 'true', '... the audit event records self_approved: true');
  return next is(v_ev -> 'made_by_users', jsonb_build_array(tests.tr_k(r, 'user')), '... made by the owner');
  -- the owner approving a storekeeper's draft is a normal approval
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  res := tests.ad_postd(r, 'user', x);
  return next is(tests.ad_audit(c, 'stock_adjustment_post', x) ->> 'self_approved', 'false', 'the owner posting someone else''s draft: not self approved');
  return query select * from tests.stk_ties(c, 'approval: ');
end $$;

-- ------------------------------------------------------------------ 11 the reversal document
create or replace function tests.test_adj_11_reversal()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); v_b uuid; x uuid; rv jsonb; e jsonb; tok text; v_ev jsonb; v_rid uuid; v_va numeric;
begin
  v_b := tests.stk_batch(c, t, 'EXP9', tests.jv_today() - 10);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_b);
  perform tests.tr_stock_a(r);
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'expired', jsonb_build_array(tests.ad_l(t, p, 3, jsonb_build_object('batch_id', v_b)), tests.ad_l(a, p, 2.5)))) ->> 'id')::uuid;
  -- something happens in between: a sale of A1
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, -5);
  perform tests.as_postgres();
  select stock_value_base into v_va from public.item_costs where item_id = a;
  return next is(v_va, 78.84::numeric, 'setup: A1 value 197.10 - 39.42 - 78.84 sold = 78.84 (Q 5)');
  -- who can reverse: not the member who posted it, not a storekeeper without an approval
  e := tests.ad_rerr(r, 'mgr_u', x, 'خطأ في الإدخال');
  return next is(e, jsonb_build_object('code', 'APPROVAL_REQUIRED', 'detail', jsonb_build_object('reason', 'write_off_reversal')), 'the member who posted the original cannot reverse it (APPROVAL_REQUIRED write_off_reversal)');
  e := tests.ad_rerr(r, 'km_u', x, 'خطأ في الإدخال');
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a storekeeper without an approval cannot reverse it');
  e := tests.ad_rerr(r, 'mgr2_u', x, '   ');
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"required"}]'::jsonb, 'a reversal needs a non-empty reason');
  e := tests.ad_rerr(r, 'mgr2_u', x, repeat('x', 401));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, '... at most 400 characters');
  e := tests.ad_rerr(r, 'mgr2_u', gen_random_uuid(), 'x');
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown document: NOT_FOUND');
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x, 'reverse');
  e := tests.ad_rerr(r, 'km_u', x, 'خطأ', jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a token from the member who posted the original: APPROVAL_REQUIRED');
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'post');
  e := tests.ad_rerr(r, 'km_u', x, 'خطأ', jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token bound to reason post cannot reverse: INVALID_APPROVER');
  -- the reversal by another manager, from his own session
  rv := tests.ad_rev(r, 'mgr2_u', x, 'سُجِّل بالخطأ');
  v_rid := (rv ->> 'id')::uuid;
  return next is(rv ->> 'status', 'posted', 'the reversal is posted');
  return next is(rv ->> 'kind', 'reversal', '... a reversal document');
  return next ok(rv ->> 'number' ~ '^ADR-MAIN-[0-9]{6}$', '... with its own number (sequence adr: ADR-MAIN-nnnnnn)');
  return next is(rv ->> 'reverses_id', x::text, '... reversing the original');
  return next is(tests.ad_status(x), 'reversed', 'the original is now reversed');
  perform tests.as_postgres();
  return next is((select reversed_by_id from public.stock_adjustments where id = x), v_rid, '... pointing to the reversal');
  return next is((select reverses_id from public.stock_adjustments where id = v_rid), x, '... and back');
  return next is((select note from public.stock_adjustments where id = v_rid), 'سُجِّل بالخطأ', 'the reversal keeps its reason');
  return next is(tests.tr_bal(c, w, t, v_b), 5::numeric, 'the expired batch is back to 5 (the same batch id)');
  return next is(tests.tr_bal(c, w, a), 7.5::numeric, 'A1: 12.5 - 2.5 - 5 + 2.5 = 7.5');
  return next is((select stock_value_base from public.item_costs where item_id = t), 16.67::numeric, 'T1 value is exactly 16.67 again');
  return next is((select avg_cost_base from public.item_costs where item_id = t), 3.334::numeric, '... and its average 3.334 again');
  return next is((select stock_value_base from public.item_costs where item_id = a), 118.26::numeric, 'A1 value: 78.84 + the exact original 39.42');
  return next is(tests.ib_lines(tests.ad_entry(c, v_rid, 'stock_adjustment_reversal')), '1141:D:49.42:MAIN 5113:C:49.42:MAIN', 'the mirror entry: Dr inventory / Cr inventory_loss, aggregated, the exact original amounts');
  return next is(tests.stk_key_balance(c, 'inventory_loss'), 0::numeric, 'account 5113 nets to zero for the pair');
  return next is(tests.ad_money(c, v_rid, 'stock_adjustment_reversal'), jsonb_build_object('moves', 2, 'engine', 49.42, 'loss', 49.42, 'inv', 49.42, 'lines', 2), 'two inbound moves of exactly the original amounts');
  return next is((select string_agg(m.move_type || ':' || m.qty::text, ',' order by m.qty) from public.stock_moves m where m.source_type = 'stock_adjustment_reversal' and m.source_id = v_rid),
                 'write_off_reversal:2.500000,write_off_reversal:3.000000', 'the moves are write_off_reversal (inbound)');
  v_ev := tests.ad_audit(c, 'stock_adjustment_reverse', v_rid);
  return next is(v_ev ->> 'approved_by_member', tests.tr_k(r, 'mgr2_m')::text, 'the audit event: the approver');
  return next is(v_ev ->> 'self_approved', 'false', '... not self approved');
  return next is(v_ev ->> 'reverses_id', x::text, '... the original');
  return next ok(not tests.ad_has_amount(v_ev, array[49.42, 39.42, 10]) and not tests.ad_has_amount(rv, array[49.42, 39.42, 10]), '... no cost figure in the event or the result');
  return query select * from tests.stk_ties(c, 'reversed: ');
  -- at most one reversal; a reversal is not reversible; drafts are not reversible
  e := tests.ad_rerr(r, 'mgr2_u', x, 'مرة ثانية');
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'reversed')), 'a second reversal: DOCUMENT_NOT_DRAFT {status: reversed}');
  e := tests.ad_rerr(r, 'mgr2_u', v_rid, 'عكس العكس');
  return next ok(e ->> 'code' in ('DOCUMENT_NOT_DRAFT', 'VALIDATION_FAILED'), 'a reversal document cannot be reversed');
  e := tests.ad_rerr(r, 'mgr2_u', tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)))), 'x');
  return next is(e -> 'detail' ->> 'status', 'draft', 'a draft cannot be reversed: DOCUMENT_NOT_DRAFT {status: draft}');
  return next is(tests.ad_count(c), 3, 'one original, its reversal and the draft');
  -- a storekeeper reverses with a bound token from a qualified non-poster
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 1.5))), 'km_u', 'mgr_u') ->> 'id')::uuid;
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'reverse');
  rv := tests.ad_rev(r, 'km_u', x, 'خطأ ثان', jsonb_build_object('token', tok));
  return next is(rv ->> 'status', 'posted', 'a reversal by the storekeeper with a bound token (reason reverse) from a qualified member');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (rv ->> 'id')::uuid) ->> 'approved_by_member', tests.tr_k(r, 'mgr2_m')::text, '... the approver is recorded');
  -- the owner exception: the owner posts and reverses his own
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1.1))), 'user', 'user') ->> 'id')::uuid;
  rv := tests.ad_rev(r, 'user', x, 'تراجع المالك');
  return next is(rv ->> 'status', 'posted', 'the owner reverses what he posted');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (rv ->> 'id')::uuid) ->> 'self_approved', 'true', '... self_approved: true');
  return query select * from tests.stk_ties(c, 'reversed 2: ');
end $$;

create or replace function tests.test_adj_11b_reversal_of_a_negative_write_off()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj11b@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); x uuid;
begin
  perform tests.tr_stock_a(r);
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 20)))) ->> 'id')::uuid;
  return next is(tests.tr_bal(c, w, a), -7.5::numeric, 'setup: written off below zero');
  perform tests.ad_rev(r, 'mgr2_u', x, 'تراجع');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, 'the reversal restores the quantity (12.5)');
  return next is(tests.stk_value(c), 197.1::numeric, '... and the value (197.10)');
  return next is(tests.stk_key_balance(c, 'inventory_loss'), 0::numeric, '5113 nets to zero');
  return query select * from tests.stk_ties(c, 'negative reversal: ');
end $$;

create or replace function tests.test_adj_11c_reversal_after_the_item_moved_on()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj11c@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); x uuid;
begin
  perform tests.tr_stock_a(r);
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 2.5)))) ->> 'id')::uuid;
  perform tests.tr_stock(r, 'w', 'a', 4, 30.1234);              -- the average moves: later receipt
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), w, a, -3);     -- and a sale
  perform tests.ad_rev(r, 'mgr2_u', x, 'تراجع');
  return next is(tests.tr_bal(c, w, a), 13.5::numeric, 'allowed regardless of later moves: 12.5 - 2.5 + 4 - 3 + 2.5 = 13.5');
  return next is(tests.stk_key_balance(c, 'inventory_loss'), 0::numeric, 'the pair nets to zero in 5113');
  return query select * from tests.stk_ties(c, 'reversal after moves: ');
end $$;

-- ------------------------------------------------------------------ 12 request_id: draft, post, reverse
create or replace function tests.test_adj_12_request_id()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  v_rq uuid := gen_random_uuid(); v_pq uuid := gen_random_uuid(); v_vq uuid := gen_random_uuid(); v_pl jsonb; d1 jsonb; d2 jsonb; x uuid; x2 uuid; res jsonb; res2 jsonb; e jsonb; v_w text; rv jsonb; rv2 jsonb;
begin
  perform tests.tr_stock_a(r);
  -- the draft: creation replays
  v_pl := tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 2.5)), jsonb_build_object('request_id', v_rq));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  d1 := public.stock_adjustment_save_draft(c, v_pl);
  d2 := public.stock_adjustment_save_draft(c, v_pl);
  x := (d1 ->> 'id')::uuid;
  return next is(d2 ->> 'id', d1 ->> 'id', 'the draft with the same request_id replays: the same document');
  return next is(d2 ->> 'replayed', 'true', '... replayed: true');
  return next is(tests.ad_count(c), 1, '... one document');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 3)), jsonb_build_object('request_id', v_rq)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'another payload under the same request_id: request_id/conflict');
  e := tests.ad_derr(r, 'mgr_u', v_pl);
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user: DUPLICATE {field: request_id}');
  -- the post
  res := tests.ad_postd(r, 'mgr_u', x, null, v_pq);
  return next is(res ->> 'status', 'posted', 'post with a request_id');
  return next ok(res ->> 'replayed' is null, '... not a replay');
  v_w := tests.tr_written(c);
  res2 := tests.ad_postd(r, 'mgr_u', x, null, v_pq);
  return next is(res2 ->> 'replayed', 'true', 'the same post request replays');
  return next is(res2 ->> 'entry_id', res ->> 'entry_id', '... the same entry');
  return next is(res2 -> 'lines', res -> 'lines', '... the same lines');
  return next is(res2 -> 'warnings', 'null'::jsonb, '... warnings: null (not available on a replay; null is not "none")');
  return next is(tests.tr_written(c), v_w, '... nothing written by the replay');
  return next is(tests.tr_bal(c, w, a), 10::numeric, '... the stock left once');
  e := tests.ad_perr(r, 'user', x, null, v_pq);
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'the post request of another user: DUPLICATE');
  x2 := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'mgr_u', x2, null, v_pq);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request_id on another document: request_id/conflict');
  return next is(tests.ad_status(x2), 'draft', '... that draft is untouched');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L, null, 'nope')$q$, c, x2));
  return next ok(e is not null, 'a request_id that is not a uuid is refused');
  -- the reverse
  rv := tests.ad_rev(r, 'mgr2_u', x, 'تراجع', null, v_vq);
  v_w := tests.tr_written(c);
  rv2 := tests.ad_rev(r, 'mgr2_u', x, 'تراجع', null, v_vq);
  return next is(rv2 ->> 'replayed', 'true', 'the same reverse request replays');
  return next is(rv2 ->> 'id', rv ->> 'id', '... the same reversal document');
  return next is(rv2 -> 'warnings', 'null'::jsonb, '... warnings: null');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  e := tests.ad_rerr(r, 'mgr2_u', x, 'سبب آخر', null, v_vq);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'another reason under the same request_id: request_id/conflict');
  e := tests.ad_rerr(r, 'user', x, 'تراجع', null, v_vq);
  return next is(e ->> 'code', 'DUPLICATE', 'the reverse request of another user: DUPLICATE');
  -- the caller's branch scope is checked before the stored document is revealed
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_adjustment_post(%L, %L, null, %L)$q$, c, x, v_pq));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a user out of the branch scope learns nothing from a replay');
  return query select * from tests.stk_ties(c, 'request_id: ');
end $$;

-- ------------------------------------------------------------------ 13 audit, schema, RLS
create or replace function tests.test_adj_13_audit_schema_rls()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj13@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  res jsonb; x uuid; v_ln uuid; v_rv jsonb;
begin
  perform tests.tr_stock_a(r);
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 2.5)), '{"note":"سقطت"}'::jsonb));
  res := tests.ad_postd(r, 'mgr_u', x);
  v_rv := tests.ad_rev(r, 'mgr2_u', x, 'تراجع');
  perform tests.as_postgres();
  select id into v_ln from public.stock_adjustment_lines where adjustment_id = x;
  return next is((select string_agg(action, ',' order by occurred_at, id) from audit.log where company_id = c and action like 'stock_adjustment%' and record_id = x),
                 'stock_adjustment_save_draft,stock_adjustment_post', 'one audit event per step of the original, in order');
  return next ok((select count(*) from audit.log where company_id = c and action = 'stock_adjustment_reverse' and record_id = (v_rv ->> 'id')::uuid) = 1, 'and one for the reversal (on the reversal document)');
  return next is((select new_data ->> 'reason' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), 'damaged', 'the post event: the reason');
  return next is((select new_data ->> 'lines' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), '1', '... the number of lines');
  return next ok((select new_data ? 'entry_id' from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), '... and the entry id');
  return next is((select document_number from audit.log where company_id = c and action = 'stock_adjustment_post' and record_id = x), res ->> 'number', '... under the document number');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_adjustments' and record_id = x) >= 3, 'the table trigger audits the document (draft, post, reversed)');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'stock_adjustment_lines') >= 1, '... and its lines');
  return next is((select string_agg(relname || ':' || relrowsecurity::text || ':' || relforcerowsecurity::text, ',' order by relname collate "C") from pg_class
                   where relnamespace = 'public'::regnamespace and relname in ('stock_adjustments', 'stock_adjustment_lines', 'stock_adjustment_line_costs')),
                 'stock_adjustment_line_costs:true:true,stock_adjustment_lines:true:true,stock_adjustments:true:true', 'RLS enabled and forced on the three tables');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_adjustments), 0, 'the storekeeper of branch B does not read a MAIN write-off');
  return next is((select count(*)::int from public.stock_adjustment_lines), 0, '... nor its lines');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_adjustments where id = x), 1, 'the storekeeper of MAIN reads it');
  return next is((select count(*)::int from public.stock_adjustment_lines where adjustment_id = x), 1, '... and its line');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X', %L, %L, 'lost', 'draft')$q$, c, w, tests.tr_k(r, 'main'))) ~ '^42501',
                 'an API role cannot insert a write-off');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_adjustments set reason = 'other' where id = %L$q$, x)) ~ '^42501', '... nor update one');
  return next ok(tests.cn_sqlerr(format($q$delete from public.stock_adjustments where id = %L$q$, x)) ~ '^42501', '... nor delete one');
  return next ok(tests.cn_sqlerr(format($q$update public.stock_adjustment_lines set reason = 'other' where id = %L$q$, v_ln)) ~ '^42501', '... nor a line');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_line_costs (company_id, adjustment_id, line_id, cost_amount) values (%L, %L, %L, 1)$q$, c, x, v_ln)) ~ '^42501', '... nor a cost row');
  perform tests.as_postgres();
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X1', %L, %L, 'stolen', 'draft')$q$, c, w, tests.tr_k(r, 'main'))) ~ 'check',
                 'a reason outside the list is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status) values (%L, 'X2', %L, %L, 'lost', 'weird')$q$, c, w, tests.tr_k(r, 'main'))) ~ 'check',
                 'a status outside draft / posted / cancelled / reversed is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status, kind) values (%L, 'X3', %L, %L, 'lost', 'draft', 'odd')$q$, c, w, tests.tr_k(r, 'main'))) ~ 'check',
                 'a kind other than write_off / reversal is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustments (company_id, number, warehouse_id, branch_id, reason, status, kind, reverses_id) values (%L, 'X4', %L, %L, 'lost', 'posted', 'reversal', %L)$q$, c, w, tests.tr_k(r, 'main'), x)) ~ 'duplicate key|unique',
                 'at most one reversal per document: guaranteed by a unique index');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 9, %L, %L, 1, 0, 0, 'lost')$q$, c, x, a, p)) ~ 'check',
                 'a line with a zero quantity is refused by a check');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 1, %L, %L, 1, 1, 1, 'lost')$q$, c, x, a, p)) ~ 'duplicate key|unique',
                 'one line number once per document');
  return next ok(tests.cn_sqlerr(format($q$insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, unit_id, factor, qty, base_qty, reason) values (%L, %L, 9, %L, %L, 1, 1, 1, 'stolen')$q$, c, x, a, p)) ~ 'check',
                 'a line reason outside the list is refused by a check');
  return query select * from tests.stk_ties(c, 'audit: ');
end $$;

-- ------------------------------------------------------------------ 14 numbering and inactive items
create or replace function tests.test_adj_14_numbering_and_inactive_items()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj14@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); res jsonb;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 5, 2.5);
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(res ->> 'number', 'ADJ-MAIN-000001', 'MAIN first');
  res := tests.ad_do(r, tests.ad_pl(r, 'wb', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))), 'kb_u', 'mgr_u');
  return next is(res ->> 'number', 'ADJ-B-000001', 'branch B has its own sequence');
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.ad_l(a, p, 1)), '{"note":"سبب"}'::jsonb));
  return next is(res ->> 'number', 'ADJ-MAIN-000002', 'MAIN second');
  perform tests.as_postgres();
  update public.items set is_active = false where id = a;
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'other', jsonb_build_array(tests.ad_l(a, p, 1)), '{"note":"سبب"}'::jsonb));
  return next is(res ->> 'status', 'posted', 'an inactive item with stock can be written off');
  return next is(tests.tr_bal(c, w, a), 9.5::numeric, '... W: 12.5 - 1 - 1 - 1 = 9.5');
  perform tests.as_postgres();
  update public.items set is_active = true where id = a;
  res := tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  return next is(res ->> 'number', 'ADJ-MAIN-000004', 'the numbers follow the drafts (assigned at draft time)');
  return query select * from tests.stk_ties(c, 'numbering: ');
end $$;

-- ------------------------------------------------------------------ 15 an approval covers the content the approver saw (I-1, R37)
create or replace function tests.test_adj_15_content_bound_approval()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); x uuid; y uuid; z uuid; e jsonb; res jsonb; tok text; tok2 text; v_w text; v_v int; v_n bigint; v_ev jsonb;
begin
  perform tests.tr_stock_a(r);
  -- the draft read: the save result and the post result expose the version
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  x := (res ->> 'id')::uuid;
  return next is((res ->> 'version')::int, 1, 'a new draft is version 1 (exposed by save_draft)');
  -- token issued, THEN the draft is edited: the token is refused, bare, and not consumed
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  res := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 2)), jsonb_build_object('id', x)));
  return next is((res ->> 'version')::int, 2, 'an edit that changes content makes version 2');
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a token issued before the last edit: INVALID_APPROVER (bare)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.as_postgres();
  return next is((select used_at is null from private.approval_tokens where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')), true, '... and the token is NOT consumed');
  -- edit, THEN a new token: accepted
  tok2 := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x);
  res := tests.ad_postd(r, 'km_u', x, jsonb_build_object('token', tok2));
  return next is(res ->> 'status', 'posted', 'a token issued after the last edit posts');
  return next is((res ->> 'version')::int, 2, '... the post result exposes the version it posted');
  return next is(tests.tr_bal(c, w, a), 10.5::numeric, '... the quantity the approver saw (2) left: 12.5 - 2');
  -- the own-session path needs the version
  y := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'mgr_u', y, '{}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'own session without a version: VALIDATION_FAILED version/stale');
  return next is(e ->> 'code', 'VALIDATION_FAILED', '... a validation failure');
  e := tests.ad_perr(r, 'mgr_u', y, jsonb_build_object('version', 7));
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'a version that is not the current one: version/stale');
  e := tests.ad_perr(r, 'mgr_u', y, jsonb_build_object('version', 'abc'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'a version that is not a number: version/stale');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 3)), jsonb_build_object('id', y)));
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'mgr_u', y, jsonb_build_object('version', 1));
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'the version the approver saw (1), edited since to 2: version/stale');
  return next is(tests.tr_written(c), v_w, '... nothing written by any refusal');
  return next is(tests.ad_status(y), 'draft', '... still a draft');
  res := tests.ad_postd(r, 'mgr_u', y, jsonb_build_object('version', 2));
  return next is(res ->> 'status', 'posted', 'the current version posts from the own session');
  return next is(tests.tr_bal(c, w, a), 7.5::numeric, '... the content that was approved (3) left: 10.5 - 3');
  -- an identical save changes nothing: no version, no new maker, no audit noise
  z := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  perform tests.as_postgres();
  select version into v_v from public.stock_adjustments where id = z;
  select count(*) into v_n from audit.log where company_id = c and record_id = z;
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  res := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)), jsonb_build_object('id', z)));
  perform tests.as_postgres();
  return next is((res ->> 'version')::int, v_v, 'an identical save keeps the version');
  return next is((select makers from public.stock_adjustments where id = z), array[tests.tr_k(r, 'km_u')], '... and adds no maker (the manager who re-saved is not one)');
  return next is((select count(*) from audit.log where company_id = c and record_id = z), v_n, '... and writes no audit row');
  res := tests.ad_postd(r, 'mgr_u', z);
  return next is(res ->> 'status', 'posted', '... so that manager can still approve it');
  -- the owner path requires the version too
  y := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'user', y, '{}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'the owner self-approving without the version: version/stale');
  res := tests.ad_postd(r, 'user', y);
  return next is(tests.ad_audit(c, 'stock_adjustment_post', y) ->> 'self_approved', 'true', '... with the version: self approved');
  -- m-3: an owner who supplies a token: the token is verified, consumed and recorded; self_approved applies only without a token
  y := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'mgr2_m'), '8765', y);
  res := tests.ad_postd(r, 'user', y, jsonb_build_object('token', tok));
  v_ev := tests.ad_audit(c, 'stock_adjustment_post', y);
  return next is(v_ev ->> 'approved_by_member', tests.tr_k(r, 'mgr2_m')::text, 'the owner posting with a manager''s token: the manager is the approver');
  return next is(v_ev ->> 'self_approved', 'false', '... not self approved');
  perform tests.as_postgres();
  return next is((select used_at is not null from private.approval_tokens where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')), true, '... and the token is consumed');
  y := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  e := tests.ad_perr(r, 'user', y, '{"token":"garbage"}'::jsonb);
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'the owner with a garbage token: INVALID_APPROVER (a token is never ignored)');
  return query select * from tests.stk_ties(c, 'content bound: ');
end $$;

-- ------------------------------------------------------------------ 16 the approver of a reversal was not involved in the original (m-2, R37)
create or replace function tests.test_adj_16_reversal_independence()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj16@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  p uuid := tests.tr_k(r, 'piece'); x uuid; x2 uuid; e jsonb; res jsonb; tok text; v_w text;
begin
  perform tests.tr_stock_a(r);
  -- the storekeeper drafts, manager M (mgr) posts from his own session: M is posted_by AND approved_by
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))), 'km_u', 'mgr_u') ->> 'id')::uuid;
  x2 := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))), 'km_u', 'mgr_u') ->> 'id')::uuid;
  e := tests.ad_rerr(r, 'mgr_u', x, 'خطأ');
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'M posted it from his own session: M cannot approve its reversal');
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x, 'reverse');
  v_w := tests.tr_written(c);
  e := tests.ad_rerr(r, 'km_u', x, 'خطأ', jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', '... nor with a token he issued');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  res := tests.ad_rev(r, 'mgr2_u', x, 'خطأ');
  return next is(res ->> 'status', 'posted', 'another qualified manager approves the reversal');
  res := tests.ad_rev(r, 'user', x2, 'خطأ');
  return next is(res ->> 'status', 'posted', 'the owner approves it too');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'self_approved', 'false', '... not self approved: he was not involved');
  -- the storekeeper posts with M's token: M is the approver of the original
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x);
  res := tests.ad_postd(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'posted', 'setup: the storekeeper posts with M''s token');
  e := tests.ad_rerr(r, 'mgr_u', x, 'خطأ');
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'M approved the original: M cannot approve its reversal (own session)');
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x, 'reverse');
  e := tests.ad_rerr(r, 'km_u', x, 'خطأ', jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', '... nor by token');
  res := tests.ad_rev(r, 'mgr2_u', x, 'خطأ');
  return next is(res ->> 'status', 'posted', 'another qualified manager can');
  -- a maker of the draft cannot approve the reversal either
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  x := (public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1)))) ->> 'id')::uuid;
  res := tests.ad_postd(r, 'mgr2_u', x);
  return next is(res ->> 'status', 'posted', 'setup: M drafts, another manager posts');
  e := tests.ad_rerr(r, 'mgr_u', x, 'خطأ');
  return next is(e ->> 'code', 'APPROVAL_REQUIRED', 'a maker of the original cannot approve its reversal');
  res := tests.ad_rev(r, 'user', x, 'خطأ');
  return next is(res ->> 'status', 'posted', 'the owner can');
  return query select * from tests.stk_ties(c, 'independence: ');
end $$;

-- ------------------------------------------------------------------ 17 the owner approves a reversal whatever his involvement (R37 m-2, fix round 1b)
create or replace function tests.test_adj_17_owner_reversal_any_involvement()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj17@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); x uuid; res jsonb; tok text; v_om uuid;
begin
  perform tests.tr_stock_a(r);
  perform tests.as_postgres();
  select id into v_om from public.company_members where company_id = c and user_id = tests.tr_k(r, 'user');
  update public.company_members set pin_hash = extensions.crypt('2222', extensions.gen_salt('bf')) where id = v_om;
  -- the owner is a MAKER only: he drafts, a manager posts; nobody else can approve the reversal but the owner
  x := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  res := tests.ad_postd(r, 'mgr_u', x);
  return next is(res ->> 'status', 'posted', 'setup: the owner drafts, a manager posts');
  res := tests.ad_rev(r, 'user', x, 'تراجع');
  return next is(res ->> 'status', 'posted', 'the owner (a maker of the original) approves its reversal');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'self_approved', 'true', '... self_approved: true (he was involved)');
  -- the owner approved the original through a token: the storekeeper posts with the owner's token
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), v_om, '2222', x);
  res := tests.ad_postd(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'posted', 'setup: the storekeeper posts with the owner''s token');
  res := tests.ad_rev(r, 'user', x, 'تراجع');
  return next is(res ->> 'status', 'posted', 'the owner (the approver of the original) approves its reversal');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'self_approved', 'true', '... self_approved: true');
  -- the owner not involved: an ordinary approval
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))), 'km_u', 'mgr_u') ->> 'id')::uuid;
  res := tests.ad_rev(r, 'user', x, 'تراجع');
  return next is(res ->> 'status', 'posted', 'the owner not involved approves it');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'self_approved', 'false', '... an ordinary approval (self_approved: false)');
  -- m-3 still holds: an owner who supplies a token: the token's approver is recorded
  x := (tests.ad_do(r, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))), 'user', 'user') ->> 'id')::uuid;
  tok := tests.ad_token(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'reverse');
  res := tests.ad_rev(r, 'user', x, 'تراجع', jsonb_build_object('token', tok));
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'approved_by_member', tests.tr_k(r, 'mgr2_m')::text, 'an owner passing a manager''s token: the manager is the approver');
  return next is(tests.ad_audit(c, 'stock_adjustment_reverse', (res ->> 'id')::uuid) ->> 'self_approved', 'false', '... self_approved: false');
  return query select * from tests.stk_ties(c, 'owner reversal: ');
end $$;

-- ------------------------------------------------------------------ 18 the token carries the version the approver saw (I-2, R38)
create or replace function tests.test_adj_18_token_bound_to_the_version()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('adj18@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); x uuid; e jsonb; res jsonb; tok text; v_w text;
begin
  perform tests.tr_stock_a(r);
  -- X1: tab A shows version 1; tab B saves a new quantity (version 2) BEFORE the PIN is entered; the PIN is entered for the version tab A displays (1)
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  perform public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 4.5)), jsonb_build_object('id', x)));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'post', 1);
  perform tests.as_postgres();
  v_w := tests.tr_written(c);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'X1: a token issued AFTER the edit for the version shown (1): INVALID_APPROVER (bare)');
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok, 'version', 2));
  return next is(e ->> 'code', 'INVALID_APPROVER', '... the caller cannot choose the version: naming 2 next to the token changes nothing');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.as_postgres();
  return next is((select used_at is null from private.approval_tokens where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')), true, '... and the token is NOT consumed');
  -- the token for the CURRENT version posts the content it saw
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x);
  res := tests.ad_postd(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'posted', 'a token for the current version posts');
  return next is(tests.tr_bal(c, w, a), 8::numeric, '... exactly the 4.5 the approver saw: 12.5 - 4.5');
  -- a token with the old unversioned reason 'post' no longer matches
  x := tests.ad_draft(r, 'km_u', tests.ad_pl(r, 'w', 'lost', jsonb_build_array(tests.ad_l(a, p, 1))));
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'post-legacy');
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e, jsonb_build_object('code', 'INVALID_APPROVER', 'detail', 'null'::jsonb), 'a token with the reason post (no version): INVALID_APPROVER');
  -- a token for a LATER version (the draft has not reached it) does not match either
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr2_m'), '8765', x, 'post', 2);
  e := tests.ad_perr(r, 'km_u', x, jsonb_build_object('token', tok));
  return next is(e ->> 'code', 'INVALID_APPROVER', 'a token for version 2 on a version 1 draft: INVALID_APPROVER');
  -- the own session names the version as a JSON number only
  e := tests.ad_perr(r, 'mgr2_u', x, jsonb_build_object('version', '1'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, 'own session: the version as the string "1": version/stale');
  e := tests.ad_perr(r, 'mgr2_u', x, '{"version":"01"}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, '... "01": version/stale');
  e := tests.ad_perr(r, 'mgr2_u', x, '{"version":1.0}'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"version","code":"stale"}]'::jsonb, '... 1.0: version/stale');
  res := tests.ad_postd(r, 'mgr2_u', x, '{"version":1}'::jsonb);
  return next is(res ->> 'status', 'posted', '... the number 1 posts');
  -- a reversal keeps its context (a posted document is immutable): reason reverse, no version
  tok := tests.ad_token(c, tests.tr_k(r, 'km_u'), tests.tr_k(r, 'mgr_m'), '4321', x, 'reverse');
  res := tests.ad_rev(r, 'km_u', x, 'تراجع', jsonb_build_object('token', tok));
  return next is(res ->> 'status', 'posted', 'a reversal token needs no version');
  return query select * from tests.stk_ties(c, 'token version: ');
end $$;
