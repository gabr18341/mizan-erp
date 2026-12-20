import type { ImportPreview } from "@/features/inventory/components/ItemsImport";
import type {
  CategoryRow, ItemDetail, ItemListRow, LookupResult, PriceListRow, TaxOption, UnitRow,
} from "@/types/inventory";

// Fabricated sample data for the inventory design previews only. Never read from or written to the database.
const id = (n: number) => `aaaaaaaa-0000-4000-8000-${String(n).padStart(12, "0")}`;

export const U = { piece: id(1), carton: id(2), kilo: id(3), gram: id(4), litre: id(5) };
export const L = { retail: id(11), wholesale: id(12) };
export const CAT = { food: id(21), sugar: id(22), drinks: id(23), old: id(24) };

export const sampleUnits: UnitRow[] = [
  { id: U.piece, nameAr: "حبة", nameEn: "Piece", isActive: true, allowsFractions: false },
  { id: U.carton, nameAr: "كرتونة", nameEn: "Carton", isActive: true, allowsFractions: false },
  { id: U.kilo, nameAr: "كيلو", nameEn: "Kilo", isActive: true, allowsFractions: true },
  { id: U.gram, nameAr: "جرام", nameEn: "Gram", isActive: true, allowsFractions: true },
  { id: U.litre, nameAr: "لتر", nameEn: "Litre", isActive: true, allowsFractions: true },
  { id: id(6), nameAr: "ربطة", nameEn: null, isActive: false, allowsFractions: false },
];

export const samplePriceLists: PriceListRow[] = [
  { id: L.retail, nameAr: "قطاعي", nameEn: "Retail", isDefault: true, isActive: true },
  { id: L.wholesale, nameAr: "جملة", nameEn: "Wholesale", isDefault: false, isActive: true },
  { id: id(13), nameAr: "عملاء الجمعية", nameEn: null, isDefault: false, isActive: false },
];

export const sampleCategories: CategoryRow[] = [
  { id: CAT.food, parentId: null, nameAr: "مواد غذائية", nameEn: "Groceries", isActive: true },
  { id: CAT.sugar, parentId: CAT.food, nameAr: "سكر وحلويات", nameEn: "Sugar and sweets", isActive: true },
  { id: CAT.drinks, parentId: null, nameAr: "مشروبات", nameEn: "Drinks", isActive: true },
  { id: CAT.old, parentId: CAT.drinks, nameAr: "عصائر قديمة", nameEn: null, isActive: false },
];

export const sampleTaxes: TaxOption[] = [{ id: id(31), nameAr: "ضريبة القيمة المضافة", rate: "17", isActive: true }];

const row = (n: number, code: string, nameAr: string, cat: string | null, unit: string, price: string | null, cost: ItemListRow["cost"], extra: Partial<ItemListRow> = {}): ItemListRow => ({
  id: id(100 + n), code, nameAr, nameEn: null, kind: "stock", categoryId: cat, baseUnitId: unit, priceCurrency: "SDG",
  trackBatches: false, isWeighed: false, isActive: true, minStock: null, basePrice: price, cost, onHand: "24", ...extra,
});

/** `withCost` false drops the cost key altogether, as the repository does for a member who may not see cost. */
export function sampleItems(withCost: boolean): ItemListRow[] {
  const rows = [
    row(1, "SUG1", "سكر الأمل 1 كيلو", CAT.sugar, U.piece, "1500", { avg: "1180.5", last: "1200" }),
    row(2, "RICE5", "أرز بسمتي 5 كيلو", CAT.food, U.piece, "9800", { avg: "8200", last: "8400" }),
    row(3, "OIL1", "زيت طعام 1 لتر", CAT.food, U.piece, "3200", { avg: "2650", last: null }, { trackBatches: true, onHand: "-3" }),
    row(4, "TOM", "طماطم", CAT.food, U.kilo, "900", null, { isWeighed: true, onHand: "12.75" }),
    row(5, "JUI", "عصير مانجو 200 مل", CAT.drinks, U.piece, "600", { avg: "410", last: "420" }, { trackBatches: true }),
    row(6, "TV1", "جهاز تلفاز بالدولار", null, U.piece, "180", { avg: "98000", last: "99000" }, { priceCurrency: "USD" }),
    row(7, "OLD1", "صنف قديم", null, U.piece, null, null, { isActive: false, onHand: "0" }),
  ];
  return withCost ? rows : rows.map((r) => {
    const plain = { ...r };
    delete plain.cost;
    return plain;
  });
}

