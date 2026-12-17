import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createPosClient, PosError } from "../client-service";
import { bankFill, buildPayments, EMPTY_FORM, previewPayment, settlePayments } from "../payment";
import type { PayForm } from "../payment";
import type { PosBootstrap } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const barcode = (i: { units: { barcodes: string[] }[] }) => i.units[0].barcodes[0];
const form = (f: Partial<PayForm>): PayForm => ({ ...EMPTY_FORM, ...f });
const CTX = { total: "25000.00", rate: "2650", step: 50 };

async function client(over: Partial<PosBootstrap> = {}) {
  const db = await freshDb(over);
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print: vi.fn() });
  await pos.openShift("0");
  return { db, pos };
}

describe("buildPayments: what «أكمل البيع» sends", () => {
  it("nothing typed: the exact total in cash (F12 then Enter)", () => {
    expect(buildPayments(EMPTY_FORM, CTX)).toEqual({ ok: true, autoCash: null, payments: [{ method: "cash", amount: "25000.00", currency: "SDG" }] });
  });

  it("a Bankak part with the cash left empty: the rest in cash, exactly", () => {
    const r = buildPayments(form({ bank: "10000", ref: " 778899 " }), CTX);
    expect(r).toEqual({ ok: true, autoCash: "15000.00", payments: [
      { method: "cash", amount: "15000.00", currency: "SDG" },
      { method: "bank", amount: "10000", currency: "SDG", reference: "778899" },
    ] });
  });

  it("«آجل»: whatever cash, Bankak and dollars leave unpaid goes on the account (dollars at the sale's rate)", () => {
    expect(buildPayments(form({ cash: "5000", credit: true }), CTX)).toMatchObject({ payments: [
      { method: "cash", amount: "5000" }, { method: "credit", amount: "20000.00" }] });
    // 5 USD = 13,250: 11,750 on credit
    expect(buildPayments(form({ usd: "5", credit: true }), CTX)).toMatchObject({ payments: [
      { method: "cash_usd", amount: "5", currency: "USD" }, { method: "credit", amount: "11750.00" }] });
  });

  it("Arabic digits and thousands separators; a field that is not an amount is refused", () => {
    expect(buildPayments(form({ cash: "٣٠٬٠٠٠" }), CTX)).toMatchObject({ ok: true, payments: [{ method: "cash", amount: "30000" }] });
    expect(buildPayments(form({ cash: "abc" }), CTX)).toEqual({ ok: false, code: "INVALID_AMOUNT" });
    expect(buildPayments(form({ cash: "-5" }), CTX)).toEqual({ ok: false, code: "INVALID_AMOUNT" });
  });
});

describe("settlePayments: the checkout's rules", () => {
  it("owner decision 2: a Bankak amount needs its operation number", () => {
    expect(settlePayments("1000", [{ method: "bank", amount: "1000", currency: "SDG" }], null, null)).toEqual({ ok: false, code: "BANK_REF_REQUIRED" });
    expect(settlePayments("1000", [{ method: "bank", amount: "1000", currency: "SDG", reference: "  " }], null, null)).toEqual({ ok: false, code: "BANK_REF_REQUIRED" });
    expect(settlePayments("1000", [{ method: "bank", amount: "1000", currency: "SDG", reference: "55" }], null, null)).toMatchObject({ ok: true });
  });

  it("no change from Bankak; dollars without a rate", () => {
    expect(settlePayments("1000", [{ method: "bank", amount: "1500", currency: "SDG", reference: "55" }], null, null)).toEqual({ ok: false, code: "PAYMENT_SUM" });
    expect(settlePayments("1000", [{ method: "cash_usd", amount: "1", currency: "USD" }], null, null)).toEqual({ ok: false, code: "RATE_MISSING" });
  });
});

