import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { catalogCards, catalogIndex, categoryChips, cartQtyByUnit, filterCards, matchRank, outOfStock, searchCards, searchKey } from "../catalog";
import type { CatalogCard } from "../catalog";
import { createPosClient, PosError } from "../client-service";
import type { LocalItem, PosBootstrap, ServerCategory, ServerItem } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const barcode = (i: ServerItem) => i.units[0].barcodes[0];
const CARTON = "00000000-0000-4000-8000-000000000301";

/** an item the shop sells without any barcode */
const NO_BC: ServerItem = { ...ITEMS.b, id: "00000000-0000-4000-8000-000000000150", code: "N1", name_ar: "خبز بلدي",
  units: [{ ...ITEMS.b.units[0], id: "00000000-0000-4000-8000-000000000250", barcodes: [], prices: [{ price_list_id: IDS.list, price: "500" }] }] };
/** pieces and a carton of 12, the carton with its own price and no barcode */
const MULTI: ServerItem = { ...ITEMS.a, id: "00000000-0000-4000-8000-000000000151", code: "M1", name_ar: "زيت صباح 1 لتر",
  units: [
    { id: "00000000-0000-4000-8000-000000000251", unit_id: IDS.unit, factor: 1, barcodes: ["6200000000151"], prices: [{ price_list_id: IDS.list, price: "4000" }] },
    { id: "00000000-0000-4000-8000-000000000252", unit_id: CARTON, factor: 12, barcodes: [], prices: [{ price_list_id: IDS.list, price: "45000" }] },
  ] };
const NO_PRICE: ServerItem = { ...NO_BC, id: "00000000-0000-4000-8000-000000000152", code: "P1", name_ar: "صنف بلا سعر",
  units: [{ ...NO_BC.units[0], id: "00000000-0000-4000-8000-000000000253", prices: [] }] };
const INACTIVE: ServerItem = { ...NO_BC, id: "00000000-0000-4000-8000-000000000153", code: "X1", is_active: false,
  units: [{ ...NO_BC.units[0], id: "00000000-0000-4000-8000-000000000254" }] };

async function client(over: Partial<PosBootstrap> = {}) {
  const db = await freshDb({
    items: [...Object.values(ITEMS), NO_BC, MULTI, NO_PRICE, INACTIVE],
    units: [...bootstrap().units, { id: CARTON, name_ar: "كرتونة", name_en: null, is_active: true, allows_fractions: false }],
    ...over,
  });
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print: vi.fn() });
  await pos.openShift("0");
  return { db, pos };
}

