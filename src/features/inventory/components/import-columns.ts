// The columns of the item import (TRD 03 §5.7): the keys of an import row, their header names in the file, and the sample rows of the
// template. One definition drives the parser, the preview and the downloadable template (TRD 05 §8).

export const IMPORT_KEYS = [
  "code", "name_ar", "category", "base_unit", "units", "barcodes", "price_currency", "price_retail", "price_wholesale",
  "tax", "min_stock", "track_batches", "is_weighed", "scale_code",
  // T009: the optional fields (all but the image)
  "sale_unit", "purchase_unit", "is_sellable", "is_purchasable", "min_sale_price", "reorder_qty", "preferred_supplier", "description", "brand", "hs_code", "weight_kg", "volume_m3",
] as const;
export type ImportKey = (typeof IMPORT_KEYS)[number];
export type ImportRow = Partial<Record<ImportKey, string>>;

export const REQUIRED_KEYS: ImportKey[] = ["code", "name_ar", "base_unit"];

/** Header names shown in the template: [Arabic, English]. Other spellings are accepted through ALIASES. */
export const HEADERS: Record<ImportKey, [string, string]> = {
  code: ["الرمز", "Code"],
  name_ar: ["الاسم", "Name"],
  category: ["التصنيف", "Category"],
  base_unit: ["الوحدة الأساسية", "Base unit"],
  units: ["الوحدات", "Units"],
  barcodes: ["الباركودات", "Barcodes"],
  price_currency: ["العملة", "Currency"],
  price_retail: ["سعر القطاعي", "Retail price"],
  price_wholesale: ["سعر الجملة", "Wholesale price"],
  tax: ["الضريبة", "Tax"],
  min_stock: ["الحد الأدنى", "Min stock"],
  track_batches: ["تتبع التشغيلات", "Track batches"],
  is_weighed: ["موزون", "Weighed"],
  scale_code: ["رمز الميزان", "Scale code"],
  sale_unit: ["وحدة البيع", "Sale unit"],
  purchase_unit: ["وحدة الشراء", "Purchase unit"],
  is_sellable: ["قابل للبيع", "For sale"],
  is_purchasable: ["قابل للشراء", "Purchasable"],
  min_sale_price: ["أدنى سعر بيع", "Lowest sale price"],
  reorder_qty: ["كمية إعادة الطلب", "Reorder quantity"],
  preferred_supplier: ["المورد المفضل", "Preferred supplier"],
  description: ["الوصف", "Description"],
  brand: ["العلامة التجارية", "Brand"],
  hs_code: ["رمز HS", "HS code"],
  weight_kg: ["الوزن (كجم)", "Weight (kg)"],
  volume_m3: ["الحجم (م³)", "Volume (m³)"],
};

const EXTRA_ALIASES: Partial<Record<ImportKey, string[]>> = {
  code: ["رمز الصنف", "item code", "sku"],
  name_ar: ["اسم الصنف", "الاسم بالعربية", "الاسم بالعربي", "name ar", "item name"],
  base_unit: ["الوحدة", "unit", "baseunit"],
  barcodes: ["باركود", "الباركود", "barcode"],
  price_currency: ["عملة التسعير", "currency"],
  price_retail: ["السعر", "سعر التجزئة", "retail", "price"],
  price_wholesale: ["سعر جملة", "wholesale"],
  min_stock: ["حد أدنى", "minimum", "min"],
  track_batches: ["يتتبع التشغيلات", "batches"],
  is_weighed: ["صنف موزون", "weighed item"],
  scale_code: ["رمز ميزان", "scale"],
  sale_unit: ["وحدة البيع الافتراضية"],
  purchase_unit: ["وحدة الشراء الافتراضية", "buying unit"],
  is_sellable: ["للبيع", "sellable"],
  is_purchasable: ["للشراء", "bought"],
  min_sale_price: ["أدنى سعر", "أقل سعر بيع", "minimum sale price", "min price"],
  reorder_qty: ["إعادة الطلب", "reorder qty"],
  preferred_supplier: ["المورد", "supplier"],
  brand: ["الماركة", "العلامة"],
  hs_code: ["البند الجمركي", "hs"],
  weight_kg: ["الوزن", "weight"],
  volume_m3: ["الحجم", "volume"],
};

/** Header text compared without case, spaces, underscores, hyphens and colons. */
export function normalizeHeader(s: string): string {
  return s.trim().toLowerCase().replace(/[\s_\-:‎‏]+/g, "");
}

const ALIAS = new Map<string, ImportKey>();
for (const key of IMPORT_KEYS) {
  for (const name of [key, ...HEADERS[key], ...(EXTRA_ALIASES[key] ?? [])]) ALIAS.set(normalizeHeader(name), key);
}

/** The import key a header names, or null. */
export function keyOfHeader(header: string): ImportKey | null {
  return ALIAS.get(normalizeHeader(header)) ?? null;
}

/** Sample rows of the template, one per kind of item the shop sells. [Arabic, English] values are the same except names. */
export const TEMPLATE_ROWS: Record<"ar" | "en", string[][]> = {
  ar: [
    ["SUG-1K", "سكر الأمل 1 كيلو", "مواد غذائية", "حبة", "كرتونة:24", "6221111111111;6221111111112", "SDG", "1500", "1400", "", "10", "لا", "لا", "", "", "كرتونة", "نعم", "نعم", "1350", "48", "", "", "الأمل", "170199", "1", "0.0012"],
    ["CHS-1", "جبنة بيضاء", "ألبان", "كيلو", "", "", "SDG", "9000", "8500", "", "2", "لا", "نعم", "42", "", "", "نعم", "نعم", "", "", "", "", "", "", "", ""],
    ["USB-32", "فلاشة 32 جيجا", "إلكترونيات", "حبة", "", "", "USD", "4", "3.5", "", "", "لا", "لا", "", "", "", "نعم", "نعم", "", "", "", "", "", "", "", ""],
  ],
  en: [
    ["SUG-1K", "Sugar 1 kg", "Groceries", "Piece", "Carton:24", "6221111111111;6221111111112", "SDG", "1500", "1400", "", "10", "no", "no", "", "", "Carton", "yes", "yes", "1350", "48", "", "", "Al Amal", "170199", "1", "0.0012"],
    ["CHS-1", "White cheese", "Dairy", "Kilogram", "", "", "SDG", "9000", "8500", "", "2", "no", "yes", "42", "", "", "yes", "yes", "", "", "", "", "", "", "", ""],
    ["USB-32", "32 GB flash drive", "Electronics", "Piece", "", "", "USD", "4", "3.5", "", "", "no", "no", "", "", "", "yes", "yes", "", "", "", "", "", "", "", ""],
  ],
};
