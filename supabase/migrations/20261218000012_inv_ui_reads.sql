-- T003 Task 9c: the reads the inventory screens still needed, and fractions per unit.
--  A. O21 public.stock_transfer_destinations(p_company_id): the company's ACTIVE NORMAL warehouses of active branches (id, code, names,
--     branch id and names), for the destination of a transfer. A branch-limited member cannot read another branch's warehouses through RLS;
--     this read gives names only: no balance, cost or member. inventory.transfer (any branch: no branch check), read-only companies read.
--     Sending and receiving keep their rules (send: inventory.transfer over the SOURCE branch; receive: over the destination).
--  B. O22 units.allows_fractions boolean not null default false. A quantity entered in a unit that does not allow fractions is a whole
--     number. A weighed item (items.is_weighed) takes at most 3 decimals in its BASE unit, always (the scale's grams), whatever that unit's
--     flag; in any other unit the unit's own flag decides (review m-1, made explicit). One rule, private.qty_fraction_check,
--     checked where each quantity path validates its lines, signatures unchanged, error {line|row, field, code:'fraction_not_allowed'}
--     inside VALIDATION_FAILED (the field of the quantity: qty, qty_received, counted_qty):
--       private.opening_stock_rows (opening_stock_validate and opening_stock_apply), stock_transfer_save_draft (qty in the line's unit),
--       stock_transfer_receive (qty_received, in the line's unit), stock_count_record (counted_qty, in the item's base unit),
--       stock_adjustment_save_draft (qty in the line's unit).
--     Not a quantity path: min_stock (a threshold in the base unit) and the sales side (T004). The base quantity stored (qty x factor) is
--     unchanged.
--     R54 (controller ruling): on a base unit that does not allow fractions, a quantity entered in another unit must also be whole once
--     converted (qty x factor; a weighed item: at most 3 decimals in its base): VALIDATION_FAILED {line|row, field (qty / qty_received),
--     code:'fraction_base_qty', unit, qty, base_unit, base_qty} in opening stock, transfer save, transfer receive (the received quantity x the
--     line's stored factor; a replay is not re-validated) and write-off save; the count is entered in the base unit, so O22 is R54 there.
--     A base unit that allows fractions adds nothing. Invariant: an item's balance always obeys its base unit's fraction rule; the sales/POS
--     and purchase paths of T004/T005 must call private.qty_fraction_check too.
--     R52 (owner ruling on review I-1, option c): a unit factor that is not a whole number needs a base unit that takes fractions, so a
--     whole-only base unit never holds a fractional balance and a count in the base unit can always record what is there. item_upsert refuses
--     such a factor (VALIDATION_FAILED {field:'units[i].factor', code:'fraction_base'}: make the smallest unit the base), which also refuses
--     moving an item to a whole-only base while it keeps such a factor; private.import_items_rows refuses such a row ({row, field:'units',
--     code:'fraction_base'}; a unit the import creates does not take fractions).
--     unit_upsert writes the flag (key allows_fractions, boolean) and refuses turning it off while a fractional quantity of the unit is open:
--     IN_USE {field:'allows_fractions', reason:'fractions_in_use', documents:[numbers, at most 20], balances:<items with a fractional balance>},
--     or while it is the base unit of an item with a non-integer factor: IN_USE {field:'allows_fractions', reason:'fractional_factors',
--     items:[codes, at most 20]} (R52). The open lines it looks at include the BASE quantity of lines of items based on the unit (R54).
--     onboarding_create_company: كيلو, جرام and لتر allow fractions, حبة and كرتونة do not.
--     Existing data (BACKFILL T003-12, only when the column is added, so a re-run never overrides an owner's later choice): the seeded
--     continuous units (name كيلو / جرام / لتر) allow fractions; any other unit allows them ONLY when a fractional quantity of it is
--     recorded anywhere (document lines of any status, counts, balances, stock moves; the weighed-item exemption counts as whole), so
--     nothing that exists becomes invalid; and (R52) the base unit of every item with a non-integer factor allows fractions — the option that
--     never blocks an apply on data that was valid before (the alternative, refusing such items, would abort the deploy). GUARD T003-12 then
--     aborts the migration if a stored entered quantity, or such a factor on a whole-only base, still breaks the rules.
--  C. public.my_effective_permissions(p_company_id): the CALLER's own effective permission keys (role defaults with the company's
--     overrides, exactly private.role_grants), his role and branch scope; nothing about other members. Membership only, read-only companies
--     read. The shell's permission hints use it.
--  A and C are STABLE with statement_timeout 15s (R53): PostgREST runs them in a read-only transaction, so they write nothing and the
--     rate-limit hook never counts them against the caller's rpc:* budget (no user-keyed rule names them; invariant 13 holds).
-- Every redefined function is the latest earlier body (named at each) plus the lines marked "T003 9c (O22)" / "T003 9c (R52)"; signatures,
-- security definer, search_path, statement_timeout, grants (create or replace keeps them), authorization order, locks and audit are unchanged.
-- Dollar quoting: every body and DO block has its own tag, mz12_ followed by its name; there is no empty tag and no q tag, so a staging
-- wrapper may use either (review m-9).
set local lock_timeout = '5s';

-- ================================================================ B. the column, the backfill, the guard
-- ==== BEGIN BACKFILL T003-12 ====
-- (the O22 rule is written four times: private.qty_fraction_check, here, GUARD T003-12 and the IN_USE query of unit_upsert; change all four)
do $mz12_backfill$
begin
  if not exists (select 1 from pg_attribute a where a.attrelid = 'public.units'::regclass and a.attname = 'allows_fractions' and not a.attisdropped) then
    alter table public.units add column allows_fractions boolean not null default false;
    execute $mz12_backfill_q$
      with q as (
        select l.company_id, l.item_id, l.unit_id, l.qty from public.stock_transfer_lines l
        union all select l.company_id, l.item_id, l.unit_id, l.qty_received from public.stock_transfer_lines l where l.qty_received is not null
        union all select l.company_id, l.item_id, l.unit_id, l.qty from public.stock_adjustment_lines l
        -- R54: the base quantity of every transfer and write-off line, in the item's base unit (an open pre-12 draft of «0.5 كيلو» of a
        -- piece-based item would otherwise send half a piece later: send uses the stored base quantity)
        union all select l.company_id, l.item_id, i.base_unit_id, l.base_qty from public.stock_transfer_lines l
                    join public.items i on i.company_id = l.company_id and i.id = l.item_id
        union all select l.company_id, l.item_id, i.base_unit_id, l.received_base_qty from public.stock_transfer_lines l
                    join public.items i on i.company_id = l.company_id and i.id = l.item_id where l.received_base_qty is not null
        union all select l.company_id, l.item_id, i.base_unit_id, l.base_qty from public.stock_adjustment_lines l
                    join public.items i on i.company_id = l.company_id and i.id = l.item_id
        union all select l.company_id, l.item_id, i.base_unit_id, l.counted_qty from public.stock_count_lines l
                    join public.items i on i.company_id = l.company_id and i.id = l.item_id where l.counted_qty is not null
        union all select sb.company_id, sb.item_id, i.base_unit_id, sb.qty from public.stock_balances sb
                    join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
        union all select m.company_id, m.item_id, i.base_unit_id, m.qty from public.stock_moves m
                    join public.items i on i.company_id = m.company_id and i.id = m.item_id),
      frac as (
        select distinct q.company_id, q.unit_id from q join public.items i on i.company_id = q.company_id and i.id = q.item_id
         where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
      update public.units u set allows_fractions = true
       where u.name_ar in ('كيلو', 'جرام', 'لتر')
          or exists (select 1 from frac f where f.company_id = u.company_id and f.unit_id = u.id)
          -- R52: the base unit of an item with a non-integer factor (its balance in that unit may be fractional). This switches the unit on
          -- for the whole company (review N-7): kept so that nothing existing becomes invalid; once such items' factors are fixed (or the
          -- smallest unit made their base), the owner can turn it off again in the units screen (unit_upsert checks that nothing is open)
          or exists (select 1 from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
                      where i.company_id = u.company_id and i.base_unit_id = u.id and iu.factor <> trunc(iu.factor))
    $mz12_backfill_q$;
  end if;
end $mz12_backfill$;
-- ==== END BACKFILL T003-12 ====

-- ==== BEGIN GUARD T003-12 ====
-- (the O22 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, here and the IN_USE query of unit_upsert; change all four)
do $mz12_guard$
declare
  v_n int;
  v_list text;
  v_bad text[];
begin
  with q as (
    select l.company_id, 'transfer line ' || l.id::text as what, l.item_id, l.unit_id, l.qty from public.stock_transfer_lines l
    union all select l.company_id, 'transfer receipt ' || l.id::text, l.item_id, l.unit_id, l.qty_received from public.stock_transfer_lines l where l.qty_received is not null
    union all select l.company_id, 'write-off line ' || l.id::text, l.item_id, l.unit_id, l.qty from public.stock_adjustment_lines l
    union all select l.company_id, 'count line ' || l.id::text, l.item_id, i.base_unit_id, l.counted_qty from public.stock_count_lines l
                join public.items i on i.company_id = l.company_id and i.id = l.item_id where l.counted_qty is not null
    -- R54: the base quantity of OPEN lines (transfer drafts and transfers in transit, write-off drafts) against the base unit
    union all select l.company_id, 'transfer line (base) ' || l.id::text, l.item_id, i.base_unit_id, l.base_qty from public.stock_transfer_lines l
                join public.stock_transfers t on t.company_id = l.company_id and t.id = l.transfer_id
                join public.items i on i.company_id = l.company_id and i.id = l.item_id where t.status in ('draft', 'sent')
    union all select l.company_id, 'write-off line (base) ' || l.id::text, l.item_id, i.base_unit_id, l.base_qty from public.stock_adjustment_lines l
                join public.stock_adjustments a on a.company_id = l.company_id and a.id = l.adjustment_id
                join public.items i on i.company_id = l.company_id and i.id = l.item_id where a.status = 'draft'),
  bad as (
    select q.what from q
      join public.items i on i.company_id = q.company_id and i.id = q.item_id
      join public.units u on u.company_id = q.company_id and u.id = q.unit_id
     where q.qty <> trunc(q.qty) and not u.allows_fractions and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
  select array_agg(bad.what order by bad.what) into v_bad from bad;
  v_n := coalesce(cardinality(v_bad), 0);
  if v_n > 0 then
    v_list := array_to_string(v_bad[1:20], ', ');
    raise exception 'T003-12 guard: % stored quantities are fractional in a unit that does not allow fractions (first: %); nothing was changed', v_n, v_list;
  end if;
  -- R52: no item keeps a non-integer factor on a base unit that does not take fractions
  select array_agg(x.code order by x.code) into v_bad
    from (select distinct i.company_id::text || ':' || i.code as code from public.items i
            join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
            join public.units u on u.company_id = i.company_id and u.id = i.base_unit_id
           where iu.factor <> trunc(iu.factor) and not u.allows_fractions) x;
  v_n := coalesce(cardinality(v_bad), 0);
  if v_n > 0 then
    raise exception 'T003-12 guard: % items have a non-integer unit factor on a base unit that does not allow fractions (first: %); nothing was changed',
      v_n, array_to_string(v_bad[1:20], ', ');
  end if;
end $mz12_guard$;
-- ==== END GUARD T003-12 ====

-- ================================================================ private.qty_fraction_check
-- The one rule of O22 and R54, for the five quantity paths below. Null when the quantity is fine, else the error's code and words:
--  * O22, the entered quantity in its unit: whole, unless the unit allows fractions; a weighed item in its BASE unit takes at most 3
--    decimals, always (the scale's grams), even when that unit allows more -> {code:'fraction_not_allowed'};
--  * R54 (controller ruling), the quantity converted to the item's base unit when the line is in another unit: on a base unit that does not
--    allow fractions, qty x factor must be whole (a weighed item: at most 3 decimals) -> {code:'fraction_base_qty', unit, qty, base_unit,
--    base_qty} (names and plain numbers for the message «0.5 كيلو = 0.5 حبة …»). A base unit that allows fractions adds nothing.
-- Invariant: the balance of an item always obeys its base unit's fraction rule; later sales/POS and purchase paths call this same check.
-- Volatile: before it accepts a fraction through a flag it takes that unit row FOR SHARE (the entered unit for O22, the base unit for R54),
-- so unit_upsert (FOR UPDATE, then it looks for open fractions) and a save that adds one never pass each other. Not security definer: only
-- the definer functions below call it. (The rule is written four times: here, BACKFILL T003-12, GUARD T003-12 and unit_upsert's IN_USE query.)
create or replace function private.qty_fraction_check(p_company uuid, p_item uuid, p_unit uuid, p_qty numeric, p_factor numeric)
returns jsonb
language plpgsql set search_path = ''
as $mz12_qty_fraction_check$
declare
  v_weighed boolean;
  v_base uuid;
  v_allows boolean;
  v_b numeric;
begin
  if p_qty is null then
    return null;
  end if;
  select i.is_weighed, i.base_unit_id into v_weighed, v_base from public.items i where i.company_id = p_company and i.id = p_item;
  if not found then
    return null;                                    -- the callers only ask for an item they found
  end if;
  -- O22: the entered quantity in its unit (in the base unit this is also R54's rule)
  if v_weighed and v_base = p_unit then
    return case when p_qty = round(p_qty, 3) then null else jsonb_build_object('code', 'fraction_not_allowed') end;
  end if;
  if p_qty <> trunc(p_qty) then
    select u.allows_fractions into v_allows from public.units u where u.company_id = p_company and u.id = p_unit for share;
    if not coalesce(v_allows, false) then
      return jsonb_build_object('code', 'fraction_not_allowed');
    end if;
  end if;
  -- R54: converted to a base unit that does not allow fractions
  if p_unit is distinct from v_base and p_factor is not null then
    v_b := p_qty * p_factor;
    if v_b <> trunc(v_b) and not (v_weighed and v_b = round(v_b, 3)) then
      select u.allows_fractions into v_allows from public.units u where u.company_id = p_company and u.id = v_base for share;
      if not coalesce(v_allows, false) then
        return jsonb_build_object('code', 'fraction_base_qty',
          'unit', (select u.name_ar from public.units u where u.company_id = p_company and u.id = p_unit), 'qty', trim_scale(p_qty)::text,
          'base_unit', (select u.name_ar from public.units u where u.company_id = p_company and u.id = v_base), 'base_qty', trim_scale(v_b)::text);
      end if;
    end if;
  end if;
  return null;
end $mz12_qty_fraction_check$;
revoke all on function private.qty_fraction_check(uuid, uuid, uuid, numeric, numeric) from public, anon, authenticated;

-- ================================================================ private.opening_stock_rows (latest earlier body: 20261218000006)
create or replace function private.opening_stock_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_opening_stock_rows$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  v_errs jsonb[] := '{}';
  v_outs jsonb[] := '{}';
  v_post jsonb[] := '{}';
  v_branches uuid[] := '{}';
  v_value numeric := 0;
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_n0 int;
  v_wh public.warehouses%rowtype;
  v_wfound boolean;
  v_item public.items%rowtype;
  v_ifound boolean;
  v_unit uuid;
  v_factor numeric;
  v_cnt int;
  v_txt text;
  v_qty numeric;
  v_cost numeric;
  v_base numeric;
  v_cbase numeric;
  v_bno text;
  v_exp date;
  v_bt public.batches%rowtype;
  v_btfound boolean;
  v_fixexp boolean;
  v_amount numeric;
  v_all jsonb;
begin
  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    -- every per-row variable starts empty: nothing of an earlier row may leak into this one (fix round 1, I1)
    v_wh := null; v_wfound := false; v_item := null; v_ifound := false; v_unit := null; v_factor := null; v_txt := null;
    v_qty := null; v_cost := null; v_base := null; v_cbase := null; v_bno := null; v_exp := null; v_bt := null; v_btfound := false;
    v_fixexp := false; v_amount := null;

    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;

    -- ---------------------------------------------------------------- warehouse
    if jsonb_typeof(v_row -> 'warehouse_code') in ('string', 'number') and btrim(v_row ->> 'warehouse_code') <> '' then
      select * into v_wh from public.warehouses w where w.company_id = p_company and w.code = btrim(v_row ->> 'warehouse_code');
      v_wfound := found;
      if not v_wfound then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'not_found'));
      else
        v_branches := array_append(v_branches, v_wh.branch_id);
        if v_wh.kind = 'transit' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'transit'));
        elsif not v_wh.is_active then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'inactive'));
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'warehouse_code'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'warehouse', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- item
    if jsonb_typeof(v_row -> 'item_code') in ('string', 'number') and btrim(v_row ->> 'item_code') <> '' then
      select * into v_item from public.items i where i.company_id = p_company and lower(i.code) = lower(btrim(v_row ->> 'item_code'));
      v_ifound := found;
      if not v_ifound then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_found'));
      elsif v_item.kind <> 'stock' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'not_stock'));
        v_ifound := false;
      elsif not v_item.is_active then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'inactive'));
        v_ifound := false;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'item_code'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'item', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- unit (one of the item's units; name_ar first, else name_en)
    if jsonb_typeof(v_row -> 'unit') = 'string' and btrim(v_row ->> 'unit') <> '' then
      if v_ifound then
        select iu.unit_id, iu.factor into v_unit, v_factor
          from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
         where iu.company_id = p_company and iu.item_id = v_item.id and u.name_ar = btrim(v_row ->> 'unit');
        if v_unit is null then
          select count(*)::int, (array_agg(iu.unit_id))[1], (array_agg(iu.factor))[1] into v_cnt, v_unit, v_factor
            from public.item_units iu join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
           where iu.company_id = p_company and iu.item_id = v_item.id and lower(u.name_en) = lower(btrim(v_row ->> 'unit'));
          if v_cnt > 1 then
            v_unit := null; v_factor := null;
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'ambiguous'));
          elsif v_cnt = 0 then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'not_found'));
          end if;
        end if;
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'unit'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'required'));
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit', 'code', 'invalid'));
    end if;

    -- ---------------------------------------------------------------- batch and expiry
    if v_ifound then
      if not v_item.track_batches then
        if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') <> 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'not_tracked'));
        end if;
        if coalesce(jsonb_typeof(v_row -> 'expiry_date'), 'null') <> 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'not_tracked'));
        end if;
      else
        if coalesce(jsonb_typeof(v_row -> 'batch_no'), 'null') = 'null' then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'BATCH_REQUIRED'));
        elsif jsonb_typeof(v_row -> 'batch_no') in ('string', 'number') and btrim(v_row ->> 'batch_no') <> ''
              and char_length(btrim(v_row ->> 'batch_no')) <= 60 then
          v_bno := btrim(v_row ->> 'batch_no');
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'batch_no', 'code', 'invalid'));
        end if;
        if coalesce(jsonb_typeof(v_row -> 'expiry_date'), 'null') <> 'null' then
          if jsonb_typeof(v_row -> 'expiry_date') = 'string' and (v_row ->> 'expiry_date') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
            begin
              v_exp := (v_row ->> 'expiry_date')::date;
            exception when others then
              v_exp := null;
            end;
          end if;
          if v_exp is null then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'invalid'));
          end if;
        end if;
        if v_bno is not null then
          select * into v_bt from public.batches b where b.company_id = p_company and b.item_id = v_item.id and b.batch_no = v_bno;
          v_btfound := found;
          if v_btfound and v_exp is not null and v_bt.expiry_date is distinct from v_exp then
            -- a batch only the undone documents touched (their openings and reversals) takes the corrected date (R29)
            if exists (select 1 from public.stock_moves m where m.company_id = p_company and m.item_id = v_item.id and m.batch_id = v_bt.id)
               and not exists (select 1 from public.stock_moves m
                                where m.company_id = p_company and m.item_id = v_item.id and m.batch_id = v_bt.id
                                  and not (m.source_type in ('opening_stock', 'opening_stock_undo')
                                           and exists (select 1 from public.stock_openings o
                                                        where o.company_id = p_company and o.id = m.source_id and o.status = 'undone'))) then
              v_fixexp := true;
            else
              v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'expiry_date', 'code', 'conflict'));
            end if;
          end if;
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- quantity and cost
    v_txt := case when jsonb_typeof(v_row -> 'qty') in ('number', 'string') then v_row ->> 'qty' end;
    if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
      v_qty := v_txt::numeric;
      if v_factor is not null then
        v_base := v_qty * v_factor;
        if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid'));
          v_base := null;
        end if;
      end if;
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'qty', 'code', 'invalid'));
    end if;
    -- T003 9c (O22) / R54: a quantity in a unit that does not allow fractions is a whole number (a weighed item: up to 3 decimals in its base unit),
    -- and on a whole-only base unit the quantity converted to base is too (fraction_not_allowed / fraction_base_qty)
    if v_ifound and v_qty is not null and v_unit is not null then
      v_fx := private.qty_fraction_check(p_company, v_item.id, v_unit, v_qty, v_factor);
      if v_fx is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'qty') || v_fx);
      end if;
    end if;
    v_txt := case when jsonb_typeof(v_row -> 'unit_cost') in ('number', 'string') then v_row ->> 'unit_cost' end;
    if coalesce(jsonb_typeof(v_row -> 'unit_cost'), 'null') = 'null' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'required'));
    elsif v_txt is not null and v_txt ~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' then
      v_cost := v_txt::numeric;
      if v_factor is not null then
        v_cbase := round(v_cost / v_factor, 10);
        if v_base is not null and round(v_base * v_cbase, 2) >= 1000000000000000 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'overflow'));
          v_cbase := null;
        end if;
      end if;
    else
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'unit_cost', 'code', 'invalid'));
    end if;

    if cardinality(v_errs) = v_n0 then
      v_amount := round(v_base * v_cbase, 2);
      v_value := v_value + v_amount;
      v_outs := array_append(v_outs, jsonb_build_object('row', v_i, 'warehouse_id', v_wh.id, 'branch_id', v_wh.branch_id,
                 'item_id', v_item.id, 'track', v_item.track_batches, 'batch_no', v_bno, 'expiry_date', v_exp,
                 'batch_id', case when v_btfound then v_bt.id end, 'fix_expiry', v_fixexp, 'base_qty', v_base, 'unit_cost_base', v_cbase));
    end if;
  end loop;

  -- ---------------------------------------------------------------- the key: once per payload, once ever (documents that are not undone)
  select coalesce(array_agg(jsonb_build_object('row', x.rw, 'field', 'item', 'code', x.code) order by x.rw), '{}') into v_post
    from (select o.rw,
                 case when o.rn > 1 then 'duplicate_row'
                      when exists (select 1 from public.stock_moves m
                                    where m.company_id = p_company and m.warehouse_id = o.wh and m.item_id = o.it
                                      and m.move_type = 'opening' and (o.bt is not null or not o.track)
                                      and m.batch_id is not distinct from o.bt
                                      and exists (select 1 from public.stock_openings d
                                                   where d.company_id = m.company_id and d.id = m.source_id and d.status = 'posted'))
                      then 'already_opened' end as code
            from (select (e ->> 'row')::int as rw, (e ->> 'warehouse_id')::uuid as wh, (e ->> 'item_id')::uuid as it,
                         (e ->> 'batch_id')::uuid as bt, (e ->> 'track')::boolean as track,
                         row_number() over (partition by e ->> 'warehouse_id', e ->> 'item_id', coalesce(e ->> 'batch_no', '')
                                            order by (e ->> 'row')::int) as rn
                    from unnest(v_outs) e) o) x
   where x.code is not null;

  -- one batch, one expiry date per payload: a later row with another date than the first dated row of the same (item, batch_no) conflicts
  -- (no silent last-row-wins, for new batches and corrected ones alike). For a NEW batch an undated row takes part too (fix round 4,
  -- m-1): its rows must agree, undated included, in any order, so the batch is never created without a date another row declares.
  v_post := v_post || coalesce((
    select array_agg(jsonb_build_object('row', y.rw, 'field', 'expiry_date', 'code', 'conflict') order by y.rw)
      from (select o.rw, o.ex, first_value(o.ex) over (partition by o.it, o.bno order by o.rw) as fe
              from (select (e ->> 'row')::int as rw, (e ->> 'item_id')::uuid as it, e ->> 'batch_no' as bno, (e ->> 'expiry_date')::date as ex
                      from unnest(v_outs) e
                     where e ->> 'batch_no' is not null and (e ->> 'expiry_date' is not null or e ->> 'batch_id' is null)) o) y
     where y.ex is distinct from y.fe), '{}');

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.n), '[]'::jsonb) into v_all
    from unnest(v_errs || v_post) with ordinality t(e, n);

  return jsonb_build_object('errors', v_all, 'rows', to_jsonb(v_outs), 'branches', to_jsonb(v_branches), 'value', v_value,
                            'truncated', v_trunc);
