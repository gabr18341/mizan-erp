import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createPosClient, fractionError, PosError } from "../client-service";
import { getMeta, pendingOutbox, setBlocked, setMeta } from "../local-repository";
import type { PosDb } from "../local-repository";
import { receiptSeller } from "../print/receipt-core";
import { buildSyncBatch } from "../protocol";
import type { OutboxDoc } from "../protocol";
import type { PosBootstrap, PosInvoice } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const barcode = (i: { units: { barcodes: string[] }[] }) => i.units[0].barcodes[0];
const CASH = (amount: string) => [{ method: "cash" as const, amount, currency: "SDG" as const }];

/** a till: `me` the account signed in on the device (O41: the cashier and the uploader), the till opened for `cashier`, a shift open */
async function client(over: Partial<PosBootstrap> = {}, opts: { me?: string | null; cashier?: string; shift?: boolean } = {}) {
  const db = await freshDb(over, opts.me === undefined ? "u1" : opts.me);
  const print = vi.fn();
  const pos = createPosClient({ db, cashierMemberId: opts.cashier ?? IDS.cashier, now: NOW, print });
  if (opts.shift !== false) await pos.openShift("0");
  return { db, pos, print };
}
const invoicesOf = async (db: PosDb) => (await pendingOutbox(db, 50)).filter((e) => e.kind === "invoice").map((e) => e.doc as PosInvoice);

/** an EAN-13 with its check digit */
function ean(first12: string): string {
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(first12[i]) * (i % 2 === 0 ? 1 : 3);
  return first12 + String((10 - (sum % 10)) % 10);
}
const company = (settings: Record<string, unknown>) => ({ company: { ...bootstrap().company, settings } });

describe("posClient cart", () => {
  it("adds by barcode, then by a scale label; an unknown code is null", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(a).toMatchObject({ item_id: ITEMS.a.id, qty: "1", unit_price: "5000.00", list_price: "5000.00" });
    await pos.addByBarcode(barcode(ITEMS.a));
    expect(pos.lines()).toHaveLength(1);
    expect(pos.lines()[0].qty).toBe("2");
    // 20 | 00123 | 01250 | check: 1.250 kg of the weighed item
    const w = await pos.addByBarcode("2000123012506");
    expect(w).toMatchObject({ item_id: ITEMS.weighed.id, qty: "1.250", weight_from_barcode: true });
    expect(await pos.addByBarcode("9999999999999")).toBeNull();
  });

  it("reads Arabic digits from the search box", async () => {
    const { pos } = await client();
    const code = barcode(ITEMS.b).replace(/[0-9]/g, (d) => "٠١٢٣٤٥٦٧٨٩"[Number(d)]);
    expect(await pos.addByBarcode(code)).toMatchObject({ item_id: ITEMS.b.id });
  });

  it("converts a USD-priced item with the cached rate and the rounding step", async () => {
    const { pos } = await client();
    const u = await pos.addByBarcode(barcode(ITEMS.usd));
    expect(u?.unit_price).toBe("5300.00"); // 2 x 2650, step 50
  });

  it("E3-M3: price_rounding_step counts only as a JSON number, as on the server", async () => {
    const asString = await client(company({ price_rounding_step: "1000" }));
    expect((await asString.pos.addByBarcode(barcode(ITEMS.usd)))?.unit_price).toBe("5300.00");
    const asNumber = await client(company({ price_rounding_step: 1000 }));
    expect((await asNumber.pos.addByBarcode(barcode(ITEMS.usd)))?.unit_price).toBe("5000.00");
  });

  it("holds and resumes a cart", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const id = await pos.hold();
    expect(pos.lines()).toHaveLength(0);
    await pos.resume(id);
    expect(pos.lines()).toHaveLength(1);
  });
});

