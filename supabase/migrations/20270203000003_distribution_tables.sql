-- T013 PR 4a, file 3: the distribution of expenses over a shipment (EXD), its expenses, each one's share on each line. Private: read only through an RPC; their log is an event on
-- the invoice. What stands on a distribution is held by triggers, and its days by private.purchase_last_value_event. Nothing writes the tables yet: safe alone.
set local lock_timeout = '5s';

create table private.expense_distributions (
  id uuid primary key,
  company_id uuid not null references public.companies (id) on delete restrict,
  branch_id uuid not null,
  invoice_id uuid not null,
  receipt_note_id uuid,
  number text not null,
  distribution_date date not null,
  amount_base numeric(20,2) not null check (amount_base > 0),
  transit_amount numeric(20,2) not null check (transit_amount >= 0),
  inventory_amount numeric(20,2) not null check (inventory_amount >= 0),
  cogs_amount numeric(20,2) not null check (cogs_amount >= 0),
  loss_amount numeric(20,2) not null check (loss_amount >= 0),
  status text not null default 'posted' check (status in ('posted', 'cancelled')),
  replaces_id uuid,
  notes text check (char_length(notes) between 1 and 400),
  client_request_id uuid not null,
  request_hash text not null,
  journal_entry_id uuid not null,
  created_at timestamptz not null,       -- the moment after the locks, no default
  created_by uuid not null,
  cancelled_at timestamptz, cancelled_by uuid, cancel_date date, cancel_reason text check (char_length(cancel_reason) between 1 and 400), cancel_request_id uuid, reversal_entry_id uuid, adjust_entry_id uuid,
  constraint expense_distributions_parts_rule check (amount_base = transit_amount + inventory_amount + cogs_amount + loss_amount),
  constraint expense_distributions_status_rule check (num_nonnulls(cancelled_at, cancelled_by, cancel_date, cancel_reason, cancel_request_id, reversal_entry_id) = case status when 'cancelled' then 6 else 0 end
                                                      and (status = 'cancelled' or adjust_entry_id is null)),
  unique (company_id, id), unique (company_id, number), unique (company_id, client_request_id), unique (company_id, replaces_id), unique (company_id, cancel_request_id),
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, invoice_id) references public.purchase_invoices (company_id, id) on delete restrict,
  foreign key (company_id, receipt_note_id) references public.receipt_notes (company_id, id) on delete restrict,
  foreign key (company_id, replaces_id) references private.expense_distributions (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, reversal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, adjust_entry_id) references public.journal_entries (company_id, id) on delete restrict);
create index on private.expense_distributions (company_id, branch_id);
create index on private.expense_distributions (company_id, invoice_id);
create index on private.expense_distributions (company_id, receipt_note_id);
create index on private.expense_distributions (company_id, journal_entry_id);
create index on private.expense_distributions (company_id, reversal_entry_id);
create index on private.expense_distributions (company_id, adjust_entry_id);

create table private.expense_distribution_sources (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  distribution_id uuid not null,
  line_no int not null,
  journal_line_id uuid not null references public.journal_lines (id) on delete restrict,
  entry_id uuid not null,
  amount_base numeric(20,2) not null check (amount_base > 0),
  basis text not null check (basis in ('value', 'quantity', 'weight', 'manual')),
  unique (company_id, id), unique (distribution_id, journal_line_id),
  foreign key (company_id, distribution_id) references private.expense_distributions (company_id, id) on delete restrict,
  foreign key (company_id, entry_id) references public.journal_entries (company_id, id) on delete restrict);
create index on private.expense_distribution_sources (company_id, distribution_id);
create index on private.expense_distribution_sources (company_id, entry_id);
create index on private.expense_distribution_sources (journal_line_id);

create table private.expense_distribution_shares (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  source_id uuid not null,
  invoice_line_id uuid not null,
  amount numeric(20,2) not null check (amount >= 0),
  unique (company_id, source_id, invoice_line_id),
  foreign key (company_id, source_id) references private.expense_distribution_sources (company_id, id) on delete restrict,
  foreign key (company_id, invoice_line_id) references public.purchase_invoice_lines (company_id, id) on delete restrict);
create index on private.expense_distribution_shares (company_id, invoice_line_id);