end $mz12_opening_stock_rows$;
revoke execute on function private.opening_stock_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ stock_transfer_save_draft (latest earlier body: 20261218000007)
create or replace function public.stock_transfer_save_draft(p_company_id uuid, p_transfer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_transfer_save$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_staged boolean := false;
  v_note text;
  v_cur public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_sw public.warehouses%rowtype;
  v_dw public.warehouses%rowtype;
  v_swf boolean := false;
  v_dwf boolean := false;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_bt boolean;
  v_lnote text;
  v_seen text[] := '{}';
  v_key text;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_replay boolean := false;
  v_created boolean := false;
  v_number text;
  v_auto boolean;
  v_n0 int;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape (header only)
  if p_transfer is null or jsonb_typeof(p_transfer) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'transfer', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_transfer) k loop
    if v_k not in ('id', 'request_id', 'source_warehouse_id', 'dest_warehouse_id', 'note', 'staged', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_transfer -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_transfer ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_transfer -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_transfer ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if coalesce(jsonb_typeof(p_transfer -> 'staged'), 'null') <> 'null' then
    if jsonb_typeof(p_transfer -> 'staged') = 'boolean' then
      v_staged := (p_transfer ->> 'staged')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'staged', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_transfer -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the warehouses named, their branches' scope, the stored draft
  if jsonb_typeof(p_transfer -> 'source_warehouse_id') = 'string' then
    begin
      select * into v_sw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'source_warehouse_id')::uuid;
      v_swf := found;
    exception when others then
      v_swf := false;
    end;
  end if;
  if jsonb_typeof(p_transfer -> 'dest_warehouse_id') = 'string' then
    begin
      select * into v_dw from public.warehouses w where w.company_id = p_company_id and w.id = (p_transfer ->> 'dest_warehouse_id')::uuid;
      v_dwf := found;
    exception when others then
      v_dwf := false;
    end;
  end if;
  if v_swf and v_sw.branch_id is not null then
    perform private.authorize(p_company_id, 'inventory.transfer', v_sw.branch_id);
  end if;
  if v_id is not null then
    select * into v_cur from public.stock_transfers t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_cur.source_branch_id);
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
  end if;
  v_hash := md5((p_transfer - 'request_id')::text);

  -- ---------------------------------------------------------------- the replay (a new document only), after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.source_branch_id);
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_id := v_prev.id;
      v_cur := v_prev;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the header, state-dependent
    if v_swf then
      if v_sw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'transit');
      elsif not v_sw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'source_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'source_warehouse_id') <> 'string' or (p_transfer ->> 'source_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'source_warehouse_id', 'code', 'not_found');
    end if;
    if v_dwf then
      if v_dw.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'transit');
      elsif not v_dw.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'inactive');
      elsif v_swf and v_sw.id = v_dw.id then
        v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'same');
      end if;
    elsif coalesce(jsonb_typeof(p_transfer -> 'dest_warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_transfer -> 'dest_warehouse_id') <> 'string' or (p_transfer ->> 'dest_warehouse_id') !~* '^[0-9a-f-]{36}$' then
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'dest_warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_transfer -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_transfer -> 'note') = 'string' and char_length(btrim(p_transfer ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_transfer ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_bt := false; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'note') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'item_id') <> 'string' then raise exception 'x'; end if;
          select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid
             for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
          v_itemf := found;
          if not v_itemf then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
          elsif v_item.kind <> 'stock' then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
            v_itemf := false;
          elsif not v_item.is_active then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'inactive');
            v_itemf := false;
          end if;
        exception when others then
          v_itemf := false;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
        end;
      end if;
      -- unit (one of the item's units)
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'required');
      else
        begin
          if jsonb_typeof(v_line -> 'unit_id') <> 'string' then raise exception 'x'; end if;
          v_unit := (v_line ->> 'unit_id')::uuid;
          if v_itemf then
            select iu.factor into v_factor from public.item_units iu
             where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
            if v_factor is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
            end if;
          end if;
        exception when others then
          v_unit := null;
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
        end;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- T003 9c (O22) / R54: the quantity in the line's unit, and on a whole-only base unit the quantity converted to base
      if v_itemf and v_qty is not null and v_factor is not null then
        v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
        if v_fx is not null then
          v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
        end if;
      end if;
      -- batch
      if v_itemf then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        else
          begin
            if jsonb_typeof(v_line -> 'batch_id') <> 'string' then raise exception 'x'; end if;
            select b.id into v_batch from public.batches b
             where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
            if v_batch is null then
              v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
            end if;
          exception when others then
            v_batch := null;
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
          end;
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      -- one (item, batch) once
      if v_itemf and jsonb_array_length(v_errors) = v_n0 then
        v_key := v_item.id::text || ':' || coalesce(v_batch::text, '');
        if v_key = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_key;
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', v_factor,
                                               'qty', v_qty, 'base_qty', v_base, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- write
    v_auto := v_sw.branch_id = v_dw.branch_id and not v_staged;
    if v_id is null then
      v_created := true;
      v_id := gen_random_uuid();
      v_number := private.next_number(p_company_id, v_sw.branch_id, 'trf');
      insert into public.stock_transfers (id, company_id, number, status, source_warehouse_id, dest_warehouse_id, source_branch_id, dest_branch_id,
                                          note, auto_receive, client_request_id, request_hash, created_by, updated_by)
      values (v_id, p_company_id, v_number, 'draft', v_sw.id, v_dw.id, v_sw.branch_id, v_dw.branch_id, v_note, v_auto, v_req, v_hash,
              auth.uid(), auth.uid());
    else
      v_number := v_cur.number;
      update public.stock_transfers t
         set source_warehouse_id = v_sw.id, dest_warehouse_id = v_dw.id, source_branch_id = v_sw.branch_id, dest_branch_id = v_dw.branch_id,
             note = v_note, auto_receive = v_auto, request_hash = v_hash, updated_at = now(), updated_by = auth.uid()
       where t.company_id = p_company_id and t.id = v_id;
      delete from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id;
    end if;
    insert into public.stock_transfer_lines (company_id, transfer_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, note)
    select p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
           (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'note'
      from jsonb_array_elements(v_rows) x;
    perform private.audit_event(p_company_id, 'stock_transfer_save_draft', 'stock_transfers', v_id, v_number,
      jsonb_build_object('created', v_created, 'lines', jsonb_array_length(v_rows), 'auto_receive', v_auto));
  else
    v_number := v_cur.number;
    v_auto := v_cur.auto_receive;
  end if;

  return jsonb_build_object('id', v_id, 'number', v_number, 'status', 'draft', 'auto_receive', v_auto, 'created', v_created,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'qty', l.qty) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_transfer_save$;

-- ================================================================ stock_transfer_receive (latest earlier body: 20261218000007)
create or replace function public.stock_transfer_receive(p_company_id uuid, p_transfer_id uuid, p_lines jsonb, p_approval jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_transfer_receive$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_arr jsonb;
  v_el jsonb;
  v_i int := 0;
  v_txt text;
  v_md5 text;
  v_pre public.stock_transfers%rowtype;
  v_prev public.stock_transfers%rowtype;
  v_doc public.stock_transfers%rowtype;
  v_status text;
  v_pass int;
  v_replay boolean := false;
  v_seen uuid[] := '{}';
  v_lid uuid;
  v_ln public.stock_transfer_lines%rowtype;
  v_q numeric;
  v_qbase numeric;
  v_note text;
  v_short boolean := false;
  v_plan jsonb := '[]'::jsonb;        -- {line_id, q, base, note} per payload element
  v_covered int := 0;
  v_approver uuid;
  v_role text;                        -- the receiver's company role (the owner exception)
  v_self boolean := false;            -- an owner receiving a shortage approves it himself
  v_items uuid[];
  v_transit uuid;
  v_tz text;
  v_date date;
  v_at timestamptz := now();
  r record;
  v_x numeric;
  v_part numeric;
  v_loss numeric;
  v_out jsonb;
  v_in jsonb;
  v_w jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_res jsonb := '{}'::jsonb;         -- line_no -> {part, loss}
  v_rl jsonb := '[]'::jsonb;
  v_sl jsonb := '[]'::jsonb;
  v_entry uuid;
  v_sentry uuid;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_lines) = 'array' then
    v_arr := p_lines;
  elsif jsonb_typeof(p_lines) = 'object' and (p_lines ? 'lines' or p_lines ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_lines) k loop
      if v_k not in ('lines', 'request_id') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_lines -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_lines -> 'request_id') <> 'string' then raise exception 'x'; end if;
        v_req := (p_lines ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_arr := p_lines -> 'lines';
  end if;
  if jsonb_typeof(v_arr) is distinct from 'array' or jsonb_array_length(v_arr) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_arr) > 200 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200)))::text;
  end if;
  for v_el in select e from jsonb_array_elements(v_arr) e loop
    v_i := v_i + 1;
    v_lid := null;
    if jsonb_typeof(v_el) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_el) k loop
      if v_k not in ('line_id', 'qty_received', 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_el -> 'line_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(v_el -> 'line_id') <> 'string' then raise exception 'x'; end if;
        v_lid := (v_el ->> 'line_id')::uuid;
        if v_lid = any (v_seen) then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'duplicate');
        end if;
        v_seen := v_seen || v_lid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'invalid');
      end;
    end if;
    v_txt := case when jsonb_typeof(v_el -> 'qty_received') in ('number', 'string') then v_el ->> 'qty_received' end;
    if coalesce(jsonb_typeof(v_el -> 'qty_received'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'required');
    elsif v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(v_el -> 'note'), 'null') <> 'null'
       and (jsonb_typeof(v_el -> 'note') <> 'string' or char_length(btrim(v_el ->> 'note')) > 400) then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_md5 := md5(v_arr::text);

  select * into v_pre from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.transfer', v_pre.dest_branch_id);

  -- ---------------------------------------------------------------- the replay, then the one atomic transition (a second pass finds the
  -- winner of a race that carried the same request_id)
  -- one request_id is serialised per company: a second transfer using it waits, then finds the first and answers request_id/conflict
  -- (never a raw unique violation of stock_transfers_receive_request_uq)
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_transfer_receive:' || p_company_id::text || ':' || v_req::text, 0));
  end if;
  for v_pass in 1..2 loop
    if v_req is not null then
      select * into v_prev from public.stock_transfers t where t.company_id = p_company_id and t.receive_request_id = v_req;
      if found then
        perform private.authorize(p_company_id, 'inventory.transfer', v_prev.dest_branch_id);
        if v_prev.received_by is distinct from auth.uid() then
          raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
        end if;
        if v_prev.id <> p_transfer_id or v_prev.receive_hash is distinct from v_md5 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
        end if;
        v_replay := true;
        v_doc := v_prev;
        exit;
      end if;
    end if;
    if v_pass = 2 then
      select t.status into v_status from public.stock_transfers t where t.company_id = p_company_id and t.id = p_transfer_id;
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
    end if;
    update public.stock_transfers t
       set status = 'received', received_at = now(), received_by = auth.uid(), receive_request_id = v_req, receive_hash = v_md5,
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = p_transfer_id and t.status = 'sent'
    returning * into v_doc;
    exit when found;
  end loop;

  if not v_replay then
    if v_doc.dest_branch_id <> v_pre.dest_branch_id then
      perform private.authorize(p_company_id, 'inventory.transfer', v_doc.dest_branch_id);
    end if;

    -- -------------------------------------------------------------- the lines against the stored ones
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_arr) e loop
      v_i := v_i + 1;
      select * into v_ln from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (v_el ->> 'line_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line_id', 'code', 'not_found');
        continue;
      end if;
      v_covered := v_covered + 1;
      v_q := (v_el ->> 'qty_received')::numeric;
      v_note := nullif(btrim(v_el ->> 'note'), '');
      v_qbase := v_q * v_ln.factor;
      if v_q > v_ln.qty then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'exceeds_sent');
        continue;
      elsif v_qbase <> round(v_qbase, 6) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty_received', 'code', 'invalid');
        continue;
      end if;
      -- T003 9c (O22) / R54: the received quantity in the line's unit, and on a whole-only base unit qty_received x the line's stored factor
      v_fx := private.qty_fraction_check(p_company_id, v_ln.item_id, v_ln.unit_id, v_q, v_ln.factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty_received') || v_fx);
        continue;
      end if;
      if v_q < v_ln.qty then
        v_short := true;
        if v_note is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
        end if;
      end if;
      v_plan := v_plan || jsonb_build_object('line_id', v_ln.id, 'q', v_q, 'base', v_qbase, 'note', v_note);
    end loop;
    if v_covered < (select count(*) from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id)
       and not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'line_id') then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'incomplete');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the approval of a shortage (O6): another member holding inventory.adjust
    perform set_config('mizan.approver_id', '', true);
    if v_short then
      select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.user_id = auth.uid() and m.status = 'active';
      if v_role = 'owner' and (p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '') then
        v_self := true;                                  -- O16: the owner approves his own shortage; no approver is recorded (only when NO token is supplied: R37 m-3,
                                                         -- a supplied token is always verified, consumed and recorded, by the branch below)
      else
        if p_approval is null or jsonb_typeof(p_approval) <> 'object' or coalesce(p_approval ->> 'token', '') = '' then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        v_approver := private.verify_approval(p_company_id, p_approval, 'inventory.adjust',
                        jsonb_build_object('type', 'stock_transfer', 'id', v_doc.id, 'reason', 'transfer_shortage'));
        if exists (select 1 from public.company_members m where m.company_id = p_company_id and m.id = v_approver and m.user_id = auth.uid()) then
          raise exception using errcode = 'P0001', message = 'APPROVAL_REQUIRED', detail = jsonb_build_object('reason', 'transfer_shortage')::text;
        end if;
        -- R32: the loss is charged to the SOURCE branch, so the approver must cover it (all_branches or a member_branches row)
        if not exists (select 1 from public.company_members m
                        where m.company_id = p_company_id and m.id = v_approver
                          and (m.all_branches or exists (select 1 from public.member_branches mb
                                                          where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = v_doc.source_branch_id))) then
          raise exception using errcode = 'P0001', message = 'INVALID_APPROVER', detail = jsonb_build_object('reason', 'approver_branch')::text;
        end if;
        update public.stock_transfers t set shortage_approved_by = v_approver where t.company_id = p_company_id and t.id = v_doc.id;
      end if;
    end if;

    -- -------------------------------------------------------------- the moves (items locked ascending first)
    select array_agg(distinct l.item_id) into v_items from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id;
    perform private.lock_items(v_items);
    select w.id into v_transit from public.warehouses w where w.company_id = p_company_id and w.kind = 'transit';
    select c.timezone into v_tz from public.companies c where c.id = p_company_id;
    v_date := (v_at at time zone v_tz)::date;

    for r in select l.*, k.cost_amount as x from public.stock_transfer_lines l
               left join public.stock_transfer_line_costs k on k.company_id = l.company_id and k.line_id = l.id
              where l.company_id = p_company_id and l.transfer_id = v_doc.id
              order by l.item_id, l.batch_id nulls first, l.line_no loop
      v_x := coalesce(r.x, 0);
      select (e ->> 'base')::numeric, e ->> 'note' into v_qbase, v_note from jsonb_array_elements(v_plan) e where (e ->> 'line_id')::uuid = r.id;
      v_part := case when v_qbase = r.base_qty then v_x when v_qbase = 0 then 0 else round(v_x * v_qbase / r.base_qty, 2) end;
      if v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - v_qbase, null,
                   'transfer_out', 'stock_transfer', v_doc.id, r.id, v_at);
        v_in := private.apply_stock_move(p_company_id, v_doc.dest_branch_id, v_doc.dest_warehouse_id, r.item_id, r.batch_id, v_qbase, null,
                  'transfer_in', 'stock_transfer', v_doc.id, r.id, v_at, v_part);
        v_part := (v_in ->> 'cost_amount')::numeric;           -- exactly what the engine returned
        for v_w in select w from jsonb_array_elements(v_in -> 'warnings') w loop
          v_warn := v_warn || jsonb_build_object('code', v_w ->> 'code', 'line', r.line_no, 'detail', v_w -> 'detail');
        end loop;
      end if;
      if r.base_qty - v_qbase > 0 then
        v_out := private.apply_stock_move(p_company_id, v_doc.source_branch_id, v_transit, r.item_id, r.batch_id, - (r.base_qty - v_qbase), null,
                   'write_off', 'stock_transfer', v_doc.id, r.id, v_at);
      end if;
      v_res := v_res || jsonb_build_object(r.line_no::text, jsonb_build_object('part', v_part, 'loss', v_x - v_part));
    end loop;

    -- -------------------------------------------------------------- the entries, one pair per line in line order
    for r in select l.line_no from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id order by l.line_no loop
      v_part := (v_res -> r.line_no::text ->> 'part')::numeric;
      v_loss := (v_res -> r.line_no::text ->> 'loss')::numeric;
      if v_part > 0 then
        v_rl := v_rl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory', 'branch_id', v_doc.dest_branch_id, 'debit', v_part, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_part, 'memo', 'سطر ' || r.line_no));
      end if;
      if v_loss > 0 then
        v_sl := v_sl || jsonb_build_array(
          jsonb_build_object('account_key', 'inventory_loss', 'branch_id', v_doc.source_branch_id, 'debit', v_loss, 'memo', 'سطر ' || r.line_no),
          jsonb_build_object('account_key', 'goods_in_transit', 'branch_id', v_doc.source_branch_id, 'credit', v_loss, 'memo', 'سطر ' || r.line_no));
      end if;
    end loop;
    if jsonb_array_length(v_rl) > 0 then
      v_entry := private.post_journal(p_company_id, v_doc.dest_branch_id, v_date, 'stock_transfer_receive', v_doc.id,
                   'تحويل مخزني — استلام ' || v_doc.number, v_rl);
    end if;
    if jsonb_array_length(v_sl) > 0 then
      v_sentry := private.post_journal(p_company_id, v_doc.source_branch_id, v_date, 'stock_transfer_shortage', v_doc.id,
                    'تحويل مخزني — نقص عند الاستلام ' || v_doc.number, v_sl);
    end if;

    update public.stock_transfer_lines l
       set qty_received = (p ->> 'q')::numeric, received_base_qty = (p ->> 'base')::numeric, receive_note = p ->> 'note'
      from jsonb_array_elements(v_plan) p
     where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.id = (p ->> 'line_id')::uuid;

    perform private.audit_event(p_company_id, 'stock_transfer_receive', 'stock_transfers', v_doc.id, v_doc.number,
      jsonb_build_object('lines', jsonb_array_length(v_plan), 'shortage', v_short, 'entry_id', v_entry, 'shortage_entry_id', v_sentry,
                         'self_approved', v_self));
  else
    select e.id into v_entry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_receive' and e.source_id = v_doc.id;
    select e.id into v_sentry from public.journal_entries e
     where e.company_id = p_company_id and e.source_type = 'stock_transfer_shortage' and e.source_id = v_doc.id;
    v_short := exists (select 1 from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id and l.qty_received < l.qty);
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', 'received', 'shortage', v_short,
    'entry_id', v_entry, 'shortage_entry_id', v_sentry,
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'qty_sent', l.qty, 'qty_received', l.qty_received,
                                                           'qty_short', l.qty - l.qty_received) order by l.line_no), '[]'::jsonb)
                from public.stock_transfer_lines l where l.company_id = p_company_id and l.transfer_id = v_doc.id),
    'warnings', case when v_replay then '[]'::jsonb else v_warn end)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_transfer_receive$;

