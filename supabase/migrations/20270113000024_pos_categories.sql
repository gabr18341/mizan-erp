-- The till's product browser (feat/pos-manual-entry): a shop without a barcode scanner rings a sale up from a grid of product cards
-- filtered by category chips. The device already receives each item's category_id (private.pos_items_json); it now also receives the
-- names of the categories.
--
-- Decisions
--   * private.pos_common_json gains ONE key, 'categories': the company's ACTIVE item categories (public.item_categories, is_active), each
--     { id, name_ar, name_en, parent_id }, ordered by name_ar then id (the till shows the top of each branch as a chip and selects the
--     whole branch). A sub-category whose parent is inactive is sent without that parent; the till treats it as a top category.
--     Categories are names only: no cost, no stock, nothing per branch. Nothing else in the body changes (copied verbatim from the latest
--     earlier body, the change is marked "CAT").
--   * pos_bootstrap and pos_delta return it through the common part (they are not redefined). An older till ignores the key; a newer till
--     facing an older server (no key) shows no category chips.
--   * Signature, grants and security unchanged (a private function: no public RPC signature and no generated type changes).
--
-- Redefines:
--   * private.pos_common_json(uuid, public.pos_terminals) (latest earlier body: 20270113000020_platform_company_logo.sql)
-- Creates: nothing.
set local lock_timeout = '5s';

-- ================================================================ pos_common_json (latest earlier body: 20270113000020)
-- what every bootstrap and delta carries in full (small): the settings, the rate, taxes, units, price lists, users, quick buttons, the open shift
create or replace function private.pos_common_json(p_company uuid, p_term public.pos_terminals)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    -- last_number (E2-I4): the highest numeric suffix of this terminal's invoices on the server (posted, or waiting in an open rejected issue); a device
    -- whose local counter was lost continues after it (it takes max(local, last_number)). 0 = none yet.
    'terminal', jsonb_build_object('id', p_term.id, 'code', p_term.code, 'name', p_term.name, 'branch_id', p_term.branch_id,
                  'last_number', greatest(
                    (select coalesce(max(substr(i.number, char_length(p_term.code) + 2)::bigint), 0) from public.sales_invoices i
                      where i.company_id = p_company and i.terminal_id = p_term.id and i.number is not null),
                    (select coalesce(max(substr(x.payload ->> 'number', char_length(p_term.code) + 2)::bigint), 0) from public.sync_issues x
                      where x.company_id = p_company and x.terminal_id = p_term.id and x.doc_type = 'invoice' and x.kind = 'rejected' and x.status = 'open'
                        and left(x.payload ->> 'number', char_length(p_term.code) + 1) = p_term.code || '-'
                        and substr(x.payload ->> 'number', char_length(p_term.code) + 2) ~ '^[0-9]{6,9}$'))),
    'company', (select jsonb_build_object('id', c.id, 'name', c.name, 'base_currency', c.base_currency, 'timezone', c.timezone,
                        'logo_path', c.logo_path,   -- T6: the object in company-logos the till keeps for offline printing (null = no logo)
                        'settings', (select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb) from jsonb_each(coalesce(c.settings, '{}'::jsonb)) s
                                      where s.key in ('allow_negative_stock', 'price_rounding_step', 'scale_barcode', 'receipt', 'whatsapp_template')))
                  from public.companies c where c.id = p_company),
    'subscription_ends_at', (select coalesce(c.subscription_ends_at, c.trial_ends_at) from public.companies c where c.id = p_company),
    'branch', (select jsonb_build_object('id', b.id, 'code', b.code, 'name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone,
                       'settings', coalesce(b.settings, '{}'::jsonb))
                 from public.branches b where b.company_id = p_company and b.id = p_term.branch_id),
    'warehouse', (select jsonb_build_object('id', w.id, 'code', w.code, 'name_ar', w.name_ar) from public.warehouses w
                   where w.company_id = p_company and w.branch_id = p_term.branch_id and w.kind = 'normal' and w.is_default_sales and w.is_active limit 1),
    'cash_account_id', private.pos_drawer_box(p_company, p_term.branch_id),
    -- the accounts a drawer movement may name as counter_account_id (E2-I3)
    'cash_counters', (select coalesce(jsonb_agg(jsonb_build_object('account_id', x.account_id, 'kind', x.kind, 'code', x.code, 'name_ar', x.name_ar, 'name_en', x.name_en)
                                                order by x.kind, x.code collate "C"), '[]'::jsonb)
                        from private.pos_counter_accounts(p_company, p_term.branch_id, private.pos_drawer_box(p_company, p_term.branch_id)) x),
    'rates', private.pos_rates(p_company),
    'taxes', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name_ar', t.name_ar, 'rate', t.rate, 'is_inclusive', t.is_inclusive, 'is_active', t.is_active)
                                        order by t.name_ar), '[]'::jsonb) from public.taxes t where t.company_id = p_company),
    -- allows_fractions (O22 / R54): the device refuses a fraction of a whole-only unit before the sale (a quantity flag, not a cost)
    'units', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name_ar', u.name_ar, 'name_en', u.name_en, 'is_active', u.is_active,
                                                           'allows_fractions', u.allows_fractions) order by u.name_ar), '[]'::jsonb)
                from public.units u where u.company_id = p_company),
    'price_lists', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'name_ar', l.name_ar, 'name_en', l.name_en, 'is_default', l.is_default) order by l.name_ar), '[]'::jsonb)
                      from public.price_lists l where l.company_id = p_company and l.is_active),
    'users', private.pos_users_json(p_company, p_term.branch_id),
    'quick_buttons', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'item_id', q.item_id, 'item_unit_id', q.item_unit_id, 'position', q.position, 'label', q.label)
                                                order by q.position, q.id), '[]'::jsonb)
                        from public.pos_quick_buttons q where q.company_id = p_company and (q.branch_id is null or q.branch_id = p_term.branch_id)),
    -- CAT: the company's active item categories, the till's filter chips (names only)
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name_ar', g.name_ar, 'name_en', g.name_en, 'parent_id', g.parent_id)
                                             order by g.name_ar, g.id), '[]'::jsonb)
                     from public.item_categories g where g.company_id = p_company and g.is_active),
    'open_shift', (select jsonb_build_object('id', s.id, 'opened_at', s.opened_at, 'opening_cash', s.opening_cash, 'cashier_member_id', s.cashier_member_id)
                     from public.pos_shifts s where s.company_id = p_company and s.terminal_id = p_term.id and s.status = 'open'));
$$;
revoke execute on function private.pos_common_json(uuid, public.pos_terminals) from public, anon, authenticated;
