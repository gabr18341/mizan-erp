-- T007 Task 4 (T7-A2): one audited correction of the kind of a legacy 0% tax.
-- M1 (20270121000001) gave every tax a kind, made every existing tax 'standard' and locked the kind of a tax a document names (decision D,
-- tax_upsert's {field:'kind', code:'in_use'}). A merchant who used a 0% tax to mean «exempt» (or «zero-rated») before M1 would see those
-- supplies reported as standard-rated forever. This migration adds a small RPC that changes the kind of such a tax ONCE, with a reason and
-- an audit event, and changes no amount.
-- Adds two columns and two constraints to public.taxes and one function, public.tax_kind_correct. Redefines NO function: tax_upsert keeps
-- its signature, its body and its in_use rule; report_tax is not redefined (it reads the kind from the tax at report time, so the lines of a
-- corrected tax, past and future, are classified by the new kind). No backfill: every existing row gets null in both columns.
-- Decisions:
--  A. (T7-A2) A new RPC, not an optional key on tax_upsert: decision D of M1 («the kind of a used tax does not change») is a guarantee the
--     reports and tests build on; a key on the general editor would open a way around it on every ordinary save. The correction is an
--     exceptional act with its own reason, audit event and «once» mark. One signature is added, none is changed (188 in the snapshot).
--  B. taxes.kind_corrected_at timestamptz and taxes.kind_corrected_by uuid, nullable, set together (taxes_kind_corrected_check).
--     kind_corrected_by is the company_members.id private.authorize returns (the pattern of stock_transfers.shortage_approved_by): a foreign
--     key (company_id, kind_corrected_by) -> company_members (company_id, id) on delete restrict, indexed. kind_corrected_at not null = «corrected»,
--     the mark that makes it once; tax_upsert never writes either column, so an ordinary save keeps the mark.
--  C. public.tax_kind_correct(p_company_id uuid, p_tax_id uuid, p_kind text, p_reason text) returns jsonb {id, kind, kind_corrected_at}:
--       * private.authorize(p_company_id, 'accounting.settings.manage', null, true): a user without the permission, a non-member and a
--         read-only company are refused first, before anything about the tax is read;
--       * the tax is read FOR UPDATE in p_company_id; not there (another company's id, an id that exists nowhere, null) => NOT_FOUND with
--         no detail: one answer, so it tells nothing about other companies (no existence oracle). NOT_FOUND comes before the validation;
--       * VALIDATION_FAILED, every error at once:
--           p_kind not 'zero' / 'exempt' (null, 'standard', any other text)  => {field:'kind',   code:'invalid'}
--           the stored kind is not 'standard'                               => {field:'kind',   code:'not_standard'}
--           the stored rate is not 0                                        => {field:'kind',   code:'rate_not_zero'}
--           kind_corrected_at is not null                                   => {field:'kind',   code:'already_corrected'}
--           the reason, trimmed, is not 1..400 characters                   => {field:'reason', code:'invalid'}
--         (a corrected tax is never standard, so a second call gets already_corrected AND not_standard);
--       * writes kind, kind_corrected_at = now(), kind_corrected_by = the member, updated_at = now(), updated_by = auth.uid(). Nothing else:
--         no rate, no document, no line, no entry. taxes_kind_rate_check holds (the rate is 0);
--       * audit: the row's update by the audit_taxes trigger (old and new kind), and private.audit_event(p_company_id, 'tax_kind_correct',
--         'taxes', id, name_ar, {from:'standard', to:p_kind, reason}) with the trimmed reason.
--     «Once» under concurrency: two calls at the same moment queue on the row lock; the second reads the committed correction and is refused
--     already_corrected (scripts/db-concurrency.sh section 31). A replay of the same call is refused the same way.
--     The tax need not be used by a document: an unused 0% tax may be corrected too (tax_upsert could change it freely anyway); after a
--     correction tax_upsert still applies its own rules (in_use for a used tax, back to standard included).
--  D. security definer, search_path '', revoke from public and anon, grant to authenticated (as tax_upsert).
set local lock_timeout = '5s';

-- ================================================================ the columns (decision B)
alter table public.taxes
  add column kind_corrected_at timestamptz,
  add column kind_corrected_by uuid,
  add constraint taxes_kind_corrected_check check ((kind_corrected_at is null) = (kind_corrected_by is null)),
  add constraint taxes_kind_corrected_by_fkey foreign key (company_id, kind_corrected_by)
    references public.company_members (company_id, id) on delete restrict;

-- every foreign key is indexed (000_invariants test 03), as stock_transfers_approver_idx
create index taxes_kind_corrected_by_idx on public.taxes (company_id, kind_corrected_by);

comment on column public.taxes.kind_corrected_at is
  'When the kind of this legacy 0% tax was corrected (tax_kind_correct, once). null = never corrected.';
comment on column public.taxes.kind_corrected_by is
  'company_members.id of the member who corrected the kind (tax_kind_correct). Set together with kind_corrected_at.';

-- ================================================================ tax_kind_correct (decision C)
create function public.tax_kind_correct(p_company_id uuid, p_tax_id uuid, p_kind text, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_cur public.taxes%rowtype;
  v_reason text := btrim(p_reason);
  v_errors jsonb := '[]'::jsonb;
  v_at timestamptz := now();
begin
  -- T7-A2: the permission, the membership and the read-only company first
  v_member := private.authorize(p_company_id, 'accounting.settings.manage', null, true);

  -- T7-A2: the row is locked, so two corrections at once queue and the second sees the first; one NOT_FOUND for whatever is not ours
  select * into v_cur from public.taxes t where t.company_id = p_company_id and t.id = p_tax_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if p_kind is null or p_kind not in ('zero', 'exempt') then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
  end if;
  if v_cur.kind <> 'standard' then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'not_standard');
  end if;
  if v_cur.rate <> 0 then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'rate_not_zero');
  end if;
  if v_cur.kind_corrected_at is not null then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'already_corrected');
  end if;
  if v_reason is null or char_length(v_reason) < 1 or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- T7-A2: the kind and the once mark only; no amount (the rate stays 0, documents and entries are not touched)
  update public.taxes t
     set kind = p_kind, kind_corrected_at = v_at, kind_corrected_by = v_member,
         updated_at = v_at, updated_by = auth.uid()
   where t.company_id = p_company_id and t.id = p_tax_id;

  perform private.audit_event(p_company_id, 'tax_kind_correct', 'taxes', p_tax_id, v_cur.name_ar,
                              jsonb_build_object('from', v_cur.kind, 'to', p_kind, 'reason', v_reason));

  return jsonb_build_object('id', p_tax_id, 'kind', p_kind, 'kind_corrected_at', v_at);
end $$;

revoke execute on function public.tax_kind_correct(uuid, uuid, text, text) from public, anon;
grant execute on function public.tax_kind_correct(uuid, uuid, text, text) to authenticated;