-- ================================================================ stock_count_record (latest earlier body: 20261218000009)
create or replace function public.stock_count_record(p_company_id uuid, p_count_id uuid, p_lines jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_count_record$
declare
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_arr jsonb;
  v_el jsonb;
  v_i int := 0;
  v_txt text;
  v_md5 text;
  v_pre public.stock_counts%rowtype;
  v_cur public.stock_counts%rowtype;
  v_prevreq public.stock_count_record_requests%rowtype;
  v_replay boolean := false;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_batch uuid;
  v_cats uuid[];
  v_final jsonb := '{}'::jsonb;        -- 'item:batch' -> {item_id, batch_id, qty}
  v_key text;
  v_e jsonb;
  v_new uuid[];
  v_book numeric;
  v_next int;
  v_exists boolean;
  v_n int := 0;
  v_recorded int;
  v_n0 int;
begin
  perform private.authorize(p_company_id, 'inventory.count');

  -- ---------------------------------------------------------------- shape
  if jsonb_typeof(p_lines) = 'array' then
    v_arr := p_lines;
  elsif jsonb_typeof(p_lines) = 'object' and (p_lines ? 'lines' or p_lines ? 'request_id') then
    for v_k in select k from jsonb_object_keys(p_lines) k loop
      if v_k not in ('lines', 'request_id') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_lines -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_lines -> 'request_id') <> 'string' then raise exception 'x'; end if;
        v_req := (p_lines ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_arr := p_lines -> 'lines';
  end if;
  if jsonb_typeof(v_arr) is distinct from 'array' or jsonb_array_length(v_arr) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_arr) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 500)))::text;
  end if;
  for v_el in select e from jsonb_array_elements(v_arr) e loop
    v_i := v_i + 1;
    if jsonb_typeof(v_el) <> 'object' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_el) k loop
      if v_k not in ('item_id', 'batch_id', 'counted_qty') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(v_el -> 'item_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(v_el -> 'item_id') <> 'string' then raise exception 'x'; end if;
        perform (v_el ->> 'item_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(v_el -> 'batch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_el -> 'batch_id') <> 'string' then raise exception 'x'; end if;
        perform (v_el ->> 'batch_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
      end;
    end if;
    v_txt := case when jsonb_typeof(v_el -> 'counted_qty') in ('number', 'string') then v_el ->> 'counted_qty' end;
    if coalesce(jsonb_typeof(v_el -> 'counted_qty'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'required');
    elsif v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' then
      v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'invalid');
    end if;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_md5 := md5(p_count_id::text || v_arr::text);

  select * into v_pre from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.count', v_pre.branch_id);

  -- ---------------------------------------------------------------- the replay, after the scope, before any state-dependent check
  if v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_count_record:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prevreq from public.stock_count_record_requests q where q.company_id = p_company_id and q.request_id = v_req;
    if found then
      -- the stored request's count may belong to another branch: the caller's scope over it comes first
      perform private.authorize(p_company_id, 'inventory.count', (select k.branch_id from public.stock_counts k where k.company_id = p_company_id and k.id = v_prevreq.count_id));
      if v_prevreq.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prevreq.count_id <> p_count_id or v_prevreq.request_hash is distinct from v_md5 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_recorded := v_prevreq.recorded;
    end if;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the document row first (record, submit, post and cancel queue on it)
    select * into v_cur from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id for update;
    if v_cur.status <> 'in_progress' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_cur.branch_id <> v_pre.branch_id then
      perform private.authorize(p_company_id, 'inventory.count', v_cur.branch_id);
    end if;
    if v_cur.scope ->> 'kind' = 'category' then
      with recursive cat as (
        select c.id from public.item_categories c where c.company_id = p_company_id and c.id = (v_cur.scope ->> 'category_id')::uuid
        union
        select c.id from public.item_categories c join cat on c.parent_id = cat.id where c.company_id = p_company_id)
      select array_agg(cat.id) into v_cats from cat;
    end if;

    -- -------------------------------------------------------------- the lines against the items, the scope and the batches
    v_i := 0;
    for v_el in select e from jsonb_array_elements(v_arr) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_batch := null;
      select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_el ->> 'item_id')::uuid
         for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
      v_itemf := found;
      if not v_itemf then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
      elsif v_item.kind <> 'stock' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
        v_itemf := false;
      elsif not (v_cur.scope ->> 'kind' = 'all'
                 or (v_cur.scope ->> 'kind' = 'category' and v_item.category_id = any (v_cats))
                 or (v_cur.scope ->> 'kind' = 'items' and (v_cur.scope -> 'item_ids') ? v_item.id::text)) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'out_of_scope');
        v_itemf := false;
      end if;
      if v_itemf then
        if coalesce(jsonb_typeof(v_el -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        else
          select b.id into v_batch from public.batches b
           where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_el ->> 'batch_id')::uuid;
          if v_batch is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
        end if;
      end if;
      -- T003 9c (O22): a count is entered in the item's base unit
      if v_itemf and private.qty_fraction_check(p_company_id, v_item.id, v_item.base_unit_id, (v_el ->> 'counted_qty')::numeric, 1) is not null then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'counted_qty', 'code', 'fraction_not_allowed');
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        -- the last value wins, also inside one call
        v_final := v_final || jsonb_build_object(v_item.id::text || ':' || coalesce(v_batch::text, ''),
                     jsonb_build_object('item_id', v_item.id, 'batch_id', v_batch, 'qty', (v_el ->> 'counted_qty')::numeric, 'line', v_i));
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- lines that are not on the sheet: lock their items (ascending), then book = balance now - moves after the start
    select array_agg(distinct (f.value ->> 'item_id')::uuid) into v_new from jsonb_each(v_final) f
     where not exists (select 1 from public.stock_count_lines l
                        where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (f.value ->> 'item_id')::uuid
                          and l.batch_id is not distinct from (f.value ->> 'batch_id')::uuid);
    if v_new is not null then
      -- (decision D) an item that gets its first line here is held by this count: the warehouse's claim lock, refuse the items another open
      -- count holds (each on its line), then hold them; only then the item locks
      perform pg_advisory_xact_lock(hashtextextended('stock_count_open:' || p_company_id::text || ':' || v_cur.warehouse_id::text, 0));
      for v_e in select f.value from jsonb_each(v_final) f
                  where exists (select 1 from public.stock_count_open_items o
                                 where o.company_id = p_company_id and o.warehouse_id = v_cur.warehouse_id
                                   and o.item_id = (f.value ->> 'item_id')::uuid and o.count_id <> p_count_id)
                  order by (f.value ->> 'line')::int loop
        v_errors := v_errors || jsonb_build_object('line', (v_e ->> 'line')::int, 'field', 'item_id', 'code', 'item_in_open_count', 'item_id', v_e ->> 'item_id');
      end loop;
      if jsonb_array_length(v_errors) > 0 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
      end if;
      insert into public.stock_count_open_items (company_id, warehouse_id, item_id, count_id)
      select p_company_id, v_cur.warehouse_id, u, p_count_id from unnest(v_new) u
      on conflict (company_id, warehouse_id, item_id) do nothing;
      -- final fix wave (M-10 / Task 6 m-1): the ON CONFLICT above only skips this count's own claims; a claim that another count holds after
      -- the insert (a refactor that drops the warehouse claim lock of stock_count_start would let one slip in) fails loudly, never silently
      for v_e in select f.value from jsonb_each(v_final) f
                  where exists (select 1 from public.stock_count_open_items o
                                 where o.company_id = p_company_id and o.warehouse_id = v_cur.warehouse_id
                                   and o.item_id = (f.value ->> 'item_id')::uuid and o.count_id <> p_count_id)
                  order by (f.value ->> 'line')::int loop
        v_errors := v_errors || jsonb_build_object('line', (v_e ->> 'line')::int, 'field', 'item_id', 'code', 'item_in_open_count', 'item_id', v_e ->> 'item_id');
      end loop;
      if jsonb_array_length(v_errors) > 0 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
      end if;
      perform private.lock_items(v_new);
    end if;
    select coalesce(max(l.line_no), 0) into v_next from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id;
    for v_e in select f.value from jsonb_each(v_final) f
                order by (f.value ->> 'item_id'), (f.value ->> 'batch_id') nulls first loop
      select true into v_exists from public.stock_count_lines l
       where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (v_e ->> 'item_id')::uuid
         and l.batch_id is not distinct from (v_e ->> 'batch_id')::uuid;
      if v_exists is true then
        update public.stock_count_lines l set counted_qty = (v_e ->> 'qty')::numeric, counted_by = auth.uid(), counted_at = now()
         where l.company_id = p_company_id and l.count_id = p_count_id and l.item_id = (v_e ->> 'item_id')::uuid
           and l.batch_id is not distinct from (v_e ->> 'batch_id')::uuid;
      else
        if v_next >= 2000 then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'count', 'code', 'too_many_lines', 'max', 2000)))::text;
        end if;
        select coalesce((select sum(sb.qty) from public.stock_balances sb
                          where sb.company_id = p_company_id and sb.warehouse_id = v_cur.warehouse_id and sb.item_id = (v_e ->> 'item_id')::uuid
                            and sb.batch_id is not distinct from (v_e ->> 'batch_id')::uuid), 0)
             - coalesce((select sum(m.qty) from public.stock_moves m
                          where m.company_id = p_company_id and m.warehouse_id = v_cur.warehouse_id and m.item_id = (v_e ->> 'item_id')::uuid
                            and m.batch_id is not distinct from (v_e ->> 'batch_id')::uuid and m.created_at > v_cur.started_at), 0)
          into v_book;
        v_next := v_next + 1;
        insert into public.stock_count_lines (company_id, count_id, line_no, item_id, batch_id, book_qty_at_start, counted_qty, counted_by, counted_at)
        values (p_company_id, p_count_id, v_next, (v_e ->> 'item_id')::uuid, (v_e ->> 'batch_id')::uuid, v_book, (v_e ->> 'qty')::numeric, auth.uid(), now());
      end if;
      v_exists := null;
      v_n := v_n + 1;
    end loop;
    v_recorded := v_n;
    if v_req is not null then
      insert into public.stock_count_record_requests (company_id, count_id, request_id, request_hash, recorded, created_by)
      values (p_company_id, p_count_id, v_req, v_md5, v_recorded, auth.uid());
    end if;
    perform private.audit_event(p_company_id, 'stock_count_record', 'stock_counts', p_count_id, v_cur.number,
      jsonb_build_object('recorded', v_recorded, 'request_id', v_req));
  else
    select * into v_cur from public.stock_counts k where k.company_id = p_company_id and k.id = p_count_id;
  end if;

  return jsonb_build_object('id', p_count_id, 'number', v_cur.number, 'status', v_cur.status, 'recorded', v_recorded,
    'lines_counted', (select count(*) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id and l.counted_qty is not null),
    'lines_total', (select count(*) from public.stock_count_lines l where l.company_id = p_company_id and l.count_id = p_count_id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_count_record$;

-- ================================================================ stock_adjustment_save_draft (latest earlier body: 20261218000010)
create or replace function public.stock_adjustment_save_draft(p_company_id uuid, p_adjustment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_write_off_save$
declare
  v_fx jsonb;                                       -- T003 9c (R54)
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_id uuid;
  v_req uuid;
  v_note text;
  v_reason text;
  v_wh public.warehouses%rowtype;
  v_whf boolean := false;
  v_pre public.stock_adjustments%rowtype;
  v_prev public.stock_adjustments%rowtype;
  v_doc public.stock_adjustments%rowtype;
  v_lines jsonb;
  v_line jsonb;
  v_i int := 0;
  v_txt text;
  v_item public.items%rowtype;
  v_itemf boolean;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_batch uuid;
  v_lreason text;
  v_lnote text;
  v_n0 int;
  v_rows jsonb := '[]'::jsonb;
  v_hash text;
  v_chash text;
  v_same boolean := false;
  v_replay boolean := false;
begin
  perform private.authorize(p_company_id, 'inventory.transfer');

  -- ---------------------------------------------------------------- shape
  if p_adjustment is null or jsonb_typeof(p_adjustment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'adjustment', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_adjustment) k loop
    if v_k not in ('id', 'request_id', 'warehouse_id', 'reason', 'note', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if coalesce(jsonb_typeof(p_adjustment -> 'request_id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'request_id') = 'string' and (p_adjustment ->> 'request_id') ~* c_uuid then
      v_req := (p_adjustment ->> 'request_id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_adjustment -> 'id'), 'null') <> 'null' then
    if jsonb_typeof(p_adjustment -> 'id') = 'string' and (p_adjustment ->> 'id') ~* c_uuid then
      v_id := (p_adjustment ->> 'id')::uuid;
    else
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end if;
  end if;
  v_lines := p_adjustment -> 'lines';
  if jsonb_typeof(v_lines) is distinct from 'array' or jsonb_array_length(v_lines) = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(v_lines) > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the stored draft's branch, the new warehouse's branch
  if v_id is not null then
    select * into v_pre from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id and a.kind = 'write_off';
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, 'inventory.transfer', v_pre.branch_id);
  end if;
  if jsonb_typeof(p_adjustment -> 'warehouse_id') = 'string' and (p_adjustment ->> 'warehouse_id') ~* c_uuid then
    select * into v_wh from public.warehouses w where w.company_id = p_company_id and w.id = (p_adjustment ->> 'warehouse_id')::uuid;
    v_whf := found;
  end if;
  if v_whf then
    perform private.authorize(p_company_id, 'inventory.transfer', v_wh.branch_id);
  end if;
  v_hash := md5((p_adjustment - 'request_id' - 'id')::text);

  -- ---------------------------------------------------------------- the replay of a creation, after the scope
  if v_id is null and v_req is not null then
    perform pg_advisory_xact_lock(hashtextextended('stock_adjustment_save_draft:' || p_company_id::text || ':' || v_req::text, 0));
    select * into v_prev from public.stock_adjustments a where a.company_id = p_company_id and a.client_request_id = v_req;
    if found then
      perform private.authorize(p_company_id, 'inventory.transfer', v_prev.branch_id);
      if v_prev.created_by is distinct from v_uid then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.request_hash is distinct from v_hash then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      v_replay := true;
      v_doc := v_prev;
    end if;
  end if;

  if not v_replay then
    if v_id is not null and v_pre.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_pre.status)::text;
    end if;

    -- -------------------------------------------------------------- the header
    if v_whf then
      if v_wh.kind = 'transit' then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'transit');
      elsif not v_wh.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'inactive');
      end if;
    elsif coalesce(jsonb_typeof(p_adjustment -> 'warehouse_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'warehouse_id') <> 'string' or (p_adjustment ->> 'warehouse_id') !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'invalid');
    else
      v_errors := v_errors || jsonb_build_object('field', 'warehouse_id', 'code', 'not_found');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'reason'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'required');
    elsif jsonb_typeof(p_adjustment -> 'reason') = 'string' and (p_adjustment ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
      v_reason := p_adjustment ->> 'reason';
    else
      v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
    end if;
    if coalesce(jsonb_typeof(p_adjustment -> 'note'), 'null') <> 'null' then
      if jsonb_typeof(p_adjustment -> 'note') = 'string' and char_length(btrim(p_adjustment ->> 'note')) <= 400 then
        v_note := nullif(btrim(p_adjustment ->> 'note'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'note', 'code', 'invalid');
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(v_lines) e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      v_item := null; v_itemf := false; v_unit := null; v_factor := null; v_qty := null; v_base := null; v_batch := null; v_lreason := v_reason; v_lnote := null;
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k loop
        if v_k not in ('item_id', 'unit_id', 'qty', 'batch_id', 'reason', 'note') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      -- item
      if coalesce(jsonb_typeof(v_line -> 'item_id'), 'null') = 'null' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'required');
      elsif jsonb_typeof(v_line -> 'item_id') <> 'string' or (v_line ->> 'item_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'invalid');
      else
        select * into v_item from public.items i where i.company_id = p_company_id and i.id = (v_line ->> 'item_id')::uuid
           for key share;   -- final fix wave (I-1): item_upsert (FOR UPDATE) never changes the item between this read and the line
        v_itemf := found;
        if not v_itemf then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_found');
        elsif v_item.kind <> 'stock' then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'item_id', 'code', 'not_stock');
          v_itemf := false;
        end if;
      end if;
      -- unit: one of the item's units, or (absent) its base unit
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        if v_itemf then
          v_unit := v_item.base_unit_id;
          select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
          v_factor := coalesce(v_factor, 1);
        end if;
      elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
      elsif v_itemf then
        v_unit := (v_line ->> 'unit_id')::uuid;
        select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_item.id and iu.unit_id = v_unit;
        if v_factor is null then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
        end if;
      end if;
      -- quantity
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is not null and v_txt ~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' and v_txt::numeric > 0 then
        v_qty := v_txt::numeric;
        if v_factor is not null then
          v_base := v_qty * v_factor;
          if v_base <> round(v_base, 6) or v_base >= 100000000000000 or v_base <= 0 then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
            v_base := null;
          end if;
        end if;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
      end if;
      -- T003 9c (O22) / R54: the quantity in the line's unit, and on a whole-only base unit the quantity converted to base
      if v_itemf and v_qty is not null and v_factor is not null then
        v_fx := private.qty_fraction_check(p_company_id, v_item.id, v_unit, v_qty, v_factor);
        if v_fx is not null then
          v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
        end if;
      end if;
      -- batch
      if v_itemf then
        if coalesce(jsonb_typeof(v_line -> 'batch_id'), 'null') = 'null' then
          if v_item.track_batches then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'BATCH_REQUIRED');
          end if;
        elsif not v_item.track_batches then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_tracked');
        elsif jsonb_typeof(v_line -> 'batch_id') <> 'string' or (v_line ->> 'batch_id') !~* c_uuid then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'invalid');
        else
          select b.id into v_batch from public.batches b
           where b.company_id = p_company_id and b.item_id = v_item.id and b.id = (v_line ->> 'batch_id')::uuid;
          if v_batch is null then
            v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'batch_id', 'code', 'not_found');
          end if;
        end if;
      end if;
      -- the line's own reason (optional override) and note
      if coalesce(jsonb_typeof(v_line -> 'reason'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'reason') = 'string' and (v_line ->> 'reason') in ('expired', 'damaged', 'lost', 'other') then
          v_lreason := v_line ->> 'reason';
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reason', 'code', 'invalid');
        end if;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'note'), 'null') <> 'null' then
        if jsonb_typeof(v_line -> 'note') = 'string' and char_length(btrim(v_line ->> 'note')) <= 400 then
          v_lnote := nullif(btrim(v_line ->> 'note'), '');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'invalid');
        end if;
      end if;
      if v_lreason = 'other' and v_lnote is null and v_note is null
         and not exists (select 1 from jsonb_array_elements(v_errors) e where (e ->> 'line')::int = v_i and e ->> 'field' = 'note') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'note', 'code', 'required');
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'item_id', v_item.id, 'batch_id', v_batch, 'unit_id', v_unit, 'factor', trim_scale(v_factor),
                                               'qty', trim_scale(v_qty), 'base_qty', trim_scale(v_base), 'reason', v_lreason, 'note', v_lnote);
      end if;
    end loop;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- the normalised content (E2): what an approver sees; scale-trimmed numbers, so 2 and 2.0 are the same content
    v_chash := md5(jsonb_build_object('warehouse_id', v_wh.id, 'reason', v_reason, 'note', v_note, 'lines', v_rows)::text);

    -- -------------------------------------------------------------- the document (its row is the first lock), then the number's sequence row
    if v_id is null then
      insert into public.stock_adjustments (company_id, number, kind, status, warehouse_id, branch_id, reason, note, makers, client_request_id, request_hash,
                                            content_hash, created_by, updated_by)
      values (p_company_id, private.next_number(p_company_id, v_wh.branch_id, 'adj'), 'write_off', 'draft', v_wh.id, v_wh.branch_id, v_reason, v_note,
              array[v_uid], v_req, v_hash, v_chash, v_uid, v_uid)
      returning * into v_doc;
    else
      select * into v_doc from public.stock_adjustments a where a.company_id = p_company_id and a.id = v_id for update;
      if v_doc.status <> 'draft' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
      end if;
      if v_doc.content_hash is not distinct from v_chash then
        v_same := true;                                  -- E2: an identical save changes nothing (no version, no maker, no audit row)
      else
        update public.stock_adjustments a
           set warehouse_id = v_wh.id, branch_id = v_wh.branch_id, reason = v_reason, note = v_note,
               makers = case when v_uid = any (a.makers) then a.makers else array_append(a.makers, v_uid) end,
               version = a.version + 1, content_hash = v_chash,
               updated_at = now(), updated_by = v_uid
         where a.company_id = p_company_id and a.id = v_id and a.status = 'draft'
         returning * into v_doc;
        delete from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id;
      end if;
    end if;
    if not v_same then
      insert into public.stock_adjustment_lines (company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason, note)
      select p_company_id, v_doc.id, (x ->> 'line_no')::int, (x ->> 'item_id')::uuid, (x ->> 'batch_id')::uuid, (x ->> 'unit_id')::uuid,
             (x ->> 'factor')::numeric, (x ->> 'qty')::numeric, (x ->> 'base_qty')::numeric, x ->> 'reason', x ->> 'note'
        from jsonb_array_elements(v_rows) x;
      perform private.audit_event(p_company_id, 'stock_adjustment_save_draft', 'stock_adjustments', v_doc.id, v_doc.number,
        jsonb_build_object('reason', v_doc.reason, 'lines', jsonb_array_length(v_rows), 'created', v_id is null, 'version', v_doc.version));
    end if;
  end if;

  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'kind', v_doc.kind, 'warehouse_id', v_doc.warehouse_id,
    'reason', v_doc.reason, 'version', v_doc.version, 'created', (v_id is null and not v_replay),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'batch_id', l.batch_id,
                                                           'unit_id', l.unit_id, 'qty', l.qty, 'base_qty', l.base_qty, 'reason', l.reason) order by l.line_no), '[]'::jsonb)
                from public.stock_adjustment_lines l where l.company_id = p_company_id and l.adjustment_id = v_doc.id),
    'warnings', '[]'::jsonb)
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $mz12_write_off_save$;