describe("addItem: selling without a scanner, with exactly the barcode's rules", () => {
  it("adds an item that has no barcode, priced from the price list; a second tap adds one more to the same line", async () => {
    const { pos } = await client();
    const first = await pos.addItem(NO_BC.id);
    expect(first).toMatchObject({ item_id: NO_BC.id, item_unit_id: NO_BC.units[0].id, qty: "1", unit_price: "500.00", list_price: "500.00", needs_price: false });
    await pos.addItem(NO_BC.id);
    expect(pos.lines()).toHaveLength(1);
    expect(pos.lines()[0].qty).toBe("2");
  });

  it("the same line as a scan of the same unit: a card tap and a barcode count together", async () => {
    const { pos } = await client();
    const viaCard = await pos.addItem(ITEMS.a.id, ITEMS.a.units[0].id);
    const viaScan = await pos.addByBarcode(barcode(ITEMS.a));
    expect(viaScan?.id).toBe(viaCard?.id);
    expect(pos.lines()).toHaveLength(1);
    expect(pos.lines()[0].qty).toBe("2");
    // and the line the scan made is the one a card would make (same fields but the id)
    const { pos: other } = await client();
    const scanned = await other.addByBarcode(barcode(ITEMS.a));
    const { pos: third } = await client();
    const tapped = await third.addItem(ITEMS.a.id);
    expect({ ...tapped, id: "" }).toEqual({ ...scanned, id: "" });
  });

  it("another unit of the item: its own line and its own price; no unit = the base unit", async () => {
    const { pos } = await client();
    expect(await pos.addItem(MULTI.id)).toMatchObject({ item_unit_id: MULTI.units[0].id, unit_price: "4000.00" });
    const carton = await pos.addItem(MULTI.id, MULTI.units[1].id);
    expect(carton).toMatchObject({ item_unit_id: MULTI.units[1].id, unit_price: "45000.00", fraction: { isBase: false, factor: "12", unitAllows: false } });
    expect(pos.lines()).toHaveLength(2);
    // a whole-only carton refuses half a carton, as for a scanned line
    expect(() => pos.setQty(carton!.id, "0.5")).toThrow(PosError);
  });

  it("a weighed item: a new line each time (each weighing is its own line), fractions of a kilo allowed", async () => {
    const { pos } = await client();
    const one = await pos.addItem(ITEMS.weighed.id);
    await pos.addItem(ITEMS.weighed.id);
    expect(pos.lines()).toHaveLength(2);
    expect(one).toMatchObject({ is_weighed: true, weight_from_barcode: false, needs_weight: true, fraction: { weighedBase: true } });
    pos.setQty(one!.id, "1.250");
    expect(pos.lines()[0].qty).toBe("1.250");
  });

  it("no price on the device: the line asks for one (needs_price), as a scan would, for a cashier who may type a price", async () => {
    const { pos } = await client({ users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "pos.price.override" as const] } : u)) });
    expect(await pos.addItem(NO_PRICE.id)).toMatchObject({ needs_price: true, unit_price: "0.00", list_price: null });
    // owner decision 2026-12-17: refused for a cashier who may not
    const { pos: plain } = await client();
    await expect(plain.addItem(NO_PRICE.id)).rejects.toMatchObject({ code: "NO_PRICE", detail: NO_PRICE.name_ar });
  });

  it("a USD item at the cached rate and the rounding step", async () => {
    const { pos } = await client();
    expect((await pos.addItem(ITEMS.usd.id))?.unit_price).toBe("5300.00");
  });

  it("a discounted line is not merged into: the next tap opens a new line", async () => {
    const { pos } = await client({ users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "sales.discount.approve"] } : u)) });
    const l = await pos.addItem(ITEMS.a.id);
    expect((await pos.applyDiscount(l!.id, "5")).ok).toBe(true);
    await pos.addItem(ITEMS.a.id);
    expect(pos.lines()).toHaveLength(2);
  });

  it("two quick taps (or a tap and a scan) at once: one line of two, never two lines of one", async () => {
    const { pos } = await client();
    await Promise.all([pos.addItem(NO_BC.id), pos.addItem(NO_BC.id), pos.addItem(ITEMS.a.id), pos.addByBarcode(barcode(ITEMS.a))]);
    expect(pos.lines().map((l) => [l.item_id, l.qty])).toEqual([[NO_BC.id, "2"], [ITEMS.a.id, "2"]]);
  });

  it("null for an unknown or inactive item, or a unit of another item", async () => {
    const { pos } = await client();
    expect(await pos.addItem("00000000-0000-4000-8000-000000000999")).toBeNull();
    expect(await pos.addItem(INACTIVE.id)).toBeNull();
    expect(await pos.addItem(ITEMS.a.id, ITEMS.b.units[0].id)).toBeNull();
    expect(pos.lines()).toHaveLength(0);
  });

  it("catalogPrices: what a line would cost now, per unit, without fixing the cart's rate", async () => {
    const { pos } = await client();
    const items = [NO_BC, MULTI, NO_PRICE, ITEMS.usd].map((i) => ({ ...i, units: i.units.map((u) => ({ id: u.id, unit_id: u.unit_id, factor: String(u.factor) })) })) as LocalItem[];
    const p = await pos.catalogPrices(items);
    expect(p).toEqual({
      [NO_BC.units[0].id]: "500.00", [MULTI.units[0].id]: "4000.00", [MULTI.units[1].id]: "45000.00", [NO_PRICE.units[0].id]: null,
      [ITEMS.usd.units[0].id]: "5300.00",
    });
    // the till's quote matches the line it then makes
    expect((await pos.addItem(MULTI.id, MULTI.units[1].id))?.unit_price).toBe(p[MULTI.units[1].id]);
  });
});

