// Whether the lines of a journal entry that reached a member are all of them. A line is read under its own branch (RLS), the entry under its
// home branch: a member of some branches may hold a part that balances by itself, since the engine makes every branch of an entry net to
// zero (private.post_journal). Pure. Read from the posting functions of supabase/migrations; a kind not listed here is never called whole.

/** Every line is posted on the document's one branch: the entry's own, which the member sees. */
const ONE_BRANCH: ReadonlySet<string> = new Set([
  "sales_invoice", "sales_invoice_cogs", "sales_return", "sales_return_cogs", "pos_shift", "pos_shift_late", "pos_cash_movement",
  "purchase_invoice", "purchase_return", "customer_opening", "supplier_opening", "payroll_advance",
  "stock_voucher", "stock_count", "stock_adjustment", "stock_adjustment_reversal", "stock_cost_diff", "stock_rounding",
  "stock_transfer_send", "stock_transfer_shortage", "stock_transfer_cancel", "delivery_note", "receipt_note", "receipt_note_adjust",
  "purchase_claim", "purchase_claim_adjust", "purchase_claim_loss", "purchase_expense", "expense_distribution_adjust",
]);
/** One branch faces the others (the box of a payment of salaries or a transfer, the store that sent), and none balances by itself: the engine ties
 *  each of them to that one with a pair of 1155 lines, so whoever misses a branch holds a line that names it. */
const TIED: ReadonlySet<string> = new Set(["voucher", "stock_transfer_receive", "expense_distribution"]);
/** Any number of branches, each balanced, with no line that names another (a payroll run of one branch: `runBranchId`). A reversal mirrors its
 *  original, so it is judged as the original's kind. */
const MANY: ReadonlySet<string> = new Set(["manual", "opening", "opening_stock", "year_close", "payroll_run"]);
/** Every kind the database posts, by how many branches its lines can have. */
export const ENTRY_KINDS = { one: ONE_BRANCH, tied: TIED, many: MANY } as const;

export type EntryOrigin = { sourceType: string; /** a reversal: the kind it reverses, null when not known */ reversedType?: string | null; /** a payroll run of one branch: that branch */ runBranchId?: string | null };

/** "whole" only when it is known; "part" = a line names a branch the member does not see; "maybe" = nothing says that all of it is here. */
export function entryCover(e: EntryOrigin & { lines: readonly { counterpartyBranchId?: string | null }[] }, member: { allBranches: boolean; branches: readonly { id: string }[] }): "whole" | "part" | "maybe" {
  if (member.allBranches) return "whole";
  const sees = (id: string) => member.branches.some((b) => b.id === id);
  if (e.lines.some((l) => l.counterpartyBranchId && !sees(l.counterpartyBranchId))) return "part";
  const kind = e.sourceType === "reversal" ? e.reversedType ?? "" : e.sourceType;
  if (ONE_BRANCH.has(kind) || TIED.has(kind)) return "whole";
  if (kind === "payroll_run" && e.runBranchId && sees(e.runBranchId)) return "whole";
  return "maybe";
}
