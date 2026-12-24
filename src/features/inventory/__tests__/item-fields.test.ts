import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ItemDetail, ItemListRow, ItemOptional } from "@/types/inventory";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
import { itemsTable } from "../export";
import { HEADERS, IMPORT_KEYS, TEMPLATE_ROWS } from "../components/import-columns";
import { tableToRows } from "../components/import-parser";
import { amountsOfOldBase, buildItemInput, emptyForm, formFromDetail, pricesBelowMin, priceKey, setBaseUnit } from "../components/item-form-model";
import { itemSchema } from "../schemas";
import { makeInventoryService } from "../service";
import type { InventoryRepo } from "../repository";

const C = "0b0e7a10-0000-4000-8000-000000000001";
const U = "0b0e7a10-0000-4000-8000-0000000000a1";
const K = "0b0e7a10-0000-4000-8000-0000000000a2";
const S = "0b0e7a10-0000-4000-8000-0000000000b1";
const ID = "0b0e7a10-0000-4000-8000-0000000000c1";
const MORE: ItemOptional = {
  saleUnitId: K, purchaseUnitId: K, isSellable: false, isPurchasable: false, minSalePrice: "35.5", reorderQty: "240", preferredSupplierId: S, description: "سطر\nثانٍ", brand: "كنار", hsCode: "847130",
  weightKg: "0.35", volumeM3: "0.000125", imagePath: "i", thumbPath: "t",
};
const detail = (more?: ItemOptional): ItemDetail => ({
  id: ID, code: "A", nameAr: "أ", nameEn: null, categoryId: null, kind: "stock", baseUnitId: U, priceCurrency: "SDG", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null,
  expiryAlertDays: 30, minStock: null, isActive: true, prices: [], branchPrices: [], more,
  units: [{ itemUnitId: "u", unitId: U, factor: "1", barcodes: [] }, { itemUnitId: "k", unitId: K, factor: "12", barcodes: [] }],
});
const tr = Object.assign((k: string) => k, { has: () => true });
const NEW = ["saleUnitId", "purchaseUnitId", "isSellable", "isPurchasable", "minSalePrice", "reorderQty", "preferredSupplierId", "description", "brand", "hsCode", "weightKg", "volumeM3"] as const;
const sent = (o: object) => Object.fromEntries(NEW.filter((k) => k in o).map((k) => [k, (o as Record<string, unknown>)[k]]));

describe("the item form's optional fields", () => {
  it("a new item that says nothing sends none of them", () => {
    expect(sent(buildItemInput(C, { ...emptyForm(U), code: "A", nameAr: "أ" }, null))).toEqual({});
  });
  it("what is typed travels, Arabic digits as Latin, and passes the schema", () => {
    const f = { ...formFromDetail(detail()), id: undefined, saleUnitId: K, purchaseUnitId: K, isSellable: false, minSalePrice: "٣٥٫٥", reorderQty: "240", preferredSupplierId: S, description: " وصف ", brand: " كنار ",
      hsCode: "8471.30", weightKg: "0.35", volumeM3: "٠٫٠٠٠١٢٥" };
    const input = buildItemInput(C, f, null);
    expect(sent(input)).toEqual({ saleUnitId: K, purchaseUnitId: K, isSellable: false, minSalePrice: "35.5", reorderQty: "240", preferredSupplierId: S, description: "وصف", brand: "كنار", hsCode: "8471.30", weightKg: "0.35", volumeM3: "0.000125" });
    expect(itemSchema.safeParse(input).success).toBe(true);
  });
  it("an edit that blanks a field clears it; one that never had it stays silent", () => {
    const before = formFromDetail(detail(MORE));
    const blank = { ...before, saleUnitId: "", purchaseUnitId: "", isSellable: true, isPurchasable: true, minSalePrice: "", reorderQty: "", preferredSupplierId: "", description: "", brand: " ", hsCode: "", weightKg: "", volumeM3: "" };
    expect(sent(buildItemInput(C, blank, before))).toEqual({ ...Object.fromEntries(NEW.map((k) => [k, null])), isSellable: true, isPurchasable: true });
    expect(sent(buildItemInput(C, formFromDetail(detail()), formFromDetail(detail())))).toEqual({});
  });
  it("a default unit taken off the item, or made its base unit, is no default", () => {
    const before = formFromDetail(detail(MORE));
    const gone = buildItemInput(C, { ...before, units: before.units.slice(0, 1) }, before);
    expect([gone.saleUnitId, gone.purchaseUnitId]).toEqual([null, null]);
    expect(buildItemInput(C, setBaseUnit(before, K, before), before).saleUnitId).toBeNull();
    // what is kept per base unit is said while it still stands as it was for the former one
    const carton = setBaseUnit(before, K, before);
    expect(amountsOfOldBase(before, before)).toEqual([]);
    expect(amountsOfOldBase(carton, before)).toEqual(["minSalePrice", "reorderQty", "weightKg", "volumeM3"]);
    expect(amountsOfOldBase({ ...carton, minSalePrice: "426", reorderQty: "٢٤٠", weightKg: "", volumeM3: "0.0015" }, before)).toEqual(["reorderQty"]);
  });
  it("names the list prices under the lowest one, per unit", () => {
    const f = { ...formFromDetail(detail(MORE)), prices: { [priceKey("l", U)]: "35.5", [priceKey("l", K)]: "425.99", [priceKey("w", U)]: "35", [priceKey("w", K)]: "" } };
    expect(pricesBelowMin(f).sort()).toEqual([priceKey("l", K), priceKey("w", U)].sort()); // 12 x 35.5 = 426
    expect(pricesBelowMin({ ...f, minSalePrice: "" })).toEqual([]);
  });
});

