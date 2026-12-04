-- T003 Task 2: scale (weighing) barcode parser, the server half of src/lib/pos/scale-barcode.ts (TRD 04 §8).
-- public.scale_barcode_parse(p_company_id, p_barcode) is a read RPC: membership of the company, no branch, no write.
-- A scale label is an EAN-13: prefix(2) | item code(N) | value(10 - N) | check(1), taken from
-- companies.settings.scale_barcode = {prefixes: ['20'..'29'], item_code_length: 5, value_kind: 'weight'|'price', decimals}.
-- Every key may be absent (defaults: prefixes 20-29, length 5, 'weight', decimals 3 for weight and 2 for price); a key that is
-- present but unusable (a prefix that is not 2 digits, a length outside 1-9, an unknown kind, decimals outside 0..value length)
-- makes every scan return null, exactly as parseScaleBarcode does for such a configuration.
-- Result: {scaleCode, kind, value} or null (SQL NULL) when the code is not a well-formed scale label of the company: not 13
-- ASCII digits, a prefix that is not configured, or a wrong EAN-13 check digit (a mistyped or damaged label is never read
-- as an item). scaleCode is the canonical form of items.scale_code (leading zeros stripped, all zeros -> '0'), compared as
-- text, never as a number; value is a decimal string with the configured decimals ('1.250', '15.00'), built from the digits
-- so no rounding or float is involved. New function: no earlier object is changed.

create or replace function public.scale_barcode_parse(p_company_id uuid, p_barcode text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cfg jsonb;
  v_prefixes jsonb;
  v_n int := 5;
  v_kind text := 'weight';
  v_dec int;
  v_len int;
  v_sum int := 0;
  v_k int;
  v_digits text;
  v_split int;
  v_whole text;
begin
  perform private.authorize(p_company_id, null, null, false);

  select c.settings -> 'scale_barcode' into v_cfg from public.companies c where c.id = p_company_id;
  if jsonb_typeof(v_cfg) is distinct from 'object' then v_cfg := '{}'::jsonb; end if;

  v_prefixes := coalesce(v_cfg -> 'prefixes', '["20","21","22","23","24","25","26","27","28","29"]'::jsonb);
  if jsonb_typeof(v_prefixes) <> 'array' or jsonb_array_length(v_prefixes) = 0
     or exists (select 1 from jsonb_array_elements(v_prefixes) e
                 where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ '^[0-9]{2}$') then
    return null;
  end if;

  if v_cfg ? 'item_code_length' then
    if jsonb_typeof(v_cfg -> 'item_code_length') <> 'number'
       or (v_cfg ->> 'item_code_length')::numeric <> trunc((v_cfg ->> 'item_code_length')::numeric) then
      return null;
    end if;
    v_n := (v_cfg ->> 'item_code_length')::numeric::int;
  end if;
  if v_n < 1 or v_n > 9 then return null; end if;
  v_len := 10 - v_n;

  if v_cfg ? 'value_kind' then
    if jsonb_typeof(v_cfg -> 'value_kind') <> 'string' or (v_cfg ->> 'value_kind') not in ('weight', 'price') then
      return null;
    end if;
    v_kind := v_cfg ->> 'value_kind';
  end if;

  if v_cfg ? 'decimals' then
    if jsonb_typeof(v_cfg -> 'decimals') <> 'number'
       or (v_cfg ->> 'decimals')::numeric <> trunc((v_cfg ->> 'decimals')::numeric) then
      return null;
    end if;
    v_dec := (v_cfg ->> 'decimals')::numeric::int;
  else
    v_dec := case when v_kind = 'weight' then 3 else 2 end;
  end if;
  if v_dec < 0 or v_dec > v_len then return null; end if;

  if p_barcode is null or p_barcode !~ '^[0-9]{13}$' then return null; end if;
  if not v_prefixes @> to_jsonb(substr(p_barcode, 1, 2)) then return null; end if;

  for v_k in 1..12 loop
    v_sum := v_sum + substr(p_barcode, v_k, 1)::int * case when v_k % 2 = 1 then 1 else 3 end;
  end loop;
  if (10 - v_sum % 10) % 10 <> substr(p_barcode, 13, 1)::int then return null; end if;

  v_digits := substr(p_barcode, 3 + v_n, v_len);
  v_split := v_len - v_dec;
  v_whole := coalesce(nullif(ltrim(substr(v_digits, 1, v_split), '0'), ''), '0');
  return jsonb_build_object(
    'scaleCode', coalesce(nullif(ltrim(substr(p_barcode, 3, v_n), '0'), ''), '0'),
    'kind', v_kind,
    'value', case when v_dec = 0 then v_whole else v_whole || '.' || substr(v_digits, v_split + 1) end);
end $$;

revoke execute on function public.scale_barcode_parse(uuid, text) from public, anon;
grant execute on function public.scale_barcode_parse(uuid, text) to authenticated;