alter table private.expense_distributions enable row level security;
alter table private.expense_distributions force row level security;
alter table private.expense_distribution_sources enable row level security;
alter table private.expense_distribution_sources force row level security;
alter table private.expense_distribution_shares enable row level security;
alter table private.expense_distribution_shares force row level security;
revoke all on private.expense_distributions, private.expense_distribution_sources, private.expense_distribution_shares from public, anon, authenticated;
create trigger expense_distributions_guard before update or delete on private.expense_distributions for each row execute function private.purchase_document_guard(
  'posted>cancelled', 'status', 'cancelled_at', 'cancelled_by', 'cancel_date', 'cancel_reason', 'cancel_request_id', 'reversal_entry_id', 'adjust_entry_id');
create trigger expense_distribution_sources_guard before update or delete on private.expense_distribution_sources for each row execute function private.purchase_document_guard();
create trigger expense_distribution_shares_guard before update or delete on private.expense_distribution_shares for each row execute function private.purchase_document_guard();

-- ================================================================ private.distribution_guard: the expense, the invoice and the claim under a distribution that stands
-- Not IN_USE: for a reason it does not know, the app of before says «it cannot be deleted, stop it instead», which is false of these.
create function private.distribution_guard()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_numbers jsonb;
begin
  select jsonb_agg(d.number order by d.created_at desc) into v_numbers from private.expense_distributions d
   where d.company_id = new.company_id and d.status = 'posted' and case tg_table_name
           when 'journal_entries' then exists (select 1 from private.expense_distribution_sources s where s.company_id = d.company_id and s.distribution_id = d.id and s.entry_id = new.id)
           when 'purchase_invoices' then d.invoice_id = new.id
           else d.invoice_id = (to_jsonb(new) ->> 'invoice_id')::uuid and d.created_at > new.created_at end;
  if v_numbers is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines') || case tg_table_name
      when 'journal_entries' then jsonb_build_object('code', 'distributed', 'numbers', v_numbers)
      when 'purchase_invoices' then jsonb_build_object('code', 'stale', 'reason', 'has_expenses', 'numbers', v_numbers)
      else jsonb_build_object('code', 'stale', 'reason', 'later_distribution', 'number', v_numbers -> 0) end))::text;
  end if;
  return new;
end $$;
revoke execute on function private.distribution_guard() from public, anon, authenticated;
create trigger distribution_guard before update of status on public.journal_entries for each row
  when (old.status = 'posted' and new.status = 'reversed' and new.source_type in ('manual', 'voucher')) execute function private.distribution_guard();
create trigger distribution_guard before update of status on public.purchase_invoices for each row when (old.status = 'posted' and new.status = 'cancelled') execute function private.distribution_guard();
create trigger distribution_guard before update of status on public.purchase_claims for each row when (old.status <> 'cancelled' and new.status = 'cancelled') execute function private.distribution_guard();

-- ================================================================ private.purchase_last_value_event (latest earlier body: 20270202000002_value_spread.sql)
create or replace function private.purchase_last_value_event(p_company uuid, p_lines uuid[])
returns table (line_id uuid, event_date date, what text)
language sql stable security definer set search_path = ''
as $$
/*T13-3>*/  -- one row a line, the latest day. A claim's cancel gives its goods back to what is awaited; it answers `cost` and names no claim: who receives goods reads it
  select distinct on (q.line_id) q.line_id, q.event_date, q.what from (
  select cl.invoice_line_id as line_id, max(c.cancel_date) as event_date, 'cost'::text as what
    from public.purchase_claim_lines cl join public.purchase_claims c on c.company_id = cl.company_id and c.id = cl.claim_id
   where cl.company_id = p_company and cl.invoice_line_id = any (p_lines) and c.status = 'cancelled'
   group by cl.invoice_line_id
  union all
/*<T13-3*//*T13-4>*/  select s.line_id, max(greatest(d.distribution_date, d.cancel_date)), 'cost'      -- who receives goods reads it: it names no distribution
    from public.purchase_cost_spreads s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.source_id
   where s.company_id = p_company and s.line_id = any (p_lines) and s.source_type = 'expense_distribution'
   group by s.line_id
  union all
/*<T13-4*/  select l.invoice_line_id, max(n.reverse_date), 'reversal'
    from public.receipt_note_lines l join public.receipt_notes n on n.company_id = l.company_id and n.id = l.note_id
   where l.company_id = p_company and l.invoice_line_id = any (p_lines) and n.kind = 'later' and n.status = 'reversed'
   group by l.invoice_line_id/*T13-3>*/) q
   order by q.line_id, q.event_date desc, q.what/*<T13-3*/;
$$;
