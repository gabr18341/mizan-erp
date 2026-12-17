import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { adoptServerShift, applySyncResults, getBlocked, pendingOutbox, saveDelta, setBlocked, snapshotTime } from "../local-repository";
import type { PosDelta } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");

function delta(over: Partial<PosDelta> = {}): PosDelta {
  const common: Partial<ReturnType<typeof bootstrap>> = bootstrap();
  delete common.stock;
  return { ...(common as PosDelta), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", ...over };
}

describe("E3-I5: offline credit after a delta that carries the customer", () => {
  it("does not count an uploaded credit invoice twice", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    // limit 100,000, bootstrap balance 60,000; sell 30,000 on credit
    await pos.setCustomer(IDS.credit);
    const a = await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    pos.setQty(a!.id, "6");
    await pos.checkout([{ method: "credit", amount: "30000", currency: "SDG" }]);
    // it uploads (the server's clock 09:01)
    const rows = await pendingOutbox(db, 50);
    await applySyncResults(db, rows.map((row) => ({ row, result: { kind: row.kind, seq: row.seq, client_uuid: row.key, status: "posted" as const } })),
      "2026-12-06T09:01:00Z");
    // before any delta: 60,000 cached + 30,000 uploaded since the snapshot
    expect(await pos.canSellOnCredit(IDS.credit, "15000")).toEqual({ ok: false, reason: "LIMIT" });
    expect(await pos.canSellOnCredit(IDS.credit, "5000")).toEqual({ ok: true });
    // the customer's phone changes: the delta brings the customer with its current balance, 90,000, which includes the sale
    const c = bootstrap().customers.find((x) => x.id === IDS.credit)!;
    await saveDelta(db, delta({ customers: [{ ...c, phone: "0999999999", balance: "90000" }] }));
    expect((await db.customers.get(IDS.credit))?.snapshot_at).toBe(snapshotTime("2026-12-06T09:10:00Z"));
    expect(await pos.canSellOnCredit(IDS.credit, "5000")).toEqual({ ok: true });
    expect(await pos.canSellOnCredit(IDS.credit, "10001")).toEqual({ ok: false, reason: "LIMIT" });
  });

  it("the snapshot is the server's real clock: server_time + 1 minute (pos_delta lags it on purpose)", () => {
    expect(snapshotTime("2026-12-06T09:10:00Z")).toBe("2026-12-06T09:11:00.000Z");
  });
});

describe("E3-I9: the server's open shift", () => {
  const open = { id: "00000000-0000-7000-8000-0000000000aa", opened_at: "2026-12-06T07:00:00Z", opening_cash: 1000, cashier_member_id: IDS.cashier };
  it("is adopted when the device has none, never twice, never over a local one", async () => {
    const db = await freshDb();
    expect(await adoptServerShift(db, open)).toBe(true);
    expect(await db.shifts.get(open.id)).toMatchObject({ status: "open", opening_cash: "1000.00" });
    expect(await adoptServerShift(db, open)).toBe(false);
    await db.shifts.update(open.id, { status: "closed" }); // closed here, the close still in the queue: the server still says open
    expect(await adoptServerShift(db, open)).toBe(false);
    expect(await adoptServerShift(db, { ...open, id: "00000000-0000-7000-8000-0000000000bb" })).toBe(true);
    expect(await adoptServerShift(db, null)).toBe(false);
  });
});

describe("E3-I10: a blocked device", () => {
  it("keeps the queue; a revocation also forgets the members' PIN hashes and the customers", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await setBlocked(db, "SUBSCRIPTION_READ_ONLY", "t", false);
    expect(await getBlocked(db)).toEqual({ code: "SUBSCRIPTION_READ_ONLY", at: "t" });
    expect(await db.users.count()).toBe(3);
    await setBlocked(db, "TERMINAL_NOT_ACTIVE", "t", true);
    expect(await db.users.count()).toBe(0);
    expect(await db.customers.count()).toBe(0);
    expect(await pendingOutbox(db, 50)).toHaveLength(1);
  });
});

