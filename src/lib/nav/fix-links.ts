// «It says what to do: let it take me there» (nav round N3, principle 1). One small map from what a refusal or a warning needs to the
// page that fixes it: the path under the company, the shell flag a member needs to do it there, and (in messages, namespace "fix") the
// action's label and the sentence that says who can when the member cannot. Pure and tiny: every form's error banner reads it.
import type { ActionResult } from "@/lib/actions/result";
import type { ShellPermissions } from "@/types/platform";

type Flag = keyof ShellPermissions;
/**
 * `to`: the path under `/<companyId>/` (`{id}` = the record), "" = the shell's rate dialog, null = no page yet (who can only).
 * `can`: the shell flag(s) the member needs there (all of them), "owner" for what only the owner does, null for everyone's own.
 * `back: false`: the target does not offer the way back, so no `?return=` is added (a return makes no sense there).
 */
export type Fix = { to: string | null; can: Flag | readonly Flag[] | "owner" | null; back?: false; /** true: any one of the flags is enough (else all of them) */ any?: true;
  /** he goes there to find one known document, whose branch may be another than the shell's: the list of all his branches (R42) */ whole?: true };

export const FIXES = {
  rate: { to: "", can: "rates" },
  // a closed period is reopened by the owner only (accounting_period_reopen checks the owner; review I-2)
  reopen: { to: "accounting/periods", can: "owner" },
  // a missing fiscal year: the periods page of whoever manages them
  periods: { to: "accounting/periods", can: "periods" },
  cash: { to: "accounting/cash", can: "accounts" },
  accounts: { to: "accounting/accounts", can: "accounts" },
  taxes: { to: "accounting/taxes", can: "accountingSettings" },
  warehouses: { to: "inventory/warehouses", can: "settings" },
  // he looks for one stopped warehouse, whose branch may be another; a missing one («warehouses») is added in the shell's branch
  warehouseStopped: { to: "inventory/warehouses", can: "settings", whole: true },
  // a device of a stopped branch is reinstated once the branch is active again (nav N4a review M10)
  branches: { to: "settings/branches", can: "settings" },
  reasons: { to: "settings/inventory", can: "accountingSettings" },
  roles: { to: "settings/inventory", can: "settings" },
  priceLists: { to: "inventory/price-lists", can: "pricesManage" },
  itemPrice: { to: "inventory/items/{id}", can: "pricesManage" },
  // a record the refusal names, opened with its id by the screen that knows it (Task 9 fix round 1: a quote's customer or item), and back
  customer: { to: "sales/customers/{id}", can: "customersManage" },
  item: { to: "inventory/items/{id}", can: "itemsManage" },
  // the sale form's empty catalogue (final review S4): the new-item page honours `?return=` and carries it after saving
  items: { to: "inventory/items/new", can: "itemsManage" },
  stockIn: { to: "inventory/receipt-vouchers/new", can: "stockVoucher" },
  stockCount: { to: "inventory/counts/new", can: "stockCount" },
  stockOpening: { to: "inventory/opening", can: ["stockOpening", "costView"] },
  negativeStock: { to: "inventory/reports/negative-stock", can: "inventory" },
  posReview: { to: "sales/pos-review", can: "posSyncResolve" },
  terminals: { to: "settings/terminals", can: "terminals" },
  posPin: { to: "settings/pos-pin", can: "posUse" },
  drafts: { to: "sales/invoices?tab=drafts", can: "salesCreate", whole: true },
  // the sale form saves AND posts (E4-I4); from the collect screen's empty state there is nothing to come back to
  newSale: { to: "sales/new", can: ["salesCreate", "salesPost"], back: false },
  mappings: { to: "accounting/mappings", can: "accounts" },
  // a customer's opening balance is entered on his page (nav round N4 item 1): the customers list leads there
  customers: { to: "sales/customers", can: "customersView" },
  // a refund voucher or an entry that a posted receipt settles is not cancelled/reversed until the receipt is (final review S2)
  receipts: { to: "sales/receipts", can: "receiptPost", whole: true },
  // a plan limit or a read-only company: the owner's «الاشتراك» page (T005 Task 10b); everyone else is told to ask the owner
  subscription: { to: "settings/subscription", can: "settings" },
  // M3 «أكمل بيانات شركتك» (taxes on, no tax number): the company details page, from the dashboard's notice (nothing to come back to)
  companyProfile: { to: "settings/company-profile", can: "settings", back: false },
  // a plan whose seats are fewer than the members and open invites: suspend a member first (T005 Task 10b fix round 1, I2)
  members: { to: "settings/members", can: "members" },
  // T005 Task 11: a stopped supplier on an order or an invoice (activate him on his page and come back); the suppliers list (add one)
  supplier: { to: "purchases/suppliers/{id}", can: "suppliersManage" },
  suppliers: { to: "purchases/suppliers", can: "suppliersManage" },
  // a goods return the credit notes already brought to zero (total/not_positive): what is left is written off, not returned (carry 5)
  // the write-offs list, opened by whoever prepares (inventory.transfer) or approves (inventory.adjust) one (M-7)
  writeOffs: { to: "inventory/write-offs", can: ["stockTransfer", "stockAdjust"], any: true, back: false },
  // T005 Task 12: an employee's page (his phone for the payslip, his end of service), the HR settings (a stopped leave type), the payroll
  // runs (a day of an approved month is corrected by a correction run)
  employee: { to: "hr/employees/{id}", can: "hrEmployees" },
  hrSettings: { to: "hr/settings", can: "hrEmployees" },
  payroll: { to: "hr/payroll", can: "hrPayrollView", back: false, whole: true },
} satisfies Record<string, Fix>;

export type FixId = keyof typeof FIXES;
export type FixRef = { id: FixId; recordId?: string };