describe("review M2: a weighed item from a card waits for its weight", () => {
  it("the line is marked; checkout refuses it (WEIGHT_REQUIRED) until a weight is typed, then sells it at that weight", async () => {
    const { pos } = await client();
    const w = await pos.addItem(ITEMS.weighed.id);
    expect(pos.lines()[0].needs_weight).toBe(true);
    await expect(pos.checkout([{ method: "cash", amount: "100000", currency: "SDG" }])).rejects.toMatchObject({ code: "WEIGHT_REQUIRED" });
    expect(pos.lines()).toHaveLength(1); // nothing sold, the cart kept
    pos.setQty(w!.id, "0.750");
    expect(pos.lines()[0].needs_weight).toBe(false);
    const total = pos.totals().total;
    const inv = await pos.checkout([{ method: "cash", amount: total, currency: "SDG" }]);
    expect(inv.lines.map((l) => l.qty)).toEqual(["0.750"]);
  });

  it("a weight of exactly 1 typed still counts as the weight", async () => {
    const { pos } = await client();
    const w = await pos.addItem(ITEMS.weighed.id);
    pos.setQty(w!.id, "1");
    expect(pos.lines()[0].needs_weight).toBe(false);
  });

  it("a scale label (weight in the barcode) is unaffected; a piece item is never marked", async () => {
    const { pos } = await client();
    // 20 | 00123 | 01250 | check: 1.250 kg of the weighed item, the weight from the label
    expect(await pos.addByBarcode("2000123012506")).toMatchObject({ item_id: ITEMS.weighed.id, qty: "1.250", weight_from_barcode: true });
    expect((await pos.addItem(ITEMS.a.id))?.needs_weight).toBeFalsy();
    expect((await pos.addItem(MULTI.id, MULTI.units[1].id))?.needs_weight).toBeFalsy();
    expect(pos.lines().some((l) => l.needs_weight)).toBe(false);
  });

  it("a held cart keeps the mark; an older held line without it reads as weighed already", async () => {
    const { db, pos } = await client();
    await pos.addItem(ITEMS.weighed.id);
    const id = await pos.hold();
    await pos.resume(id);
    expect(pos.lines()[0].needs_weight).toBe(true);
    const old = await pos.hold();
    const row = (await db.held.get(old))!;
    const cart = row.cart as { lines: Record<string, unknown>[] };
    delete cart.lines[0].needs_weight;
    await db.held.put(row);
    await pos.resume(old);
    expect(pos.lines()[0].needs_weight).toBeUndefined();
  });
});

