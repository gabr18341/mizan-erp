// A stored voucher's lines as editor lines (pure): the names and the item facts come from the page's DocNames, the explicit costs from the
// voucher read (cost holders only), the average per base unit from item_costs (cost holders only).
import type { DocNames } from "@/types/stock";
import type { VoucherDetail } from "@/types/voucher";
import type { EditorLine } from "./DocLinesEditor";
import { fmtIsoDate, itemLabel, unitLabel } from "./stock-format";
import { qtyDecimalsFor } from "./stock-model";
import { entryCost } from "./voucher-model";

export function toVoucherEditorLines(doc: VoucherDetail, names: DocNames, locale: string, fractions: Record<string, boolean>, averages: Record<string, string | null> | null): EditorLine[] {
  return doc.lines.map((l) => {
    const item = names.items[l.itemId];
    const receipt = doc.direction === "receipt";
    const explicit = receipt && doc.costVisible && l.unitCost !== undefined && l.unitCost !== null;
    const avg = receipt && doc.costVisible && averages ? averages[l.itemId] : undefined;
    return {
      key: l.lineId, itemId: l.itemId, itemLabel: itemLabel(names, l.itemId, locale) === "—" ? l.itemNameAr : itemLabel(names, l.itemId, locale), itemCode: item?.code ?? l.itemCode, unitId: l.unitId,
      units: [{ value: l.unitId, label: unitLabel(names, l.unitId, locale) || l.unitNameAr }], qty: l.qty, batchId: l.batchId ?? "", trackBatches: !!item?.trackBatches,
      batches: l.batchId ? [{ id: l.batchId, batchNo: l.batchNo ?? names.batches[l.batchId]?.batchNo ?? "", expiryDate: l.expiryDate ?? names.batches[l.batchId]?.expiryDate ?? null, qty: null }] : [],
      isWeighed: !!item?.isWeighed, baseUnitId: item?.baseUnitId ?? null, factors: { [l.unitId]: l.factor },
      baseUnitName: item?.baseUnitId ? unitLabel(names, item.baseUnitId, locale) : undefined,
      decimals: qtyDecimalsFor({ isWeighed: !!item?.isWeighed, baseUnitId: item?.baseUnitId ?? null }, l.unitId, fractions), note: l.note ?? "", reason: "",
      ...(receipt ? { batchNo: l.batchId ? "" : l.batchNo ?? "", expiryDate: l.batchId ? "" : (l.expiryDate ?? "").slice(0, 10) } : {}),
      ...(explicit ? { unitCost: l.unitCost as string, costTouched: true, avgBase: avg } : avg !== undefined ? { unitCost: entryCost(avg, l.factor), costTouched: false, avgBase: avg } : {}),
    };
  });
}
export const batchLabel = (b: { batchNo: string; expiryDate: string | null }, expires: (date: string) => string) => (b.expiryDate ? `${b.batchNo} · ${expires(fmtIsoDate(b.expiryDate))}` : b.batchNo);
