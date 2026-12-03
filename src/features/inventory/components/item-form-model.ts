// The item form's state and its translation to the action input (T003 Task 9a). Pure and browser-safe. Nothing here decides a rule:
// the form only shapes what the person typed (Arabic digits, blanks) into what item_upsert takes; the RPC validates and refuses.
import { parseAmountInput } from "@/lib/money";
import type { Currency, ItemDetail, ItemKind } from "@/types/inventory";
import type { ItemInput } from "../schemas";

export type FormUnit = {
  key: string;
  unitId: string;
  /** Base units in one of this unit; the base row is always "1". */
  factor: string;
  barcodes: string[];
  /** Set for a unit the item already has (needed by barcode_generate and branch prices). */
  itemUnitId?: string;
};

export type ItemFormState = {
  id?: string;
  code: string;
  nameAr: string;
  nameEn: string;
  categoryId: string;
  kind: ItemKind;
  baseUnitId: string;
  priceCurrency: Currency;
  taxId: string;
  trackBatches: boolean;
  isWeighed: boolean;
  scaleCode: string;
  expiryAlertDays: string;
  minStock: string;
  isActive: boolean;
  units: FormUnit[];
  /** price text by priceKey(list, unit): "" = no price */
  prices: Record<string, string>;
};

export const priceKey = (priceListId: string, unitId: string) => `${priceListId}|${unitId}`;

let seq = 0;
export const newUnitKey = () => `u${++seq}`;

export function emptyForm(baseUnitId = ""): ItemFormState {
  return {
    code: "", nameAr: "", nameEn: "", categoryId: "", kind: "stock", baseUnitId, priceCurrency: "SDG", taxId: "", trackBatches: false,
    isWeighed: false, scaleCode: "", expiryAlertDays: "30", minStock: "", isActive: true,
    units: [{ key: newUnitKey(), unitId: baseUnitId, factor: "1", barcodes: [] }], prices: {},
  };
}

/** Numeric text as stored ("24.000000", "1500.0000") shown without trailing zeros. */
const trimZeros = (s: string) => (s.includes(".") ? s.replace(/0+$/, "").replace(/\.$/, "") : s);

export function formFromDetail(d: ItemDetail): ItemFormState {
  const units: FormUnit[] = [...d.units]
    .sort((a, b) => (a.unitId === d.baseUnitId ? -1 : b.unitId === d.baseUnitId ? 1 : Number(a.factor) - Number(b.factor)))
    .map((u) => ({ key: newUnitKey(), unitId: u.unitId, factor: trimZeros(u.factor), barcodes: [...u.barcodes], itemUnitId: u.itemUnitId }));
  const unitOf = new Map(d.units.map((u) => [u.itemUnitId, u.unitId]));
  const prices: Record<string, string> = {};
  for (const p of d.prices) {
    const unitId = unitOf.get(p.itemUnitId);
    if (unitId) prices[priceKey(p.priceListId, unitId)] = trimZeros(p.price);
  }
  return {
    id: d.id, code: d.code, nameAr: d.nameAr, nameEn: d.nameEn ?? "", categoryId: d.categoryId ?? "", kind: d.kind, baseUnitId: d.baseUnitId,
    priceCurrency: d.priceCurrency, taxId: d.taxId ?? "", trackBatches: d.trackBatches, isWeighed: d.isWeighed, scaleCode: d.scaleCode ?? "",
    expiryAlertDays: String(d.expiryAlertDays), minStock: d.minStock ? trimZeros(d.minStock) : "", isActive: d.isActive, units, prices,
  };
}

/** Changes the base unit: row 0 takes it (factor 1) and another row of the same unit is dropped. */
export function setBaseUnit(f: ItemFormState, unitId: string): ItemFormState {
  const [first, ...rest] = f.units;
  const head = { ...(first ?? { key: newUnitKey(), barcodes: [] }), unitId, factor: "1" } as FormUnit;
  return { ...f, baseUnitId: unitId, units: [head, ...rest.filter((u) => u.unitId !== unitId)] };
}

/** Typed text as the plain decimal the schema takes ("٢٤" -> "24", "1,500" -> "1500"); unparsable text is kept so the form shows it. */
const asDecimal = (s: string) => parseAmountInput(s) ?? s.trim();

/** The units in payload order: the base unit first with factor 1, the others as listed. */
function orderedUnits(f: ItemFormState) {
  const base = f.units.find((u) => u.unitId === f.baseUnitId) ?? f.units[0];
  const rest = f.units.filter((u) => u !== base);
  return [{ ...base, unitId: f.baseUnitId, factor: "1" }, ...rest];
}

/** The price rows of the form (non-empty cells of units the item has), in a stable order: by list then unit order. */
function priceRows(f: ItemFormState) {
  const units = orderedUnits(f);
  const lists = [...new Set(Object.keys(f.prices).map((k) => k.split("|")[0]))];
  const rows: { priceListId: string; unitId: string; price: string }[] = [];
  for (const list of lists) {
    for (const u of units) {
      const v = (f.prices[priceKey(list, u.unitId)] ?? "").trim();
      if (v !== "") rows.push({ priceListId: list, unitId: u.unitId, price: asDecimal(v) });
    }
  }
  return rows;
}

/**
 * The action input for the form. On create everything that has a value is sent. On edit (`original` given) a blanked optional field
 * is sent as null (clears it), `prices` is sent only when the set changed or the currency changed (item_upsert needs the whole
 * set then), and `units` is always the whole set.
 */
export function buildItemInput(companyId: string, f: ItemFormState, original: ItemFormState | null): ItemInput {
  const edit = original !== null && f.id !== undefined;
  const input: ItemInput = {
    companyId,
    code: f.code.trim(),
    nameAr: f.nameAr.trim(),
    kind: f.kind,
    baseUnitId: f.baseUnitId,
    priceCurrency: f.priceCurrency,
    trackBatches: f.kind === "service" ? false : f.trackBatches,
    isWeighed: f.isWeighed,
    expiryAlertDays: Number(asDecimal(f.expiryAlertDays)) || 0,
    units: orderedUnits(f).map((u) => ({ unitId: u.unitId, factor: asDecimal(u.factor), barcodes: u.barcodes.map((b) => b.trim()).filter(Boolean) })),
  };
  if (f.expiryAlertDays.trim() === "") input.expiryAlertDays = 30;
  if (edit) input.id = f.id;

  // optional fields: a value is sent; a blank clears on edit and is simply absent on create
  const optional = <K extends "nameEn" | "categoryId" | "taxId" | "minStock">(key: K, value: string, before: string) => {
    const v = key === "minStock" ? asDecimal(value) : value.trim();
    if (v !== "") (input as Record<string, unknown>)[key] = v;
    else if (edit && before.trim() !== "") (input as Record<string, unknown>)[key] = null;
  };
  optional("nameEn", f.nameEn, original?.nameEn ?? "");
  optional("categoryId", f.categoryId, original?.categoryId ?? "");
  optional("taxId", f.taxId, original?.taxId ?? "");
  optional("minStock", f.minStock, original?.minStock ?? "");

  if (f.isWeighed) input.scaleCode = f.scaleCode.trim();
  else if (edit && original!.isWeighed) input.scaleCode = null;
  if (edit) input.isActive = f.isActive;

  const prices = priceRows(f);
  if (!edit) {
    if (prices.length) input.prices = prices;
  } else {
    const before = JSON.stringify(priceRows(original!));
    if (JSON.stringify(prices) !== before || f.priceCurrency !== original!.priceCurrency) input.prices = prices;
  }
  return input;
}