describe("previewPayment", () => {
  it("cash over the total: «رجّع للزبون»; short: still owed", () => {
    expect(previewPayment(form({ cash: "30000" }), CTX)).toMatchObject({ ok: true, change: "5000.00", owed: "0.00" });
    expect(previewPayment(form({ cash: "20000" }), CTX)).toMatchObject({ ok: false, code: "PAYMENT_SUM", change: "0.00", owed: "5000.00" });
  });

  it("dollars: the rate, the total in dollars (rounded up), the change in SDG rounded to the step", () => {
    // 10 USD = 26,500: 1,500 back; 25,000 / 2,650 = 9.4339… → 9.44
    expect(previewPayment(form({ usd: "10" }), CTX)).toMatchObject({ ok: true, rate: "2650", totalUsd: "9.44", change: "1500.00" });
    // 9.5 USD = 25,175: 175 back, rounded to the step of 50 → 200
    expect(previewPayment(form({ usd: "9.5" }), CTX)).toMatchObject({ ok: true, change: "200.00" });
    // 9 USD = 23,850: 1,150 still owed
    expect(previewPayment(form({ usd: "9" }), CTX)).toMatchObject({ ok: false, owed: "1150.00" });
  });

  it("mixed: Bankak with no cash shows the rest in cash; Bankak without its number is refused", () => {
    expect(previewPayment(form({ bank: "10000", ref: "1" }), CTX)).toMatchObject({ ok: true, autoCash: "15000.00", change: "0.00" });
    expect(previewPayment(form({ bank: "10000" }), CTX)).toMatchObject({ ok: false, code: "BANK_REF_REQUIRED" });
  });

  it("no rate on the device: no dollar figures", () => {
    expect(previewPayment(EMPTY_FORM, { ...CTX, rate: null })).toMatchObject({ ok: true, rate: null, totalUsd: null });
  });
});

describe("bankFill: «بنكك» fills what is still owed", () => {
  it("the total less the cash and the dollars typed; nothing when they cover it", () => {
    expect(bankFill(EMPTY_FORM, CTX)).toBe("25000.00");
    expect(bankFill(form({ cash: "5000" }), CTX)).toBe("20000.00");
    expect(bankFill(form({ usd: "5" }), CTX)).toBe("11750.00");
    expect(bankFill(form({ cash: "30000" }), CTX)).toBe("");
    expect(bankFill(form({ cash: "x" }), CTX)).toBe("25000.00");
  });
});

describe("the preview is the sale: pos.previewPayment against pos.checkout", () => {
  // each case on a fresh till with the same cart: 5 x A1 at 5,000 = 25,000 (the fixtures' rate 2,650 and step 50)
  const cases: Partial<PayForm>[] = [
    {}, { cash: "25000" }, { cash: "30000" }, { cash: "24000" }, { usd: "10" }, { usd: "9.5" }, { usd: "9.43" }, { usd: "9" },
    { cash: "5000", usd: "8" }, { bank: "10000", ref: "77" }, { bank: "10000" }, { bank: "25000", ref: "9" }, { bank: "26000", ref: "9" },
    { cash: "20000", bank: "5000", ref: "8" }, { cash: "2000", bank: "5000", ref: "8" }, { cash: "٢٥٬٠٠٠" }, { cash: "1,000.555" },
  ];
  for (const c of cases) {
    it(`same outcome and change: ${JSON.stringify(c)}`, async () => {
      const { pos } = await client();
      const a = await pos.addByBarcode(barcode(ITEMS.a));
      pos.setQty(a!.id, "5");
      const preview = await pos.previewPayment(form(c));
      expect(preview).not.toBeNull();
      const built = buildPayments(form(c), (await pos.paymentContext())!);
      if (!built.ok) {
        expect(preview!.ok).toBe(false);
        return;
      }
      const sold = await pos.checkout(built.payments).then((inv) => ({ ok: true as const, change: inv.change_due }), (e: unknown) => ({ ok: false as const, code: (e as PosError).code }));
      if (sold.ok) expect(preview).toMatchObject({ ok: true, change: sold.change });
      else expect(preview).toMatchObject({ ok: false, code: sold.code });
    });
  }

  it("a USD-priced line: the preview uses the rate the cart was priced at, as checkout does", async () => {
    const { db, pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.usd)); // 2 USD at 2,650 = 5,300
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T08:30:00Z" });
    const preview = await pos.previewPayment(form({ usd: "2" }));
    expect(preview).toMatchObject({ rate: "2650", ok: true, change: "0.00" });
    const inv = await pos.checkout(preview!.payments!);
    expect(inv.change_due).toBe("0.00");
    expect(inv.rate_used?.USD).toBe("2650");
  });

  it("checkout refuses a Bankak payment without its operation number", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await expect(pos.checkout([{ method: "bank", amount: "5000", currency: "SDG" }])).rejects.toMatchObject({ code: "BANK_REF_REQUIRED" });
  });

  it("credit: the rest on the customer's account settles with no change", async () => {
    const { pos } = await client();
    await pos.addByBarcode(barcode(ITEMS.a));
    await pos.setCustomer(IDS.credit);
    const preview = await pos.previewPayment(form({ cash: "1000", credit: true }));
    expect(preview).toMatchObject({ ok: true, credit: "4000.00", change: "0.00" });
    const inv = await pos.checkout(preview!.payments!);
    expect(inv.payments).toEqual([{ method: "cash", amount: "1000", currency: "SDG" }, { method: "credit", amount: "4000.00", currency: "SDG" }]);
  });
});

