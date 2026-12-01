-- T003 Task 2: public.scale_barcode_parse (the server half of the shared scale barcode parser).
-- Uses tests.inv_new / tests.inv_err / tests.inv_upsert (catalog.test.sql). The vectors below are a verbatim copy of
-- src/lib/pos/scale-vectors.json (a Vitest test asserts the two are identical), the same cases src/lib/pos/scale-barcode.ts
-- passes. A wrong check digit must come back null (Review Focus 4): the label is never read as an item.

create or replace function tests.test_scale_01_vectors()
returns setof text language plpgsql as $t$
declare
  v_vectors constant jsonb := $vec$
{
  "defaultConfig": { "prefixes": ["20", "21", "22", "23", "24", "25", "26", "27", "28", "29"], "itemCodeLength": 5, "valueKind": "weight", "decimals": 3 },
  "cases": [
    { "name": "weight, 1.250 kg", "barcode": "2012345012509", "expected": { "scaleCode": "12345", "kind": "weight", "value": "1.250" } },
    { "name": "price kind, 15.00", "barcode": "2312345015006", "config": { "prefixes": ["23"], "itemCodeLength": 5, "valueKind": "price", "decimals": 2 }, "expected": { "scaleCode": "12345", "kind": "price", "value": "15.00" } },
    { "name": "price kind, 1.50", "barcode": "2312345001504", "config": { "prefixes": ["23"], "itemCodeLength": 5, "valueKind": "price", "decimals": 2 }, "expected": { "scaleCode": "12345", "kind": "price", "value": "1.50" } },
    { "name": "wrong check digit is rejected, never read as an item", "barcode": "2012345012503", "expected": null },
    { "name": "check digit off by one", "barcode": "2012345012508", "expected": null },
    { "name": "prefix 30 is not a scale prefix", "barcode": "3001234501254", "expected": null },
    { "name": "internal prefix 04 is not a scale prefix", "barcode": "0412345012509", "expected": null },
    { "name": "12 digits", "barcode": "201234501250", "expected": null },
    { "name": "14 digits", "barcode": "20123450125090", "expected": null },
    { "name": "empty", "barcode": "", "expected": null },
    { "name": "non-digit character", "barcode": "20123450125A9", "expected": null },
    { "name": "surrounding space is not trimmed", "barcode": " 2012345012509", "expected": null },
    { "name": "leading zeros of the item code are stripped (canonical scale_code)", "barcode": "2000123005003", "expected": { "scaleCode": "123", "kind": "weight", "value": "0.500" } },
    { "name": "all-zero item code and value", "barcode": "2000000000008", "expected": { "scaleCode": "0", "kind": "weight", "value": "0.000" } },
    { "name": "prefix 25, 12.345 kg", "barcode": "2512345123453", "expected": { "scaleCode": "12345", "kind": "weight", "value": "12.345" } },
    { "name": "prefix 21, item 0, one gram", "barcode": "2100000000012", "expected": { "scaleCode": "0", "kind": "weight", "value": "0.001" } },
    { "name": "price kind zero value", "barcode": "2312345000002", "config": { "prefixes": ["23"], "itemCodeLength": 5, "valueKind": "price", "decimals": 2 }, "expected": { "scaleCode": "12345", "kind": "price", "value": "0.00" } },
    { "name": "price kind maximum", "barcode": "2312345999993", "config": { "prefixes": ["23"], "itemCodeLength": 5, "valueKind": "price", "decimals": 2 }, "expected": { "scaleCode": "12345", "kind": "price", "value": "999.99" } },
    { "name": "price kind with no decimals", "barcode": "2012345012509", "config": { "prefixes": ["20"], "itemCodeLength": 5, "valueKind": "price", "decimals": 0 }, "expected": { "scaleCode": "12345", "kind": "price", "value": "1250" } },
    { "name": "6-digit item code leaves a 4-digit value", "barcode": "4012345607505", "config": { "prefixes": ["40"], "itemCodeLength": 6, "valueKind": "weight", "decimals": 3 }, "expected": { "scaleCode": "123456", "kind": "weight", "value": "0.750" } },
    { "name": "a prefix outside the configured list", "barcode": "2012345012509", "config": { "prefixes": ["21", "22"], "itemCodeLength": 5, "valueKind": "weight", "decimals": 3 }, "expected": null },
    { "name": "invalid config: item code length 10", "barcode": "2012345012509", "config": { "prefixes": ["20"], "itemCodeLength": 10, "valueKind": "weight", "decimals": 3 }, "expected": null },
    { "name": "invalid config: decimals wider than the value", "barcode": "2012345012509", "config": { "prefixes": ["20"], "itemCodeLength": 5, "valueKind": "weight", "decimals": 6 }, "expected": null },
    { "name": "invalid config: unknown value kind", "barcode": "2012345012509", "config": { "prefixes": ["20"], "itemCodeLength": 5, "valueKind": "volume", "decimals": 3 }, "expected": null }
  ]
}
$vec$;
  r jsonb := tests.inv_new('scale1@x.test'); c uuid := (r ->> 'company')::uuid;
  v jsonb; cfg jsonb; v_got jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  return next ok(jsonb_array_length(v_vectors -> 'cases') >= 12, 'at least 12 shared vectors');
  for v in select e from jsonb_array_elements(v_vectors -> 'cases') e loop
    if v ? 'config' then
      cfg := v -> 'config';
      update public.companies set settings = settings || jsonb_build_object('scale_barcode', jsonb_build_object(
        'prefixes', cfg -> 'prefixes', 'item_code_length', cfg -> 'itemCodeLength',
        'value_kind', cfg -> 'valueKind', 'decimals', cfg -> 'decimals')) where id = c;
    else
      update public.companies set settings = settings - 'scale_barcode' where id = c;
    end if;
    v_got := public.scale_barcode_parse(c, v ->> 'barcode');
    return next is(v_got, case when v -> 'expected' = 'null'::jsonb then null else v -> 'expected' end, v ->> 'name');
  end loop;