-- ================================================================ unit_upsert (latest earlier body: 20261218000011)
-- p_unit: {id?, name_ar, name_en?, is_active?, allows_fractions?}. Returns {id, name_ar, name_en, is_active, allows_fractions, created}.
-- Errors as before, plus VALIDATION_FAILED {field:'allows_fractions', code:'invalid'} and IN_USE {field:'allows_fractions',
-- reason:'fractions_in_use', documents, balances} (see the header).
create or replace function public.unit_upsert(p_company_id uuid, p_unit jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mz12_unit_upsert$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.units%rowtype;
  v_name_ar text;
  v_name_en text;
  v_active boolean;
  v_frac boolean;                                   -- T003 9c (O22)
  v_docs jsonb;                                     -- T003 9c (O22)
  v_bal int;                                        -- T003 9c (O22)
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_unit is null or jsonb_typeof(p_unit) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'unit', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_unit -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_unit -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_unit ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- the row lock: an item_upsert that adds the unit waits for this answer
    select * into v_cur from public.units u where u.company_id = p_company_id and u.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;
  if v_new then
    v_active := true;
    v_frac := false;                                -- T003 9c (O22)
  else
    v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_active := v_cur.is_active;
    v_frac := v_cur.allows_fractions;               -- T003 9c (O22)
  end if;

  if v_new or p_unit ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_unit -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_unit ->> 'name_ar'); end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_unit -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_unit ->> 'name_en'), '');
      if char_length(v_name_en) > 60 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_unit -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_unit ? 'is_active' then
    if jsonb_typeof(p_unit -> 'is_active') = 'boolean' then
      v_active := (p_unit ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- T003 9c (O22)
  if p_unit ? 'allows_fractions' then
    if jsonb_typeof(p_unit -> 'allows_fractions') = 'boolean' then
      v_frac := (p_unit ->> 'allows_fractions')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'allows_fractions', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if exists (select 1 from public.units u where u.company_id = p_company_id and lower(private.trim_ws(u.name_ar)) = lower(v_name_ar) and u.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end if;
  if not v_new and v_cur.is_active and not v_active then
    if exists (select 1 from public.item_units iu join public.items i on i.company_id = iu.company_id and i.id = iu.item_id
                where iu.company_id = p_company_id and iu.unit_id = v_id and i.is_active)
       or exists (select 1 from public.items i where i.company_id = p_company_id and i.base_unit_id = v_id and i.is_active) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'has_items')::text;
    end if;
  end if;
  -- T003 9c (O22): turning fractions off is refused while a fractional quantity of the unit is open: a line of an open document (transfer draft or
  -- sent, write-off draft, count in progress or submitted; a count is in the item's base unit) or a balance of an item whose base unit it is.
  -- The unit row is locked above (for update) and every quantity path reads the flags through private.qty_fraction_check, which takes the row
  -- for share before it accepts a fraction, so a save that is adding a fraction either committed before this check (and is seen) or waits
  -- and then sees the flag off. The O22/R54 rule is written four times: private.qty_fraction_check, BACKFILL T003-12, GUARD T003-12 and here (the
  -- set-based ones cannot call the helper per row cheaply): a change to the rule is made in all four.
  if not v_new and v_cur.allows_fractions and not v_frac then
    with q as (
      select t.number as doc, l.item_id, l.unit_id, l.qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.unit_id = v_id

      union all
      select a.number, l.item_id, l.unit_id, l.qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
       where a.company_id = p_company_id and a.status = 'draft' and l.unit_id = v_id
      -- R54: the BASE quantity of open lines of items based on this unit, whatever unit the line was entered in
      union all
      select t.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where t.company_id = p_company_id and t.status in ('draft', 'sent') and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select a.number, l.item_id, i.base_unit_id, l.base_qty
        from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where a.company_id = p_company_id and a.status = 'draft' and i.base_unit_id = v_id and l.unit_id <> v_id
      union all
      select k.number, l.item_id, i.base_unit_id, l.counted_qty
        from public.stock_counts k join public.stock_count_lines l on l.company_id = k.company_id and l.count_id = k.id
        join public.items i on i.company_id = l.company_id and i.id = l.item_id
       where k.company_id = p_company_id and k.status in ('in_progress', 'submitted') and i.base_unit_id = v_id and l.counted_qty is not null
      union all
      select null, sb.item_id, i.base_unit_id, sb.qty
        from public.stock_balances sb join public.items i on i.company_id = sb.company_id and i.id = sb.item_id
       where sb.company_id = p_company_id and i.base_unit_id = v_id and sb.qty <> 0),
    f as (
      select q.* from q join public.items i on i.company_id = p_company_id and i.id = q.item_id
       where q.qty <> trunc(q.qty) and not (i.is_weighed and i.base_unit_id = q.unit_id and q.qty = round(q.qty, 3)))
    select (select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) from (select distinct f.doc from f where f.doc is not null order by f.doc limit 20) d),
           (select count(distinct f.item_id)::int from f where f.doc is null)
      into v_docs, v_bal;
    if jsonb_array_length(v_docs) > 0 or v_bal > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractions_in_use', 'documents', v_docs, 'balances', v_bal)::text;
    end if;
    -- T003 9c (R52): nor while the unit is the base of an item with a non-integer factor (that item's balance in the unit may be fractional);
    -- item_upsert takes this row FOR SHARE before it accepts such a factor, so the two never pass each other
    select coalesce(jsonb_agg(x.code order by x.code), '[]'::jsonb) into v_docs
      from (select distinct i.code from public.items i
              join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
             where i.company_id = p_company_id and i.base_unit_id = v_id and iu.factor <> trunc(iu.factor)
             order by i.code limit 20) x;
    if jsonb_array_length(v_docs) > 0 then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'allows_fractions', 'reason', 'fractional_factors', 'items', v_docs)::text;
    end if;
  end if;

  begin
    if v_new then
      insert into public.units (company_id, name_ar, name_en, is_active, allows_fractions, created_by, updated_by)   -- T003 9c (O22): allows_fractions
      values (p_company_id, v_name_ar, v_name_en, v_active, v_frac, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.units u
         set name_ar = v_name_ar, name_en = v_name_en, is_active = v_active, allows_fractions = v_frac,   -- T003 9c (O22)
             updated_at = now(), updated_by = auth.uid()
       where u.company_id = p_company_id and u.id = v_id;
    end if;
  exception when unique_violation then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'name_ar')::text;
  end;

  return jsonb_build_object('id', v_id, 'name_ar', v_name_ar, 'name_en', v_name_en, 'is_active', v_active, 'allows_fractions', v_frac,   -- T003 9c (O22)
                            'created', v_new);
end $mz12_unit_upsert$;

-- ================================================================ item_upsert (latest earlier body: 20261218000011)
-- Errors as before, plus VALIDATION_FAILED {field:'units[i].factor', code:'fraction_base'} (R52, see the header), and (final fix wave, I-1 /
-- M-1) IN_USE {field: base_unit_id | track_batches | is_weighed | kind, reason:'open_documents', documents:[numbers, at most 20]} while an open
-- document holds the item, IN_USE {field:'is_weighed', reason:'has_moves'} when the weighed flag is cleared on an item with moves; (I-4) code and
-- names are trimmed with private.trim_ws, VALIDATION_FAILED code/invalid_chars (an invisible character inside the code),
-- units[i].barcodes[j]/invalid_chars (outside printable ASCII), scale_code/invalid_chars (non-ASCII digits), and no extra scale_code/required
-- after scale_code/invalid.
create or replace function public.item_upsert(p_company_id uuid, p_item jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_item_upsert$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.items%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_category uuid;
  v_kind text;
  v_base uuid;
  v_currency text;
  v_tax uuid;
  v_track boolean;
  v_weighed boolean;
  v_scale text;
  v_alert int;
  v_min numeric;
  v_active boolean;
  v_has_units boolean;
  v_has_prices boolean;
  v_units jsonb;
  v_prices jsonb;
  v_pu jsonb := '[]'::jsonb;        -- parsed units: [{unit_id, factor, barcodes | null}]
  v_pp jsonb := '[]'::jsonb;        -- parsed prices: [{price_list_id, unit_id, price}]
  v_unit_ids uuid[] := '{}';
  v_all_barcodes text[] := '{}';
  v_e jsonb;
  v_i int;
  v_b jsonb;
  v_j int;
  v_tmp uuid;
  v_num numeric;
  v_txt text;
  v_moves boolean := false;
  v_prices_change boolean := false;
  v_dup text;
  v_cname text;
  v_pgdetail text;
  v_ref_active boolean;               -- T003 Task 8 (R39 m-2): is the category / unit a NEW reference active
  v_field text;                       -- final fix wave (I-1 / M-1): the stock-identity field that changes
  v_docs jsonb;                       -- final fix wave (I-1): the open documents that hold the item
  v_scale_bad boolean := false;       -- final fix wave (I-4): the scale code itself is wrong (no extra 'required')
  r record;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.items.manage');

  if p_item is null or jsonb_typeof(p_item) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'item', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- identity
  if coalesce(jsonb_typeof(p_item -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_item -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_item ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.items i where i.company_id = p_company_id and i.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;
  v_new := v_id is null;

  -- start from the stored row (update) or the defaults (create); a key present then overrides
  if v_new then
    v_kind := 'stock'; v_currency := 'SDG'; v_track := false; v_weighed := false; v_alert := 30; v_active := true;
  else
    v_code := v_cur.code; v_name_ar := v_cur.name_ar; v_name_en := v_cur.name_en; v_category := v_cur.category_id;
    v_kind := v_cur.kind; v_base := v_cur.base_unit_id; v_currency := v_cur.price_currency; v_tax := v_cur.tax_id;
    v_track := v_cur.track_batches; v_weighed := v_cur.is_weighed; v_scale := v_cur.scale_code;
    v_alert := v_cur.expiry_alert_days; v_min := v_cur.min_stock; v_active := v_cur.is_active;
  end if;

  -- ---------------------------------------------------------------- scalar fields
  if v_new or p_item ? 'code' then
    v_code := null;
    -- final fix wave (I-4): the invisible characters at the ends go (private.trim_ws, as the import); one left inside => invalid_chars
    if jsonb_typeof(p_item -> 'code') = 'string' then v_code := private.trim_ws(p_item ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 60 then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid_chars');
    end if;
  end if;
  if v_new or p_item ? 'name_ar' then
    v_name_ar := null;
    if jsonb_typeof(p_item -> 'name_ar') = 'string' then v_name_ar := private.trim_ws(p_item ->> 'name_ar'); end if;   -- I-4
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 200 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'name_en' then
    v_name_en := null;
    if jsonb_typeof(p_item -> 'name_en') = 'string' then
      v_name_en := nullif(private.trim_ws(p_item ->> 'name_en'), '');   -- I-4
      if char_length(v_name_en) > 200 then
        v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_item -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'kind' then
    if jsonb_typeof(p_item -> 'kind') = 'string' and (p_item ->> 'kind') in ('stock', 'service') then
      v_kind := p_item ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'price_currency' then
    if jsonb_typeof(p_item -> 'price_currency') = 'string' and (p_item ->> 'price_currency') in ('SDG', 'USD') then
      v_currency := p_item ->> 'price_currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'price_currency', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'track_batches' then
    if jsonb_typeof(p_item -> 'track_batches') = 'boolean' then
      v_track := (p_item ->> 'track_batches')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_weighed' then
    if jsonb_typeof(p_item -> 'is_weighed') = 'boolean' then
      v_weighed := (p_item ->> 'is_weighed')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_weighed', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'is_active' then
    if jsonb_typeof(p_item -> 'is_active') = 'boolean' then
      v_active := (p_item ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'scale_code' then
    v_scale := null;
    if jsonb_typeof(p_item -> 'scale_code') = 'string' then
      v_scale := private.trim_ws(p_item ->> 'scale_code');   -- I-4
      if v_scale ~ '[^\u0001-\u007f]' then
        -- I-4: Arabic-Indic / Persian digits or a mark inside: invalid_chars, as the import says
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid_chars');
        v_scale := null; v_scale_bad := true;
      elsif v_scale !~ '^[0-9]{1,12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
        v_scale := null; v_scale_bad := true;
      else
        -- canonical form: '00123' and '123' are the same scale code (the scale's item-code field is compared as a number)
        v_scale := regexp_replace(v_scale, '^0+(?=[0-9])', '');
      end if;
    elsif jsonb_typeof(p_item -> 'scale_code') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'invalid');
      v_scale_bad := true;
    end if;
  end if;
  if p_item ? 'expiry_alert_days' and jsonb_typeof(p_item -> 'expiry_alert_days') <> 'null' then
    if jsonb_typeof(p_item -> 'expiry_alert_days') = 'number'
       and (p_item ->> 'expiry_alert_days')::numeric = trunc((p_item ->> 'expiry_alert_days')::numeric)
       and (p_item ->> 'expiry_alert_days')::numeric between 0 and 3650 then
      v_alert := (p_item ->> 'expiry_alert_days')::int;
    else
      v_errors := v_errors || jsonb_build_object('field', 'expiry_alert_days', 'code', 'invalid');
    end if;
  elsif p_item ? 'expiry_alert_days' then
    v_alert := 30;
  end if;
  if p_item ? 'min_stock' then
    v_min := null;
    if jsonb_typeof(p_item -> 'min_stock') = 'number' then
      v_num := (p_item ->> 'min_stock')::numeric;
      if v_num < 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
        v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
      else
        v_min := v_num;
      end if;
    elsif jsonb_typeof(p_item -> 'min_stock') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'min_stock', 'code', 'invalid');
    end if;
  end if;

  -- ---------------------------------------------------------------- references: category, base unit, tax
  if p_item ? 'category_id' then
    v_category := null;
    if jsonb_typeof(p_item -> 'category_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'category_id')::uuid;
        if exists (select 1 from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp) then
          v_category := v_tmp;
          -- T003 Task 8 (R39 m-2): a NEW reference to an inactive category is refused; the row is locked FOR SHARE so that a deactivation
          -- (item_category_upsert takes it FOR UPDATE) waits for this transaction and then finds the item (IN_USE), or has committed and is seen here
          if v_tmp is distinct from v_cur.category_id then
            select c.is_active into v_ref_active from public.item_categories c where c.company_id = p_company_id and c.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'category_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    end if;
  end if;
  if p_item ? 'tax_id' then
    v_tax := null;
    if jsonb_typeof(p_item -> 'tax_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'tax_id')::uuid;
        if exists (select 1 from public.taxes t where t.company_id = p_company_id and t.id = v_tmp) then
          v_tax := v_tmp;
        else
          v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
      end;
    elsif jsonb_typeof(p_item -> 'tax_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'tax_id', 'code', 'invalid');
    end if;
  end if;
  if v_new or p_item ? 'base_unit_id' then
    v_base := null;
    if jsonb_typeof(p_item -> 'base_unit_id') = 'string' then
      begin
        v_tmp := (p_item ->> 'base_unit_id')::uuid;
        if exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
          v_base := v_tmp;
          -- T003 Task 8 (R39 m-2), as the category above (unit_upsert locks the row FOR UPDATE). A unit the item ALREADY holds in item_units is
          -- not a new reference (round 2): making it the base unit is allowed even when it has been deactivated since.
          if v_tmp is distinct from v_cur.base_unit_id
             and not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_cur.id and iu.unit_id = v_tmp) then
            select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
            if not v_ref_active then
              v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'inactive');
            end if;
          end if;
        else
          v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'not_found');
        end if;
      exception when invalid_text_representation then
        v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'base_unit_id', 'code', 'invalid');
    end if;
  end if;

  -- cross-field rules (I-4: a scale code already refused as invalid / invalid_chars adds no 'required')
  if v_scale_bad then
    null;
  elsif v_weighed and v_scale is null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'required');
  elsif not v_weighed and v_scale is not null then
    v_errors := v_errors || jsonb_build_object('field', 'scale_code', 'code', 'not_allowed');
  end if;
  if v_kind = 'service' and v_track then
    v_errors := v_errors || jsonb_build_object('field', 'track_batches', 'code', 'not_allowed');
  end if;

  -- ---------------------------------------------------------------- units
  v_has_units := p_item ? 'units';
  if v_new and not v_has_units then
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  elsif v_has_units then
    v_units := p_item -> 'units';
    if jsonb_typeof(v_units) <> 'array' or jsonb_array_length(v_units) = 0 or jsonb_array_length(v_units) > 20 then
      v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_units) with ordinality e loop
        declare
          v_uid uuid;
          v_factor numeric;
          v_bcs jsonb := null;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          -- unit
          v_uid := null;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              if not exists (select 1 from public.units u where u.company_id = p_company_id and u.id = v_tmp) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'not_found');
              elsif v_tmp = any (v_unit_ids) then
                v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'duplicate');
              else
                v_uid := v_tmp;
                v_unit_ids := v_unit_ids || v_tmp;
                -- T003 Task 8 (R39 m-2): a unit the item does not have yet must be active (locked FOR SHARE, as above)
                if not exists (select 1 from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                  select u.is_active into v_ref_active from public.units u where u.company_id = p_company_id and u.id = v_tmp for share;
                  if not v_ref_active then
                    v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'inactive');
                  end if;
                end if;
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- factor: > 0, numeric(20,6)
          if jsonb_typeof(v_e -> 'factor') = 'number' then
            v_num := (v_e ->> 'factor')::numeric;
            if v_num <= 0 or v_num >= 100000000000000 or v_num <> round(v_num, 6) then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
            else
              v_factor := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'invalid');
          end if;
          -- the base unit: factor exactly 1
          if v_uid is not null and v_uid is not distinct from v_base then
            if v_factor is not null and v_factor <> 1 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'base_factor');
            end if;
          -- T003 9c (R52): a factor that is not a whole number makes part of a base unit, so the base unit must take fractions (else a count in
          -- the base unit could not record the balance); the answer is to make the smallest unit the base. This also refuses moving the item to
          -- a whole-only base while it keeps such a factor (the payload's factors are relative to the new base). The base unit row is taken FOR
          -- SHARE, so unit_upsert (FOR UPDATE, then it looks for such factors) and this save never pass each other.
          elsif v_factor is not null and v_factor <> trunc(v_factor) and v_base is not null
                and not coalesce((select u.allows_fractions from public.units u where u.company_id = p_company_id and u.id = v_base for share), false) then
            v_errors := v_errors || jsonb_build_object('field', format('units[%s].factor', v_i), 'code', 'fraction_base');
          end if;
          -- barcodes: this unit's complete set (key present), each unique in the payload
          if v_e ? 'barcodes' then
            if jsonb_typeof(v_e -> 'barcodes') <> 'array' or jsonb_array_length(v_e -> 'barcodes') > 20 then
              v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes', v_i), 'code', 'invalid');
            else
              v_bcs := '[]'::jsonb;
              for v_b, v_j in select b.value, (b.ordinality - 1)::int from jsonb_array_elements(v_e -> 'barcodes') with ordinality b loop
                v_txt := null;
                -- final fix wave (I-4): explicit code points, not the collation: a blank or a control inside (or a length outside 1..64) is
                -- invalid; any other character outside printable ASCII (Arabic-Indic digits, marks) is invalid_chars, as the import says
                if jsonb_typeof(v_b) = 'string' then v_txt := private.trim_ws(v_b #>> '{}'); end if;
                if v_txt is null or v_txt = '' or char_length(v_txt) > 64 or v_txt ~ '[\u0001-\u0020\u007f]' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid');
                elsif v_txt !~ '^[\u0021-\u007e]+$' then
                  v_errors := v_errors || jsonb_build_object('field', format('units[%s].barcodes[%s]', v_i, v_j), 'code', 'invalid_chars');
                elsif v_txt = any (v_all_barcodes) then
                  -- the same barcode twice in one payload (two units or two items' worth of data)
                  raise exception using errcode = 'P0001', message = 'DUPLICATE',
                    detail = jsonb_build_object('field', 'barcode', 'barcode', v_txt)::text;
                else
                  v_all_barcodes := v_all_barcodes || v_txt;
                  v_bcs := v_bcs || to_jsonb(v_txt);
                end if;
              end loop;
            end if;
          end if;
          if v_uid is not null and v_factor is not null then
            v_pu := v_pu || jsonb_build_object('unit_id', v_uid, 'factor', v_factor, 'barcodes', v_bcs);
          end if;
        end;
      end loop;
      -- the unit list must carry the base unit (with factor 1)
      if v_base is not null and not (v_base = any (v_unit_ids)) then
        v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'base_unit_required');
      end if;
    end if;
  elsif p_item ? 'base_unit_id' and v_base is distinct from v_cur.base_unit_id then
    -- a new base unit needs the unit list that carries its factor 1
    v_errors := v_errors || jsonb_build_object('field', 'units', 'code', 'required');
  end if;

  -- ---------------------------------------------------------------- prices
  v_has_prices := p_item ? 'prices';
  if v_has_prices then
    v_prices := p_item -> 'prices';
    if jsonb_typeof(v_prices) <> 'array' or jsonb_array_length(v_prices) > 500 then
      v_errors := v_errors || jsonb_build_object('field', 'prices', 'code', 'invalid');
    else
      for v_e, v_i in select e.value, (e.ordinality - 1)::int from jsonb_array_elements(v_prices) with ordinality e loop
        declare
          v_pl uuid;
          v_unit_ref uuid;
          v_price numeric;
        begin
          if jsonb_typeof(v_e) <> 'object' then
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'invalid');
            continue;
          end if;
          if jsonb_typeof(v_e -> 'price_list_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'price_list_id')::uuid;
              if exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_tmp) then
                v_pl := v_tmp;
              else
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'not_found');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price_list_id', v_i), 'code', 'invalid');
          end if;
          if jsonb_typeof(v_e -> 'unit_id') = 'string' then
            begin
              v_tmp := (v_e ->> 'unit_id')::uuid;
              -- the price is of one of the item's units: the payload's unit list, else the stored one
              if v_has_units then
                if v_tmp = any (v_unit_ids) then v_unit_ref := v_tmp; end if;
              elsif not v_new and exists (select 1 from public.item_units iu
                                           where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = v_tmp) then
                v_unit_ref := v_tmp;
              end if;
              if v_unit_ref is null then
                v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'not_in_item');
              end if;
            exception when invalid_text_representation then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
            end;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].unit_id', v_i), 'code', 'invalid');
          end if;
          -- numeric(20,4), not negative
          if jsonb_typeof(v_e -> 'price') = 'number' then
            v_num := (v_e ->> 'price')::numeric;
            if v_num < 0 or v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
            else
              v_price := v_num;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', format('prices[%s].price', v_i), 'code', 'invalid');
          end if;
          if v_pl is not null and v_unit_ref is not null and v_price is not null then
            if exists (select 1 from jsonb_array_elements(v_pp) x
                        where (x ->> 'price_list_id')::uuid = v_pl and (x ->> 'unit_id')::uuid = v_unit_ref) then
              v_errors := v_errors || jsonb_build_object('field', format('prices[%s]', v_i), 'code', 'duplicate');
            else
              v_pp := v_pp || jsonb_build_object('price_list_id', v_pl, 'unit_id', v_unit_ref, 'price', v_price);
            end if;
          end if;
        end;
      end loop;
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- uniqueness with a clear message
  if exists (select 1 from public.items i where i.company_id = p_company_id and lower(i.code) = lower(v_code)
                and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;
  if v_scale is not null and exists (select 1 from public.items i where i.company_id = p_company_id
                                       and i.scale_code = v_scale and i.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'scale_code')::text;
  end if;
  if cardinality(v_all_barcodes) > 0 then
    select b.barcode into v_dup
      from public.item_barcodes b
     where b.company_id = p_company_id and b.barcode = any (v_all_barcodes) and b.item_id is distinct from v_id
     limit 1;
    if v_dup is not null then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'barcode', 'barcode', v_dup)::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- prices through item_upsert need inventory.prices.manage
  if v_has_prices then
    if v_new then
      v_prices_change := jsonb_array_length(v_pp) > 0;
    else
      v_prices_change :=
        exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                 where not exists (select 1 from public.item_prices ip
                                     join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                                    where ip.company_id = p_company_id and ip.item_id = v_id
                                      and ip.price_list_id = x.price_list_id and iu.unit_id = x.unit_id and ip.price = x.price))
        or exists (select 1 from public.item_prices ip
                    join public.item_units iu on iu.company_id = ip.company_id and iu.id = ip.item_unit_id
                   where ip.company_id = p_company_id and ip.item_id = v_id
                     and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                                      where x.price_list_id = ip.price_list_id and x.unit_id = iu.unit_id));
    end if;
    if v_prices_change then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
    end if;
  end if;

  -- ---------------------------------------------------------------- dropping a unit that has prices needs inventory.prices.manage
  if not v_new and v_has_units then
    if exists (select 1 from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                  and (exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_unit_id = iu.id)
                       or exists (select 1 from public.branch_item_prices b where b.company_id = p_company_id and b.item_unit_id = iu.id))) then
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      -- branch prices of the dropped units: every branch they sit in must be in the caller's scope (BRANCH_OUT_OF_SCOPE)
      for r in select distinct b.branch_id
                 from public.branch_item_prices b
                 join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by b.branch_id loop
        perform private.authorize(p_company_id, 'inventory.prices.manage', r.branch_id);
      end loop;
    end if;
  end if;

  -- ---------------------------------------------------------------- a currency change must not reinterpret stored prices
  if not v_new and v_currency is distinct from v_cur.price_currency then
    if exists (select 1 from public.branch_item_prices b join public.item_units iu on iu.company_id = b.company_id and iu.id = b.item_unit_id
                where b.company_id = p_company_id and iu.item_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_branch_prices')::text;
    end if;
    if exists (select 1 from public.item_prices ip where ip.company_id = p_company_id and ip.item_id = v_id) then
      -- the stored prices are in the old currency: only a holder of prices.manage may replace them, and every one must change
      perform private.authorize(p_company_id, 'inventory.prices.manage');
      if not v_has_prices then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'has_prices')::text;
      end if;
      if exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                  join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                  join public.item_prices ip on ip.company_id = p_company_id and ip.item_unit_id = iu.id
                                            and ip.price_list_id = x.price_list_id
                 where ip.price = x.price and ip.price <> 0) then   -- 0 means the same in both currencies
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'price_currency', 'reason', 'prices_unchanged')::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- items with stock moves keep their stock identity
  if not v_new then
    -- quantities are stored in base units, so the factor of a non-base unit may change; track_batches and the base unit may not
    -- (T003 Task 3 review I3: the kind may not leave 'stock' either, it would strand the item's stock and its ledger value)
    -- final fix wave (M-1): nor may is_weighed be cleared: a weighed item on a whole-only base legitimately holds up to 3 decimals
    if v_track is distinct from v_cur.track_batches or v_base is distinct from v_cur.base_unit_id
       or (v_cur.kind = 'stock' and v_kind <> 'stock') or (v_cur.is_weighed and not v_weighed) then
      v_field := case when v_track is distinct from v_cur.track_batches then 'track_batches'
                      when v_base is distinct from v_cur.base_unit_id then 'base_unit_id'
                      when v_cur.is_weighed and not v_weighed then 'is_weighed' else 'kind' end;
      -- public.stock_moves comes with Task 3; until then no item has moves
      if to_regclass('public.stock_moves') is not null then
        execute 'select exists (select 1 from public.stock_moves m where m.company_id = $1 and m.item_id = $2)'
          into v_moves using p_company_id, v_id;
      end if;
      if v_moves then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'has_moves')::text;
      end if;
      -- final fix wave (I-1): an OPEN document holds quantities of the item in its current base unit (a transfer draft or a sent transfer, a
      -- write-off draft, a count in progress or submitted, which holds its items in stock_count_open_items), so it holds the stock identity
      -- like a move: a new base would re-scale them, and the other three would change how they post. The item row is locked FOR UPDATE above
      -- (the item first, as everywhere); every document writer takes the item row FOR KEY SHARE when it reads the item (and the line insert
      -- references it), so a save either committed before this check (and is seen here) or waits for this answer and reads the new row.
      select coalesce(jsonb_agg(d.doc order by d.doc), '[]'::jsonb) into v_docs
        from (select distinct x.doc from (
                select t.number as doc
                  from public.stock_transfers t join public.stock_transfer_lines l on l.company_id = t.company_id and l.transfer_id = t.id
                 where t.company_id = p_company_id and t.status in ('draft', 'sent') and l.item_id = v_id
                union all
                select a.number
                  from public.stock_adjustments a join public.stock_adjustment_lines l on l.company_id = a.company_id and l.adjustment_id = a.id
                 where a.company_id = p_company_id and a.status = 'draft' and l.item_id = v_id
                union all
                select k.number
                  from public.stock_count_open_items o join public.stock_counts k on k.company_id = o.company_id and k.id = o.count_id
                 where o.company_id = p_company_id and o.item_id = v_id) x
              order by x.doc limit 20) d;
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', v_field, 'reason', 'open_documents', 'documents', v_docs)::text;
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- write
  begin
    if v_new then
      insert into public.items (company_id, code, name_ar, name_en, category_id, kind, base_unit_id, price_currency, tax_id,
                                track_batches, is_weighed, scale_code, expiry_alert_days, min_stock, is_active,
                                created_by, updated_by)
      values (p_company_id, v_code, v_name_ar, v_name_en, v_category, v_kind, v_base, v_currency, v_tax,
              v_track, v_weighed, v_scale, v_alert, v_min, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.items i
         set code = v_code, name_ar = v_name_ar, name_en = v_name_en, category_id = v_category, kind = v_kind,
             base_unit_id = v_base, price_currency = v_currency, tax_id = v_tax, track_batches = v_track,
             is_weighed = v_weighed, scale_code = v_scale, expiry_alert_days = v_alert, min_stock = v_min,
             is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where i.company_id = p_company_id and i.id = v_id;
      if v_currency is distinct from v_cur.price_currency then
        perform private.audit_event(p_company_id, 'price_currency_change', 'items', v_id, v_code,
          jsonb_build_object('from', v_cur.price_currency, 'to', v_currency));
      end if;
    end if;

    if v_has_units then
      -- units that are no longer listed go, with their barcodes and prices; a unit a document still uses => IN_USE
      for r in select iu.id from public.item_units iu
                where iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id <> all (v_unit_ids)
                order by iu.id loop
        begin
          delete from public.item_barcodes where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.branch_item_prices where company_id = p_company_id and item_unit_id = r.id;
          delete from public.item_units where company_id = p_company_id and id = r.id;
        exception when foreign_key_violation then
          raise exception using errcode = 'P0001', message = 'IN_USE',
            detail = jsonb_build_object('field', 'units', 'reason', 'referenced')::text;
        end;
      end loop;

      insert into public.item_units (company_id, item_id, unit_id, factor, created_by, updated_by)
      select p_company_id, v_id, x.unit_id, x.factor, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric)
      on conflict (company_id, item_id, unit_id) do update
        set factor = excluded.factor, updated_at = now(), updated_by = auth.uid()
        where public.item_units.factor is distinct from excluded.factor;

      -- barcodes of the units that carry the key: drop what is no longer listed, add what is new
      delete from public.item_barcodes b
       using jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb),
             public.item_units iu
       where x.barcodes is not null and jsonb_typeof(x.barcodes) = 'array'
         and iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
         and b.company_id = p_company_id and b.item_unit_id = iu.id
         and not (b.barcode in (select jsonb_array_elements_text(x.barcodes)));
      insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode, created_by, updated_by)
      select p_company_id, v_id, iu.id, bc.barcode, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pu) as x(unit_id uuid, factor numeric, barcodes jsonb)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(x.barcodes) = 'array' then x.barcodes else '[]'::jsonb end) as bc(barcode)
       where not exists (select 1 from public.item_barcodes b
                          where b.company_id = p_company_id and b.item_unit_id = iu.id and b.barcode = bc.barcode);
    end if;

    if v_has_prices then
      delete from public.item_prices ip
       where ip.company_id = p_company_id and ip.item_id = v_id
         and not exists (select 1 from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
                           join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
                          where x.price_list_id = ip.price_list_id and iu.id = ip.item_unit_id);
      insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price, created_by, updated_by)
      select p_company_id, x.price_list_id, v_id, iu.id, x.price, auth.uid(), auth.uid()
        from jsonb_to_recordset(v_pp) as x(price_list_id uuid, unit_id uuid, price numeric)
        join public.item_units iu on iu.company_id = p_company_id and iu.item_id = v_id and iu.unit_id = x.unit_id
      on conflict (company_id, price_list_id, item_unit_id) do update
        set price = excluded.price, updated_at = now(), updated_by = auth.uid()
        where public.item_prices.price is distinct from excluded.price;
    end if;
  exception when unique_violation then
    get stacked diagnostics v_cname = constraint_name, v_pgdetail = pg_exception_detail;
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = (jsonb_build_object('field', case v_cname
                                              when 'items_company_code_uq' then 'code'
                                              when 'items_company_scale_code_uq' then 'scale_code'
                                              when 'item_barcodes_company_id_barcode_key' then 'barcode'
                                              else 'item' end)
                || case when v_cname = 'item_barcodes_company_id_barcode_key'
                        then jsonb_build_object('barcode', substring(v_pgdetail from '^Key \(company_id, barcode\)=\([^,]+, (.*)\) already exists\.$'))
                        else '{}'::jsonb end)::text;
  end;

  select jsonb_build_object(
           'id', v_id, 'code', v_code, 'created', v_new,
           'units', coalesce((select jsonb_agg(jsonb_build_object(
                        'item_unit_id', iu.id, 'unit_id', iu.unit_id, 'factor', iu.factor,
                        'barcodes', coalesce((select jsonb_agg(b.barcode order by b.barcode) from public.item_barcodes b
                                               where b.company_id = p_company_id and b.item_unit_id = iu.id), '[]'::jsonb))
                        order by iu.factor, iu.id)
                       from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_id), '[]'::jsonb),
           'warnings', '[]'::jsonb)
    into v_result;
  return v_result;
