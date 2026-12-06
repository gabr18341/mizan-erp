import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createPosClient, PosError } from "../client-service";
import { getMeta, pendingOutbox } from "../local-repository";
import { freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const barcode = (i: { units: { barcodes: string[] }[] }) => i.units[0].barcodes[0];

async function client(over = {}) {
  const db = await freshDb(over);
  const print = vi.fn();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print });
  return { db, pos, print };
}

describe("posClient cart", () => {
  it("adds by barcode, then by a scale label; an unknown code is null", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(a).toMatchObject({ item_id: ITEMS.a.id, qty: "1", unit_price: "5000.00" });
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

  it("a discount above the branch limit needs an approver who holds sales.discount.approve", async () => {
    const { pos } = await client();
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    expect(await pos.applyDiscount(a!.id, "20")).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.cashier })).toEqual({ ok: false, reason: "APPROVAL_REQUIRED" });
    expect(await pos.applyDiscount(a!.id, "20", { approverMemberId: IDS.manager })).toEqual({ ok: true });
    expect(pos.lines()[0].discount).toBe("1000.00");
    expect(pos.totals().total).toBe("4000.00");
    expect(await pos.applyDiscount(null, "5")).toEqual({ ok: true });
    expect(pos.totals().total).toBe("3800.00");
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

describe("posClient.checkout", () => {
  it("numbers invoices without a gap and saves them with the counter in one transaction, then prints", async () => {
    const { db, pos, print } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const i1 = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    await pos.addByBarcode(barcode(ITEMS.b));
    const i2 = await pos.checkout([{ method: "cash", amount: "3000", currency: "SDG" }]);
    expect([i1.number, i2.number]).toEqual(["MAIN1-000001", "MAIN1-000002"]);
    expect(await getMeta(db, "numberCounter")).toBe(2);
    expect((await pendingOutbox(db, 50)).map((e) => e.key)).toEqual([i1.client_uuid, i2.client_uuid]);
    expect(print).toHaveBeenCalledTimes(2);
    expect(i1.share_token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(i1.totals.total).toBe("5000.00");
  });

  it("a failed save leaves the counter where it was and prints nothing", async () => {
    const { db, pos, print } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    const spy = vi.spyOn(db.outbox, "add").mockRejectedValueOnce(new Error("QuotaExceededError"));
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toThrow();
    expect((await getMeta(db, "numberCounter")) ?? 0).toBe(0);
    expect(print).not.toHaveBeenCalled();
    expect(pos.lines()).toHaveLength(1); // the cart is kept for another try
    spy.mockRestore();
    const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    expect(inv.number).toBe("MAIN1-000001");
  });

  it("change: SDG cash over the total; dollars cash with the change in SDG (Review Focus 4)", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.b));
    const i1 = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    expect(i1.change_due).toBe("2000.00");
    // 25,000: 5 x A1 at 5000; USD 10 at 2650 = 26,500 -> change 1,500
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    pos.setQty(a!.id, "5");
    const i2 = await pos.checkout([{ method: "cash_usd", amount: "10", currency: "USD" }]);
    expect(i2.totals.total).toBe("25000.00");
    expect(i2.change_due).toBe("1500.00");
    expect(i2.rate_used?.USD).toBe("2650");
  });

  it("refuses a payment that does not cover the total", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout([{ method: "cash", amount: "4000", currency: "SDG" }])).rejects.toMatchObject({ code: "PAYMENT_SUM" });
  });

  it("tax-inclusive lines total like the server", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.taxed));
    const inv = await pos.checkout([{ method: "cash", amount: "1150", currency: "SDG" }]);
    expect(inv.lines[0]).toMatchObject({ tax_amount: "150.00", line_total: "1150.00", tax_id: IDS.tax });
  });

  it("stops selling three days after the subscription ends", async () => {
    const { pos } = await client({ subscription_ends_at: "2026-12-02T00:00:00Z" });
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toBeInstanceOf(PosError);
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toMatchObject({ code: "SUBSCRIPTION_ENDED" });
  });
});

describe("posClient.canSellOnCredit (Review Focus 3)", () => {
  it("counts the device's unsynced credit invoices on top of the cached balance", async () => {
    const { pos } = await client();
    // limit 100,000, cached balance 60,000
    expect(await pos.canSellOnCredit(IDS.credit, "30000")).toEqual({ ok: true });
    for (let k = 0; k < 2; k++) {
      pos.setCustomer(IDS.credit);
      const a = await pos.addByBarcode(barcode(ITEMS.a));
      pos.setQty(a!.id, "3"); // 15,000 on credit
      await pos.checkout([{ method: "credit", amount: "15000", currency: "SDG" }]);
    }
    expect(await pos.canSellOnCredit(IDS.credit, "15000")).toEqual({ ok: false, reason: "LIMIT" });
    expect(await pos.canSellOnCredit(IDS.credit, "10000")).toEqual({ ok: true });
    expect(await pos.canSellOnCredit("00000000-0000-4000-8000-00000000ffff", "1")).toEqual({ ok: false, reason: "NOT_CACHED" });
    pos.setCustomer(IDS.credit);
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    pos.setQty(a!.id, "3");
    await expect(pos.checkout([{ method: "credit", amount: "15000", currency: "SDG" }])).rejects.toMatchObject({ code: "CREDIT_LIMIT" });
  });
});

describe("shifts", () => {
  it("opens a shift, moves cash and closes with the expected cash of the device", async () => {
    const { db, pos } = await client();
    await pos.openShift("10000");
    await pos.cashMovement("in", "1000", "فكة");
    await pos.addByBarcode(barcode(ITEMS.b));
    const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    expect(inv.shift_client_uuid).toBeDefined();
    const close = await pos.closeShift("14000");
    expect(close.expected_cash).toBe("14000.00"); // 10,000 + 3,000 (5,000 - 2,000 change) + 1,000
    const kinds = (await pendingOutbox(db, 50)).map((e) => e.kind);
    expect(kinds).toEqual(["shift", "cash_movement", "invoice", "shift_close"]);
  });
});