describe("import and export carry every field but the image", () => {
  const NEW_KEYS = ["sale_unit", "purchase_unit", "is_sellable", "is_purchasable", "min_sale_price", "reorder_qty", "preferred_supplier", "description", "brand", "hs_code", "weight_kg", "volume_m3"];
  const row = (more?: ItemOptional): ItemListRow => ({ id: ID, code: "A", nameAr: "أ", nameEn: null, kind: "stock", categoryId: null, baseUnitId: U, priceCurrency: "SDG", trackBatches: false, isWeighed: false, isActive: true,
    minStock: null, basePrice: "1", onHand: "0", more });
  const ctx = { locale: "ar", categories: [], units: [{ id: U, nameAr: "حبة", nameEn: "Piece" }, { id: K, nameAr: "كرتونة", nameEn: "Carton" }], suppliers: [{ id: S, code: "S00001" }], costView: false,
    words: { items: tr, cost: tr, exports: tr } };
  it("the import knows the twelve columns in both languages and every sample row fills the header", () => {
    expect(IMPORT_KEYS.slice(14)).toEqual(NEW_KEYS);
    for (const lang of [0, 1]) {
      const t = tableToRows([NEW_KEYS.map((k) => HEADERS[k as (typeof IMPORT_KEYS)[number]][lang])]);
      expect(t.problems.filter((p) => p.code !== "missing_column")).toEqual([]);
    }
    for (const r of [...TEMPLATE_ROWS.ar, ...TEMPLATE_ROWS.en]) expect(r).toHaveLength(IMPORT_KEYS.length);
  });
  it("the export writes each under the import's own header, and the import reads that column back", () => {
    const t = itemsTable([row(MORE)], ctx);
    const at = Object.fromEntries(t.header.map((h, i) => [h, t.rows[0][i]]));
    const text = (v: unknown) => (v && typeof v === "object" ? (v as { text: string }).text : v);
    expect(NEW_KEYS.map((k) => text(at[HEADERS[k as (typeof IMPORT_KEYS)[number]][0]]))).toEqual(["كرتونة", "كرتونة", "لا", "لا", "35.5", "240", "S00001", "سطر\nثانٍ", "كنار", "847130", "0.35", "0.000125"]);
    expect(JSON.stringify(t)).not.toMatch(/صورة|"i"|"t"/);
    const back = tableToRows([t.header, t.rows[0].map(text)]).rows[0];
    expect(back.min_sale_price).toBe("35.5");
    expect(back.preferred_supplier).toBe("S00001");
  });
  it("a read without them (the screen's) keeps the table of before", () => {
    expect(itemsTable([row()], ctx).header).toHaveLength(8);
  });
});