end $mz12_item_upsert$;

-- ================================================================ private.import_items_rows (latest earlier body: 20261218000011)
-- Errors as before, plus {row, field:'units', code:'fraction_base'} (R52, see the header), and (final fix wave, I-4) {row, field:'code',
-- code:'invalid_chars'} for a code holding an invisible character inside (the barcode rule is written with explicit code points).
create or replace function private.import_items_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_import_items_rows$
declare
  v_errs jsonb[] := '{}';
  v_post jsonb[] := '{}';
  v_items jsonb[] := '{}';
  v_units jsonb[] := '{}';
  v_bcs jsonb[] := '{}';
  v_prices jsonb[] := '{}';
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_last int;
  v_n0 int;
  v_k text;
  v_t text;
  v_txt text;
  v_bad boolean;
  v_num numeric;
  v_uar jsonb;
  v_uen jsonb;
  v_cats jsonb;
  v_taxes jsonb;
  v_newcat jsonb := '{}'::jsonb;
  v_newun jsonb := '{}'::jsonb;
  v_list_retail uuid;
  v_list_whole uuid;
  v_code text;
  v_name text;
  v_cat_txt text;
  v_cat_id uuid;
  v_tax_txt text;
  v_tax_id uuid;
  v_cur text;
  v_min numeric;
  v_ret numeric;
  v_who numeric;
  v_track boolean;
  v_weighed boolean;
  v_wbad boolean;
  v_scale text;
  v_sbad boolean;
  v_schars boolean;
  v_base_name text;
  v_base_id uuid;
  v_base_key text;
  v_base_listed boolean;
  v_part text;
  v_uname text;
  v_ftxt text;
  v_factor numeric;
  v_uid uuid;
  v_ukey text;
  v_seen text[];
  v_uinv boolean;
  v_udup boolean;
  v_ubase boolean;
  v_ents jsonb[];
  v_btok text[];
  v_rowbc text[];
  v_binv boolean;
  v_e jsonb;
  v_errors jsonb;
  v_entries int := 0;
  v_max_entries constant int := 30000;
  v_uj jsonb;
  v_uinact boolean;
  v_ufmt boolean;
  v_fmt boolean;
  v_bchars boolean;
  v_base_frac boolean;                              -- T003 9c (R52)