describe("E3-I3: the company's scale-label settings, in their stored snake_case keys", () => {
  it("value_kind price: the label is an amount, not a weight", async () => {
    const { pos } = await client(company({ scale_barcode: { prefixes: ["23"], value_kind: "price" } }));
    // 23 | 00123 | 015 00: 15.00 SDG of the weighed item at 2,000 a kilo (decimals default to 2 for price)
    const line = await pos.addByBarcode(ean("230012301500"));
    expect(line).toMatchObject({ item_id: ITEMS.weighed.id, scale_price: "15.00", qty: "0.008" });
  });

  it("item_code_length 6 reads a six-digit item code", async () => {
    const { pos } = await client(company({ scale_barcode: { item_code_length: 6 } }));
    // 20 | 000123 | 1250 -> 1.250 kg
    expect(await pos.addByBarcode(ean("200001231250"))).toMatchObject({ item_id: ITEMS.weighed.id, qty: "1.250" });
    // the default layout no longer reads as this item
    expect(await pos.addByBarcode("2000123012506")).toBeNull();
  });

  it("a malformed setting reads no label at all (as scale_barcode_parse)", async () => {
    const { pos } = await client(company({ scale_barcode: { item_code_length: "5" } }));
    expect(await pos.addByBarcode("2000123012506")).toBeNull();
  });
});

describe("E3-I4: the unit-fraction rule (R54) on the device, as private.qty_fraction_check", () => {
  const base = { weighedBase: false, isBase: true, factor: "1", isWeighed: false };
  it("judges like the server", () => {
    expect(fractionError({ ...base, weighedBase: true, isWeighed: true }, "1.234")).toBeNull();
    expect(fractionError({ ...base, weighedBase: true, isWeighed: true }, "1.2345")).toBe("fraction_not_allowed");
    expect(fractionError({ ...base, unitAllows: false }, "1.5")).toBe("fraction_not_allowed");
    expect(fractionError({ ...base, unitAllows: true }, "1.5")).toBeNull();
    expect(fractionError({ ...base, unitAllows: false }, "2")).toBeNull();
    // a carton of 0.5 base units that take no fractions: 3 cartons = 1.5 base units
    expect(fractionError({ ...base, isBase: false, factor: "0.5", unitAllows: false, baseAllows: false }, "3")).toBe("fraction_base_qty");
    expect(fractionError({ ...base, isBase: false, factor: "0.5", unitAllows: false, baseAllows: false }, "4")).toBeNull();
    // the server did not say (pos_common_json does not send allows_fractions yet): left to the server
    expect(fractionError(base, "1.5")).toBeNull();
  });

  it("E3-I4: allows_fractions from the bootstrap's units: a whole-only unit refuses 1.5, a fractional unit takes it", async () => {
    const LITRE = "00000000-0000-4000-8000-000000000301";
    const units = [
      { id: IDS.unit, name_ar: "حبة", name_en: null, is_active: true, allows_fractions: false },
      { id: LITRE, name_ar: "لتر", name_en: null, is_active: true, allows_fractions: true },
    ];
    const oil = { ...ITEMS.b, base_unit_id: LITRE, units: [{ ...ITEMS.b.units[0], unit_id: LITRE }] };
    const { pos } = await client({ units, items: [ITEMS.a, oil] });
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(() => pos.setQty(a!.id, "1.5")).toThrowError("FRACTION_NOT_ALLOWED");
    const o = await pos.addByBarcode(barcode(oil));
    pos.setQty(o!.id, "1.5");
    expect(pos.lines().find((l) => l.id === o!.id)?.qty).toBe("1.5");
  });

  it("setQty refuses a fraction the unit does not take; a weighed line takes 3 decimals", async () => {
    const units = [{ id: IDS.unit, name_ar: "حبة", name_en: null, is_active: true, allows_fractions: false }];
    const { pos } = await client({ units });
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(() => pos.setQty(a!.id, "1.5")).toThrow(PosError);
    pos.setQty(a!.id, "2");
    const w = await pos.addByBarcode("2000123012506");
    expect(() => pos.setQty(w!.id, "1.2345")).toThrowError("FRACTION_NOT_ALLOWED");
    pos.setQty(w!.id, "1.234");
    expect(pos.lines().map((l) => l.qty)).toEqual(["2", "1.234"]);
  });
});

