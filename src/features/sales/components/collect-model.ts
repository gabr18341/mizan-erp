import type { ActionResult } from "@/lib/actions/result";
import type { CashBoxRef, Currency } from "@/types/sales";

/** The boxes a customer's payment can go into: his own currency, or pounds (a dollar customer paying in pounds, S29). */
export const collectBoxes = (boxes: CashBoxRef[], currency: Currency) => boxes.filter((b) => b.currency === currency || b.currency === "SDG");

/** S29: the exact pound amount that settles a dollar customer's invoices (amount/not_fully_allocated {expected}), as typed text; else null. */
export function expectedAmount(res: ActionResult<unknown> | undefined): string | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const e = ((res.detail as { errors?: { field?: string; code?: string; expected?: unknown }[] } | undefined)?.errors ?? [])
    .find((x) => x.field === "amount" && x.code === "not_fully_allocated");
  const v = e?.expected;
  return typeof v === "number" || (typeof v === "string" && /^\d+(\.\d+)?$/.test(v)) ? String(v) : null;
}
