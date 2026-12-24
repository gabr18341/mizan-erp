import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { startUnit } from "@/lib/inventory/start-unit";
import type { LookupItem, LookupUnit } from "@/types/inventory";
import { belowMinimum } from "../components/min-price";
import { changeUnit, pickedLine, repriceLines, saleFigures } from "../components/sale-lines-model";
import type { SaleLine } from "../components/sale-lines-model";
import { salesErrorsOf } from "../components/sales-errors";

const unit = (id: string, factor: string, amount: string, min: string | null, cur: "SDG" | "USD" = "SDG", native = amount): LookupUnit => ({
  itemUnitId: `iu-${id}`, unitId: id, nameAr: id, factor, barcodes: [], price: { amount, native, currency: cur, source: "list" }, minPrice: min === null ? null : { amount: min, native: min, currency: cur },
});
const item = (over: Partial<LookupItem> = {}): LookupItem => ({
  id: "a", code: "A", nameAr: "سكر", nameEn: null, kind: "stock", priceCurrency: "SDG", isWeighed: false, scaleCode: null, match: "name", matchedItemUnitId: "iu-حبة",
  units: [unit("حبة", "1", "40", "35"), unit("كرتونة", "12", "480", "420")], ...over,
});
const SDG = { currency: "SDG" as const, rate: null };
const line = (over: Partial<SaleLine> = {}): SaleLine => ({ ...pickedLine(item(), SDG)!, key: "k", qty: "2", ...over });
const low = (ls: SaleLine[], discount = "") => belowMinimum(ls, saleFigures(ls, { discount }));

describe("the unit a line starts in", () => {
  it("a barcode's own unit; else the default of the sale or of the purchase; else the base unit", () => {
    const it0 = item({ saleUnitId: "كرتونة", purchaseUnitId: null });
    expect(startUnit(it0, "sale")?.unitId).toBe("كرتونة");
    expect(startUnit(it0, "purchase")?.unitId).toBe("حبة");
    expect(startUnit({ ...it0, match: "barcode" }, "sale")?.unitId).toBe("حبة");
    expect(startUnit({ ...it0, match: "code" }, "sale")?.unitId).toBe("كرتونة");
    expect(startUnit(item(), "sale")?.unitId).toBe("حبة");
    expect(startUnit({ ...it0, saleUnitId: "gone" }, "sale")?.unitId).toBe("حبة");
    expect(startUnit(item({ units: [] }), "sale")).toBeUndefined();
  });
  it("the line may change to another of its units, with that unit's price and lowest price", () => {
    const l = changeUnit(line(), "iu-كرتونة");
    expect([l.itemUnitId, l.unitName, l.price, l.min]).toEqual(["iu-كرتونة", "كرتونة", "480", "420"]);
    expect(changeUnit(l, "iu-x")).toBe(l);
    expect(pickedLine(item({ units: [unit("حبة", "1", "40", null)] }), SDG)).not.toHaveProperty("units");
  });
});

describe("a line under its item's lowest price (the server's comparison)", () => {
  it("at it nothing is said; a cent under it is", () => {
    expect(low([line({ price: "35" })])).toEqual([]);
    expect(low([line({ price: "34.99" })])).toEqual([{ key: "k", name: "سكر", unitName: "حبة", net: "34.99", min: "35" }]);
  });
  it("after the line's share of the invoice discount", () => {
    expect(low([line()], "10")).toEqual([]); // (80 - 10) / 2 = 35
    expect(low([line()], "11").map((x) => x.net)).toEqual(["34.50"]);
  });
  it("a tax on top does not lift a low price, a tax inside is part of the price", () => {
    const ls = [line({ price: "34", taxId: "t" })];
    expect(belowMinimum(ls, saleFigures(ls, { taxes: { t: { rate: "15", inclusive: false, active: true } } }))).toHaveLength(1);
    const at = [line({ price: "35", taxId: "t" })];
    expect(belowMinimum(at, saleFigures(at, { taxes: { t: { rate: "15", inclusive: true, active: true } } }))).toEqual([]);
  });
  it("no lowest price, no quantity or no price: not asked about", () => {
    expect(low([line({ min: undefined, price: "1" }), line({ qty: "" }), line({ price: null }), line({ qty: "0", price: "1" })])).toEqual([]);
  });
  it("a dollar invoice divides a pound item's lowest price by the rate, as its price", () => {
    const l = pickedLine(item({ units: [unit("حبة", "1", "5300", "2650")] }), { currency: "USD", rate: "2650" })!;
    expect([l.price, l.min]).toEqual(["2.00", "1.00"]);
  });
  it("priced again from another list, the lowest price comes again with it", () => {
    const l = line({ min: "1" });
    const { apply } = repriceLines([l], new Map([["a", item()]]), SDG);
    expect(apply([l])[0].min).toBe("35");
    expect(repriceLines([l], new Map([["a", item({ units: [unit("حبة", "1", "40", null)] })]]), SDG).apply([l])[0].min).toBeUndefined();
  });
});

describe("the refusal names the item, its net price and its lowest one", () => {
  const tr = (ns: string): ErrorsTranslator => {
    const get = (k: string) => `${ns}.${k}`.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown> | undefined)?.[x], ar);
    return Object.assign((k: string, v: Record<string, string | number> = {}) => String(get(k)).replace(/\{(\w+)\}/g, (_, x: string) => String(v[x])), { has: (k: string) => typeof get(k) === "string" });
  };
  const said = (detail: object) => salesErrorsOf(tr("sales.errors"), tr("errors"), { ok: false, code: "APPROVAL_REQUIRED", detail }, { itemName: (id) => (id === "a" ? "سكر" : undefined) }).form!;
  const lines = [{ line: 1, item_id: "a", min_price: 35, net_price: 30, short: 10 }];
  it("alone", () => {
    expect(said({ reason: "min_price", min_price_lines: lines })).toMatch(/«سكر».*30.*35.*موافقة مدير/);
    expect(said({ reason: "min_price", min_price_lines: [{ ...lines[0], line: 4, item_id: "x" }] })).toMatch(/السطر 4/);
  });
  it("beside a discount over the branch's limit: both in one sentence", () => {
    const s = said({ reason: "discount", effective_pct: 25, max_discount_pct: 10, min_price_lines: lines });
    expect(s).toMatch(/25/);
    expect(s).toMatch(/«سكر»/);
    expect(said({ reason: "discount", effective_pct: 25, max_discount_pct: 10 })).not.toMatch(/أدنى/);
  });
});