describe("a search for a sale or a purchase", () => {
  const raw = (id: string, over: object = {}) => ({ id, code: id, name_ar: id, match: "name", units: [], is_sellable: true, is_purchasable: true, ...over });
  const lookup = vi.fn();
  const svc = makeInventoryService({ firstBranchId: async () => "b", itemLookup: lookup } as unknown as InventoryRepo);
  const ids = async (use?: "sale" | "purchase") => { const r = await svc.lookup(C, "x", { use }); return r.ok ? { ids: r.data.items.map((i) => i.id), out: r.data.notOffered?.code } : null; };
  beforeEach(() => lookup.mockReset());
  it("is not offered what is not for sale / not bought, and the answer is 20 at most", async () => {
    lookup.mockResolvedValue({ ok: true, warnings: [], data: { items: [...Array.from({ length: 20 }, (_, i) => raw(`raw${i}`, { is_sellable: false })), raw("sugar", { is_purchasable: false })] } });
    expect(await ids("sale")).toEqual({ ids: ["sugar"], out: undefined });
    expect((await ids("purchase"))!.ids).toHaveLength(20);
    expect((await ids())!.ids).toHaveLength(20);
  });
  it("an item left out though its very code or barcode was given is named", async () => {
    lookup.mockResolvedValue({ ok: true, warnings: [], data: { items: [raw("a", { match: "barcode", is_sellable: false }), raw("b")] } });
    expect(await ids("sale")).toEqual({ ids: ["b"], out: "a" });
    expect(await ids("purchase")).toEqual({ ids: ["a", "b"], out: undefined });
  });
  it("an older answer without the flags offers everything", async () => {
    lookup.mockResolvedValue({ ok: true, warnings: [], data: { items: [{ id: "a", code: "a", name_ar: "a", match: "name", units: [] }] } });
    expect((await ids("sale"))!.ids).toEqual(["a"]);
  });
});

describe("saving the image", () => {
  const webp = (size = 20) => { const b = new Uint8Array(size); b.set(new TextEncoder().encode("RIFF")); b.set(new TextEncoder().encode("WEBP"), 8); return new File([b], "x", { type: "text/html" }); };
  const repo = { uploadItemImage: vi.fn(), itemUpsert: vi.fn() };
  const svc = makeInventoryService(repo as unknown as InventoryRepo);
  beforeEach(() => { repo.uploadItemImage.mockReset(); repo.itemUpsert.mockReset(); });
  it("two objects by what their bytes are, then the item takes both in one save", async () => {
    repo.uploadItemImage.mockResolvedValueOnce({ ok: true, data: "big", warnings: [] }).mockResolvedValueOnce({ ok: true, data: "small", warnings: [] });
    repo.itemUpsert.mockResolvedValue({ ok: true, data: {}, warnings: [] });
    expect((await svc.setItemImage({ companyId: C, itemId: ID, image: webp(), thumb: webp() })).ok).toBe(true);
    expect(repo.uploadItemImage.mock.calls.map((c) => c[3])).toEqual(["image/webp", "image/webp"]);
    expect(repo.itemUpsert).toHaveBeenCalledWith(C, { id: ID, image_path: "big", thumb_path: "small" });
  });
  it("something else than a picture, or one too large, never reaches storage", async () => {
    const page = new File(["<svg onload=alert(1)>"], "x.webp", { type: "image/webp" });
    for (const [image, thumb] of [[page, webp()], [webp(), page], [webp(300_001), webp()], [webp(), webp(20_001)]]) {
      expect(await svc.setItemImage({ companyId: C, itemId: ID, image, thumb })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(repo.uploadItemImage).not.toHaveBeenCalled();
  });
  it("storage's refusal is said, and the item is not touched", async () => {
    repo.uploadItemImage.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(await svc.setItemImage({ companyId: C, itemId: ID, image: webp(), thumb: webp() })).toMatchObject({ code: "INSUFFICIENT_PERMISSION" });
    expect(repo.itemUpsert).not.toHaveBeenCalled();
  });
});