begin
  -- units by lower(private.trim_ws(name_ar)) (one unit per such name: units_company_name_ci_uq) and by lower(name_en): {id, a (is_active)}
  select coalesce(jsonb_object_agg(lower(private.trim_ws(u.name_ar)), jsonb_build_object('id', u.id, 'a', u.is_active, 'f', u.allows_fractions)), '{}'::jsonb) into v_uar
    from public.units u where u.company_id = p_company;
  select coalesce(jsonb_object_agg(x.k, x.j), '{}'::jsonb) into v_uen
    from (select lower(u.name_en) as k, (array_agg(jsonb_build_object('id', u.id, 'a', u.is_active, 'f', u.allows_fractions) order by u.created_at, u.id))[1] as j
            from public.units u where u.company_id = p_company and u.name_en is not null group by lower(u.name_en)) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id, 'a', x.a)), '{}'::jsonb) into v_cats
    from (select c.name_ar, count(*) as n, (array_agg(c.id order by c.id))[1] as id, bool_and(c.is_active) as a
            from public.item_categories c where c.company_id = p_company group by c.name_ar) x;
  select coalesce(jsonb_object_agg(x.name_ar, jsonb_build_object('n', x.n, 'id', x.id)), '{}'::jsonb) into v_taxes
    from (select t.name_ar, count(*) as n, (array_agg(t.id order by t.id))[1] as id
            from public.taxes t where t.company_id = p_company and t.is_active group by t.name_ar) x;
  select l.id into v_list_retail from public.price_lists l where l.company_id = p_company and l.is_default and l.is_active;
  select l.id into v_list_whole from public.price_lists l where l.company_id = p_company and l.name_ar = 'جملة' and l.is_active;

  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    -- every per-row variable starts empty: nothing of an earlier row may leak into this one
    v_code := null; v_name := null; v_cat_txt := null; v_cat_id := null; v_tax_txt := null; v_tax_id := null; v_cur := 'SDG';
    v_min := null; v_ret := null; v_who := null; v_track := false; v_weighed := false; v_wbad := false; v_scale := null; v_sbad := false; v_schars := false;
    v_base_name := null; v_base_id := null; v_base_key := null; v_base_listed := false; v_seen := '{}'; v_uinv := false; v_udup := false;
    v_ubase := false; v_ents := '{}'; v_btok := '{}'; v_binv := false; v_uinact := false; v_ufmt := false; v_bchars := false;
    v_base_frac := false;                           -- T003 9c (R52): a unit the import creates does not take fractions

    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select jsonb_object_keys(v_row) loop
      if v_k not in ('code', 'name_ar', 'category', 'base_unit', 'units', 'barcodes', 'price_currency', 'price_retail', 'price_wholesale',
                     'tax', 'min_stock', 'track_batches', 'is_weighed', 'scale_code') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      end if;
    end loop;

    -- ---------------------------------------------------------------- code, name
    v_t := jsonb_typeof(v_row -> 'code');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
    else
      v_code := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'code'), '') end;
      if v_code is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'required'));
      elsif char_length(v_code) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid'));
      elsif v_code ~ '[\u0001-\u001f\u007f- ­͏؜ᅟᅠ ឴឵᠋-᠏ -‏ -  -⁯　ㅤ︀-️﻿ﾠ￰-￻]' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'code', 'code', 'invalid_chars'));   -- final fix wave (I-4), as item_upsert
      end if;
    end if;
    v_t := jsonb_typeof(v_row -> 'name_ar');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'invalid'));
    else
      v_name := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'name_ar'), '') end;
      if v_name is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'required'));
      elsif char_length(v_name) > 200 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name_ar', 'code', 'invalid'));
      end if;
    end if;

    -- ---------------------------------------------------------------- category: found by its name anywhere in the tree, else created at the top
    v_t := jsonb_typeof(v_row -> 'category');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'invalid'));
    else
      v_cat_txt := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'category'), '') end;
      if v_cat_txt is not null then
        if char_length(v_cat_txt) > 120 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'invalid'));
        elsif v_cats ? v_cat_txt then
          if (v_cats -> v_cat_txt ->> 'n')::int > 1 then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'ambiguous'));
          elsif not (v_cats -> v_cat_txt ->> 'a')::boolean then
            v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'category', 'code', 'inactive'));
          else
            v_cat_id := (v_cats -> v_cat_txt ->> 'id')::uuid;
          end if;
        elsif not (v_newcat ? v_cat_txt) then
          v_newcat := v_newcat || jsonb_build_object(v_cat_txt, true);
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- tax: the name of an active tax
    v_t := jsonb_typeof(v_row -> 'tax');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'invalid'));
    else
      v_tax_txt := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'tax'), '') end;
      if v_tax_txt is not null then
        if not (v_taxes ? v_tax_txt) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'not_found'));
        elsif (v_taxes -> v_tax_txt ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'tax', 'code', 'ambiguous'));
        else
          v_tax_id := (v_taxes -> v_tax_txt ->> 'id')::uuid;
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- currency
    v_t := jsonb_typeof(v_row -> 'price_currency');
    if v_t in ('boolean', 'array', 'object', 'number') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'price_currency', 'code', 'invalid'));
    elsif v_t = 'string' and private.trim_ws(v_row ->> 'price_currency') <> '' then
      v_cur := upper(private.trim_ws(v_row ->> 'price_currency'));
      if v_cur not in ('SDG', 'USD') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'price_currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;

    -- ---------------------------------------------------------------- numbers: min_stock (6 decimals), the two prices (4 decimals), all >= 0
    foreach v_k in array array['min_stock', 'price_retail', 'price_wholesale'] loop
      v_num := null; v_txt := null; v_bad := false; v_fmt := false;
      v_t := jsonb_typeof(v_row -> v_k);
      if v_t in ('string', 'number') then
        v_txt := nullif(private.trim_ws(v_row ->> v_k), '');
      elsif v_t in ('boolean', 'array', 'object') then
        v_bad := true;
      end if;
      if v_txt is not null then
        if v_txt ~ '[,،٬]' then
          v_fmt := true;       -- a decimal comma or a thousands mark: 1,5 and 1,500 cannot be told apart, so none is guessed
        else
          v_txt := translate(v_txt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');   -- Arabic-Indic and Persian digits, the Arabic decimal separator
        end if;
        if v_fmt then
          null;
        elsif v_txt !~ '^[0-9]+([.][0-9]+)?$' then
          v_bad := true;
        else
          v_num := v_txt::numeric;
          if v_k = 'min_stock' then
            if v_num >= 100000000000000 or v_num <> round(v_num, 6) then v_bad := true; end if;
          elsif v_num >= 10000000000000000 or v_num <> round(v_num, 4) then
            v_bad := true;
          end if;
        end if;
      end if;
      if v_fmt then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'number_format'));
        v_num := null;
      elsif v_bad then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
        v_num := null;
      elsif v_num is not null and v_k = 'price_retail' and v_list_retail is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'no_price_list'));
        v_num := null;
      elsif v_num is not null and v_k = 'price_wholesale' and v_list_whole is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'no_price_list'));
        v_num := null;
      end if;
      if v_k = 'min_stock' then v_min := v_num;
      elsif v_k = 'price_retail' then v_ret := v_num;
      else v_who := v_num;
      end if;
    end loop;

    -- ---------------------------------------------------------------- booleans
    foreach v_k in array array['track_batches', 'is_weighed'] loop
      v_bad := false;
      v_t := jsonb_typeof(v_row -> v_k);
      if v_t in ('boolean', 'number', 'string') then
        v_txt := lower(private.trim_ws(v_row ->> v_k));
        if v_txt in ('true', '1', 'yes', 'y', 'نعم') then
          if v_k = 'track_batches' then v_track := true; else v_weighed := true; end if;
        elsif v_txt not in ('', 'false', '0', 'no', 'n', 'لا') then
          v_bad := true;
        end if;
      elsif v_t in ('array', 'object') then
        v_bad := true;
      end if;
      if v_bad then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
        if v_k = 'is_weighed' then v_wbad := true; end if;
      end if;
    end loop;

    -- ---------------------------------------------------------------- scale code (canonical: no leading zeros) and the weighed flag
    v_t := jsonb_typeof(v_row -> 'scale_code');
    if v_t in ('boolean', 'array', 'object') then
      v_sbad := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'scale_code') <> '' then
      v_txt := private.trim_ws(v_row ->> 'scale_code');
      if v_txt ~ '[^\x01-\x7F]' then
        v_sbad := true; v_schars := true;        -- Arabic-Indic or Persian digits, a mark inside the code: invalid_chars, as for a barcode
      elsif v_txt !~ '^[0-9]{1,12}$' then
        v_sbad := true;
      else
        v_scale := regexp_replace(v_txt, '^0+(?=[0-9])', '');
      end if;
    end if;
    if v_sbad then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', case when v_schars then 'invalid_chars' else 'invalid' end));
    elsif not v_wbad then
      if v_weighed and v_scale is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', 'required'));
      elsif not v_weighed and v_scale is not null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'scale_code', 'code', 'not_allowed'));
      end if;
    end if;

    -- ---------------------------------------------------------------- base unit: by its arabic name, then its english name, else created
    v_t := jsonb_typeof(v_row -> 'base_unit');
    if v_t in ('boolean', 'array', 'object') then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'invalid'));
    else
      v_base_name := case when v_t in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'base_unit'), '') end;
      if v_base_name is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'required'));
      elsif char_length(v_base_name) > 60 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'invalid'));
        v_base_name := null;
      else
        v_uj := v_uar -> lower(v_base_name);
        if v_uj is null then v_uj := v_uen -> lower(v_base_name); end if;
        v_base_id := (v_uj ->> 'id')::uuid;
        v_base_frac := coalesce((v_uj ->> 'f')::boolean, false);   -- T003 9c (R52)
        if v_uj is not null and not (v_uj ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'base_unit', 'code', 'inactive'));
        end if;
        v_base_key := coalesce(v_base_id::text, 'n:' || lower(v_base_name));
        if v_base_id is null and not (v_newun ? lower(v_base_name)) then
          v_newun := v_newun || jsonb_build_object(lower(v_base_name), v_base_name);      -- key: the case-insensitive name, value: the first spelling
        end if;
      end if;
    end if;

    -- ---------------------------------------------------------------- units "name:factor;name:factor" (the base unit is always factor 1)
    v_t := jsonb_typeof(v_row -> 'units');
    if v_t in ('boolean', 'array', 'object') then
      v_uinv := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'units') <> '' then
      foreach v_part in array regexp_split_to_array(private.trim_ws(v_row ->> 'units'), '\s*[;؛]\s*') loop
        v_part := private.trim_ws(v_part);
        if v_part = '' then continue; end if;
        if v_part !~ '^[^:]+:[^:]+$' then v_uinv := true; continue; end if;
        v_uname := private.trim_ws(split_part(v_part, ':', 1));
        v_ftxt := private.trim_ws(split_part(v_part, ':', 2));
        if v_ftxt ~ '[,،٬]' then v_ufmt := true; continue; end if;
        v_ftxt := translate(v_ftxt, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');
        if v_uname = '' or char_length(v_uname) > 60 or v_ftxt !~ '^[0-9]+([.][0-9]{1,6})?$' then
          v_uinv := true;
          continue;
        end if;
        v_factor := v_ftxt::numeric;
        if v_factor <= 0 or v_factor >= 100000000000000 then v_uinv := true; continue; end if;
        v_uj := v_uar -> lower(v_uname);
        if v_uj is null then v_uj := v_uen -> lower(v_uname); end if;
        v_uid := (v_uj ->> 'id')::uuid;
        v_ukey := coalesce(v_uid::text, 'n:' || lower(v_uname));
        if v_base_key is not null and v_ukey = v_base_key then
          -- the base unit named again: the same name with factor 1 is accepted, another factor or another name for it is not
          if lower(v_uname) = lower(v_base_name) and not v_base_listed then
            v_base_listed := true;
            if v_factor <> 1 then v_ubase := true; end if;
          else
            v_udup := true;
          end if;
          continue;
        end if;
        if v_ukey = any (v_seen) then v_udup := true; continue; end if;
        v_seen := array_append(v_seen, v_ukey);
        if v_uj is not null and not (v_uj ->> 'a')::boolean then v_uinact := true; end if;
        if v_uid is null and not (v_newun ? lower(v_uname)) then
          v_newun := v_newun || jsonb_build_object(lower(v_uname), v_uname);
        end if;
        v_ents := array_append(v_ents, jsonb_build_object('unit_id', v_uid, 'name', lower(v_uname), 'factor', v_factor));
      end loop;
      if cardinality(v_seen) + 1 > 20 then v_uinv := true; end if;
    end if;
    if v_uinv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'invalid')); end if;
    if v_udup then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'duplicate')); end if;
    if v_ubase then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'base_factor')); end if;
    if v_ufmt then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'number_format')); end if;
    if v_uinact then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'inactive')); end if;
    -- T003 9c (R52): as item_upsert, a factor that is not a whole number needs a base unit that takes fractions (the flag is read again FOR SHARE,
    -- so a concurrent unit_upsert that turns it off and this import never pass each other)
    if exists (select 1 from unnest(v_ents) x where (x ->> 'factor')::numeric <> trunc((x ->> 'factor')::numeric)) then
      if v_base_frac and v_base_id is not null then
        select u.allows_fractions into v_base_frac from public.units u where u.company_id = p_company and u.id = v_base_id for share;
      end if;
      if not coalesce(v_base_frac, false) then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'units', 'code', 'fraction_base'));
      end if;
    end if;

    -- ---------------------------------------------------------------- barcodes "a;b" of the base unit (the duplicates come from the set-based pass below)
    v_t := jsonb_typeof(v_row -> 'barcodes');
    if v_t in ('boolean', 'array', 'object') then
      v_binv := true;
    elsif v_t in ('string', 'number') and private.trim_ws(v_row ->> 'barcodes') <> '' then
      foreach v_part in array regexp_split_to_array(private.trim_ws(v_row ->> 'barcodes'), '\s*[;؛]\s*') loop
        v_part := private.trim_ws(v_part);
        if v_part = '' then continue; end if;
        if char_length(v_part) > 64 or v_part ~ '[\u0001-\u0020\u007f]' then   -- final fix wave (I-4): explicit code points, as item_upsert
          v_binv := true;
        elsif v_part !~ '^[\u0021-\u007e]+$' then
          v_bchars := true;      -- Arabic-Indic digits and any other non-ASCII character: a scanner never emits them
        else
          v_btok := array_append(v_btok, v_part);
        end if;
      end loop;
      if cardinality(v_btok) > 20 then v_binv := true; end if;
    end if;
    if v_binv then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'barcodes', 'code', 'invalid')); end if;
    if v_bchars then v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'barcodes', 'code', 'invalid_chars')); end if;

    -- the size of the work: the item, its units (the base unit included), barcodes and prices (see decision B)
    v_entries := v_entries + 2 + cardinality(v_seen) + cardinality(v_btok)
                 + case when v_ret is not null then 1 else 0 end + case when v_who is not null then 1 else 0 end;
    if v_entries > v_max_entries then
      return jsonb_build_object('too_many_entries', true, 'max_entries', v_max_entries);
    end if;

    -- ---------------------------------------------------------------- the resolved row (only of a row without errors)
    if cardinality(v_errs) = v_n0 then
      v_items := array_append(v_items, jsonb_build_object('row', v_i, 'ck', lower(v_code), 'code', v_code, 'name_ar', v_name,
        'cat_id', v_cat_id, 'cat_name', case when v_cat_id is null then v_cat_txt end,
        'base_unit_id', v_base_id, 'base_unit', case when v_base_id is null then lower(v_base_name) end,
        'currency', v_cur, 'tax_id', v_tax_id, 'track', v_track, 'weighed', v_weighed, 'scale', v_scale, 'min_stock', v_min));
      v_units := array_append(v_units, jsonb_build_object('ck', lower(v_code), 'unit_id', v_base_id, 'name', lower(v_base_name), 'factor', 1));
      foreach v_e in array v_ents loop
        v_units := array_append(v_units, jsonb_build_object('ck', lower(v_code)) || v_e);
      end loop;
      foreach v_part in array v_btok loop
        v_bcs := array_append(v_bcs, jsonb_build_object('ck', lower(v_code), 'barcode', v_part));
      end loop;
      if v_ret is not null then
        v_prices := array_append(v_prices, jsonb_build_object('ck', lower(v_code), 'list_id', v_list_retail, 'price', v_ret));
      end if;
      if v_who is not null then
        v_prices := array_append(v_prices, jsonb_build_object('ck', lower(v_code), 'list_id', v_list_whole, 'price', v_who));
      end if;
    end if;
  end loop;

  -- ---------------------------------------------------------------- the payload-wide pass: codes, barcodes and scale codes already taken or repeated
  v_last := case when v_trunc then v_i - 1 else v_i end;
  select coalesce(array_agg(q.e order by q.n, q.o), '{}'::jsonb[]) into v_post
    from (
      with r as (
        select x.n::int as n, x.v from jsonb_array_elements(p_rows) with ordinality x(v, n)
         where x.n <= v_last and jsonb_typeof(x.v) = 'object'),
      c as (
        select r.n, lower(private.trim_ws(r.v ->> 'code')) as k from r
         where jsonb_typeof(r.v -> 'code') in ('string', 'number') and private.trim_ws(r.v ->> 'code') <> '' and char_length(private.trim_ws(r.v ->> 'code')) <= 60),
      cx as (select c.n, c.k, row_number() over (partition by c.k order by c.n) as rn from c),
      b as (
        select r.n, private.trim_ws(t.tok) as tok
          from r, lateral regexp_split_to_table(case when jsonb_typeof(r.v -> 'barcodes') in ('string', 'number')
                                                     then private.trim_ws(r.v ->> 'barcodes') else '' end, '\s*[;؛]\s*') t(tok)
         where private.trim_ws(t.tok) ~ '^[\x21-\x7E]{1,64}$'),
      bx as (select b.n, b.tok, row_number() over (partition by b.tok order by b.n) as rn from b),
      s as (
        select r.n, regexp_replace(private.trim_ws(r.v ->> 'scale_code'), '^0+(?=[0-9])', '') as k from r
         where jsonb_typeof(r.v -> 'scale_code') in ('string', 'number') and private.trim_ws(r.v ->> 'scale_code') ~ '^[0-9]{1,12}$'
           and lower(private.trim_ws(coalesce(r.v ->> 'is_weighed', ''))) in ('true', '1', 'yes', 'y', 'نعم')),
      sx as (select s.n, s.k, row_number() over (partition by s.k order by s.n) as rn from s)
      select distinct n, o, e from (
        select c.n, 1 as o, jsonb_build_object('row', c.n, 'field', 'code', 'code', 'duplicate') as e from c
         where exists (select 1 from public.items i where i.company_id = p_company and lower(i.code) = c.k)
        union all
        select cx.n, 2, jsonb_build_object('row', cx.n, 'field', 'code', 'code', 'duplicate_row') from cx where cx.rn > 1
        union all
        select b.n, 3, jsonb_build_object('row', b.n, 'field', 'barcodes', 'code', 'duplicate') from b
         where exists (select 1 from public.item_barcodes ib where ib.company_id = p_company and ib.barcode = b.tok)
        union all
        select bx.n, 4, jsonb_build_object('row', bx.n, 'field', 'barcodes', 'code', 'duplicate_row') from bx where bx.rn > 1
        union all
        select s.n, 5, jsonb_build_object('row', s.n, 'field', 'scale_code', 'code', 'duplicate') from s
         where exists (select 1 from public.items i where i.company_id = p_company and i.scale_code = s.k)
        union all
        select sx.n, 6, jsonb_build_object('row', sx.n, 'field', 'scale_code', 'code', 'duplicate_row') from sx where sx.rn > 1
      ) u
    ) q;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors
    from unnest(v_errs || v_post) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;

  return jsonb_build_object('too_many_entries', false, 'errors', v_errors, 'truncated', v_trunc,
    'items', to_jsonb(v_items), 'units', to_jsonb(v_units), 'barcodes', to_jsonb(v_bcs), 'prices', to_jsonb(v_prices),
    'new_categories', (select coalesce(jsonb_agg(k), '[]'::jsonb) from jsonb_object_keys(v_newcat) k),
    'new_units', (select coalesce(jsonb_agg(e.value), '[]'::jsonb) from jsonb_each_text(v_newun) e));