describe("removeLine / restoreLine: the undo after a removal", () => {
  it("puts the line back where it was, with its quantity, price and discount", async () => {
    const { pos } = await client({ users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "sales.discount.approve", "pos.price.override"] } : u)) });
    await pos.addItem(ITEMS.a.id);
    const mid = await pos.addItem(NO_PRICE.id);
    await pos.addItem(ITEMS.b.id);
    await pos.setPrice(mid!.id, "750");
    pos.setQty(mid!.id, "3");
    expect((await pos.applyDiscount(mid!.id, "5")).ok).toBe(true);
    const before = pos.lines();
    const totals = pos.totals().total;
    const removed = pos.removeLine(mid!.id);
    expect(removed).not.toBeNull();
    expect(pos.lines().map((l) => l.id)).toEqual([before[0].id, before[2].id]);
    expect(await pos.restoreLine(removed!)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines()).toEqual(before);
    expect(pos.totals().total).toBe(totals);
    // twice: refused, nothing doubled
    expect(await pos.restoreLine(removed!)).toEqual({ ok: false, reason: "present" });
    expect(pos.lines()).toHaveLength(3);
  });

  it("an unknown line: null", async () => {
    const { pos } = await client();
    expect(pos.removeLine("nope")).toBeNull();
  });

  it("a dollar line at its list price comes back priced as a new line would be: at the cart's rate", async () => {
    const { db, pos } = await client();
    const u = await pos.addItem(ITEMS.usd.id);
    const removed = pos.removeLine(u!.id)!;
    expect(removed.rate).toBe("2650");
    expect(pos.rate()).toBeNull(); // no dollar line left: the cart has no rate
    // the cached rate moves meanwhile: a new line would be priced at 3000, and so is the restored one
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T08:30:00Z" });
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true });
    expect(pos.lines()[0].unit_price).toBe("6000.00");
    expect(pos.rate()).toBe("3000");
  });

  it("while other dollar lines keep the cart's rate, the restored line takes that rate", async () => {
    const { db, pos } = await client();
    const keep = await pos.addItem(ITEMS.usd.id);
    pos.setQty(keep!.id, "2");
    expect((await pos.applyDiscount(keep!.id, "5")).ok).toBe(true); // a discounted line: never merged into
    const u = await pos.addItem(ITEMS.usd.id);
    const removed = pos.removeLine(u!.id)!;
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T08:30:00Z" });
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines().map((l) => l.unit_price)).toEqual(["5300.00", "5300.00"]);
  });

  it("a dollar line with a typed price is refused (reason rate) when the cart now uses another dollar rate", async () => {
    const usdNoPrice: ServerItem = { ...ITEMS.usd, id: "00000000-0000-4000-8000-000000000160", code: "U9",
      units: [{ ...ITEMS.usd.units[0], id: "00000000-0000-4000-8000-000000000260", barcodes: [], prices: [] }] };
    const { db, pos } = await client({ items: [...Object.values(ITEMS), usdNoPrice],
      users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "pos.price.override"] } : u)) });
    const listed = await pos.addItem(ITEMS.usd.id); // the cart's rate: 2650
    const typed = await pos.addItem(usdNoPrice.id);
    await pos.setPrice(typed!.id, "7000");
    const removed = pos.removeLine(typed!.id)!;
    pos.removeLine(listed!.id); // no dollar line left
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T08:30:00Z" });
    await pos.addItem(ITEMS.usd.id); // the cart's rate is now 3000
    expect(await pos.restoreLine(removed)).toEqual({ ok: false, reason: "rate" });
    expect(pos.lines()).toHaveLength(1);
  });

  it("into an identical line added since: one line, the quantities together (addUnit's rule)", async () => {
    const { pos } = await client();
    const first = await pos.addItem(NO_BC.id);
    pos.setQty(first!.id, "3");
    const removed = pos.removeLine(first!.id)!;
    await pos.addItem(NO_BC.id);
    const r = await pos.restoreLine(removed);
    expect(r).toMatchObject({ ok: true, merged: true });
    expect(pos.lines().map((l) => [l.item_id, l.qty])).toEqual([[NO_BC.id, "4"]]);
  });

  // review I1: a merge never loses a price the cashier typed
  const override = (): Partial<PosBootstrap> => ({ users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "pos.price.override" as const] } : u)) });

  it("a removed line with a typed price is not merged into a list-priced line added since: it comes back at its place, its price kept", async () => {
    const { pos } = await client(override());
    await pos.addItem(ITEMS.a.id);
    const typed = await pos.addItem(NO_BC.id);
    await pos.setPrice(typed!.id, "700");
    pos.setQty(typed!.id, "2");
    const removed = pos.removeLine(typed!.id)!;
    expect(removed.index).toBe(1);
    await pos.addItem(NO_BC.id); // list price 500, at the end
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines().map((l) => [l.item_id, l.qty])).toEqual([[ITEMS.a.id, "1"], [NO_BC.id, "2"], [NO_BC.id, "1"]]);
    expect(pos.lines().slice(1).map((l) => [l.unit_price, l.list_price])).toEqual([["700.00", "500.00"], ["500.00", "500.00"]]);
  });

  it("a list-priced removed line is not merged into a line added since whose price was typed: the typed price stays", async () => {
    const { pos } = await client(override());
    const listed = await pos.addItem(NO_BC.id);
    pos.setQty(listed!.id, "3");
    const removed = pos.removeLine(listed!.id)!;
    const again = await pos.addItem(NO_BC.id);
    await pos.setPrice(again!.id, "450");
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines().map((l) => [l.qty, l.unit_price, l.list_price])).toEqual([["3", "500.00", "500.00"], ["1", "450.00", "500.00"]]);
  });

  it("a line still waiting for a price is never merged, either way", async () => {
    const { pos } = await client(override());
    const waiting = await pos.addItem(NO_PRICE.id);
    const removed = pos.removeLine(waiting!.id)!;
    await pos.addItem(NO_PRICE.id);
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines()).toHaveLength(2);
    expect(pos.lines().every((l) => l.needs_price)).toBe(true);
  });

  it("a weighed line is never merged: it comes back as its own line", async () => {
    const { pos } = await client();
    const w = await pos.addItem(ITEMS.weighed.id);
    const removed = pos.removeLine(w!.id)!;
    await pos.addItem(ITEMS.weighed.id);
    expect(await pos.restoreLine(removed)).toMatchObject({ ok: true, merged: false });
    expect(pos.lines()).toHaveLength(2);
  });

  it("a line at its list price is priced again when the list changed meanwhile", async () => {
    const { db, pos } = await client();
    const l = await pos.addItem(NO_BC.id);
    const removed = pos.removeLine(l!.id)!;
    await db.prices.put({ item_id: NO_BC.id, item_unit_id: NO_BC.units[0].id, price_list_id: IDS.list, price: "650" });
    await pos.restoreLine(removed);
    expect(pos.lines()[0]).toMatchObject({ unit_price: "650.00", list_price: "650.00" });
  });
});

