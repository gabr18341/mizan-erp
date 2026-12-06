// The line arithmetic of an invoice, the same as the server's private.sales_doc_lines + private.compute_tax: pos_sync
// refuses an invoice whose total differs from the server's (TOTAL_MISMATCH), so every rounding here must match SQL.
//   gross  = round_money(qty x unit_price)
//   after  = gross - line discount - its share of the invoice discount (spread in cents, largest remainder, ties to the
//            earlier line)
//   tax    : exclusive -> net = after, tax = round_money(after x rate / 100)
//            inclusive -> net = round_money(after / (1 + rate / 100)), tax = after - net
import Decimal from "decimal.js";
import { roundMoney } from "@/lib/money";

export type ArithLine = { qty: string; unitPrice: string; discount: string; taxRate: string | null; taxInclusive: boolean };
export type ArithRow = { gross: string; discount: string; headerDiscount: string; net: string; tax: string; lineTotal: string };
export type ArithResult = { rows: ArithRow[]; subtotal: string; discountTotal: string; taxTotal: string; total: string };

export class ArithmeticError extends Error {
  constructor(readonly code: "DISCOUNT_EXCEEDS") {
    super(code);
  }
}

const s = (d: Decimal) => d.toFixed(2);

export function computeTax(amount: Decimal, rate: Decimal, inclusive: boolean): { net: Decimal; tax: Decimal } {
  if (inclusive) {
    const net = roundMoney(amount.div(rate.div(100).plus(1)));
    return { net, tax: amount.minus(net) };
  }
  return { net: amount, tax: roundMoney(amount.times(rate).div(100)) };
}

/** The invoice discount spread over the lines' (gross - discount), in cents, by the largest remainder. */
export function spreadHeaderDiscount(bases: Decimal[], header: Decimal): Decimal[] {
  const cents = bases.map((b) => b.times(100));
  const total = cents.reduce((a, b) => a.plus(b), new Decimal(0));
  const h = header.times(100);
  if (h.isZero()) return bases.map(() => new Decimal(0));
  if (h.gt(total)) throw new ArithmeticError("DISCOUNT_EXCEEDS");
  const parts = cents.map((bc, n) => {
    const exact = h.times(bc);
    const fl = exact.div(total).floor();
    return { n, fl, fr: exact.minus(fl.times(total)) };
  });
  const left = h.minus(parts.reduce((a, p) => a.plus(p.fl), new Decimal(0))).toNumber();
  const ranked = [...parts].sort((a, b) => b.fr.comparedTo(a.fr) || a.n - b.n);
  const extra = new Set(ranked.slice(0, left).map((p) => p.n));
  return parts.map((p) => p.fl.plus(extra.has(p.n) ? 1 : 0).div(100));
}

export function computeInvoice(lines: ArithLine[], headerDiscount = "0"): ArithResult {
  const gross = lines.map((l) => roundMoney(new Decimal(l.qty).times(l.unitPrice)));
  const disc = lines.map((l) => new Decimal(l.discount || "0"));
  gross.forEach((g, i) => {
    if (disc[i].gt(g)) throw new ArithmeticError("DISCOUNT_EXCEEDS");
  });
  const shares = spreadHeaderDiscount(gross.map((g, i) => g.minus(disc[i])), new Decimal(headerDiscount || "0"));
  let sub = new Decimal(0), dt = new Decimal(0), tt = new Decimal(0), tot = new Decimal(0);
  const rows = lines.map((l, i) => {
    const after = gross[i].minus(disc[i]).minus(shares[i]);
    const { net, tax } = l.taxRate === null ? { net: after, tax: new Decimal(0) } : computeTax(after, new Decimal(l.taxRate), l.taxInclusive);
    sub = sub.plus(gross[i]);
    dt = dt.plus(disc[i]).plus(shares[i]);
    tt = tt.plus(tax);
    tot = tot.plus(net).plus(tax);
    return { gross: s(gross[i]), discount: s(disc[i]), headerDiscount: s(shares[i]), net: s(net), tax: s(tax), lineTotal: s(net.plus(tax)) };
  });
  return { rows, subtotal: s(sub), discountTotal: s(dt), taxTotal: s(tt), total: s(tot) };
}