export const sampleSugar: ItemDetail = {
  id: id(101), code: "SUG1", nameAr: "سكر الأمل 1 كيلو", nameEn: "Al Amal sugar 1 kg", categoryId: CAT.sugar, kind: "stock",
  baseUnitId: U.piece, priceCurrency: "SDG", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null, expiryAlertDays: 0,
  minStock: "48", isActive: true,
  units: [
    { itemUnitId: id(201), unitId: U.piece, factor: "1", barcodes: ["6221111111111"] },
    { itemUnitId: id(202), unitId: U.carton, factor: "24", barcodes: ["6221111111112", "6221111111129"] },
  ],
  prices: [
    { priceListId: L.retail, itemUnitId: id(201), price: "1500" }, { priceListId: L.retail, itemUnitId: id(202), price: "34000" },
    { priceListId: L.wholesale, itemUnitId: id(201), price: "1350" }, { priceListId: L.wholesale, itemUnitId: id(202), price: "31000" },
  ],
  branchPrices: [{ branchId: "11111111-1111-4111-8111-111111111111", priceListId: L.retail, itemUnitId: id(201), price: "1600" }],
  cost: { avg: "1180.5", last: "1200" },
};

export const sampleUsd: ItemDetail = {
  id: id(106), code: "TV1", nameAr: "جهاز تلفاز بالدولار", nameEn: null, categoryId: null, kind: "stock", baseUnitId: U.piece,
  priceCurrency: "USD", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null, expiryAlertDays: 0, minStock: null, isActive: true,
  units: [{ itemUnitId: id(301), unitId: U.piece, factor: "1", barcodes: [] }],
  prices: [{ priceListId: L.retail, itemUnitId: id(301), price: "180" }, { priceListId: L.wholesale, itemUnitId: id(301), price: "165" }],
  branchPrices: [], cost: { avg: "98000", last: "99000" },
};

export const sampleSdg = {
  prices: {
    [`${L.retail}|${id(301)}`]: { amount: "477000", source: "list" as const },
    [`${L.wholesale}|${id(301)}`]: { amount: "437250", source: "list" as const },
  },
  warnings: [],
};

/** What item_lookup answers to the carton's barcode: the item, the matched carton and its server-computed price. */
export const sampleBarcodeLookup: LookupResult = {
  items: [{
    id: id(101), code: "SUG1", nameAr: "سكر الأمل 1 كيلو", nameEn: "Al Amal sugar 1 kg", kind: "stock", priceCurrency: "SDG", isWeighed: false,
    scaleCode: null, match: "barcode", matchedItemUnitId: id(202),
    units: [
      { itemUnitId: id(201), unitId: U.piece, nameAr: "حبة", factor: "1", barcodes: ["6221111111111"], price: { amount: "1600", native: "1600", currency: "SDG", source: "branch" } },
      { itemUnitId: id(202), unitId: U.carton, nameAr: "كرتونة", factor: "24", barcodes: ["6221111111112", "6221111111129"], price: { amount: "34000", native: "34000", currency: "SDG", source: "list" } },
    ],
  }],
  warnings: [],
};

const R = (code: string, name: string, unit: string, price: string, extra: Record<string, string> = {}) => ({ code, name_ar: name, base_unit: unit, price_retail: price, ...extra });
const ROWS = [R("IMP1", "أرز", "حبة", "100", { units: "كرتونة:12" }), R("IMP2", "عدس", "حبة", "250"), R("IMP3", "فول مصري", "حبة", "3,25")];

export function sampleImport(state: "bad" | "ok" | "done"): ImportPreview {
  const rows = state === "bad" ? ROWS : ROWS.map((r) => (r.code === "IMP3" ? { ...r, price_retail: "3.25" } : r));
  const base = { fileName: "items.xlsx", rows, lines: [2, 3, 4] };
  const counts = { rows: 3, items: 3, categories: 0, units: 1, barcodes: 0, prices: 3, truncated: false };
  if (state === "bad") return { ...base, validation: { ...counts, valid: false, errors: [{ row: 3, field: "price_retail", code: "number_format" }] } };
  return { ...base, validation: { ...counts, valid: true, errors: [] }, ...(state === "done" ? { done: { items: 3, categories: 0, units: 1, barcodes: 0, prices: 3 } } : {}) };
}

/** Labels preview: five labels chosen (sugar piece and carton, rice, oil, a weighed item without a drawable code). */
export const sampleLabelEntries: import("@/features/inventory/components/LabelsPrint").LabelEntry[] = [
  { itemUnitId: id(201), code: "SUG1", name: "سكر الأمل 1 كيلو", unitName: "حبة", barcodes: ["6221111111117"], price: "1600", qty: "2" },
  { itemUnitId: id(202), code: "SUG1", name: "سكر الأمل 1 كيلو", unitName: "كرتونة", barcodes: ["6221111111124"], price: "34000", qty: "1" },
  { itemUnitId: id(203), code: "RICE5", name: "أرز بسمتي 5 كيلو", unitName: "حبة", barcodes: [], price: "9800", qty: "1" },
  { itemUnitId: id(204), code: "OIL1", name: "زيت طعام 1 لتر", unitName: "حبة", barcodes: ["0400000000015"], price: null, qty: "1" },
];
