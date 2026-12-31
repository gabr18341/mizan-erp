// The account mappings screen (nav round N4 item 2), pure: which system keys exist, who may change each, and which accounts a picker offers.
// account_mapping_set (latest body 20261218000005) is the authority; these rules only keep the picker honest and say who can before a refusal.
import type { AccountRow, MappingRow } from "@/types/accounting";

/** The 27 system keys in the order of the chart (accounts.system_key check). */
export const MAPPING_KEYS = [
  "cash", "bank_default", "ar", "inventory", "goods_in_transit", "purchases_in_transit", "inventory_undelivered", "employee_advances", "tax_input", "interbranch", "supplier_claims",
  "ap", "tax_output", "salaries_payable", "opening_balance", "retained_earnings", "current_year_earnings",
  "sales", "sales_returns", "sales_discount", "fx_gain", "rounding", "cash_over_short",
  "cogs", "inventory_loss", "inventory_adjust", "fx_loss", "salaries_expense",
] as const;

/** O7: moving where every customer, supplier or stock balance is kept is the owner's alone. */
export const OWNER_KEYS: ReadonlySet<string> = new Set(["ar", "ap", "inventory"]);
/** CC (R23): a cost key is mapped only by a holder of inventory.cost.view. */
export const COST_KEYS: ReadonlySet<string> = new Set(["inventory", "cogs", "goods_in_transit", "inventory_loss", "inventory_adjust"]);
/** The engine's own accounts never move: between branches, the goods sold and not delivered (T012), those bought and not arrived, and what is claimed from suppliers (T013). */
export const FIXED_KEYS: ReadonlySet<string> = new Set(["interbranch", "inventory_undelivered", "purchases_in_transit", "supplier_claims"]);

export type MappingAccess = "ok" | "owner" | "cost" | "fixed";

/** May this member change the key? The reason when not (the screen says who can). */
export function mappingAccess(key: string, me: { isOwner: boolean; costView: boolean }): MappingAccess {
  if (FIXED_KEYS.has(key)) return "fixed";
  if (OWNER_KEYS.has(key) && !me.isOwner) return "owner";
  if (COST_KEYS.has(key) && !me.costView) return "cost";
  return "ok";
}

/** The keys this company has (an account carries it) in chart order, each with its company default and its branch overrides. */
export function mappingRows(accounts: AccountRow[], mappings: MappingRow[]) {
  const present = new Set(accounts.map((a) => a.systemKey).filter((k): k is string => !!k));
  return MAPPING_KEYS.filter((k) => present.has(k)).map((key) => ({
    key,
    company: mappings.find((m) => m.key === key && m.branchId === null)?.accountId ?? null,
    branches: mappings.filter((m) => m.key === key && m.branchId !== null).map((m) => ({ branchId: m.branchId as string, accountId: m.accountId })),
  }));
}

/**
 * The accounts a key may point at (the RPC's rules, as far as the client can see them): an active leaf; ar / inventory an asset and ap a
 * liability that is not a cash box and is a control account or still plain; the four other cost keys an expense (goods_in_transit an asset)
 * that is not a cash box, a control account or another key's system account; any other key never a control account. The current
 * account is always offered.
 */
export function mappingCandidates(key: string, accounts: AccountRow[], current: string | null): AccountRow[] {
  return accounts.filter((a) => {
    if (a.id === current) return true;
    if (a.isGroup || !a.isActive) return false;
    if (OWNER_KEYS.has(key)) {
      return a.type === (key === "ap" ? "liability" : "asset") && !a.isCashBox && (a.isControl || a.systemKey === null || a.systemKey === key);
    }
    if (COST_KEYS.has(key)) {
      return a.type === (key === "goods_in_transit" ? "asset" : "expense") && !a.isCashBox && !a.isControl && (a.systemKey === null || a.systemKey === key);
    }
    return !a.isControl && (a.systemKey === null || a.systemKey === key);
  });
}
