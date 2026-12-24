// The item form's state and its translation to the action input (T003 Task 9a). Pure and browser-safe. Nothing here decides a rule:
// the form only shapes what the person typed (Arabic digits, blanks) into what item_upsert takes; the RPC validates and refuses.
import { parseAmountInput } from "@/lib/money/parse";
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
  /** After a base-unit change: the factor that follows exactly from the old one, offered to the person, never applied by itself. */
  suggested?: string;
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
  // T009: the optional fields; a default unit "" = the base unit
  saleUnitId: string;
  purchaseUnitId: string;
  isSellable: boolean;
  isPurchasable: boolean;
  minSalePrice: string;
  reorderQty: string;
  preferredSupplierId: string;
  description: string;
  brand: string;
  hsCode: string;
  weightKg: string;
  volumeM3: string;
  units: FormUnit[];
  /** price text by priceKey(list, unit): "" = no price */
  prices: Record<string, string>;
};

export const priceKey = (priceListId: string, unitId: string) => `${priceListId}|${unitId}`;

let seq = 0;
export const newUnitKey = () => `u${++seq}`;

const NO_MORE = {
  saleUnitId: "", purchaseUnitId: "", isSellable: true, isPurchasable: true, minSalePrice: "", reorderQty: "", preferredSupplierId: "", description: "", brand: "", hsCode: "",
  weightKg: "", volumeM3: "",
};

export function emptyForm(baseUnitId = ""): ItemFormState {
  return {
    code: "", nameAr: "", nameEn: "", categoryId: "", kind: "stock", baseUnitId, priceCurrency: "SDG", taxId: "", trackBatches: false,
    isWeighed: false, scaleCode: "", expiryAlertDays: "30", minStock: "", isActive: true, ...NO_MORE,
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
    ...NO_MORE,
    ...(d.more ? {
      saleUnitId: d.more.saleUnitId ?? "", purchaseUnitId: d.more.purchaseUnitId ?? "", isSellable: d.more.isSellable, isPurchasable: d.more.isPurchasable,
      minSalePrice: d.more.minSalePrice ?? "", reorderQty: d.more.reorderQty ?? "", preferredSupplierId: d.more.preferredSupplierId ?? "", description: d.more.description ?? "",
      brand: d.more.brand ?? "", hsCode: d.more.hsCode ?? "", weightKg: d.more.weightKg ?? "", volumeM3: d.more.volumeM3 ?? "",
    } : {}),
  };
}

const SCALE = 6;
const ZERO = BigInt(0);
const ONE = BigInt(1000000);

/** "24" / "0.25" as an integer count of millionths; null when it is not a plain decimal of at most 6 places. */
function toMicro(v: string): bigint | null {
  const m = /^(\d+)(?:\.(\d{1,6}))?$/.exec(v.trim());
  if (!m) return null;
  return BigInt(m[1]) * ONE + BigInt((m[2] ?? "").padEnd(SCALE, "0"));
}

/** a / b as plain decimal text when the quotient has at most 6 decimals and is positive; null when it does not divide exactly. */
function exactQuotient(a: string, b: string): string | null {
  const x = toMicro(a);
  const y = toMicro(b);
  if (x === null || y === null || x === ZERO || y === ZERO) return null;
  const num = x * ONE;
  if (num % y !== ZERO) return null;
  const q = num / y;
  if (q === ZERO) return null;
  const whole = q / ONE;
  const frac = (q % ONE).toString().padStart(SCALE, "0").replace(/0+$/, "");
  return frac ? `${whole}.${frac}` : `${whole}`;
}

/**
 * Changes the base unit without moving anything. Every unit row keeps its own barcodes and prices (prices are keyed by unit): the new
 * base is the row of that unit (a fresh row when the item has none), and every other row, the old base included, becomes an ordinary
 * unit whose factor was relative to the old base and is therefore asked again (blank, which blocks saving until it is given). When the
 * answer follows exactly from the old numbers it is offered as `suggested` and applied only if the person accepts it. Going back to the
 * saved base (`original`) restores the saved factors.
 */
export function setBaseUnit(f: ItemFormState, unitId: string, original?: ItemFormState | null): ItemFormState {
  if (unitId === f.baseUnitId) return f;
  // back to the saved base: the saved factors are restored for the rows that were saved (nothing to ask again)
  if (original && unitId === original.baseUnitId) {
    const saved = new Map(original.units.map((u) => [u.unitId, u.factor]));
    const units = f.units.map((u): FormUnit => ({ ...u, factor: u.unitId === unitId ? "1" : saved.get(u.unitId) ?? "", suggested: undefined }));
    const head = units.find((u) => u.unitId === unitId);
    return { ...f, baseUnitId: unitId, units: head ? [head, ...units.filter((u) => u !== head)] : units };
  }
  const existing = f.units.find((u) => u.unitId === unitId);
  const head: FormUnit = existing ? { ...existing, factor: "1", suggested: undefined } : { key: newUnitKey(), unitId, factor: "1", barcodes: [] };
  const rest = f.units
    .filter((u) => u !== existing)
    .map((u): FormUnit => {
      const old = u.unitId === f.baseUnitId ? "1" : u.factor;
      const suggested = existing ? exactQuotient(old, existing.factor) : null;
      return { ...u, factor: "", suggested: suggested ?? undefined };
    });
  return { ...f, baseUnitId: unitId, units: [head, ...rest] };
}