describe("owner decision 1 and H2: an item with no price", () => {
  const NO_PRICE = { ...ITEMS.b, id: "00000000-0000-4000-8000-000000000160", code: "NP1", name_ar: "كرت شحن",
    units: [{ ...ITEMS.b.units[0], id: "00000000-0000-4000-8000-000000000260", barcodes: ["6299999999993"], prices: [] }] };
  const withOverride = (): Partial<PosBootstrap> => ({ items: [...Object.values(ITEMS), NO_PRICE],
    users: bootstrap().users.map((u) => (u.member_id === IDS.cashier ? { ...u, permissions: [...u.permissions, "pos.price.override" as const] } : u)) });

  it("a cashier who may not type a price: refused by card and by scan, named, nothing in the cart", async () => {
    const { pos } = await client({ items: [...Object.values(ITEMS), NO_PRICE] });
    await expect(pos.addItem(NO_PRICE.id)).rejects.toMatchObject({ code: "NO_PRICE", detail: "كرت شحن" });
    await expect(pos.addByBarcode("6299999999993")).rejects.toBeInstanceOf(PosError);
    expect(pos.lines()).toHaveLength(0);
    expect(await pos.mayTypePrice()).toBe(false);
  });

  it("a cashier with pos.price.override gets the line asking for its price; the sale waits for it (PRICE_REQUIRED)", async () => {
    const { pos } = await client(withOverride());
    const l = await pos.addItem(NO_PRICE.id);
    expect(l).toMatchObject({ needs_price: true });
    expect(await pos.mayTypePrice()).toBe(true);
    await expect(pos.checkout([{ method: "cash", amount: "1000", currency: "SDG" }])).rejects.toMatchObject({ code: "PRICE_REQUIRED" });
    await pos.setPrice(l!.id, "1000");
    await expect(pos.checkout([{ method: "cash", amount: "1000", currency: "SDG" }])).resolves.toMatchObject({ change_due: "0.00" });
  });
});

describe("owner decision 1 on the other ways in (review M-e, M-m)", () => {
  const NO_PRICE_W = { ...ITEMS.weighed, units: [{ ...ITEMS.weighed.units[0], prices: [] }] };
  const items = () => [...Object.values(ITEMS).filter((i) => i.id !== ITEMS.weighed.id), NO_PRICE_W];
  const override = (perms: boolean) => bootstrap().users.map((u) => (u.member_id === IDS.cashier && perms
    ? { ...u, permissions: [...u.permissions, "pos.price.override" as const] } : u));

  it("a scale label of an item with no price: refused for a cashier who may not type one", async () => {
    const { pos } = await client({ items: items() });
    // 20 | 00123 | 01250 | check: 1.250 kg of the weighed item (scale code 123)
    await expect(pos.addByBarcode("2000123012506")).rejects.toMatchObject({ code: "NO_PRICE", itemId: ITEMS.weighed.id });
    expect(pos.lines()).toHaveLength(0);
  });

  it("a quick button (an item and its unit, as addItem with a unit): refused the same way", async () => {
    const { pos } = await client({ items: items() });
    await expect(pos.addItem(NO_PRICE_W.id, NO_PRICE_W.units[0].id)).rejects.toMatchObject({ code: "NO_PRICE" });
    expect(pos.lines()).toHaveLength(0);
  });

  it("one more of a line waiting for its price (a cart held by a member who may type it) is refused too", async () => {
    const NP = { ...ITEMS.b, id: "00000000-0000-4000-8000-000000000161", code: "NP2",
      units: [{ ...ITEMS.b.units[0], id: "00000000-0000-4000-8000-000000000261", barcodes: ["6299999999986"], prices: [] }] };
    const db = await freshDb({ items: [...Object.values(ITEMS), NP], users: override(true) });
    const manager = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print: vi.fn() });
    await manager.openShift("0");
    await manager.addItem(NP.id);
    await manager.hold();
    // the same device, now a cashier without the right resumes it
    await db.users.update(IDS.cashier, { permissions: ["pos.use"] });
    const cashier = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print: vi.fn() });
    const [h] = await db.held.toArray();
    await cashier.resume(h.id);
    await expect(cashier.addItem(NP.id)).rejects.toMatchObject({ code: "NO_PRICE" });
    expect(cashier.lines()[0].qty).toBe("1");
  });
});

describe("discountLimit (M2)", () => {
  it("the branch limit and whether the cashier may go above it alone", async () => {
    const { pos } = await client();
    expect(await pos.discountLimit()).toEqual({ pct: "10", free: false });
  });
});
