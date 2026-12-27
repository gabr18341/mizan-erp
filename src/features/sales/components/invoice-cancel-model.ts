// «ألغِ الفاتورة» on a posted invoice's page (T014-4), pure: what already stands against the cancel when the page opens, and the server's refusals in words.
// The server decides (sales_invoice_cancel, through cash_checked_post); what the page knows only saves the person from writing a reason for nothing.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { negativeCash } from "@/lib/actions/negative-cash";
import type { ActionResult } from "@/lib/actions/result";
import type { InvoiceDetail } from "@/types/sales";
import { day } from "./format";

export type CancelBlock = "returnedAll" | "returnedLater" | "returned" | "settled" | "delivered";
type Known = Pick<InvoiceDetail, "deliveryMode" | "allocated" | "total" | "lines">;

const left = (inv: Known) => inv.deliveryMode === "later" && inv.lines.some((l) => l.delivery && Number(l.delivery.remaining) > 0);
/** Which of the three sentences a return needs: nothing is left, some still waits for delivery, or neither. `returned`: the total of the invoice's returns. */
function returnBlock(inv: Known, returned: string | null): CancelBlock {
  if (returned !== null && Number(returned) >= Number(inv.total)) return "returnedAll";
  return left(inv) ? "returnedLater" : "returned";
}

/** What the page already knows, in the server's own order: returns, receipts, deliveries. null: nothing seen, the server says the rest. */
export function cancelBlock(inv: Known, returned: string | null): CancelBlock | null {
  if (returned !== null && Number(returned) > 0) return returnBlock(inv, returned);
  if (inv.allocated !== null && Number(inv.allocated) > 0) return "settled";
  return inv.deliveryMode === "later" && inv.lines.some((l) => l.delivery && Number(l.delivery.delivered) > 0) ? "delivered" : null;
}

/** `canCancelReceipt`: cash.vouchers.post; without it the sentence says who has it. */
export const blockMessage = (t: ErrorsTranslator, block: CancelBlock, canCancelReceipt: boolean) =>
  block === "settled" && !canCancelReceipt ? `${t("block.settled")} ${t("block.settledBy")}` : t(`block.${block}`);

type Refusal = { field?: unknown; code?: unknown };
/** A refused cancel: `reason` beside its field, `form` in the dialog. `t`: sales.invoice.cancel, `te`: errors. */
export function cancelErrors(t: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown>, inv: Known, canCancelReceipt: boolean): { form?: string; reason?: string } {
  if (res.ok) return {};
  const d = (res.detail ?? {}) as { reason?: unknown; date?: unknown; errors?: Refusal[] };
  if (negativeCash(res)) return { form: t("refused.balance") };
  // dated today, with no date to change: the closed day, and who opens it
  if (res.code === "PERIOD_CLOSED" && typeof d.date === "string") return { form: te("periodClosedDate", { date: day(d.date) }) };
  if (res.code === "IN_USE") {
    if (d.reason === "pos_sale") return { form: t("refused.till") };
    const block = d.reason === "has_returns" ? returnBlock(inv, null) : d.reason === "has_settlements" ? "settled" : d.reason === "has_deliveries" ? "delivered" : null;
    if (block) return { form: blockMessage(t, block, canCancelReceipt) };
  }
  const errors = Array.isArray(d.errors) ? d.errors : [];
  if (res.code === "VALIDATION_FAILED") {
    if (errors.some((e) => e.field === "reason")) return { reason: t("refused.reason") };
    // the reversal is written on the invoice's own branch, warehouse and accounts: the server names a line of the entry, which nobody sees here
    const said = errors.map((e) => `${String(e.field)}.${String(e.code)}`);
    const known = (["date.no_fiscal_period", "warehouse_id.inactive", "branch_id.inactive", "account_id.inactive"] as const).find((k) => said.includes(k));
    if (known) return { form: t(`refused.${known}`) };
    return { form: te("UNKNOWN") };
  }
  return { form: errorMessage(te, res) ?? te("UNKNOWN") };
}