describe("the cart's queue: hold, resume, clear and checkout wait for a tap still being looked up", () => {
  it("hold right after a tap: the line goes with the held cart, the new cart is empty", async () => {
    const { db, pos } = await client();
    const tap = pos.addItem(NO_BC.id); // not awaited: still reading IndexedDB
    const held = pos.hold();
    await Promise.all([tap, held]);
    expect(pos.lines()).toHaveLength(0);
    const parked = await db.held.get(await held);
    expect((parked!.cart as { lines: { item_id: string }[] }).lines.map((x) => x.item_id)).toEqual([NO_BC.id]);
  });

  it("clear right after a tap empties the cart with that line; resume with holdCurrent parks the cart first", async () => {
    const { db, pos } = await client();
    void pos.addItem(NO_BC.id);
    await pos.clear();
    expect(pos.lines()).toHaveLength(0);
    await pos.addItem(ITEMS.a.id);
    const id = await pos.hold();
    void pos.addItem(NO_BC.id);
    await pos.resume(id, { holdCurrent: true });
    expect(pos.lines().map((l) => l.item_id)).toEqual([ITEMS.a.id]);
    expect(await db.held.count()).toBe(1); // the bread's cart, parked
  });

  it("checkout right after a tap sells the tapped line too", async () => {
    const { pos } = await client();
    await pos.addItem(NO_BC.id);
    void pos.addItem(NO_BC.id);
    const inv = await pos.checkout([{ method: "cash", amount: "1000", currency: "SDG" }]);
    expect(inv.lines.map((l) => l.qty)).toEqual(["2"]);
  });
});

describe("a quantity: at most 6 whole digits", () => {
  it("a barcode scanned into a quantity field is refused with its own reason (QTY_TOO_LARGE, review M8); 999999 and decimals still pass", async () => {
    const { pos } = await client();
    const l = await pos.addItem(ITEMS.weighed.id);
    expect(() => pos.setQty(l!.id, "6251000000059")).toThrow(expect.objectContaining({ code: "QTY_TOO_LARGE" }));
    expect(() => pos.setQty(l!.id, "1234567")).toThrow(expect.objectContaining({ code: "QTY_TOO_LARGE" }));
    expect(() => pos.setQty(l!.id, "1234567.5")).toThrow(expect.objectContaining({ code: "QTY_TOO_LARGE" }));
    expect(() => pos.setQty(l!.id, "abc")).toThrow(expect.objectContaining({ code: "INVALID_AMOUNT" }));
    expect(() => pos.setQty(l!.id, "0")).toThrow(expect.objectContaining({ code: "INVALID_AMOUNT" }));
    pos.setQty(l!.id, "999999");
    pos.setQty(l!.id, "1.250");
    expect(pos.lines()[0].qty).toBe("1.250");
  });
});

// ---------------------------------------------------------------- the product browser's pure rules
const local = (i: ServerItem, category_id: string | null = null): LocalItem =>
  ({ ...i, category_id, units: i.units.map((u) => ({ id: u.id, unit_id: u.unit_id, factor: String(u.factor) })) }) as LocalItem;