describe("round 1 m6/m8: the issues a delta brings", () => {
  it("a resolved shift_close issue updates the close row, not the shift open", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    const shift = await pos.openShift("0");
    await pos.closeShift("0");
    const closeKey = `close:${shift.client_uuid}`;
    await db.outbox.update(shift.client_uuid, { status: "synced" });
    await db.outbox.update(closeKey, { status: "rejected", issueId: "c1", lastError: "VALIDATION_FAILED" });
    await saveDelta(db, delta({ issues: [{ issue_id: "c1", client_uuid: shift.client_uuid, doc_type: "shift_close", kind: "rejected", status: "resolved", invoice_id: null, invoice_number: null }] }));
    const close = await db.outbox.get(closeKey);
    expect(close?.status).toBe("synced");
    expect(close?.lastError).toBeUndefined();
    expect(await db.outbox.get(shift.client_uuid)).toMatchObject({ status: "synced" });
  });

  it("a refused close the cashier's own close replaced (resolution 'superseded', N6 rule F) leaves the queue as not posted", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    const shift = await pos.openShift("0");
    await pos.closeShift("0");
    const closeKey = `close:${shift.client_uuid}`;
    await db.outbox.update(shift.client_uuid, { status: "synced" });
    await db.outbox.update(closeKey, { status: "rejected", issueId: "c2", lastError: "VALIDATION_FAILED" });
    await saveDelta(db, delta({ issues: [{ issue_id: "c2", client_uuid: shift.client_uuid, doc_type: "shift_close", kind: "rejected", status: "resolved", resolution: "superseded", invoice_id: null, invoice_number: null }] }));
    expect(await db.outbox.get(closeKey)).toMatchObject({ status: "discarded", superseded: true });
  });

  it("a review closed on the server (resolved, or 'attached' when its shift arrived) leaves the till's follow-up list", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    await db.outbox.update(inv.client_uuid, { status: "synced", issueId: "r1", reviewCodes: ["SHIFT_UNKNOWN"] });
    await saveDelta(db, delta({ issues: [{ issue_id: "r1", client_uuid: inv.client_uuid, doc_type: "invoice", kind: "review", status: "resolved", invoice_id: inv.client_uuid, invoice_number: inv.number }] }));
    expect((await db.outbox.get(inv.client_uuid))?.reviewCodes).toBeUndefined();
  });

  it("fix wave 6 round 1: an accepted review shows as reviewed ('reviewed'), a shift's arrival as attached; without the key, as reviewed", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    const ids: string[] = [];
    for (let k = 0; k < 3; k++) {
      await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
      const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
      await db.outbox.update(inv.client_uuid, { status: "synced", issueId: `r${k}`, reviewCodes: ["DISCOUNT_UNAPPROVED"] });
      ids.push(inv.client_uuid);
    }
    const review = (k: number, resolution?: "reviewed" | "attached") => ({ issue_id: `r${k}`, client_uuid: ids[k], doc_type: "invoice" as const, kind: "review" as const,
      status: "resolved" as const, invoice_id: ids[k], invoice_number: null, ...(resolution ? { resolution } : {}) });
    await saveDelta(db, delta({ issues: [review(0, "reviewed"), review(1, "attached"), review(2)] }));
    expect(await db.outbox.get(ids[0])).toMatchObject({ status: "synced", reviewOutcome: "reviewed" });
    expect((await db.outbox.get(ids[0]))?.reviewCodes).toBeUndefined();
    expect(await db.outbox.get(ids[1])).toMatchObject({ reviewOutcome: "attached" });
    expect(await db.outbox.get(ids[2])).toMatchObject({ reviewOutcome: "reviewed" });
  });

  it("fix wave 6 round 1: a refused document follows its resolution when the server sends it", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    await db.outbox.update(inv.client_uuid, { status: "rejected", issueId: "i9", lastError: "TAX_UNEXPLAINED" });
    await saveDelta(db, delta({ issues: [{ issue_id: "i9", client_uuid: inv.client_uuid, doc_type: "invoice", kind: "rejected", status: "discarded", resolution: "discard", invoice_id: null, invoice_number: null }] }));
    expect(await db.outbox.get(inv.client_uuid)).toMatchObject({ status: "discarded" });
  });

  it("a refused invoice retried by the back office becomes synced on the device; one discarded becomes discarded", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    const ids: string[] = [];
    for (let k = 0; k < 2; k++) {
      await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
      const inv = await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
      await db.outbox.update(inv.client_uuid, { status: "rejected", issueId: `i${k}`, lastError: "INSUFFICIENT_STOCK" });
      ids.push(inv.client_uuid);
    }
    const issue = (k: number, status: "resolved" | "discarded") =>
      ({ issue_id: `i${k}`, client_uuid: ids[k], doc_type: "invoice" as const, kind: "rejected" as const, status, invoice_id: status === "resolved" ? ids[k] : null, invoice_number: null });
    await saveDelta(db, delta({ issues: [issue(0, "resolved"), issue(1, "discarded")] }));
    expect(await db.outbox.get(ids[0])).toMatchObject({ status: "synced", serverId: ids[0] });
    expect(await db.outbox.get(ids[1])).toMatchObject({ status: "discarded" });
  });
});

describe("review M1: the till reads the items again only when they changed", () => {
  it("a bootstrap stamps the items; a delta without items keeps the stamp; one with items, or a deleted item, changes it", async () => {
    const { getMeta, ITEMS_AT } = await import("../local-repository");
    const db = await freshDb();
    const first = await getMeta<string>(db, ITEMS_AT);
    expect(first).toBeTruthy();
    await saveDelta(db, delta());
    expect(await getMeta<string>(db, ITEMS_AT)).toBe(first);
    await saveDelta(db, delta({ items: [{ ...ITEMS.a, name_ar: "اسم جديد" }] }));
    const second = await getMeta<string>(db, ITEMS_AT);
    expect(second).not.toBe(first);
    await saveDelta(db, delta({ deleted_items: [ITEMS.b.id] }));
    expect(await getMeta<string>(db, ITEMS_AT)).not.toBe(second);
  });

  it("pricingKey changes with what prices a card (the rate, the customer's list), not with an unrelated delta", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    const k0 = await pos.pricingKey();
    await saveDelta(db, delta());
    expect(await pos.pricingKey()).toBe(k0);
    await db.rates.put({ currency: "USD", rate: "3000", effective_at: "2026-12-06T09:20:00Z" });
    expect(await pos.pricingKey()).not.toBe(k0);
  });
});
