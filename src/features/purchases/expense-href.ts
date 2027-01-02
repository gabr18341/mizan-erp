// The page of an expense of an import. A file of its own: a report that only leads to it must not load the buttons of the distributions.
export type OpensExpense = { /** may open a journal; a voucher; a supplier's bill */ journals: boolean; vouchers: boolean; bills: boolean };
/** The page of an expense, or null for who may not open it. */
export function expenseHref(companyId: string, s: { sourceType: string; sourceId: string; entryId: string }, opens: OpensExpense): string | null {
  if (s.sourceType === "voucher") return opens.vouchers ? `/${companyId}/accounting/vouchers/${s.sourceId}` : null;
  if (s.sourceType === "purchase_expense" && opens.bills) return `/${companyId}/purchases/expenses/${s.sourceId}`;
  return opens.journals ? `/${companyId}/accounting/journals/${s.entryId}` : null;
}