/**
 * T009: the lowest price, the reorder quantity, the weight and the volume are of ONE BASE UNIT: which of them still stand as they were saved for the
 * former one. item_upsert refuses the save until each is written for the new unit or cleared (IN_USE base_unit_id/has_unit_amounts).
 */
export function amountsOfOldBase(f: ItemFormState, original: ItemFormState | null | undefined): ("minSalePrice" | "reorderQty" | "weightKg" | "volumeM3")[] {
  if (!original || f.baseUnitId === original.baseUnitId) return [];
  return (["minSalePrice", "reorderQty", "weightKg", "volumeM3"] as const).filter((k) => original[k].trim() !== "" && Number(asDecimal(f[k])) === Number(asDecimal(original[k])));
}

/** Keys of the non-base unit rows whose factor is still blank (after a base change): saving waits until each is given. */
export function unitFactorProblems(f: ItemFormState): string[] {
  const base = f.units.find((u) => u.unitId === f.baseUnitId) ?? f.units[0];
  return f.units.filter((u) => u !== base && u.factor.trim() === "").map((u) => u.key);
}

/**
 * R52: the units whose factor is not a whole number while the base unit does not take fractions (keys). item_upsert refuses them at
 * units[i].factor (fraction_base); the form says it at the factor as it is typed and sends nothing until it is fixed.
 */
export function fractionalFactorKeys(f: ItemFormState, units: readonly { id: string; allowsFractions?: boolean }[]): string[] {
  if (units.find((u) => u.id === f.baseUnitId)?.allowsFractions !== false) return [];
  const base = f.units.find((u) => u.unitId === f.baseUnitId) ?? f.units[0];
  return f.units.filter((u) => {
    if (u === base) return false;
    const n = Number(asDecimal(u.factor));
    return u.factor.trim() !== "" && Number.isFinite(n) && n > 0 && !Number.isInteger(n);
  }).map((u) => u.key);
}

/** Item prices can be written only with both permissions: item_upsert needs items.manage for the item and prices.manage for prices. */
export const pricesEditable = (canManage: boolean, canPrices: boolean) => canManage && canPrices;

/** The price cells an `prices[i].price` error points at (i counts the payload rows, see priceRows). */
export function priceErrorKeys(f: ItemFormState, errors: Record<string, string>): Set<string> {
  const rows = priceRows(f);
  const out = new Set<string>();
  for (const key of Object.keys(errors)) {
    const m = /^prices\[(\d+)\]\.price$/.exec(key) ?? /^prices\.(\d+)\.price$/.exec(key);
    const row = m ? rows[Number(m[1])] : undefined;
    if (row) out.add(priceKey(row.priceListId, row.unitId));
  }
  return out;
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

const MORE_TEXT = ["minSalePrice", "reorderQty", "preferredSupplierId", "description", "brand", "hsCode", "weightKg", "volumeM3"] as const;
type OptionalKey = "nameEn" | "categoryId" | "taxId" | "minStock" | "saleUnitId" | "purchaseUnitId" | (typeof MORE_TEXT)[number];
const DECIMALS: ReadonlySet<OptionalKey> = new Set<OptionalKey>(["minStock", "minSalePrice", "reorderQty", "weightKg", "volumeM3"]);

/**
 * T009: the list prices typed below the lowest sale price (price keys): every sale at such a price would ask for an approval, so the form says it. The
 * lowest price is of one base unit; a unit's is that times its factor.
 */
export function pricesBelowMin(f: ItemFormState): string[] {
  const min = Number(asDecimal(f.minSalePrice));
  if (!(min > 0)) return [];
  return orderedUnits(f).flatMap((u) => {
    const factor = Number(asDecimal(u.factor));
    if (!(factor > 0)) return [];
    return Object.entries(f.prices).filter(([k, v]) => k.endsWith(`|${u.unitId}`) && v.trim() !== "" && Number(asDecimal(v)) + 1e-9 < min * factor).map(([k]) => k);
  });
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
  const optional = (key: OptionalKey, value: string, before: string) => {
    const v = DECIMALS.has(key) ? asDecimal(value) : value.trim();
    if (v !== "") (input as Record<string, unknown>)[key] = v;
    else if (edit && before.trim() !== "") (input as Record<string, unknown>)[key] = null;
  };
  optional("nameEn", f.nameEn, original?.nameEn ?? "");
  optional("categoryId", f.categoryId, original?.categoryId ?? "");
  optional("taxId", f.taxId, original?.taxId ?? "");
  optional("minStock", f.minStock, original?.minStock ?? "");
  // T009: a default unit that is no longer among the item's units, or is the base unit, is none
  const unitIds = new Set(f.units.map((u) => u.unitId));
  const unit = (id: string) => (id !== f.baseUnitId && unitIds.has(id) ? id : "");
  optional("saleUnitId", unit(f.saleUnitId), original?.saleUnitId ?? "");
  optional("purchaseUnitId", unit(f.purchaseUnitId), original?.purchaseUnitId ?? "");
  for (const key of MORE_TEXT) optional(key, f[key], original?.[key] ?? "");
  // the two switches travel only when they say something new (yes is what an item starts with)
  if (f.isSellable !== (original?.isSellable ?? true)) input.isSellable = f.isSellable;
  if (f.isPurchasable !== (original?.isPurchasable ?? true)) input.isPurchasable = f.isPurchasable;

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
