// Readers of the receipt RPCs (T013), pure. A value is read ONLY when the answer says cost_visible: a member without inventory.cost.view never gets one into a view model.
import type { Json } from "@/types/database";
import type { ReceiptLoad, UnreceivedFilters, UnreceivedList } from "@/types/receipt";
import { plainNum } from "./voucher-read";

type O = Record<string, unknown>;
const o = (v: unknown): O => (v && typeof v === "object" && !Array.isArray(v) ? (v as O) : {});
const arr = (v: unknown): O[] => (Array.isArray(v) ? v.map(o) : []);
const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const sn = (v: unknown): string | null => (v === null || v === undefined ? null : String(v));
const q = (v: unknown): string => plainNum(v) ?? "0";

export function readReceiptLoad(data: Json | null): ReceiptLoad | null {
  const d = o(data), i = o(d.invoice);
  if (!i.id) return null;
  return {
    invoiceId: s(i.id), number: sn(i.number), status: s(i.status), receiptMode: s(i.receipt_mode), invoiceDate: sn(i.invoice_date), expectedDate: sn(i.expected_arrival_date),
    supplier: s(i.supplier_name), branchId: s(i.branch_id),
    warehouses: arr(d.warehouses).map((w) => ({
      warehouseId: s(w.id), nameAr: s(w.name), nameEn: sn(w.name_en), earliestDate: sn(w.earliest_date),
      lines: arr(w.lines).map((l) => ({
        invoiceLineId: s(l.invoice_line_id), lineNo: Number(l.line_no ?? 0), itemId: s(l.item_id), code: s(l.code), nameAr: s(l.name), nameEn: sn(l.name_en), unitId: s(l.unit_id),
        units: arr(l.units).map((u) => ({ unitId: s(u.unit_id), nameAr: s(u.name), nameEn: sn(u.name_en), factor: q(u.factor), allowsFractions: u.allows_fractions === true })),
        ordered: q(l.ordered), received: q(l.received), short: q(l.short), remaining: q(l.remaining), remainingBase: q(l.remaining_base), trackBatches: l.track_batches === true,
      })),
    })),
  };
}

export function readUnreceived(data: Json | null): UnreceivedList {
  const d = o(data), totals = o(d.totals), cost = d.cost_visible === true;
  const next = d.truncated === true && d.next ? o(d.next) : null;
  return {
    lines: Number(totals.lines ?? 0), invoices: Number(totals.invoices ?? 0), ...(cost && "value" in totals ? { value: q(totals.value) } : {}),
    next: next && { date: s(next.date), line_id: s(next.line_id) },
    rows: arr(d.rows).map((r) => ({
      lineId: s(r.line_id), invoiceId: s(r.invoice_id), invoiceNumber: s(r.invoice_number), invoiceDate: s(r.invoice_date), expectedDate: sn(r.expected_arrival_date), days: Number(r.days ?? 0),
      supplier: s(r.supplier), itemId: s(r.item_id), code: s(r.code), nameAr: s(r.name_ar), nameEn: sn(r.name_en), warehouseId: s(r.warehouse_id), warehouseAr: s(r.warehouse_name), warehouseEn: sn(r.warehouse_name_en),
      unitAr: s(r.unit_ar), unitEn: sn(r.unit_en), ordered: q(r.ordered), received: q(r.received), short: q(r.short), remaining: q(r.remaining), ...(cost && "value" in r ? { value: q(r.value) } : {}),
    })),
  };
}

/** The RPC's names of the filters; what is not asked for is not sent. */
export function unreceivedRpcFilters(f: UnreceivedFilters): Record<string, Json> {
  const all: Record<string, unknown> = { branch_ids: f.branchId ? [f.branchId] : undefined, warehouse_ids: f.warehouseId ? [f.warehouseId] : undefined, item_id: f.itemId,
    supplier_id: f.supplierId, days_min: f.minDays || undefined, limit: f.limit, after: f.after };
  return Object.fromEntries(Object.entries(all).filter(([, v]) => v !== undefined && v !== null)) as Record<string, Json>;
}