describe("discounts: the server's measure and the rights of the signed-in cashier (O41)", () => {
  it("a discount above the branch limit needs an approver who holds the right AND a POS PIN; it is reviewed", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(await pos.applyDiscount(a!.id, "20")).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.cashier })).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    // the owner holds the right but set no POS PIN: cannot approve offline
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.owner })).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(pos.lines()[0].discount_pct).toBeNull(); // a refusal leaves the cart as it was
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.manager })).toEqual({ ok: true, review: true });
    expect(pos.lines()[0].discount).toBe("1000.00");
    expect(pos.totals().total).toBe("4000.00");
    expect(pos.reviewFlags()).toEqual(["discount"]);
    // 5% more on the invoice makes 24% in effect: more than the 20% approved, so it asks again
    expect(await pos.applyDiscount(null, "5")).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(await pos.applyDiscount(null, "5", { approverMemberId: IDS.manager })).toEqual({ ok: true, review: true });
    expect(pos.totals().total).toBe("3800.00");
    const inv = await pos.checkout(CASH("3800"));
    expect(inv.approver_member_id).toBe(IDS.manager);
    expect(pos.lastReviewFlags()).toEqual(["discount"]);
  });

  it("E3-I8: a 10% line discount and a 10% invoice discount are 19% in effect, over a 10% limit", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(await pos.applyDiscount(a!.id, "10")).toEqual({ ok: true, review: false });
    expect(await pos.applyDiscount(null, "10")).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
  });

  // O41 replaces ruling A (nav N6): this test asserted the minimum of a PIN-switched cashier and the uploader; there is no such pair any more
  it("O41: the cashier is the signed-in account; its own right is clean, a till opened for another member writes nothing", async () => {
    // the manager on the manager's own account: clean
    const own = await client({}, { cashier: IDS.manager, me: "u2" });
    const b = await own.pos.addByBarcode(barcode(ITEMS.a));
    expect(await own.pos.applyDiscount(b!.id, "20")).toEqual({ ok: true, review: false });
    expect(own.pos.reviewFlags()).toEqual([]);
    expect((await own.pos.checkout(CASH("4000"))).cashier_member_id).toBe(IDS.manager);
    // the cashier on the cashier's account lacks it: a supervisor's PIN is needed
    const mine = await client({}, { cashier: IDS.cashier, me: "u1" });
    const c = await mine.pos.addByBarcode(barcode(ITEMS.a));
    expect(await mine.pos.applyDiscount(c!.id, "20")).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    // a till opened for the manager on the cashier's account (the released PIN switch): no shift, no sale under the manager's name
    const switched = await client({}, { cashier: IDS.manager, me: "u1", shift: false });
    await expect(switched.pos.openShift("0")).rejects.toMatchObject({ code: "NOT_SIGNED_IN" });
  });

  it("E3-M16: an approval is not sent once the discount it approved is gone", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.manager });
    expect(await pos.applyDiscount(a!.id, "0")).toEqual({ ok: true, review: false });
    const inv = await pos.checkout(CASH("5000"));
    expect(inv.approver_member_id).toBeUndefined();
    expect(pos.lastReviewFlags()).toEqual([]);
  });
});

