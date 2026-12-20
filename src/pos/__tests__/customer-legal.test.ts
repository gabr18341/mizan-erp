import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { customerLegal, saveDelta } from "../local-repository";
import type { PosDelta, ServerCustomer } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// M5 (migration 20270121000005, decision G): pos_customers_json adds customer_type, tax_number and commercial_registration to each customer.
// An older device ignores them; a newer device reads a payload (or a cache) without them as unknown. Never the national ID on a device.

const NOW = () => new Date("2026-12-06T09:00:00Z");

function delta(over: Partial<PosDelta> = {}): PosDelta {
  const common: Partial<ReturnType<typeof bootstrap>> = bootstrap();
  delete common.stock;
  return { ...(common as PosDelta), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", ...over };
}

const credit = () => bootstrap().customers.find((c) => c.id === IDS.credit)!;

describe("the customer's legal data on the till (M5)", () => {
  it("a cache written from an older server's payload (no M5 keys) reads as unknown, and selling works as before", async () => {
    const db = await freshDb();
    const cached = await db.customers.get(IDS.credit);
    expect(cached).toBeDefined();
    expect("customer_type" in cached! || "tax_number" in cached!).toBe(false);
    expect(customerLegal(cached)).toEqual({ type: null, taxNumber: null, commercialRegistration: null });
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await pos.setCustomer(IDS.credit);
    expect(await pos.canSellOnCredit(IDS.credit, "5000")).toEqual({ ok: true });
  });

  it("a newer payload is kept: type, tax number, registration (and the earlier fields unchanged)", async () => {
    const c: ServerCustomer = { ...credit(), customer_type: "company", tax_number: "300-123", commercial_registration: "CR-9" };
    const db = await freshDb({ customers: [bootstrap().customers[0], c] });
    const cached = await db.customers.get(IDS.credit);
    expect(customerLegal(cached)).toEqual({ type: "company", taxNumber: "300-123", commercialRegistration: "CR-9" });
    expect(cached).toMatchObject({ name: "عميل آجل", phone: "0912345678", balance: "60000", credit_limit: "100000", payment_terms_days: 30 });
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await pos.setCustomer(IDS.credit);
    const a = await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    expect(a).not.toBeNull();
    expect(await pos.canSellOnCredit(IDS.credit, "40000")).toEqual({ ok: true });
  });

  it("a delta brings the change to a customer cached before M5", async () => {
    const db = await freshDb();
    await saveDelta(db, delta({ customers: [{ ...credit(), customer_type: "individual", tax_number: null, commercial_registration: null }] }));
    expect(customerLegal(await db.customers.get(IDS.credit))).toEqual({ type: "individual", taxNumber: null, commercialRegistration: null });
    await saveDelta(db, delta({ customers: [{ ...credit(), customer_type: "company", tax_number: "77", commercial_registration: null }] }));
    expect(customerLegal(await db.customers.get(IDS.credit))).toEqual({ type: "company", taxNumber: "77", commercialRegistration: null });
  });

  it("never keeps a national ID, an e-mail or a contact person, whatever a server sends", async () => {
    const rogue = { ...credit(), customer_type: "individual", national_id: "NID-1", email: "a@example.com", contact_name: "x" } as ServerCustomer;
    const db = await freshDb({ customers: [bootstrap().customers[0], rogue] });
    const cached = (await db.customers.get(IDS.credit)) as Record<string, unknown> | undefined;
    expect(cached?.national_id).toBeUndefined();
    expect(cached?.email).toBeUndefined();
    expect(cached?.contact_name).toBeUndefined();
    await saveDelta(db, delta({ customers: [rogue] }));
    expect(JSON.stringify(await db.customers.toArray())).not.toMatch(/NID-1|a@b\.sd/);
  });

  it("reads an unknown type or a blank number as unknown", () => {
    expect(customerLegal({ customer_type: "shop" as "company", tax_number: "  ", commercial_registration: undefined }))
      .toEqual({ type: null, taxNumber: null, commercialRegistration: null });
    expect(customerLegal(null)).toEqual({ type: null, taxNumber: null, commercialRegistration: null });
  });
});
