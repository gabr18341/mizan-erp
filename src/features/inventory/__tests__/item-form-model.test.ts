import { describe, expect, it } from "vitest";
import type { ItemDetail } from "@/types/inventory";
import { buildItemInput, emptyForm, formFromDetail, priceKey, setBaseUnit } from "../components/item-form-model";

const C = "11111111-1111-4111-8111-111111111111";
const PIECE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const CARTON = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";
const RETAIL = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1";
const WHOLE = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2";

const DETAIL: ItemDetail = {
  id: "cccccccc-cccc-4ccc-8ccc-ccccccccccc1", code: "SUG", nameAr: "سكر", nameEn: "Sugar", categoryId: null, kind: "stock",
  baseUnitId: PIECE, priceCurrency: "SDG", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null, expiryAlertDays: 30,
  minStock: "5.000000", isActive: true,
  units: [
    { itemUnitId: "u1", unitId: PIECE, factor: "1.000000", barcodes: ["111"] },
    { itemUnitId: "u2", unitId: CARTON, factor: "24.000000", barcodes: ["222", "333"] },
  ],
  prices: [{ priceListId: RETAIL, itemUnitId: "u1", price: "1500.0000" }, { priceListId: RETAIL, itemUnitId: "u2", price: "34000.0000" }],
  branchPrices: [],
};

describe("buildItemInput", () => {
  it("create: a carton of 24 with two barcodes and prices as the RPC takes them", () => {
    const f = emptyForm(PIECE);
    f.code = " SUG "; f.nameAr = "سكر"; f.minStock = "٥";
    f.units = [{ key: "a", unitId: PIECE, factor: "1", barcodes: ["111"] }, { key: "b", unitId: CARTON, factor: "٢٤", barcodes: ["222"] }];
    f.prices[priceKey(RETAIL, PIECE)] = "1,500";
    f.prices[priceKey(RETAIL, CARTON)] = "";
    const i = buildItemInput(C, f, null);
    expect(i).toEqual({
      companyId: C, code: "SUG", nameAr: "سكر", kind: "stock", baseUnitId: PIECE, priceCurrency: "SDG",
      trackBatches: false, isWeighed: false, minStock: "5", expiryAlertDays: 30,
      units: [{ unitId: PIECE, factor: "1", barcodes: ["111"] }, { unitId: CARTON, factor: "24", barcodes: ["222"] }],
      prices: [{ priceListId: RETAIL, unitId: PIECE, price: "1500" }],
    });
  });

  it("the base unit always has factor 1 and comes first", () => {
    const f = emptyForm(PIECE);
    f.units = [{ key: "b", unitId: CARTON, factor: "24", barcodes: [] }, { key: "a", unitId: PIECE, factor: "9", barcodes: [] }];
    expect(buildItemInput(C, f, null).units.map((u) => [u.unitId, u.factor])).toEqual([[PIECE, "1"], [CARTON, "24"]]);
  });

  it("a weighed item sends its scale code; others never do", () => {
    const f = emptyForm(PIECE);
    f.isWeighed = true; f.scaleCode = "00042";
    expect(buildItemInput(C, f, null).scaleCode).toBe("00042");
    f.isWeighed = false;
    expect(buildItemInput(C, f, null)).not.toHaveProperty("scaleCode");
  });

  it("edit: sends the id, clears a blanked optional field with null, and omits prices that did not change", () => {
    const orig = formFromDetail(DETAIL);
    const f = formFromDetail(DETAIL);
    f.nameEn = "";
    const i = buildItemInput(C, f, orig);
    expect(i.id).toBe(DETAIL.id);
    expect(i.nameEn).toBeNull();
    expect(i).not.toHaveProperty("prices");
    expect(i.units[1]).toEqual({ unitId: CARTON, factor: "24", barcodes: ["222", "333"] });
  });

  it("edit: a changed price sends the whole set of prices", () => {
    const orig = formFromDetail(DETAIL);
    const f = formFromDetail(DETAIL);
    f.prices[priceKey(WHOLE, PIECE)] = "1400";
    expect(buildItemInput(C, f, orig).prices).toEqual([
      { priceListId: RETAIL, unitId: PIECE, price: "1500" },
      { priceListId: RETAIL, unitId: CARTON, price: "34000" },
      { priceListId: WHOLE, unitId: PIECE, price: "1400" },
    ]);
  });

  it("edit: a currency change always sends prices (possibly none), as the RPC requires", () => {
    const orig = formFromDetail(DETAIL);
    const f = formFromDetail(DETAIL);
    f.priceCurrency = "USD";
    for (const k of Object.keys(f.prices)) f.prices[k] = "";
    expect(buildItemInput(C, f, orig).prices).toEqual([]);
  });

  it("a removed unit is simply absent from units (the RPC treats units as the full set)", () => {
    const orig = formFromDetail(DETAIL);
    const f = formFromDetail(DETAIL);
    f.units = f.units.slice(0, 1);
    expect(buildItemInput(C, f, orig).units).toHaveLength(1);
  });
});

describe("form helpers", () => {
  it("formFromDetail trims numeric noise (24.000000 -> 24, 1500.0000 -> 1500)", () => {
    const f = formFromDetail(DETAIL);
    expect(f.units[1].factor).toBe("24");
    expect(f.prices[priceKey(RETAIL, PIECE)]).toBe("1500");
    expect(f.minStock).toBe("5");
  });
  it("setBaseUnit replaces row 0's unit and drops a duplicate extra row of that unit", () => {
    const f = formFromDetail(DETAIL);
    const g = setBaseUnit(f, CARTON);
    expect(g.baseUnitId).toBe(CARTON);
    expect(g.units.map((u) => u.unitId)).toEqual([CARTON]);
  });
});