describe("prices", () => {
  const noPrice = { items: [{ ...ITEMS.a, units: [{ ...ITEMS.a.units[0], prices: [] }] }] };

  it("E3-M6: typing a price needs pos.price.override (O41: the signed-in cashier's own right, then clean)", async () => {
    // owner decision 2026-12-17: without the right the item is refused outright (NO_PRICE), never a line waiting for a price
    const cashier = await client(noPrice);
    await expect(cashier.pos.addByBarcode(barcode(ITEMS.a))).rejects.toMatchObject({ code: "NO_PRICE" });
    expect(cashier.pos.lines()).toHaveLength(0);

    const own = await client(noPrice, { cashier: IDS.manager, me: "u2" });
    const o = await own.pos.addByBarcode(barcode(ITEMS.a));
    expect(o).toMatchObject({ needs_price: true, list_price: null });
    await expect(own.pos.checkout(CASH("4000"))).rejects.toMatchObject({ code: "PRICE_REQUIRED" });
    await own.pos.setPrice(o!.id, "4000");
    expect(own.pos.reviewFlags()).toEqual([]);
  });

  it("E3-M7: no customer = the cash customer's list; choosing a customer prices the list lines again", async () => {
    const L2 = "00000000-0000-4000-8000-000000000005";
    const b = bootstrap();
    const { pos } = await client({
      price_lists: [...b.price_lists, { id: L2, name_ar: "قطاعي", name_en: null, is_default: false }],
      customers: b.customers.map((c) => (c.is_cash_customer ? { ...c, price_list_id: L2 } : c)),
      items: [{ ...ITEMS.a, units: [{ ...ITEMS.a.units[0], prices: [{ price_list_id: IDS.list, price: "5000" }, { price_list_id: L2, price: "4500" }] }] }],
    });
    expect((await pos.addByBarcode(barcode(ITEMS.a)))?.unit_price).toBe("4500.00");
    await pos.setCustomer(IDS.credit); // no list of its own: the default list
    expect(pos.lines()[0]).toMatchObject({ unit_price: "5000.00", list_price: "5000.00" });
  });
});