const CATS: ServerCategory[] = [
  { id: "c-food", name_ar: "مواد غذائية", name_en: "Food", parent_id: null },
  { id: "c-grain", name_ar: "حبوب", name_en: null, parent_id: "c-food" },
  { id: "c-drinks", name_ar: "مشروبات", name_en: null, parent_id: null },
  { id: "c-empty", name_ar: "منظفات", name_en: null, parent_id: null },
];
const RICE = local({ ...NO_BC, id: "rice", code: "R100", name_ar: "أرز بسمتي", name_en: "Basmati rice" }, "c-grain");
const SUGAR = local({ ...NO_BC, id: "sugar", code: "S200", name_ar: "سكر كنانة", name_en: "Kenana sugar" }, "c-food");
const TEA = local({ ...NO_BC, id: "tea", code: "T300", name_ar: "شاي الغزالتين", name_en: null }, "c-drinks");
const OIL = local({ ...MULTI, id: "oil" }, null);
const OLD = local({ ...INACTIVE, id: "old", code: "Z1", name_ar: "صنف موقوف" }, "c-empty");
const ALL = [RICE, SUGAR, TEA, OIL, OLD];
const names = (cards: CatalogCard[]) => cards.map((c) => c.item.id);

describe("catalog: search and filter chips", () => {
  it("searchKey: Arabic digits, alef forms, taa marbuta, alef maqsura, harakat and tatweel", () => {
    expect(searchKey("  زيت ١ لتر ")).toBe("زيت 1 لتر");
    expect(searchKey("أرز")).toBe(searchKey("ارز"));
    expect(searchKey("إبريق آلي")).toBe("ابريق الي");
    expect(searchKey("مكرونة")).toBe(searchKey("مكرونه"));
    expect(searchKey("مستشفى")).toBe(searchKey("مستشفي"));
    expect(searchKey("سُكّر")).toBe("سكر");
    expect(searchKey("شـــاي")).toBe("شاي");
    expect(searchKey("RICE")).toBe("rice");
  });

  it("«الكل»: every active item once, in its base unit, by name; an inactive item never", () => {
    const cards = catalogCards({ items: ALL, quick: [], filter: { kind: "all" }, query: "" });
    expect(names(cards).sort()).toEqual(["oil", "rice", "sugar", "tea"]);
    expect(cards.find((c) => c.item.id === "oil")?.unitId).toBe(MULTI.units[0].id);
  });

  it("search by Arabic name (any alef), English name or code; every word must match", () => {
    const find = (query: string, locale = "ar") => names(catalogCards({ items: ALL, quick: [], filter: { kind: "all" }, query, locale }));
    expect(find("ارز")).toEqual(["rice"]);
    expect(find("basmati")).toEqual(["rice"]);
    expect(find("s200")).toEqual(["sugar"]);
    expect(find("زيت ١")).toEqual(["oil"]);
    expect(find("سكر شاي")).toEqual([]);
    expect(find("موقوف")).toEqual([]);
  });

  it("the exact code first, then a name or code that starts with the search, then the rest", () => {
    const a = local({ ...NO_BC, id: "a", code: "AB", name_ar: "صابون AB" });
    const b = local({ ...NO_BC, id: "b", code: "X9", name_ar: "AB شامبو" });
    const c = local({ ...NO_BC, id: "c", code: "Y1", name_ar: "مسحوق AB" });
    expect(names(catalogCards({ items: [c, b, a], quick: [], filter: { kind: "all" }, query: "ab" }))[0]).toBe("a");
    expect(matchRank({ key: "", item: b, unitId: "", label: null }, "ab")).toBe(1);
    expect(matchRank({ key: "", item: c, unitId: "", label: null }, "ab")).toBe(2);
    expect(matchRank({ key: "", item: c, unitId: "", label: null }, "zz")).toBeNull();
  });

  it("«المفضلة»: the quick buttons in their order, in their unit, with their label; a button of an inactive item is left out", () => {
    const quick = [
      { id: "q2", item_id: "oil", item_unit_id: MULTI.units[1].id, label: "كرتونة زيت", position: 2 },
      { id: "q1", item_id: "tea", item_unit_id: null, label: null, position: 1 },
      { id: "q3", item_id: "old", item_unit_id: null, label: "قديم", position: 3 },
    ];
    const cards = catalogCards({ items: ALL, quick, filter: { kind: "favourites" }, query: "" });
    expect(cards.map((c) => [c.item.id, c.unitId, c.label])).toEqual([["tea", TEA.units[0].id, null], ["oil", MULTI.units[1].id, "كرتونة زيت"]]);
    // the label is searchable
    expect(names(catalogCards({ items: ALL, quick, filter: { kind: "favourites" }, query: "كرتونه" }))).toEqual(["oil"]);
  });

  it("a category chip takes its whole branch; the chips are the top categories that hold an active item", () => {
    expect(names(catalogCards({ items: ALL, quick: [], categories: CATS, filter: { kind: "category", id: "c-food" }, query: "" })).sort()).toEqual(["rice", "sugar"]);
    expect(categoryChips(CATS, ALL).map((c) => c.id)).toEqual(["c-food", "c-drinks"]);
  });

  it("an older server sent no categories: no category chips, and the browser still works", () => {
    expect(categoryChips(undefined, ALL)).toEqual([]);
    expect(categoryChips(null, ALL)).toEqual([]);
    expect(names(catalogCards({ items: ALL, quick: [], categories: null, filter: { kind: "category", id: "c-food" }, query: "" }))).toEqual([]);
  });

  it("a cycle or a missing parent in the categories does not hang or lose the item", () => {
    const cyc: ServerCategory[] = [{ id: "x", name_ar: "س", name_en: null, parent_id: "y" }, { id: "y", name_ar: "ص", name_en: null, parent_id: "x" },
      { id: "orphan", name_ar: "ع", name_en: null, parent_id: "gone" }];
    const it1 = local({ ...NO_BC, id: "i1" }, "orphan");
    expect(categoryChips(cyc, [it1]).map((c) => c.id)).toEqual(["orphan"]);
  });

  it("the cart badge sums the lines of a unit; the stock hint marks a stock item at zero or below, never a service", () => {
    expect(cartQtyByUnit([{ item_unit_id: "u", qty: "2" }, { item_unit_id: "u", qty: "1.250" }, { item_unit_id: "v", qty: "1" }])).toEqual({ u: "3.25", v: "1" });
    const service = local({ ...NO_BC, id: "svc", kind: "service" });
    expect([...outOfStock([RICE, SUGAR, service], [{ item_id: "rice", qty: "0" }, { item_id: "sugar", qty: "4" }])].sort()).toEqual(["rice"]);
    expect([...outOfStock([RICE, TEA], [{ item_id: "sugar", qty: "4" }])].sort()).toEqual(["rice", "tea"]); // no row = none in the warehouse
    expect(outOfStock([RICE], []).size).toBe(0); // the device holds no stock rows at all: no hint
  });
});

