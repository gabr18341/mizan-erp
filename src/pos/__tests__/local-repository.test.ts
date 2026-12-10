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