describe("posClient.checkout", () => {
  it("numbers invoices without a gap and saves them with the counter in one transaction, then prints", async () => {
    const { db, pos, print } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const i1 = await pos.checkout(CASH("5000"));
    await pos.addByBarcode(barcode(ITEMS.b));
    const i2 = await pos.checkout(CASH("3000"));
    expect([i1.number, i2.number]).toEqual(["MAIN1-000001", "MAIN1-000002"]);
    expect(await getMeta(db, "numberCounter")).toBe(2);
    expect((await invoicesOf(db)).map((i) => i.client_uuid)).toEqual([i1.client_uuid, i2.client_uuid]);
    expect(print).toHaveBeenCalledTimes(2);
    expect(i1.share_token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(i1.totals.total).toBe("5000.00");
    expect(i1.shift_client_uuid).toBe((await pos.currentShift())?.client_uuid);
  });

  it("E3-I9: a device whose counter was lost continues after the server's last number", async () => {
    const t = bootstrap().terminal;
    const { db, pos } = await client({ terminal: { ...t, last_number: 41 } });
    await pos.addByBarcode(barcode(ITEMS.a));
    expect((await pos.checkout(CASH("5000"))).number).toBe("MAIN1-000042");
    // a local counter ahead of the server wins
    await db.meta.put({ key: "numberCounter", value: 50 });
    await pos.addByBarcode(barcode(ITEMS.a));
    expect((await pos.checkout(CASH("5000"))).number).toBe("MAIN1-000051");
  });

  it("E3-M2: a save failing AFTER the counter write rolls the invoice, the counter and the sequence back", async () => {
    const { db, pos, print } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const seq = await getMeta<number>(db, "outboxSeq");
    const put = db.meta.put.bind(db.meta);
    const spy = vi.spyOn(db.meta, "put").mockImplementation(((row: { key: string }) =>
      row.key === "numberCounter" ? Promise.reject(new Error("QuotaExceededError")) : put(row as never)) as never);
    await expect(pos.checkout(CASH("5000"))).rejects.toThrow("QuotaExceededError");
    spy.mockRestore();
    expect((await getMeta(db, "numberCounter")) ?? 0).toBe(0);
    expect(await getMeta(db, "outboxSeq")).toBe(seq);
    expect(await invoicesOf(db)).toHaveLength(0);
    expect(print).not.toHaveBeenCalled();
    expect(pos.lines()).toHaveLength(1); // the cart is kept for another try
    expect((await pos.checkout(CASH("5000"))).number).toBe("MAIN1-000001");
  });

  it("E3-M1: a second checkout while the first is saving is refused; one invoice only", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const [a, b] = await Promise.allSettled([pos.checkout(CASH("5000")), pos.checkout(CASH("5000"))]);
    expect(a.status).toBe("fulfilled");
    expect(b).toMatchObject({ status: "rejected", reason: { code: "BUSY" } });
    expect(await invoicesOf(db)).toHaveLength(1);
  });

  it("change: SDG cash over the total; dollars cash with the change in SDG at the rate sent as rate_used", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.b));
    const i1 = await pos.checkout(CASH("5000"));
    expect(i1.change_due).toBe("2000.00");
    expect(i1.rate_used).toBeUndefined();
    // 25,000: 5 x A1 at 5000; USD 10 at 2650 = 26,500 -> change 1,500
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    pos.setQty(a!.id, "5");
    const i2 = await pos.checkout([{ method: "cash_usd", amount: "10", currency: "USD" }]);
    expect(i2.totals.total).toBe("25000.00");
    expect(i2.change_due).toBe("1500.00");
    expect(i2.rate_used).toEqual({ USD: "2650", effective_at: "2026-12-06T08:00:00Z" });
  });

  it("a USD-priced line sends the rate it was shown at, even when paid in pounds", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.usd));
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T08:30:00Z" }); // a refresh after the line was priced
    const inv = await pos.checkout(CASH("5300"));
    expect(inv.rate_used?.USD).toBe("2650");
    expect(inv.lines[0].unit_price).toBe("5300.00");
  });

  it("refuses a payment that does not cover the total", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout(CASH("4000"))).rejects.toMatchObject({ code: "PAYMENT_SUM" });
  });

  it("tax-inclusive lines total like the server", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.taxed));
    const inv = await pos.checkout(CASH("1150"));
    expect(inv.lines[0]).toMatchObject({ tax_amount: "150.00", line_total: "1150.00", tax_id: IDS.tax });
  });

  it("stops selling three days after the subscription ends", async () => {
    const { pos } = await client({ subscription_ends_at: "2026-12-02T00:00:00Z" });
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout(CASH("5000"))).rejects.toBeInstanceOf(PosError);
    await expect(pos.checkout(CASH("5000"))).rejects.toMatchObject({ code: "SUBSCRIPTION_ENDED" });
  });

  it("fix round 1 (I2): a device clock set back behind the last server time it heard stops selling (CLOCK_BEHIND), within 30 minutes it sells", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    // the last upload answer came at 09:29 (server clock): the device says 09:00, 29 minutes behind: tolerated
    await setMeta(db, "lastServerAt", "2026-12-06T09:29:00Z");
    await expect(pos.checkout(CASH("5000"))).resolves.toBeTruthy();
    // a later answer at 09:31: the device clock is 31 minutes behind it: refused, nothing queued
    await setMeta(db, "lastServerAt", "2026-12-06T09:31:00Z");
    const before = (await invoicesOf(db)).length;
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout(CASH("5000"))).rejects.toMatchObject({ code: "CLOCK_BEHIND" });
    expect((await invoicesOf(db)).length).toBe(before);
    // the bootstrap / delta time counts too (it lags the server clock by one minute): a delta of three days ahead stops selling
    await setMeta(db, "lastServerAt", "2026-12-06T08:00:00Z");
    await setMeta(db, "lastDeltaAt", "2026-12-09T09:00:00Z");
    await expect(pos.checkout(CASH("5000"))).rejects.toMatchObject({ code: "CLOCK_BEHIND" });
  });

  it("E3-I10: a blocked device sells nothing and opens no shift", async () => {
    const { db, pos } = await client({}, { shift: false });
    await setBlocked(db, "TERMINAL_NOT_ACTIVE", NOW().toISOString(), false);
    await expect(pos.openShift("0")).rejects.toMatchObject({ code: "BLOCKED" });
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout(CASH("5000"))).rejects.toMatchObject({ code: "BLOCKED" });
  });

  it("every invoice carries its shift: no sale without an open shift", async () => {
    const { pos } = await client({}, { shift: false });
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout(CASH("5000"))).rejects.toMatchObject({ code: "NO_SHIFT" });
  });
});

