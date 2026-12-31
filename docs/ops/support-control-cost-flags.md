# Support action: clearing a control / cost-sensitive flag on an account (owner decision O13)

`accounts.is_control` (T003 Task CA: 1131 / 1141 / 2111, 1133 for wholesale, and any account `account_mapping_set` promoted for `ar`, `ap`
or `inventory`) and `accounts.is_cost_sensitive` (T003 Task CC: the targets of `inventory`, `cogs`, `goods_in_transit`, `inventory_loss`,
`inventory_adjust`) are **sticky**: no RPC clears them, `account_upsert` ignores them, and re-mapping a key leaves the previous target
flagged. That is deliberate: a flag hides cost entries from members without `inventory.cost.view` and keeps manual lines off party and stock
accounts, so a slip must not open them.

**Clearing a flag is a technical-support action, never an owner action and never an app feature.** It is done only on a written request
from the company's owner (keep the ticket), after support has checked that it is safe:

1. The account is not a target of any mapping that needs the flag (company or branch level):
   ```sql
   select m.key, m.branch_id from public.account_mappings m where m.company_id = :'company' and m.account_id = :'account';
   -- is_control: no ar / ap / inventory row; is_cost_sensitive: no inventory / cogs / goods_in_transit / inventory_loss / inventory_adjust row
   ```
2. For `is_cost_sensitive`: the owner understands that every existing entry on the account becomes readable by members without
   `inventory.cost.view` (R20 / R25 decide on the flag, not on the entry).
3. For `is_control`: the account is not a template control row (1131 / 1141 / 2111 / 1133 of `private.coa_templates`).
4. **Never** on the engine's own accounts 1143 (`inventory_undelivered`, T012), 1144 (`purchases_in_transit`, T013) and 1156 (`supplier_claims`, T013), whatever their code in this company: find them by `accounts.system_key`. A manual line there
   breaks «the balance = what is on the way» (1156: = the open claims), and their entries carry costs.

Then, in the SQL editor of the project, in ONE transaction, with the ticket in the audit record (the `:'…'` names are placeholders:
write the literal company id, account id, ticket, owner's user id and reason in their place):

```sql
begin;
update public.accounts set is_control = false, updated_at = now()          -- or: is_cost_sensitive = false
 where company_id = :'company' and id = :'account';
-- the row change itself is recorded by the audit trigger audit_accounts; the semantic record names who asked and why
select private.audit_event(:'company', 'control_flag_cleared', 'accounts', :'account', (select code from public.accounts where id = :'account'),
                           jsonb_build_object('by', 'support', 'ticket', :'ticket', 'requested_by_owner', :'owner_user_id', 'reason', :'reason'));
                           -- action 'cost_flag_cleared' for is_cost_sensitive
commit;
```

Never use the service role from the app for this, never add an RPC for it, and never clear a flag to "fix" a refusal the owner sees in
the app (`control_account`, `control_account_required`, `cost_account_type`): those refusals are the flag working.
