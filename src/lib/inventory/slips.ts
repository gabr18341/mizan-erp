// The stock slips (T011): a slip's address, the page's URL filters, and where each source document stands. Pure, server and client safe.
import { canOpenStock, canReadDeliveries, canReadGoodsReceipts, canReadReturns } from "@/lib/nav/sections";
import type { ShellPermissions } from "@/types/platform";
import { SLIP_DIRECTIONS, SLIP_SOURCES } from "@/types/slip";
import type { SlipDirection, SlipFilters, SlipKey, SlipRow, SlipSource } from "@/types/slip";
import { dayTime, isoToDisplay } from "@/lib/date/dates";
import { sumDecimal } from "@/lib/money/decimal-sum";
import type { DocNames, TransferDetail } from "@/types/stock";
import { decodeAfter, filterDate } from "./reports";

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const SLIP_ID = new RegExp(`^([a-z][a-z_]{0,39})\\.(${UUID})\\.(${UUID})\\.(in|out)$`, "i");

/** A slip has no number of its own (owner, 2026-12-25): its address is what makes it one: document, warehouse, direction. */
export const slipId = (k: SlipKey): string => `${k.sourceType}.${k.sourceId}.${k.warehouseId}.${k.direction}`;
export function parseSlipId(id: string): SlipKey | null {
  const m = SLIP_ID.exec(id);
  return m ? { sourceType: m[1].toLowerCase(), sourceId: m[2].toLowerCase(), warehouseId: m[3].toLowerCase(), direction: m[4].toLowerCase() as SlipDirection } : null;
}
export const slipHref = (companyId: string, id: string) => `/${companyId}/inventory/slips/${id}`;
/** The page that shows a slip as the sheet it prints. */
export const slipPrintHref = (companyId: string, id: string) => `${slipHref(companyId, id)}/print`;

/**
 * The page of a slip's document, or null when the member may not open it (he then sees the number alone) or the source is not known. The rights are
 * those of the document's own page and of its table's policy; the page and the database decide again. `allBranches`: an opening stock may cover branches
 * he does not see, so only a member of every branch is led to it.
 */
export function sourceHref(companyId: string, k: Pick<SlipKey, "sourceType" | "sourceId" | "direction">, m: { can: ShellPermissions; allBranches: boolean }): string | null {
  const c = m.can;
  const to = (ok: unknown, path: string) => (ok ? `/${companyId}/${path}/${k.sourceId}` : null);
  switch (k.sourceType) {
    case "sales_invoice":
      return to((c.salesCreate || c.salesPost || c.customersView) && (c.salesCreate || c.salesPost || c.salesCancel || c.receiptPost || c.posUse || c.reports), "sales/invoices");
    case "pos_shift": return to(c.posUse || c.posSyncResolve, "sales/pos-shifts");
    case "sales_return": return to(canReadReturns(c), "sales/returns");
    case "purchase_invoice": return to(c.costView && (c.purchaseInvoice || c.purchaseOrder), "purchases/invoices");
    case "purchase_return": return to(c.costView && (c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder), "purchases/returns");
    case "stock_transfer": case "stock_transfer_cancel": return to(canOpenStock(c, "transfers"), "inventory/transfers");
    case "stock_count": return to(canOpenStock(c, "counts"), "inventory/counts");
    case "stock_adjustment": case "stock_adjustment_reversal": return to(canOpenStock(c, "writeOffs"), "inventory/write-offs");
    case "opening_stock": case "opening_stock_undo": return to(canOpenStock(c, "opening") && m.allBranches, "inventory/opening");
    case "stock_voucher": return to(canOpenStock(c, "vouchers"), k.direction === "in" ? "inventory/receipt-vouchers" : "inventory/issue-vouchers");
    case "delivery_note": return to(canReadDeliveries(c), "inventory/deliveries");
    case "receipt_note": return to(canReadGoodsReceipts(c), "inventory/receipts");
    default: return null;
  }
}

