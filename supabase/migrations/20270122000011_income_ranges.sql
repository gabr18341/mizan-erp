-- Mizan T008-3: several income statements' totals in one read, for the dashboard.
--
-- One opening of the dashboard called report_income_statement up to seven times, of the thirty a minute one person has for the report itself.
--
-- Decisions
--   A. report_income_ranges(p_company_id, {ranges: [{from, to}, ...], branch_ids?}): for each range, in the order asked, the statement's own
--      revenue, expense and net_income. NOT ONE SUM IS WRITTEN HERE: each range passes the three private functions report_income_statement
--      passes, in its order and with its arguments (report_args, report_scope_restricted, report_statement), so the figures, the branches a
--      member covers and the year-close rule are that report's by construction. report_income_statement itself is not touched.
--   B. A range that holds a cost the member may not see answers {from, to, restricted: true} where the report refuses the call: the other
--      ranges stand, as when each was asked alone.
--   C. 1 to 12 ranges, both ends given. An unknown key is refused.
--   D. Its own allowance (rpc:report_income_ranges, 30 a minute for one person): counted apart from the report's. VOLATILE, because the
--      request counter writes nothing for a stable function.
-- No existing function, table or policy changes.
set local lock_timeout = '5s';

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:report_income_ranges', 'user', 30, 60);

create function public.report_income_ranges(p_company_id uuid, p_filters jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzir$
declare
  v_member uuid;
  v_r jsonb;
  v_a record;
  v_t jsonb;
  v_out jsonb := '[]'::jsonb;
  v_k text;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  if jsonb_typeof(p_filters) is distinct from 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  select k into v_k from jsonb_object_keys(p_filters) k where k not in ('ranges', 'branch_ids') limit 1;
  if found then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', v_k, 'code', 'unknown')))::text;
  end if;
  if jsonb_typeof(p_filters -> 'ranges') is distinct from 'array' or jsonb_array_length(p_filters -> 'ranges') not between 1 and 12 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'ranges', 'code', 'invalid', 'max', 12)))::text;
  end if;

  for v_r in select e from jsonb_array_elements(p_filters -> 'ranges') with ordinality as x(e, n) order by n loop
    if jsonb_typeof(v_r) <> 'object' or jsonb_typeof(v_r -> 'from') is distinct from 'string' or jsonb_typeof(v_r -> 'to') is distinct from 'string' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'ranges', 'code', 'invalid')))::text;
    end if;
    -- what report_income_statement does with {from, to, branch_ids}
    select * into v_a from private.report_args(p_company_id, v_member,
      jsonb_build_object('from', v_r -> 'from', 'to', v_r -> 'to', 'branch_ids', p_filters -> 'branch_ids'), 'is');
    if private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, null, array['revenue', 'expense'], true) then
      v_out := v_out || jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'restricted', true);
    else
      v_t := private.report_statement(p_company_id, 'is', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch) -> 'totals';
      v_out := v_out || jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to,
                                           'revenue', v_t -> 'revenue', 'expense', v_t -> 'expense', 'net_income', v_t -> 'net_income');
    end if;
  end loop;
  return jsonb_build_object('ranges', v_out);
end $mzir$;
revoke execute on function public.report_income_ranges(uuid, jsonb) from public, anon;
grant execute on function public.report_income_ranges(uuid, jsonb) to authenticated;