end $mz12_import_items_rows$;

-- ================================================================ onboarding_create_company (latest earlier body: 20261218000005)
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz12_onboarding$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key, c.is_control, c.is_cost_sensitive,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  -- ---------------------------------------------------------------- T002 Task 5: main cash box and USD rate
  -- The main branch's SDG box is account 1111 (cash key); a usd_rate in the payload becomes the first exchange rate.
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
  select v_company, v_branch, a.id, 'cash', a.name_ar, 'SDG', v_uid
    from public.accounts a where a.company_id = v_company and a.system_key = 'cash';
  if v_usd is not null then
    insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
    values (v_company, 'USD', v_usd, clock_timestamp(), v_uid);
  end if;
  -- ---------------------------------------------------------------- end T002 Task 5

  -- ---------------------------------------------------------------- T003 Task 1: price lists and units
  -- «قطاعي» (the default list) and «جملة»; the units a Sudanese shop starts with.
  insert into public.price_lists (company_id, name_ar, name_en, is_default, created_by)
  values (v_company, 'قطاعي', 'Retail', true, v_uid),
         (v_company, 'جملة', 'Wholesale', false, v_uid);
  insert into public.units (company_id, name_ar, name_en, allows_fractions, created_by)   -- T003 9c (O22): weight and volume take fractions
  values (v_company, 'حبة', 'Piece', false, v_uid),
         (v_company, 'كرتونة', 'Carton', false, v_uid),
         (v_company, 'كيلو', 'Kilogram', true, v_uid),
         (v_company, 'جرام', 'Gram', true, v_uid),
         (v_company, 'لتر', 'Liter', true, v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $mz12_onboarding$;

-- ================================================================ A. stock_transfer_destinations (O21)
-- STABLE (R53): a read; PostgREST runs it read-only, so the rate-limit hook does not count it (no user-keyed rule names it,
-- invariant 13). private.authorize(..., p_write => false) writes nothing (it only sets the transaction-local mizan.member_id).
-- Result {warehouses:[{id, code, name_ar, name_en, branch_id, branch_name, branch_name_en}]} ordered by branch code, warehouse code.
create or replace function public.stock_transfer_destinations(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mz12_transfer_destinations$
declare
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.transfer', null, false);
  select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'code', w.code, 'name_ar', w.name_ar, 'name_en', w.name_en,
                                               'branch_id', w.branch_id, 'branch_name', b.name_ar, 'branch_name_en', b.name_en)
                            order by b.code, w.code), '[]'::jsonb)
    into v_result
    from public.warehouses w
    join public.branches b on b.company_id = w.company_id and b.id = w.branch_id
   where w.company_id = p_company_id and w.kind = 'normal' and w.is_active and b.is_active;
  return jsonb_build_object('warehouses', v_result);
