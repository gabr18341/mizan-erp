import { describe, expect, it } from "vitest";
import type { ItemDetail } from "@/types/inventory";
import {
  buildItemInput, emptyForm, formFromDetail, fractionalFactorKeys, priceErrorKeys, priceKey, pricesEditable, setBaseUnit, unitFactorProblems,
} from "../components/item-form-model";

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
});

describe("changing the base unit (I-1): every unit row keeps its own barcodes and prices", () => {
  it("sugar: piece -> carton keeps the piece barcode on the piece row and the carton barcodes on the carton row", () => {
    const g = setBaseUnit(formFromDetail(DETAIL), CARTON);
    expect(g.baseUnitId).toBe(CARTON);
    expect(g.units[0]).toMatchObject({ unitId: CARTON, factor: "1", barcodes: ["222", "333"], itemUnitId: "u2" });
    expect(g.units[1]).toMatchObject({ unitId: PIECE, barcodes: ["111"], itemUnitId: "u1" });
    expect(g.units).toHaveLength(2);
  });

  it("prices stay with their unit (nothing is moved or dropped)", () => {
    const f = formFromDetail(DETAIL);
    const g = setBaseUnit(f, CARTON);
    expect(g.prices).toEqual(f.prices);
  });

  it("the old base becomes an ordinary unit whose factor is blank, and the form is blocked until it is given", () => {
    const g = setBaseUnit(formFromDetail(DETAIL), CARTON);
    expect(g.units[1].factor).toBe("");
    expect(unitFactorProblems(g)).toEqual([g.units[1].key]);
    g.units[1].factor = "0.5";
    expect(unitFactorProblems(g)).toEqual([]);
  });

  it("a factor is suggested (never applied) only when the division is exact", () => {
    const exact = formFromDetail({ ...DETAIL, units: [DETAIL.units[0], { ...DETAIL.units[1], factor: "4.000000" }] });
    expect(setBaseUnit(exact, CARTON).units[1]).toMatchObject({ factor: "", suggested: "0.25" });
    const inexact = setBaseUnit(formFromDetail(DETAIL), CARTON);
    expect(inexact.units[1].suggested).toBeUndefined();
  });

  it("a third unit is re-asked too: its factor was relative to the old base", () => {
    const sack = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
    const d = { ...DETAIL, units: [...DETAIL.units, { itemUnitId: "u3", unitId: sack, factor: "48.000000", barcodes: ["444"] }] };
    const g = setBaseUnit(formFromDetail(d), CARTON);
    const third = g.units.find((u) => u.unitId === sack)!;
    expect(third).toMatchObject({ factor: "", suggested: "2", barcodes: ["444"] });
    expect(unitFactorProblems(g)).toHaveLength(2);
  });

  it("a unit the item does not have yet becomes a fresh base row; the old base keeps its barcodes and prices", () => {
    const litre = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9";
    const f = formFromDetail({ ...DETAIL, units: [DETAIL.units[0]], prices: [DETAIL.prices[0]] });
    const g = setBaseUnit(f, litre);
    expect(g.units[0]).toMatchObject({ unitId: litre, factor: "1", barcodes: [] });
    expect(g.units[0].itemUnitId).toBeUndefined();
    expect(g.units[1]).toMatchObject({ unitId: PIECE, barcodes: ["111"], factor: "" });
    expect(g.prices[priceKey(RETAIL, PIECE)]).toBe("1500");
  });

  it("choosing the current base again changes nothing", () => {
    const f = formFromDetail(DETAIL);
    expect(setBaseUnit(f, PIECE)).toEqual(f);
  });

  it("the payload after the switch sends each barcode with its own unit", () => {
    const f = formFromDetail(DETAIL);
    const g = setBaseUnit(f, CARTON);
    g.units[1].factor = "0.5";
    const i = buildItemInput(C, g, f);
    expect(i.baseUnitId).toBe(CARTON);
    expect(i.units).toEqual([{ unitId: CARTON, factor: "1", barcodes: ["222", "333"] }, { unitId: PIECE, factor: "0.5", barcodes: ["111"] }]);
  });
});

describe("price cells and who may edit them", () => {
  it("a price error index maps to the (list, unit) cell it came from, in payload order", () => {
    const f = formFromDetail(DETAIL);
    f.prices[priceKey(WHOLE, PIECE)] = "1300";
    // payload order: list by list (RETAIL: piece, carton; WHOLE: piece)
    expect([...priceErrorKeys(f, { "prices[1].price": "x", "prices[2].price": "y", code: "z" })].sort())
      .toEqual([priceKey(RETAIL, CARTON), priceKey(WHOLE, PIECE)].sort());
    expect([...priceErrorKeys(f, {})]).toEqual([]);
  });

  it("prices are editable only with both items.manage and prices.manage (item_upsert needs both to write them)", () => {
    expect(pricesEditable(true, true)).toBe(true);
    expect(pricesEditable(true, false)).toBe(false);
    expect(pricesEditable(false, true)).toBe(false);
    expect(pricesEditable(false, false)).toBe(false);
  });
});

describe("switching the base unit back restores the saved factors (m-16)", () => {
  it("piece -> carton -> piece gives the original factor of the carton again", () => {
    const original = formFromDetail(DETAIL);
    const g = setBaseUnit(setBaseUnit(original, CARTON, original), original.baseUnitId, original);
    expect(g.baseUnitId).toBe(original.baseUnitId);
    const carton = g.units.find((u) => u.unitId === CARTON)!;
    const was = original.units.find((u) => u.unitId === CARTON)!;
    expect(carton.factor).toBe(was.factor);
    expect(unitFactorProblems(g)).toEqual([]);
  });
});

describe("fractionalFactorKeys (R52): a fractional factor needs a base unit that takes fractions", () => {
  const units = [{ id: PIECE, allowsFractions: false }, { id: CARTON, allowsFractions: false }];
  it("names the units with a non-integer factor on a whole-only base, as typed (Arabic digits too)", () => {
    const f = formFromDetail(DETAIL);
    expect(fractionalFactorKeys(f, units)).toEqual([]);
    const g = { ...f, units: f.units.map((u, i) => (i === 1 ? { ...u, factor: "٠٫٥" } : u)) };
    expect(fractionalFactorKeys(g, units)).toEqual([g.units[1].key]);
    // an empty or unparsable factor is another check's business
    expect(fractionalFactorKeys({ ...f, units: f.units.map((u, i) => (i === 1 ? { ...u, factor: "" } : u)) }, units)).toEqual([]);
  });
  it("says nothing when the base unit takes fractions (or is unknown)", () => {
    const g = { ...formFromDetail(DETAIL), units: formFromDetail(DETAIL).units.map((u, i) => (i === 1 ? { ...u, factor: "0.5" } : u)) };
    expect(fractionalFactorKeys(g, [{ id: PIECE, allowsFractions: true }])).toEqual([]);
    expect(fractionalFactorKeys(g, [])).toEqual([]);
  });
});
