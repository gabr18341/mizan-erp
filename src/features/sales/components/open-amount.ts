import { parseUnits } from "@/lib/money/decimal-text";

// What an invoice still owes, as the screens show it (E4-C2). The figure comes from public.sales_invoice_open only; null there = the
// reader may not read the receipts' allocations, so the screens show «—» with a hint and never fall back to the frozen balance_due.
export type OpenFigure = { kind: "unknown" } | { kind: "amount"; value: string; owed: boolean };

export function openFigure(open: string | null): OpenFigure {
  if (open === null) return { kind: "unknown" };
  const cents = parseUnits(open, 2);
  return { kind: "amount", value: open, owed: cents !== null && cents > BigInt(0) };
}

/**
 * The refund method a return starts with: «off the customer's account» while the invoice is still owed, cash when it is settled, and
 * NONE when the open amount cannot be read (the user chooses; a default from the frozen figure could refund cash on an unpaid invoice).
 */
export function defaultRefundMethod(open: string | null): "credit" | "cash" | "" {
  const f = openFigure(open);
  if (f.kind === "unknown") return "";
  return f.owed ? "credit" : "cash";
}
