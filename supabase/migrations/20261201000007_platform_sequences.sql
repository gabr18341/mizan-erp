-- Task 7 / 1 of 2: gapless document numbering (TRD 01 §8).
-- document_sequences is a counter that changes on every document, so it is exempt from the
-- audit trigger (invariant 12 allowlist). Rows are created lazily by private.next_number.

create table public.document_sequences (
  company_id uuid   not null references public.companies (id) on delete restrict,
  branch_id  uuid   not null,
  doc_type   text   not null,
  prefix     text   not null,
  next_value bigint not null default 1 check (next_value >= 1),
  primary key (company_id, branch_id, doc_type),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);

alter table public.document_sequences enable row level security;
alter table public.document_sequences force row level security;

create policy document_sequences_select on public.document_sequences
  for select to authenticated using ((select private.can_access_branch(company_id, branch_id)));
-- New tables inherit Supabase's default API-role grants: strip them, then grant read only.
revoke all on public.document_sequences from anon, authenticated;
grant select on public.document_sequences to authenticated;

-- Returns '<prefix>-<branch code>-<n padded to 6>'. The UPDATE takes the row lock, so numbers are
-- gapless within the calling transaction and concurrent callers are serialized until it ends.
-- The row lock on (company, branch, doc_type) is held until commit: posting RPCs should call this
-- LAST (after item locks, taken in item_id order) to keep the hold short and avoid lock-order deadlocks.
-- Past 999,999 the number simply gets longer (no truncation).
create or replace function private.next_number(p_company uuid, p_branch uuid, p_doc_type text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_code text;
  v_prefix text;
  v_n bigint;
begin
  select b.code into v_code
    from public.branches b
   where b.company_id = p_company and b.id = p_branch;
  if v_code is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  insert into public.document_sequences (company_id, branch_id, doc_type, prefix)
  values (p_company, p_branch, p_doc_type,
          case p_doc_type
            when 'sales_invoice'    then 'INV'
            when 'sales_return'     then 'RET'
            when 'receipt'          then 'RCV'
            when 'journal'          then 'JV'
            when 'purchase_invoice' then 'PUR'
            else upper(p_doc_type)
          end)
  on conflict (company_id, branch_id, doc_type) do nothing;

  update public.document_sequences s
     set next_value = s.next_value + 1
   where s.company_id = p_company and s.branch_id = p_branch and s.doc_type = p_doc_type
  returning s.prefix, s.next_value - 1 into v_prefix, v_n;

  return v_prefix || '-' || v_code || '-' || lpad(v_n::text, greatest(6, length(v_n::text)), '0');
end $$;

revoke execute on function private.next_number(uuid, uuid, text) from public, anon, authenticated;