describe("T007 Task 3 (A5, Review Focus 4): the cart keeps the customer as he was shown when chosen", () => {
  it("a customer dropped from the cache after setCustomer and before the sale: the invoice still keeps his name", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.credit);
    const shown = (await db.customers.get(IDS.credit))!;
    await db.customers.delete(IDS.credit); // a delta took him out (or the cache was rebuilt) while the cart was open
    const inv = await pos.checkout(CASH("5000"));
    expect(inv.customer_id).toBe(IDS.credit);
    expect(inv.printedCustomer?.name).toBe(shown.name);
    expect((await invoicesOf(db))[0].printedCustomer?.name).toBe(shown.name);
  });

  it("a held cart keeps him too: resumed after he left the cache, the sale still names him", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.credit);
    const name = (await db.customers.get(IDS.credit))!.name;
    const id = await pos.hold();
    await db.customers.delete(IDS.credit);
    await pos.resume(id);
    expect((await pos.checkout(CASH("5000"))).printedCustomer?.name).toBe(name);
  });

  it("the cache row at the sale wins over what was shown (the customer's data as of the sale), and the cash customer is null", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.credit);
    await db.customers.update(IDS.credit, { name: "اسم يوم البيع" });
    expect((await pos.checkout(CASH("5000"))).printedCustomer?.name).toBe("اسم يوم البيع");
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.cashCustomer);
    await db.customers.delete(IDS.cashCustomer);
    expect((await pos.checkout(CASH("5000"))).printedCustomer).toBeNull();
    // set then cleared: no customer, nothing kept
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.credit);
    await pos.setCustomer(null);
    expect((await pos.checkout(CASH("5000"))).printedCustomer).toBeNull();
  });
});

describe("T007 Task 3 fix round 1: the cart's customer and the seller kept at the sale", () => {
  it("two overlapping setCustomer calls end with the id and the shown customer of the LAST one, and so does the sale", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    // the first read is slow: without the queue its answer would land after the second call
    const get = db.customers.get.bind(db.customers);
    let first = true;
    const spy = vi.spyOn(db.customers, "get").mockImplementation(((key: string) => {
      if (first && key === IDS.credit) {
        first = false;
        return new Promise((r) => setTimeout(r, 30)).then(() => get(key));
      }
      return get(key);
    }) as never);
    const a = pos.setCustomer(IDS.credit);
    const b = pos.setCustomer(IDS.cashCustomer);
    await Promise.all([a, b]);
    spy.mockRestore();
    expect(pos.customerId()).toBe(IDS.cashCustomer);
    // the chosen customer leaves the cache before the sale: the sale keeps what the cart showed for HIM (the cash customer: nothing),
    // never the first customer's name under his id
    await db.customers.delete(IDS.cashCustomer);
    const inv = await pos.checkout(CASH("5000"));
    expect(inv.customer_id).toBe(IDS.cashCustomer);
    expect(inv.printedCustomer).toBeNull();
    // the other order: the credit customer last, a matching pair
    await pos.addByBarcode(barcode(ITEMS.a));
    const c = pos.setCustomer(IDS.cashCustomer);
    const d = pos.setCustomer(IDS.credit);
    await Promise.all([c, d]);
    expect(pos.customerId()).toBe(IDS.credit);
    const inv2 = await pos.checkout(CASH("5000"));
    expect(inv2.customer_id).toBe(IDS.credit);
    expect(inv2.printedCustomer?.name).toBe((await db.customers.get(IDS.credit))!.name);
  });

  it("no company in the cache: the sale is saved without printedSeller and still builds its upload", async () => {
    const { db, pos } = await client();
    await db.meta.delete("company");
    await pos.addByBarcode(barcode(ITEMS.a));
    const inv = await pos.checkout(CASH("5000"));
    expect("printedSeller" in inv).toBe(false);
    const rows = (await pendingOutbox(db, 50)) as OutboxDoc[];
    const batch = buildSyncBatch(rows);
    const sent = batch.docs.find((x) => x.kind === "invoice")!.payload as unknown as Record<string, unknown>;
    expect(sent.client_uuid).toBe(inv.client_uuid);
    expect("printedSeller" in sent).toBe(false);
    expect("printedCustomer" in sent).toBe(false);
  });

  it("a blank or missing company name keeps the seller (name \"\") and its identity; the reprint shows the cached name of the day", async () => {
    for (const name of ["   ", undefined]) {
      const { db, pos } = await client();
      const c = (await getMeta<Record<string, unknown>>(db, "company"))!;
      await setMeta(db, "company", { ...c, name, tax_number: "300-KEPT" });
      await pos.addByBarcode(barcode(ITEMS.a));
      const inv = await pos.checkout(CASH("5000"));
      expect(inv.printedSeller).toMatchObject({ name: "", tax_number: "300-KEPT" });
      const s = receiptSeller(inv, { ...c, name: "اسم اليوم", tax_number: "300-NOW" }, "ar");
      expect(s.company).toBe("اسم اليوم");
      expect(s.identity?.taxNumber).toBe("300-KEPT");
    }
  });
});

