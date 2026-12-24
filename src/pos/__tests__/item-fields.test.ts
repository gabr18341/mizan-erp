import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { catalogCards, categoryChips } from "../catalog";
import { createPosClient, PosError } from "../client-service";
import { pendingOutbox, saveDelta } from "../local-repository";
import type { PosBootstrap, PosDelta, PosInvoice, ServerItem } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// T009: the items' «for sale» flag, default sale unit and lowest price on the till, all from the device's own data (no network anywhere here).
const NOW = () => new Date("2026-12-06T09:00:00Z");
const CASH = (amount: string) => [{ method: "cash" as const, amount, currency: "SDG" as const }];
const CARTON = "00000000-0000-4000-8000-000000000301", CARTON_ROW = "00000000-0000-4000-8000-000000000291";
const withCarton = (i: ServerItem, over: Partial<ServerItem> = {}): ServerItem => ({ ...i, ...over,
  units: [...i.units, { id: CARTON_ROW, unit_id: CARTON, factor: 12, barcodes: ["777"], prices: [{ price_list_id: IDS.list, price: "55000" }] }] });
async function till(items: ServerItem[], over: Partial<PosBootstrap> = {}, who: { me: string; cashier: string } = { me: "u1", cashier: IDS.cashier }) {
  const db = await freshDb({ items, ...over }, who.me);
  const pos = createPosClient({ db, cashierMemberId: who.cashier, now: NOW, print: vi.fn() });
  await pos.openShift("0");
  return { db, pos };
}
const refusal = (p: Promise<unknown>) => p.then(() => null, (e: PosError) => [e.code, e.detail]);

describe("not for sale", () => {
  const items = [{ ...ITEMS.a, is_sellable: false, category_id: "c1" }, { ...ITEMS.b, is_sellable: true, category_id: "c2" }, { ...ITEMS.weighed, is_sellable: false }, ITEMS.taxed];
  it("no card, no quick button, no chip, no search; an older server says nothing: for sale", async () => {
    const { db } = await till(items);
    const local = await db.items.toArray();
    const quick = [{ id: "q", item_id: ITEMS.a.id, item_unit_id: null, label: null, position: 0 }, { id: "p", item_id: ITEMS.b.id, item_unit_id: null, label: null, position: 1 }];
    const codes = (filter: "all" | "favourites", query = "") => catalogCards({ items: local, quick, filter: { kind: filter }, query }).map((c) => c.item.code).sort();
    expect(codes("all")).toEqual(["B1", "T1"]);
    expect(codes("favourites")).toEqual(["B1"]);
    expect(codes("all", "A1")).toEqual([]);
    expect(categoryChips([{ id: "c1", name_ar: "أ", name_en: null, parent_id: null }, { id: "c2", name_ar: "ب", name_en: null, parent_id: null }], local).map((c) => c.id)).toEqual(["c2"]);
  });
  it("its barcode, its scale label and a direct add say why, and the cart stays as it was", async () => {
    const { pos } = await till(items);
    expect(await refusal(pos.addByBarcode(ITEMS.a.units[0].barcodes[0]))).toEqual(["NOT_FOR_SALE", ITEMS.a.name_ar]);
    expect(await refusal(pos.addByBarcode("2000123012506"))).toEqual(["NOT_FOR_SALE", ITEMS.weighed.name_ar]);
    expect(await refusal(pos.addItem(ITEMS.a.id))).toEqual(["NOT_FOR_SALE", ITEMS.a.name_ar]);
    expect(pos.lines()).toEqual([]);
  });
  it("a cart that already held it is still sold: the server takes it", async () => {
    const { db, pos } = await till([ITEMS.a]);
    await pos.addItem(ITEMS.a.id);
    const common = bootstrap();
    await saveDelta(db, { ...common, items: [{ ...ITEMS.a, is_sellable: false }], deleted_items: [], customers: [], issues: [] } as unknown as PosDelta);
    expect((await pos.checkout(CASH("5000"))).lines).toHaveLength(1);
  });
});

