import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { zReport } from "../z-report";
import { freshDb, IDS, ITEMS } from "./fixtures";

describe("zReport", () => {
  it("sums the shift's invoices by payment method and agrees with the close's expected cash", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: () => new Date("2026-12-06T09:00:00Z") });
    const shift = await pos.openShift("10000");
    await pos.cashMovement("out", "500", IDS.expense, "نثرية");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout([{ method: "cash", amount: "6000", currency: "SDG" }]);
    await pos.addByBarcode(ITEMS.b.units[0].barcodes[0]);
    await pos.checkout([{ method: "bank", amount: "3000", currency: "SDG", reference: "TX1" }]);
    const before = await zReport(db, shift.client_uuid);
    expect(before).toMatchObject({
      invoices: 2, total: "8000.00", opening: "10000.00", cashIn: "0.00", cashOut: "500.00", expectedCash: "14500.00", counted: null,
      byMethod: { cash: "5000.00", bank: "3000.00", credit: "0.00", cash_usd: "0.00" },
    });
    const close = await pos.closeShift("14400");
    expect(close.expected_cash).toBe(before!.expectedCash);
    expect(await zReport(db, shift.client_uuid)).toMatchObject({ counted: "14400.00", difference: "-100.00", closedAt: close.closed_at });
  });
});