describe("posClient credit (Review Focus 3)", () => {
  it("counts the device's unsynced credit invoices on top of the cached balance; over the limit a supervisor approves", async () => {
    const { pos } = await client();
    // limit 100,000, cached balance 60,000
    expect(await pos.canSellOnCredit(IDS.credit, "30000")).toEqual({ ok: true });
    for (let k = 0; k < 2; k++) {
      await pos.setCustomer(IDS.credit);
      const a = await pos.addByBarcode(barcode(ITEMS.a));
      pos.setQty(a!.id, "3"); // 15,000 on credit
      await pos.checkout([{ method: "credit", amount: "15000", currency: "SDG" }]);
    }
    expect(await pos.canSellOnCredit(IDS.credit, "15000")).toEqual({ ok: false, reason: "LIMIT" });
    expect(await pos.canSellOnCredit(IDS.credit, "10000")).toEqual({ ok: true });
    expect(await pos.canSellOnCredit("00000000-0000-4000-8000-00000000ffff", "1")).toEqual({ ok: false, reason: "NOT_CACHED" });
    await pos.setCustomer(IDS.credit);
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    pos.setQty(a!.id, "3");
    const credit = [{ method: "credit" as const, amount: "15000", currency: "SDG" as const }];
    await expect(pos.checkout(credit)).rejects.toMatchObject({ code: "CREDIT_APPROVAL_REQUIRED" });
    expect(await pos.approveCredit(IDS.owner)).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" }); // no POS PIN
    expect(await pos.approveCredit(IDS.manager)).toEqual({ ok: true });
    const inv = await pos.checkout(credit);
    expect(inv.approver_member_id).toBe(IDS.manager);
    expect(pos.lastReviewFlags()).toEqual(["credit"]);
  });
});

describe("shifts", () => {
  it("opens a shift, moves cash against a counter account and closes with the expected cash of the device", async () => {
    const { db, pos } = await client({}, { shift: false });
    await pos.openShift("10000");
    await expect(pos.cashMovement("in", "1000", "00000000-0000-4000-8000-00000000ffff")).rejects.toMatchObject({ code: "COUNTER_REQUIRED" });
    const move = await pos.cashMovement("in", "1000", IDS.expense, "فكة");
    expect(move).toMatchObject({ counter_account_id: IDS.expense, amount: "1000.00" });
    await pos.addByBarcode(barcode(ITEMS.b));
    const inv = await pos.checkout(CASH("5000"));
    expect(inv.shift_client_uuid).toBe(move.shift_client_uuid);
    const close = await pos.closeShift("14000");
    expect(close.expected_cash).toBe("14000.00"); // 10,000 + 3,000 (5,000 - 2,000 change) + 1,000
    const kinds = (await pendingOutbox(db, 50)).map((e) => e.kind);
    expect(kinds).toEqual(["shift", "cash_movement", "invoice", "shift_close"]);
  });
});
