// Readers of the delivery RPCs (T012), pure.
import type { Json } from "@/types/database";
import type { DeliveryLoad, UndeliveredFilters, UndeliveredList } from "@/types/delivery";
import { plainNum } from "./voucher-read";

type O = Record<string, unknown>;
const o = (v: unknown): O => (v && typeof v === "object" && !Array.isArray(v) ? (v as O) : {});
const arr = (v: unknown): O[] => (Array.isArray(v) ? v.map(o) : []);
const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const sn = (v: unknown): string | null => (v === null || v === undefined ? null : String(v));
const q = (v: unknown): string => plainNum(v) ?? "0";
const stateOf = (v: unknown) => (v === "none" || v === "partial" || v === "done" ? v : null);

export function readDeliveryLoad(data: Json | null): DeliveryLoad | null {
  const d = o(data);
  if (!d.invoice_id) return null;
  return {
    invoiceId: s(d.invoice_id), number: sn(d.number), invoiceDate: sn(d.invoice_date), status: s(d.status), deliveryMode: s(d.delivery_mode), branchId: s(d.branch_id), customer: s(d.customer),
    deliveryStatus: stateOf(d.delivery_status), unpaid: d.unpaid === true,
    warehouses: arr(d.warehouses).map((w) => ({
      warehouseId: s(w.warehouse_id), nameAr: s(w.name_ar), nameEn: sn(w.name_en),
      lines: arr(w.lines).map((l) => ({
        invoiceLineId: s(l.invoice_line_id), lineNo: Number(l.line_no ?? 0), itemId: s(l.item_id), code: s(l.code), nameAr: s(l.name_ar), nameEn: sn(l.name_en), unitAr: s(l.unit_ar), unitEn: sn(l.unit_en),
        factor: q(l.factor), sold: q(l.sold), delivered: q(l.delivered), cancelled: q(l.cancelled), remaining: q(l.remaining), trackBatches: l.track_batches === true, onHand: q(l.on_hand),
        batches: arr(l.batches).map((b) => ({ batchId: s(b.batch_id), batchNo: sn(b.batch_no), expiryDate: sn(b.expiry_date), onHand: q(b.on_hand) })),
      })),
    })),
  };
}

export function readUndelivered(data: Json | null): UndeliveredList {
  const d = o(data);
  const totals = o(d.totals);
  const next = d.truncated === true && d.next ? o(d.next) : null;
  return {
    lines: Number(totals.lines ?? 0), invoices: Number(totals.invoices ?? 0), next: next && { date: s(next.date), line_id: s(next.line_id) },
    rows: arr(d.rows).map((r) => ({
      lineId: s(r.line_id), invoiceId: s(r.invoice_id), invoiceNumber: s(r.invoice_number), invoiceDate: s(r.invoice_date), days: Number(r.days ?? 0), customerId: s(r.customer_id), customer: s(r.customer),
      itemId: s(r.item_id), code: s(r.code), nameAr: s(r.name_ar), nameEn: sn(r.name_en), warehouseId: s(r.warehouse_id), warehouseAr: s(r.warehouse_name), warehouseEn: sn(r.warehouse_name_en),
      unitAr: s(r.unit_ar), unitEn: sn(r.unit_en), sold: q(r.sold), delivered: q(r.delivered), cancelled: q(r.cancelled), remaining: q(r.remaining),
    })),
  };
}

/** The RPC's names of the filters; what is not asked for is not sent. */
export function undeliveredRpcFilters(f: UndeliveredFilters): Record<string, Json> {
  const all: Record<string, unknown> = { branch_ids: f.branchId ? [f.branchId] : undefined, warehouse_ids: f.warehouseId ? [f.warehouseId] : undefined, item_id: f.itemId,
    customer_id: f.customerId, min_days: f.minDays || undefined, limit: f.limit, after: f.after };
  return Object.fromEntries(Object.entries(all).filter(([, v]) => v !== undefined && v !== null)) as Record<string, Json>;
}