/** The page of a fix (with `?return=back` when given), "" for the rate dialog, null when there is no page to go to. */
export function fixHref(companyId: string, ref: FixRef, back?: string | null): string | null {
  const to: string | null = FIXES[ref.id].to;
  if (to === null || (to.includes("{id}") && !ref.recordId)) return null;
  if (to === "") return "";
  const path = `/${companyId}/${to.replace("{id}", ref.recordId ?? "")}`;
  if (!back || (FIXES[ref.id] as Fix).back === false) return path;
  return `${path}${path.includes("?") ? "&" : "?"}return=${encodeURIComponent(back)}`;
}

/** Does this fix send him to look for one document in a list? */
export const inWholeList = (id: FixId): boolean => (FIXES[id] as Fix).whole === true;

/** May the member do the fix (the flags are hints; the page and the RPC decide)? A fix with no flag is everyone's own. */
export function canFix(scope: { can: Partial<ShellPermissions>; owner?: boolean }, id: FixId): boolean {
  const need = (FIXES[id] as Fix).can;
  if (need === null) return true;
  if (need === "owner") return !!scope.owner;
  const flags = typeof need === "string" ? [need] : need;
  return (FIXES[id] as Fix).any ? flags.some((f) => !!scope.can[f]) : flags.every((f) => !!scope.can[f]);
}

/**
 * field/code of a refusal → its fix (field paths without line indexes). Every pair is one the server raises (a test reads the migrations).
 */
export const BY_FIELD: Record<string, FixId> = {
  "exchange_rate/missing": "rate",
  "date/no_fiscal_period": "periods",
  "doc_date/no_fiscal_period": "periods",
  "fiscal_year/no_fiscal_period": "periods",
  "entry_date/period_closed": "reopen",
  "account_mapping/missing": "mappings",
  "reason_id/account_not_mapped": "reasons",
  "reason_id/account_invalid": "reasons",
  "reason_id/inactive": "reasons",
  "warehouse_id/inactive": "warehouseStopped",
  // a quote converts into the branch's default sales warehouse (sales_quote_to_invoice): none = the warehouses page, and back (Task 9)
  "warehouse_id/required": "warehouses",
  // a quote's customer stopped, closed to the quote's branch, or of another currency now; an item stopped since (Task 9 fix round 1).
  // The record's id is the screen's to give (fixOf has none): without it the action shows only who can.
  "customer_id/inactive": "customer",
  "customer_id/branch_not_allowed": "customer",
  "currency/mismatch": "customer",
  "item_id/inactive": "item",
  "source_warehouse_id/inactive": "warehouseStopped",
  "dest_warehouse_id/inactive": "warehouseStopped",
  "payments/change_box_missing": "cash",
  "tax_id/item_tax_inactive": "taxes",
  "price_retail/no_price_list": "priceLists",
  "price_wholesale/no_price_list": "priceLists",
  "currency/usd_required_for_opening_balance": "cash",
  // the paid limits (branch_upsert, member_invite, terminal_approve): add branches / users or upgrade from «الاشتراك» (T005 Task 10b)
  "max_branches/limit": "subscription",
  "max_users/limit": "subscription",
  "max_terminals/limit": "subscription",
  // a request (or its approval) whose limits are under what the company uses: stop a branch or a member first (fix round 1, I2)
  "extra_branches/below_usage": "branches",
  "extra_users/below_usage": "members",
  // T005 Task 11: a stopped supplier on a purchase order or invoice (the screen gives his id); no «خصم مكتسب» account 4214 (carry 6)
  "supplier_id/inactive": "supplier",
  "discount_earned/account_missing": "accounts",
  // T005 Task 12: attendance_record's row refusals (20270120000007 F, 20270120000008 J); an advance or a pay from a box of another currency
  "leave_type_id/inactive": "hrSettings",
  "day/payroll_approved": "payroll",
  "cash_account_id/currency_mismatch": "cash",
};

/** error code → its fix. */
export const BY_CODE: Record<string, FixId> = {
  PERIOD_CLOSED: "reopen", INSUFFICIENT_STOCK: "stockIn", TERMINAL_NOT_ACTIVE: "terminals",
  // «اطلب من المالك»: the owner's roles page, or that the owner decides (tier 3)
  INSUFFICIENT_PERMISSION: "roles",
  // the write window ended: renew from «الاشتراك» (T005 Task 10b)
  SUBSCRIPTION_READ_ONLY: "subscription",
};

/** The fix of one field error {field, code}, or undefined. */
export const fieldFix = (field: unknown, code: unknown): FixId | undefined => BY_FIELD[`${String(field).replace(/\[\d+\]/g, "")}/${String(code)}`];

/**
 * IN_USE {reason:'has_settlements', document_type:'customer_debit'} (migration 20270113000014): a posted receipt names a debit line of the
 * entry. The detail names no customer or receipt, so the fix is the receipts list.
 */
function isDebitSettled(result: { code: string; detail?: unknown }): boolean {
  const d = result.detail as { reason?: unknown; document_type?: unknown } | undefined;
  return result.code === "IN_USE" && d?.reason === "has_settlements" && d?.document_type === "customer_debit";
}

/** The fix a failed result asks for (`error`: the field error that asks for it), or null. */
export function fixOf(result: ActionResult<unknown> | null | undefined): (FixRef & { error?: { field: string; code: string } }) | null {
  if (!result || result.ok) return null;
  if (isDebitSettled(result)) return { id: "receipts" };
  const errors = (result.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors;
  for (const e of Array.isArray(errors) ? errors : []) {
    const id = fieldFix(e?.field, e?.code);
    if (id) return { id, error: e };
  }
  return BY_CODE[result.code] ? { id: BY_CODE[result.code] } : null;
}
