// The receipts of purchases (T013): their addresses, the filters of «مشتريات لم تُستلم», and the arithmetic of the receiving form. Pure, server and client safe.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { ReceiptLine, ReceiptNoteInput } from "@/types/receipt";
import { uuidParam } from "./deliveries";
import { decodeAfter } from "./reports";

export const receiptsHref = (companyId: string) => `/${companyId}/inventory/receipts`;
/** «استلم»: what arrived of a later purchase, one warehouse at a time. */
export const receiveHref = (companyId: string, invoiceId: string, warehouseId?: string) => `${receiptsHref(companyId)}/new?invoice=${invoiceId}${warehouseId ? `&warehouse=${warehouseId}` : ""}`;
export const receiptHref = (companyId: string, id: string) => `${receiptsHref(companyId)}/${id}`;
/** One sheet for each standing paper of the purchase. */
export const receiptsPrintHref = (companyId: string, invoiceId: string) => `${receiptsHref(companyId)}/print?invoice=${invoiceId}`;

type Sp = Record<string, string | string[] | undefined>;
const one = (sp: Sp, k: string) => { const v = sp[k]; return (Array.isArray(v) ? v[0] : v)?.trim() || undefined; };

export type UnreceivedFilterKey = "warehouse" | "supplier" | "item" | "days";
/** What the address asks for; a value that is not one is an error, shown on its field and never sent. */
export function unreceivedQuery(sp: Sp) {
  const errors: Partial<Record<UnreceivedFilterKey | "after", "invalid">> = {};
  const id = (k: "warehouse" | "supplier") => { const v = one(sp, k); if (!v) return undefined; const u = uuidParam(v); if (!u) errors[k] = "invalid"; return u ?? undefined; };
  const warehouseId = id("warehouse"), supplierId = id("supplier");
  const itemCode = one(sp, "item")?.slice(0, 60);
  const d = one(sp, "days");
  const minDays = d === undefined ? undefined : /^\d{1,4}$/.test(d) ? Number(d) : ((errors.days = "invalid"), undefined);
  const after = one(sp, "after");
  const at = after ? decodeAfter(after) : undefined;
  if (after && !at) errors.after = "invalid";
  return { query: { warehouseId, supplierId, itemCode, minDays, after: at ?? undefined }, errors, filtered: (["warehouse", "supplier", "item", "days"] as const).some((k) => !!one(sp, k)) };
}
export type UnreceivedQuery = ReturnType<typeof unreceivedQuery>["query"];

const SCALE = 6;
const ZERO = BigInt(0), ONE = BigInt(10) ** BigInt(SCALE);
const units = (v: string) => parseUnits(v, SCALE) ?? ZERO;
const text = (u: bigint) => unitsToFixed(u, SCALE).replace(/\.?0+$/, "") || "0";

/** What is typed for one part of a line: a quantity in a unit, and (an item with batches) which batch it is. A line may arrive in several units and batches. */
export type ReceiptPart = { key: string; unitId: string; qty: string; batchNo: string; expiryDate: string };

/** All that is left of a line in one of its units; "" when it is not a round number of them (the person then writes what is in front of them). */
export function restIn(l: Pick<ReceiptLine, "units" | "remainingBase">, unitId: string): string {
  const f = units(l.units.find((u) => u.unitId === unitId)?.factor ?? "0");
  if (f <= ZERO) return "";
  const n = units(l.remainingBase) * ONE;
  return n % f === ZERO ? text(n / f) : "";
}
/** A line starts at all that is left of it, in its own unit, or (2 pieces of a carton of 3) in the first one it is a round number of. */
export function firstPart(l: ReceiptLine): ReceiptPart {
  const unitId = [l.unitId, ...l.units.map((u) => u.unitId)].find((u) => restIn(l, u) !== "") ?? l.unitId;
  return { key: "0", unitId, qty: restIn(l, unitId) || l.remaining, batchNo: "", expiryDate: "" };
}

export type PartProblem = "invalid" | "batch" | "over" | "twice";
type Sent = ReceiptNoteInput["lines"][number];
/** The parts of a line as they are sent (an empty or zero quantity does not go), or the first thing wrong with them. The server judges again, under the invoice's lock. */
export function receiptParts(l: ReceiptLine, parts: ReceiptPart[]): Sent[] | PartProblem {
  const out: Sent[] = [];
  let base = ZERO;
  for (const p of parts) {
    const n = p.qty.trim() === "" ? "0" : parseAmountInput(p.qty);
    if (n === null || n.startsWith("-") || (n.split(".")[1]?.length ?? 0) > SCALE) return "invalid";
    const u = units(n);
    if (u === ZERO) continue;
    if (l.trackBatches && (!p.batchNo.trim() || !p.expiryDate)) return "batch";
    base += u * units(l.units.find((x) => x.unitId === p.unitId)?.factor ?? "1");
    const sent: Sent = { invoiceLineId: l.invoiceLineId, unitId: p.unitId, qty: text(u), ...(l.trackBatches ? { batchNo: p.batchNo.trim(), expiryDate: p.expiryDate } : {}) };
    if (out.some((x) => x.unitId === sent.unitId && x.batchNo === sent.batchNo)) return "twice";
    out.push(sent);
  }
  return base > units(l.remainingBase) * ONE ? "over" : out;
}
