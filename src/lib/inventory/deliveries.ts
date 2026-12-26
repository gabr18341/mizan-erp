// The deliveries (T012): their addresses, the filters of «مبيعات لم تُسلَّم», and the arithmetic of the delivery form. Pure, server and client safe.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { DeliveryLine } from "@/types/delivery";
import type { DeliveryState } from "@/types/sales";
import { decodeAfter } from "./reports";

export const deliveriesHref = (companyId: string) => `/${companyId}/inventory/deliveries`;
export const deliverHref = (companyId: string, invoiceId: string, warehouseId?: string) => `${deliveriesHref(companyId)}/new?invoice=${invoiceId}${warehouseId ? `&warehouse=${warehouseId}` : ""}`;
export const noteHref = (companyId: string, id: string) => `${deliveriesHref(companyId)}/${id}`;
/** One sheet for each standing note of the invoice. */
export const notesPrintHref = (companyId: string, invoiceId: string) => `${deliveriesHref(companyId)}/print?invoice=${invoiceId}`;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const uuidParam = (v: unknown): string | null => (typeof v === "string" && UUID.test(v) ? v.toLowerCase() : null);

type Sp = Record<string, string | string[] | undefined>;
const one = (sp: Sp, k: string) => { const v = sp[k]; return (Array.isArray(v) ? v[0] : v)?.trim() || undefined; };

/** «منذ» (days waiting) is chosen, not typed. */
export const WAITING_DAYS = [7, 30, 60, 90] as const;
export type UndeliveredFilterKey = "warehouse" | "customer" | "item" | "days";
/** What the address asks for; a value that is not one is an error, shown on its field and never sent. */
export function undeliveredQuery(sp: Sp) {
  const errors: Partial<Record<UndeliveredFilterKey | "after", "invalid">> = {};
  const id = (k: "warehouse" | "customer") => { const v = one(sp, k); if (!v) return undefined; const u = uuidParam(v); if (!u) errors[k] = "invalid"; return u ?? undefined; };
  const warehouseId = id("warehouse"), customerId = id("customer");
  const itemCode = one(sp, "item")?.slice(0, 60);
  const d = one(sp, "days");
  const minDays = d === undefined ? undefined : /^\d{1,4}$/.test(d) ? Number(d) : ((errors.days = "invalid"), undefined);
  const after = one(sp, "after");
  const at = after ? decodeAfter(after) : undefined;
  if (after && !at) errors.after = "invalid";
  return { query: { warehouseId, customerId, itemCode, minDays, after: at ?? undefined }, errors, filtered: (["warehouse", "customer", "item", "days"] as const).some((k) => !!one(sp, k)) };
}
export type UndeliveredQuery = ReturnType<typeof undeliveredQuery>["query"];

const SCALE = 6;
const ZERO = BigInt(0);
const units = (v: string) => parseUnits(v, SCALE) ?? ZERO;
const text = (u: bigint) => { const f = unitsToFixed(u, SCALE); return f.replace(/\.?0+$/, "") || "0"; };

/** What is typed for a line: one quantity, or (an item with batches) one for each batch. */
export type DeliveryEntry = { qty: string; batches: Record<string, string> };

/** base units -> the line's unit, rounded DOWN to 6 decimals: what a batch can give is never overstated. */
export function inLineUnit(base: string, factor: string): string {
  const f = units(factor);
  return f <= ZERO ? "0" : text((units(base) * BigInt(10) ** BigInt(SCALE)) / f);
}

/** The batches the server would take for `qty` (the earliest expiry first; the list comes in that order), in the line's unit; what no batch covers is left to the server to say. */
export function fefo(line: Pick<DeliveryLine, "batches" | "factor">, qty: string): Record<string, string> {
  let left = units(qty);
  const out: Record<string, string> = {};
  for (const b of line.batches) {
    if (left <= ZERO) break;
    const has = units(inLineUnit(b.onHand, line.factor));
    const take = has < left ? has : left;
    if (take > ZERO) out[b.batchId] = text(take);
    left -= take;
  }
  return out;
}

/** A line starts at what is left of it, from the batches that expire first. */
export const firstEntry = (l: DeliveryLine): DeliveryEntry => ({ qty: l.remaining, batches: l.trackBatches ? fefo(l, l.remaining) : {} });

/** The line as it is sent: null = nothing of it goes now; "invalid" = not a quantity; "over" = more than is left. */
export function deliveryLine(l: DeliveryLine, e: DeliveryEntry): { invoiceLineId: string; qty: string; batches?: { batchId: string; qty: string }[] } | null | "invalid" | "over" {
  const read = (v: string | undefined) => { const n = parseAmountInput(v ?? ""); return (v ?? "").trim() === "" ? ZERO : n === null || n.startsWith("-") || (n.split(".")[1]?.length ?? 0) > SCALE ? null : parseUnits(n, SCALE); };
  if (l.trackBatches && l.batches.length > 0) {
    const parts = l.batches.map((b) => ({ batchId: b.batchId, u: read(e.batches[b.batchId]) }));
    if (parts.some((p) => p.u === null)) return "invalid";
    const taken = parts.filter((p) => p.u! > ZERO);
    const sum = taken.reduce((x, p) => x + p.u!, ZERO);
    if (sum === ZERO) return null;
    return sum > units(l.remaining) ? "over" : { invoiceLineId: l.invoiceLineId, qty: text(sum), batches: taken.map((p) => ({ batchId: p.batchId, qty: text(p.u!) })) };
  }
  const u = read(e.qty);
  if (u === null) return "invalid";
  if (u === ZERO) return null;
  return u > units(l.remaining) ? "over" : { invoiceLineId: l.invoiceLineId, qty: text(u) };
}

/** «12 من 20»: the quantities as the status says them. */
export const deliveredOf = (d: Pick<DeliveryState, "sold" | "delivered">) => ({ delivered: text(units(d.delivered)), sold: text(units(d.sold)) });