/** What a slip's document is called: its number, a shift's till (and when it opened, for who may know), the day of a document that has no number. */
export function slipDocument(s: Pick<SlipRow, "shift" | "number" | "docDate">, t: (key: "shiftOf" | "shiftTill", values: Record<string, string>) => string): string | null {
  if (!s.shift) return s.number ?? (s.docDate ? isoToDisplay(s.docDate.slice(0, 10)) : null);
  const terminal = s.shift.terminalCode ?? "—";
  return s.shift.openedAt ? t("shiftOf", { terminal, at: dayTime(new Date(s.shift.openedAt)) }) : t("shiftTill", { terminal });
}

/** A line of a transfer that received less than was sent: the difference was written off on the way, from the transit store, so no slip shows it. */
export type TransferShortage = { nameAr: string; nameEn: string | null; unitAr: string; unitEn: string | null; sent: string; received: string; missing: string };
export function transferShortages(doc: Pick<TransferDetail, "status" | "lines">, names: DocNames): TransferShortage[] {
  if (doc.status !== "received") return [];
  return doc.lines.flatMap((l) => {
    const missing = l.qtyReceived === null ? null : sumDecimal([l.qty, `-${l.qtyReceived}`]);
    if (missing === null || missing === "0" || missing.startsWith("-")) return [];
    const item = names.items[l.itemId], unit = names.units[l.unitId];
    return [{ nameAr: item?.nameAr ?? "—", nameEn: item?.nameEn ?? null, unitAr: unit?.nameAr ?? "", unitEn: unit?.nameEn ?? null, sent: l.qty, received: l.qtyReceived ?? "0", missing }];
  });
}

type Sp = Record<string, string | string[] | undefined>;
const one = (sp: Sp, k: string): string | undefined => {
  const v = sp[k];
  return (Array.isArray(v) ? v[0] : v)?.trim() || undefined;
};
const DIGITS = "٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹";
/** «٠١٥» typed on an Arabic keypad -> «015». */
export const latinDigits = (s: string) => s.replace(/[٠-٩۰-۹]/g, (d) => String(DIGITS.indexOf(d) % 10));

export const SLIP_FILTERS = ["source", "number", "direction", "warehouse", "item", "user", "from", "to"] as const;
export type SlipFilterKey = (typeof SLIP_FILTERS)[number];
/** What the address asks for: `query` as the RPC takes it (the item still by its code), `errors` = a refused value, never sent, `raw` = its text. */
export type SlipQuery = Pick<SlipFilters, "source" | "number" | "direction" | "warehouseId" | "userId" | "from" | "to" | "after"> & { itemCode?: string };

export function slipQuery(sp: Sp): { query: SlipQuery; errors: Partial<Record<SlipFilterKey | "after", "invalid">>; raw: Partial<Record<SlipFilterKey, string>>; filtered: boolean } {
  const query: SlipQuery = {};
  const errors: Partial<Record<SlipFilterKey | "after", "invalid">> = {};
  const raw: Partial<Record<SlipFilterKey, string>> = {};
  const bad = (k: SlipFilterKey, v: string) => { errors[k] = "invalid"; raw[k] = v; };
  const source = one(sp, "source");
  if (source) { if ((SLIP_SOURCES as readonly string[]).includes(source)) query.source = source as SlipSource; else bad("source", source); }
  const direction = one(sp, "direction");
  if (direction) { if ((SLIP_DIRECTIONS as readonly string[]).includes(direction)) query.direction = direction as SlipDirection; else bad("direction", direction); }
  const number = one(sp, "number");
  if (number) { if (number.length <= 60) query.number = latinDigits(number); else bad("number", number); }
  const item = one(sp, "item");
  if (item) query.itemCode = item.slice(0, 60);
  for (const [k, out] of [["warehouse", "warehouseId"], ["user", "userId"]] as const) {
    const v = one(sp, k);
    if (v) { if (new RegExp(`^${UUID}$`, "i").test(v)) query[out] = v.toLowerCase(); else bad(k, v); }
  }
  for (const k of ["from", "to"] as const) {
    const v = one(sp, k);
    const d = filterDate(v);
    if (d === null) bad(k, v ?? ""); else if (d) query[k] = d;
  }
  if (query.from && query.to && query.from > query.to) errors.to = "invalid";
  const filtered = SLIP_FILTERS.some((k) => !!one(sp, k));
  const after = one(sp, "after");
  if (after) { const a = decodeAfter(after); if (a) query.after = a; else errors.after = "invalid"; }
  return { query, errors, raw, filtered };
}