describe("categories reach the device (meta), and an older payload leaves none", () => {
  it("bootstrap with categories / without", async () => {
    const { getMeta } = await import("../local-repository");
    const withCats = await freshDb({ categories: CATS });
    expect(await getMeta(withCats, "categories")).toEqual(CATS);
    const old = await freshDb();
    expect(await getMeta(old, "categories")).toBeNull();
  });
});

describe("a large catalogue", () => {
  const many: LocalItem[] = Array.from({ length: 5000 }, (_, n) => ({
    ...local(NO_BC), id: `item-${n}`, code: `K${String(n).padStart(5, "0")}`,
    name_ar: `${["أرز", "سكر", "زيت", "شاي", "عدس"][n % 5]} صنف رقم ${n}`, name_en: `Item ${n}`,
    units: [{ id: `unit-${n}`, unit_id: IDS.unit, factor: "1" }],
  }) as LocalItem);

  it("the search keys are computed once; a search over 5,000 items then takes well under 50ms", () => {
    const index = catalogIndex(many, "ar");
    const all = filterCards(index, { quick: [], filter: { kind: "all" } });
    expect(all).toHaveLength(5000);
    searchCards(all, "ارز", index); // warm up (the JIT)
    const times: number[] = [];
    let found = 0;
    for (const q of ["ارز ٤٢", "K01234", "صنف رقم 49", "item 4999", "زيت"]) {
      const t0 = performance.now();
      found += searchCards(all, q, index).length;
      times.push(performance.now() - t0);
    }
    times.sort((a, b) => a - b);
    expect(found).toBeGreaterThan(0);
    expect(times[2]).toBeLessThan(50); // the median: one slow run on a busy machine does not fail the test
  });

  it("ranks the exact code first and reports it (rank 0: the scanner may add it at once)", () => {
    const index = catalogIndex(many, "ar");
    const r = searchCards(filterCards(index, { quick: [], filter: { kind: "all" } }), "k01234", index);
    expect(r[0]).toMatchObject({ rank: 0, card: { item: { code: "K01234" } } });
    expect(r.slice(1).every((x) => x.rank > 0)).toBe(true);
  });
});
