// The warning before a payment takes a cash box or a bank account below zero (cash_checked_post, 20270122000009): what its refusal shows, what
// a yes to it sends, and the call itself. No server code here: the forms read it too.
import type { Json } from "@/types/database";
import type { ActionResult } from "./result";

/** One account the payment would take below zero; no `figures` for a member who may not see its balance. */
export type NegativeCash = {
  cashAccountId: string; name: string; kind: "cash" | "bank"; currency: "SDG" | "USD";
  figures: { before: number; amount: number; after: number } | null;
};
/** His yes: the accounts he was shown, with the balance that was to be left in each. */
export type CashConfirm = { cashAccountId: string; balanceAfter?: number }[];

type Refused = { field?: string; code?: string; cash_account_id?: unknown; name?: unknown; kind?: unknown; currency?: unknown; balance_before?: unknown; amount?: unknown; balance_after?: unknown };

/** The accounts a refusal asks about; null for any other answer (or one that asks something else as well). */
export function negativeCash(res: ActionResult<unknown> | undefined): NegativeCash[] | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const errors = (res.detail as { errors?: Refused[] } | undefined)?.errors;
  if (!Array.isArray(errors) || errors.length === 0 || !errors.every((e) => e?.code === "balance_negative" && typeof e.cash_account_id === "string")) return null;
  return errors.map((e) => {
    const [before, amount, after] = [e.balance_before, e.amount, e.balance_after].map((v) => (typeof v === "number" ? v : null));
    return {
      cashAccountId: String(e.cash_account_id), name: String(e.name ?? ""), kind: e.kind === "bank" ? "bank" : "cash", currency: e.currency === "USD" ? "USD" : "SDG",
      figures: before === null || amount === null || after === null ? null : { before, amount, after },
    };
  });
}

/** Yes to exactly what was shown: a lower balance by then is asked about again. */
export const confirmOf = (shown: readonly NegativeCash[]): CashConfirm => shown.map((a) => ({ cashAccountId: a.cashAccountId, ...(a.figures ? { balanceAfter: a.figures.after } : {}) }));

/** The functions cash_checked_post calls. */
export type CashAction = "voucher_post" | "voucher_cancel" | "supplier_payment_post" | "advance_create" | "payroll_run_pay" | "purchase_invoice_post" | "sales_invoice_post" | "sales_return_post" | "sales_invoice_cancel" | "journal_post" | "journal_reverse" | "import_expense_post";

/** The arguments of cash_checked_post for one of them; a key that is undefined is not sent. */
export const checkedPost = (companyId: string, action: CashAction, args: Record<string, Json | undefined>, confirm?: CashConfirm) => ({
  p_company_id: companyId, p_action: action, p_args: Object.fromEntries(Object.entries(args).filter(([, v]) => v !== undefined)) as Json,
  p_options: (confirm?.length ? { confirm_negative_cash: true, accounts: confirm.map((c) => ({ cash_account_id: c.cashAccountId, ...(c.balanceAfter === undefined ? {} : { balance_after: c.balanceAfter }) })) } : {}) as Json,
});
