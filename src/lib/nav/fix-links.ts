// «It says what to do: let it take me there» (nav round N3, principle 1). One small map from what a refusal or a warning needs to the
// page that fixes it: the path under the company, the shell flag a member needs to do it there, and (in messages, namespace "fix") the
// action's label and the sentence that says who can when the member cannot. Pure and tiny: every form's error banner reads it.
import type { ActionResult } from "@/lib/actions/result";
import type { ShellPermissions } from "@/types/platform";

/** `to`: the path under `/<companyId>/` (`{id}` = the record), "" = the shell's rate dialog, null = no page yet (who can only). */
export type Fix = { to: string | null; can: keyof ShellPermissions | null };

export const FIXES = {
  rate: { to: "", can: "rates" },
  periods: { to: "accounting/periods", can: "periods" },
  cash: { to: "accounting/cash", can: "accounts" },
  accounts: { to: "accounting/accounts", can: "accounts" },
  taxes: { to: "accounting/taxes", can: "accountingSettings" },
  warehouses: { to: "inventory/warehouses", can: "settings" },
  reasons: { to: "settings/inventory", can: "accountingSettings" },
  roles: { to: "settings/inventory", can: "settings" },
  priceLists: { to: "inventory/price-lists", can: "pricesManage" },
  itemPrice: { to: "inventory/items/{id}", can: "pricesManage" },
  stockIn: { to: "inventory/receipt-vouchers/new", can: "stockVoucher" },
  stockCount: { to: "inventory/counts/new", can: "stockCount" },
  stockOpening: { to: "inventory/opening", can: "stockOpening" },
  negativeStock: { to: "inventory/reports/negative-stock", can: "inventory" },
  posReview: { to: "sales/pos-review", can: "posSyncResolve" },
  terminals: { to: "settings/terminals", can: "terminals" },
  posPin: { to: "settings/pos-pin", can: "posUse" },
  drafts: { to: "sales/invoices?tab=drafts", can: "salesCreate" },
  newSale: { to: "sales/new", can: "salesPost" },
  mappings: { to: "accounting/mappings", can: "accounts" },
  // a customer's opening balance is entered on his page (nav round N4 item 1): the customers list leads there
  customers: { to: "sales/customers", can: "customersView" },
} satisfies Record<string, Fix>;

export type FixId = keyof typeof FIXES;
export type FixRef = { id: FixId; recordId?: string };

/** The page of a fix (with `?return=back` when given), "" for the rate dialog, null when there is no page to go to. */
export function fixHref(companyId: string, ref: FixRef, back?: string | null): string | null {
  const to: string | null = FIXES[ref.id].to;
  if (to === null || (to.includes("{id}") && !ref.recordId)) return null;
  if (to === "") return "";
  const path = `/${companyId}/${to.replace("{id}", ref.recordId ?? "")}`;
  if (!back) return path;
  return `${path}${path.includes("?") ? "&" : "?"}return=${encodeURIComponent(back)}`;
}

/** May the member do the fix (the flag is a hint; the page and the RPC decide)? A fix with no flag is everyone's own. */
export function canFix(can: Partial<ShellPermissions>, id: FixId): boolean {
  const flag: keyof ShellPermissions | null = FIXES[id].can;
  return flag === null || !!can[flag];
}

/** field/code of a refusal → its fix (field paths without line indexes, e.g. header.warehouse_id). */
const BY_FIELD: Record<string, FixId> = {
  "exchange_rate/missing": "rate",
  "date/no_fiscal_period": "periods",
  "doc_date/no_fiscal_period": "periods",
  "fiscal_year/no_fiscal_period": "periods",
  "entry_date/period_closed": "periods",
  "account_mapping/missing": "mappings",
  "header.reason_id/account_not_mapped": "reasons",
  "header.reason_id/account_invalid": "reasons",
  "reason_id/account_not_mapped": "reasons",
  "reason_id/account_invalid": "reasons",
  "header.warehouse_id/inactive": "warehouses",
  "warehouse_id/inactive": "warehouses",
  "payments/change_box_missing": "cash",
  "tax_id/item_tax_inactive": "taxes",
  "import.price_retail/no_price_list": "priceLists",
  "import.price_wholesale/no_price_list": "priceLists",
  "currency/usd_required_for_opening_balance": "cash",
};

const BY_CODE: Record<string, FixId> = {
  PERIOD_CLOSED: "periods", INSUFFICIENT_STOCK: "stockIn", TERMINAL_NOT_ACTIVE: "terminals",
  // «اطلب من المالك»: the owner's roles page, or that the owner decides (tier 3)
  INSUFFICIENT_PERMISSION: "roles",
};

/** The fix of one field error {field, code}, or undefined. */
export const fieldFix = (field: unknown, code: unknown): FixId | undefined => BY_FIELD[`${String(field).replace(/\[\d+\]/g, "")}/${String(code)}`];

/** The fix a failed result asks for (`error`: the field error that asks for it), or null. */
export function fixOf(result: ActionResult<unknown> | null | undefined): (FixRef & { error?: { field: string; code: string } }) | null {
  if (!result || result.ok) return null;
  const errors = (result.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors;
  for (const e of Array.isArray(errors) ? errors : []) {
    const id = fieldFix(e?.field, e?.code);
    if (id) return { id, error: e };
  }
  return BY_CODE[result.code] ? { id: BY_CODE[result.code] } : null;
}