end $mz12_transfer_destinations$;
revoke execute on function public.stock_transfer_destinations(uuid) from public, anon;
grant execute on function public.stock_transfer_destinations(uuid) to authenticated;

-- ================================================================ C. my_effective_permissions
-- STABLE (I3, R53): the shell calls it on every page; read-only under PostgREST, so it never spends the caller's rpc:* budget.
-- Result {role, permissions:[keys, sorted], all_branches, branch_ids:[the branches the caller covers, by code]}. permissions = every key
-- the role holds after the company's overrides (the same answer private.authorize gives for each key).
create or replace function public.my_effective_permissions(p_company_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mz12_my_effective_permissions$
declare
  v_member uuid;
  v_role text;
  v_all boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select m.role, m.all_branches into v_role, v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  return jsonb_build_object(
    'role', v_role,
    'permissions', (select coalesce(jsonb_agg(p.permission order by p.permission), '[]'::jsonb)
                      from (select rp.permission from public.role_permissions rp where rp.role_code = v_role
                            union
                            select o.permission from public.company_role_overrides o where o.company_id = p_company_id and o.role_code = v_role) p
                     where private.role_grants(p_company_id, v_role, p.permission)),
    'all_branches', v_all,
    'branch_ids', (select coalesce(jsonb_agg(b.id order by b.code), '[]'::jsonb)
                     from public.branches b
                    where b.company_id = p_company_id
                      and (v_all or exists (select 1 from public.member_branches mb
                                             where mb.company_id = p_company_id and mb.member_id = v_member and mb.branch_id = b.id))));
end $mz12_my_effective_permissions$;
revoke execute on function public.my_effective_permissions(uuid) from public, anon;
grant execute on function public.my_effective_permissions(uuid) to authenticated;
