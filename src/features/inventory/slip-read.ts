// Reader of report_stock_slips (pure). A value is read ONLY when the answer says cost_visible: a member without inventory.cost.view never gets one
// into a view model.
import type { Json } from "@/types/database";
import { slipId } from "@/lib/inventory/slips";
import { SLIP_SOURCES } from "@/types/slip";
import type { SlipDirection, SlipFilters, SlipLine, SlipList, SlipRow, SlipSource } from "@/types/slip";
import { plainNum } from "./voucher-read";

type O = Record<string, unknown>;
const o = (v: unknown): O => (v && typeof v === "object" && !Array.isArray(v) ? (v as O) : {});
const arr = (v: unknown): O[] => (Array.isArray(v) ? v.map(o) : []);
const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const sn = (v: unknown): string | null => (v === null || v === undefined ? null : String(v));

const line = (l: O, i: number, cost: boolean): SlipLine => ({
  key: `${s(l.item_id)}:${s(l.batch_no)}:${s(l.unit_ar)}:${i}`, itemId: s(l.item_id), code: s(l.code), nameAr: s(l.name_ar), nameEn: sn(l.name_en),
  batchNo: sn(l.batch_no), expiryDate: sn(l.expiry_date), qty: plainNum(l.qty) ?? "0", unitAr: s(l.unit_ar), unitEn: sn(l.unit_en),
  baseQty: plainNum(l.base_qty) ?? "0", baseUnitAr: s(l.base_unit_ar), baseUnitEn: sn(l.base_unit_en),
  ...(l.remaining !== undefined && l.remaining !== null ? { remaining: plainNum(l.remaining) ?? "0" } : {}),
  ...(cost && "value" in l ? { value: plainNum(l.value) ?? "0" } : {}),
});

export function readSlips(data: Json | null): SlipList {
  const d = o(data);
  const cost = d.cost_visible === true;
  const rows = arr(d.rows).map((r): SlipRow => {
    const key = { sourceType: s(r.source_type), sourceId: s(r.source_id), warehouseId: s(r.warehouse_id), direction: (r.direction === "in" ? "in" : "out") as SlipDirection };
    const party = r.party ? o(r.party) : null;
    const shift = r.shift ? o(r.shift) : null;
    const note = r.note ? o(r.note) : null;
    return {
      ...key, id: slipId(key), at: s(r.at), source: (SLIP_SOURCES as readonly string[]).includes(s(r.source)) ? (r.source as SlipSource) : "other", reversal: r.reversal === true, cancelled: r.cancelled === true,
      number: sn(r.number), docDate: sn(r.doc_date), warehouseNameAr: s(r.warehouse_name), warehouseNameEn: sn(r.warehouse_name_en), branchId: s(r.branch_id),
      items: Number(r.items ?? 0), documents: Number(r.documents ?? 0), createdBy: sn(r.created_by), users: Number(r.users ?? 0),
      party: party && party.name ? { kind: party.kind === "supplier" || party.kind === "warehouse" ? party.kind : "customer", nameAr: s(party.name), nameEn: sn(party.name_en) } : null,
      shift: shift ? { terminalCode: sn(shift.terminal_code), openedAt: sn(shift.opened_at), closedAt: sn(shift.closed_at), cashierId: sn(shift.cashier_id) } : null,
      ...(note ? { note: { id: s(note.id), number: s(note.number), kind: note.kind === "later" ? "later" as const : "immediate" as const, invoiceId: s(note.invoice_id), invoiceNumber: sn(note.invoice_number), receiverName: sn(note.receiver_name) } } : {}),
      ...(cost && "value" in r ? { value: plainNum(r.value) ?? "0" } : {}),
      ...(Array.isArray(r.lines) ? { lines: arr(r.lines).map((l, i) => line(l, i, cost)) } : {}),
    };
  });
  return { rows, from: sn(d.from), to: sn(d.to), costVisible: cost, numberCut: d.number_cut === true, next: d.truncated === true ? d.next ?? null : null };
}

/** The RPC's names of the filters; what is not asked for is not sent. */
export function slipRpcFilters(f: SlipFilters): Record<string, Json> {
  const all: Record<string, unknown> = {
    branch_ids: f.branchId ? [f.branchId] : undefined, warehouse_ids: f.warehouseId ? [f.warehouseId] : undefined, item_id: f.itemId, from: f.from, to: f.to, source: f.source,
    direction: f.direction, user_id: f.userId, number: f.number, source_id: f.sourceId, source_type: f.sourceType, shift_id: f.shiftId, lines: f.lines || undefined, limit: f.limit,
    after: f.after,
  };
  return Object.fromEntries(Object.entries(all).filter(([, v]) => v !== undefined && v !== null)) as Record<string, Json>;
}