describe("the default sale unit", () => {
  it("a card and an add without a unit use it; a barcode keeps its own; one the item no longer has: the base unit", async () => {
    const { db, pos } = await till([withCarton(ITEMS.a, { sale_unit_id: CARTON }), { ...ITEMS.b, sale_unit_id: CARTON }]);
    const card = (code: string) => db.items.toArray().then((items) => catalogCards({ items, quick: [], filter: { kind: "all" }, query: code })[0].unitId);
    expect([await card("A1"), await card("B1")]).toEqual([CARTON_ROW, ITEMS.b.units[0].id]);
    expect(await pos.addItem(ITEMS.a.id)).toMatchObject({ item_unit_id: CARTON_ROW, unit_price: "55000.00" });
    expect(await pos.addByBarcode(ITEMS.a.units[0].barcodes[0])).toMatchObject({ item_unit_id: ITEMS.a.units[0].id });
    expect(await pos.addItem(ITEMS.b.id)).toMatchObject({ item_unit_id: ITEMS.b.units[0].id });
  });
});

describe("the lowest price", () => {
  const low = (over: Partial<ServerItem> = {}) => ({ ...ITEMS.a, min_sale_price: 4700, ...over });
  it("a discount inside the branch's limit that goes below it: named, asked for at the payment, once, then sold and reviewed", async () => {
    const { db, pos } = await till([low(), ITEMS.b]);
    const a = await pos.addItem(ITEMS.a.id);
    await pos.addItem(ITEMS.b.id);
    expect(await pos.belowMinimum()).toEqual([]);
    expect(await pos.applyDiscount(a!.id, "6")).toEqual({ ok: true, review: false }); // 4700: equal to the lowest
    expect(await pos.belowMinimum()).toEqual([]);
    expect(await pos.applyDiscount(a!.id, "7")).toEqual({ ok: true, review: false });
    expect(await pos.belowMinimum()).toEqual([{ lineId: a!.id, name_ar: ITEMS.a.name_ar, item_id: ITEMS.a.id, item_unit_id: a!.item_unit_id, min: "4700.00", net: "4650" }]);
    await expect(pos.checkout(CASH("7650"))).rejects.toMatchObject({ code: "MIN_PRICE_APPROVAL_REQUIRED" });
    expect((await pendingOutbox(db, 9)).filter((r) => r.kind === "invoice")).toEqual([]);
    // the cashier, and the owner who set no POS PIN, cannot; the manager can
    for (const by of [IDS.cashier, IDS.owner]) expect(await pos.approveMinPrice(by)).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(await pos.approveMinPrice(IDS.manager)).toEqual({ ok: true });
    expect(pos.reviewFlags()).toEqual(["minPrice"]);
    const inv = await pos.checkout(CASH("7650"));
    expect(inv.approver_member_id).toBe(IDS.manager);
    expect(pos.lastReviewFlags()).toEqual(["minPrice"]);
    // what is uploaded has no new key
    expect(Object.keys((await pendingOutbox(db, 9)).find((r) => r.kind === "invoice")!.doc as PosInvoice)).not.toContain("min_price");
  });
  it("the approval is for that price: more of the same stands, a lower one is asked about again, a price put right needs none", async () => {
    const { pos } = await till([low({ min_sale_price: "4700.5" })]);
    const a = await pos.addItem(ITEMS.a.id);
    await pos.applyDiscount(a!.id, "7");
    await pos.approveMinPrice(IDS.manager);
    pos.setQty(a!.id, "3");
    await pos.applyDiscount(a!.id, "8");
    await expect(pos.checkout(CASH("13800"))).rejects.toMatchObject({ code: "MIN_PRICE_APPROVAL_REQUIRED" });
    await pos.applyDiscount(a!.id, "7");
    const id = await pos.hold();
    await pos.resume(id); // held and taken back by the same cashier: the approval is with it
    expect((await pos.checkout(CASH("13950"))).approver_member_id).toBe(IDS.manager);
    const b = await pos.addItem(ITEMS.a.id);
    await pos.applyDiscount(b!.id, "7");
    await pos.approveMinPrice(IDS.manager);
    await pos.applyDiscount(b!.id, "0");
    expect((await pos.checkout(CASH("5000"))).approver_member_id).toBeUndefined();
    expect(pos.lastReviewFlags()).toEqual([]);
  });
  it("one PIN covers the branch's limit and the lowest price, both named", async () => {
    const { pos } = await till([low()]);
    const a = await pos.addItem(ITEMS.a.id);
    expect(await pos.applyDiscount(a!.id, "20")).toMatchObject({ ok: false, reason: "APPROVAL_REQUIRED", below: [{ lineId: a!.id, min: "4700.00", net: "4000" }] });
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.manager })).toEqual({ ok: true, review: true });
    expect((await pos.checkout(CASH("4000"))).approver_member_id).toBe(IDS.manager);
    expect(pos.lastReviewFlags()).toEqual(["discount", "minPrice"]);
  });
  it("then the credit over the limit: the same approver for both", async () => {
    const { pos } = await till([low({ min_sale_price: 50000, units: [{ ...ITEMS.a.units[0], prices: [{ price_list_id: IDS.list, price: "45000" }] }] })]);
    await pos.addItem(ITEMS.a.id); // the list price itself is below the lowest
    await pos.setCustomer(IDS.credit);
    const credit = [{ method: "credit" as const, amount: "45000", currency: "SDG" as const }];
    await expect(pos.checkout(credit)).rejects.toMatchObject({ code: "MIN_PRICE_APPROVAL_REQUIRED" });
    await pos.approveMinPrice(IDS.manager);
    await expect(pos.checkout(credit)).rejects.toMatchObject({ code: "CREDIT_APPROVAL_REQUIRED" });
    expect(await pos.approveCredit(IDS.manager)).toEqual({ ok: true });
    expect((await pos.checkout(credit)).approver_member_id).toBe(IDS.manager);
    expect(pos.lastReviewFlags()).toEqual(["minPrice", "credit"]);
  });
  it("a cashier who holds the right sells below it alone, still told", async () => {
    const { pos } = await till([low()], {}, { me: "u2", cashier: IDS.manager });
    const a = await pos.addItem(ITEMS.a.id);
    await pos.applyDiscount(a!.id, "20");
    expect(await pos.belowMinimum()).toHaveLength(1);
    expect((await pos.checkout(CASH("4000"))).approver_member_id).toBeUndefined();
    expect(pos.lastReviewFlags()).toEqual([]);
  });
  it("a carton's is its factor's; a dollar item's is converted and rounded as its price is, and not asked about without a rate", async () => {
    const { pos } = await till([withCarton(low()), { ...ITEMS.usd, min_sale_price: "2" }]);
    await pos.addItem(ITEMS.a.id, CARTON_ROW); // 55,000 against 12 x 4,700 = 56,400
    const u = await pos.addItem(ITEMS.usd.id); // 2 dollars at 2650 = 5,300 against 5,300
    expect((await pos.belowMinimum()).map((b) => [b.min, b.net])).toEqual([["56400.00", "55000"]]);
    await pos.applyDiscount(u!.id, "1");
    expect((await pos.belowMinimum()).map((b) => b.min)).toEqual(["56400.00", "5300.00"]);
    const none = await till([{ ...ITEMS.usd, min_sale_price: "2" }], { rates: { USD: null } }, { me: "u2", cashier: IDS.manager });
    const n = await none.pos.addItem(ITEMS.usd.id);
    await none.pos.setPrice(n!.id, "1");
    expect(await none.pos.belowMinimum()).toEqual([]);
  });
  it("the invoice's discount counts for each line's share, and the tax as the list price has it", async () => {
    const { pos } = await till([low({ min_sale_price: 4600 }), { ...ITEMS.taxed, min_sale_price: 1100 }]);
    await pos.addItem(ITEMS.a.id);
    await pos.addItem(ITEMS.taxed.id); // 1150 with its tax inside
    await pos.applyDiscount(null, "4");
    expect(await pos.belowMinimum()).toEqual([]); // 4800 and 1104
    await pos.applyDiscount(null, "9");
    expect((await pos.belowMinimum()).map((b) => b.net)).toEqual(["4550", "1046.5"]);
  });
});