end $t$;

-- the settings key is optional piece by piece; the default decimals follow the kind
create or replace function tests.test_scale_02_settings_defaults()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.inv_new('scale2@x.test'); c uuid := (r ->> 'company')::uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  update public.companies set settings = settings - 'scale_barcode' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509'), '{"scaleCode":"12345","kind":"weight","value":"1.250"}'::jsonb,
    'no settings: the defaults (prefix 20-29, 5 digits, weight, 3 decimals)');
  update public.companies set settings = settings || '{"scale_barcode":{"value_kind":"price"}}' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509'), '{"scaleCode":"12345","kind":"price","value":"12.50"}'::jsonb,
    'only the kind configured: price takes 2 decimals');
  update public.companies set settings = settings || '{"scale_barcode":"nonsense"}' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509') ->> 'value', '1.250', 'a non-object setting falls back to the defaults');
  update public.companies set settings = settings || '{"scale_barcode":{"prefixes":["2"]}}' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509'), null::jsonb, 'an unusable prefix list reads nothing');
  update public.companies set settings = settings || '{"scale_barcode":{"decimals":2.5}}' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509'), null::jsonb, 'fractional decimals read nothing');
  update public.companies set settings = settings || '{"scale_barcode":{"item_code_length":"5"}}' where id = c;
  return next is(public.scale_barcode_parse(c, '2012345012509'), null::jsonb, 'a non-numeric item code length reads nothing');
  update public.companies set settings = settings - 'scale_barcode' where id = c;
  return next is(public.scale_barcode_parse(c, null), null::jsonb, 'a null barcode reads nothing');
end $t$;

-- the item code from a label is compared, as text, with the canonical items.scale_code (leading zeros stripped)
create or replace function tests.test_scale_03_matches_canonical_scale_code()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.inv_new('scale3@x.test'); c uuid := (r ->> 'company')::uuid;
  v_kg uuid := (r ->> 'kg')::uuid;
  v_parsed jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.inv_upsert(c, tests.inv_item('SCL1', v_kg, '{"is_weighed":true,"scale_code":"00123"}'::jsonb));
  v_parsed := public.scale_barcode_parse(c, '2000123005003');
  return next is((select scale_code from public.items where company_id = c and code = 'SCL1'), '123', 'the item stores 123');
  return next is(v_parsed ->> 'scaleCode', '123', 'the label gives 123');
  return next is((select count(*)::int from public.items where company_id = c and scale_code = v_parsed ->> 'scaleCode'), 1,
    'the parsed code finds the item by plain text equality');
  return next is(v_parsed ->> 'value', '0.500', 'half a kilo');
end $t$;

-- read RPC: every member may call it, nobody else; no write grant to anon
create or replace function tests.test_scale_04_access()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.inv_new('scale4@x.test'); c uuid := (r ->> 'company')::uuid;
  v_cashier uuid; v_out uuid; v_q text;
begin
  v_cashier := tests.create_user('scale4c@x.test');
  perform tests.add_member(c, v_cashier, 'cashier');
  v_out := tests.create_user('scale4o@x.test');
  v_q := format($q$select public.scale_barcode_parse(%L, '2012345012509')$q$, c);
  perform tests.set_claims(v_cashier);
  return next lives_ok(v_q, 'a cashier can parse');
  perform tests.set_claims(v_out);
  return next is(tests.inv_err(v_q) ->> 'code', 'NOT_A_MEMBER', 'a non-member cannot');
  perform tests.set_claims(null);
  return next is(tests.inv_err(v_q) ->> 'code', 'NOT_AUTHENTICATED', 'no session cannot');
  perform tests.set_claims((r ->> 'user')::uuid);
  update public.companies set status = 'read_only' where id = c;
  return next lives_ok(v_q, 'a read-only company can still parse');
  return next is(has_function_privilege('anon', 'public.scale_barcode_parse(uuid, text)', 'execute'), false, 'anon has no execute');
  return next is(has_function_privilege('authenticated', 'public.scale_barcode_parse(uuid, text)', 'execute'), true, 'authenticated has execute');
end $t$;
