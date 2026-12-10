// The local Z report of a shift (TRD 04 §6): from the device's own documents, printable offline. The server recomputes the
// expected cash at sync time and records any difference as a warning; this report is what the cashier counts against.
import Decimal from "decimal.js";
import type { PosDb } from "./local-repository";
import type { PaymentMethod, PosCashMovementDoc, PosInvoice } from "./types";

export type ZReport = {
  shiftClientUuid: string;
  openedAt: string;
  closedAt: string | null;
  invoices: number;
  total: string;
  /** what each method brought in; cash is net of the change given back */
  byMethod: Record<PaymentMethod, string>;
  /** dollars received in cash (in USD), kept apart from the SDG drawer */
  usdReceived: string;
  opening: string;
  cashIn: string;
  cashOut: string;
  expectedCash: string;
  counted: string | null;
  difference: string | null;
};

export async function zReport(db: PosDb, shiftClientUuid: string): Promise<ZReport | null> {
  const shift = await db.shifts.get(shiftClientUuid);
  if (!shift) return null;
  const zero = () => new Decimal(0);
  const by: Record<PaymentMethod, Decimal> = { cash: zero(), bank: zero(), credit: zero(), cash_usd: zero() };
  let usd = zero();
  let total = zero();
  let count = 0;
  let cashIn = zero();
  let cashOut = zero();
  let counted: string | null = null;
  const rows = await db.outbox.toArray();
  for (const r of rows) {
    if (r.status === "discarded") continue;
    if (r.kind === "invoice") {
      const inv = r.doc as PosInvoice;
      if (inv.shift_client_uuid !== shiftClientUuid) continue;
      count += 1;
      total = total.plus(inv.totals.total);
      let change = new Decimal(inv.change_due);
      for (const p of inv.payments) {
        if (p.method === "cash_usd") {
          usd = usd.plus(p.amount);
          continue;
        }
        let amount = new Decimal(p.amount);
        // the change leaves the SDG drawer (from the first cash line, as the server does)
        if (p.method === "cash" && change.gt(0)) {
          const take = Decimal.min(change, amount);
          amount = amount.minus(take);
          change = change.minus(take);
        }
        by[p.method] = by[p.method].plus(amount);
      }
      // dollars paid: the SDG value covered the rest of the invoice (and any change came out of the SDG drawer)
      const usdPart = inv.payments.some((p) => p.method === "cash_usd")
        ? new Decimal(inv.totals.total).minus(inv.payments.filter((p) => p.method !== "cash_usd").reduce((a, p) => a.plus(p.amount), zero()))
        : zero();
      by.cash_usd = by.cash_usd.plus(usdPart);
      if (usdPart.gt(0)) by.cash = by.cash.minus(change);
    } else if (r.kind === "cash_movement") {
      const m = r.doc as PosCashMovementDoc;
      if (m.shift_client_uuid !== shiftClientUuid) continue;
      if (m.kind === "in") cashIn = cashIn.plus(m.amount);
      else cashOut = cashOut.plus(m.amount);
    } else if (r.kind === "shift_close" && r.key === `close:${shiftClientUuid}`) {
      counted = (r.doc as { counted_cash: string }).counted_cash;
    }
  }
  const expected = new Decimal(shift.opening_cash).plus(by.cash).plus(cashIn).minus(cashOut);
  const f = (d: Decimal) => d.toFixed(2);
  return {
    shiftClientUuid,
    openedAt: shift.opened_at,
    closedAt: shift.closed_at ?? null,
    invoices: count,
    total: f(total),
    byMethod: { cash: f(by.cash), bank: f(by.bank), credit: f(by.credit), cash_usd: f(by.cash_usd) },
    usdReceived: usd.toFixed(2),
    opening: f(new Decimal(shift.opening_cash)),
    cashIn: f(cashIn),
    cashOut: f(cashOut),
    expectedCash: f(expected),
    counted,
    difference: counted === null ? null : f(new Decimal(counted).minus(expected)),
  };
}
