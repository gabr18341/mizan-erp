import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createRefreshTriggers } from "../events";
import { createPinGuard } from "../pin";
import { freshDb, IDS } from "./fixtures";

function fakeDoc() {
  const t = new EventTarget() as EventTarget & { visibilityState: "visible" | "hidden" };
  t.visibilityState = "visible";
  return t;
}

describe("events.onRefreshTrigger", () => {
  it("two 'visible' events within 30 seconds make one delta request", () => {
    let clock = 0;
    const win = new EventTarget();
    const doc = fakeDoc();
    const triggers = createRefreshTriggers({ win, doc, now: () => clock });
    const cb = vi.fn();
    const off = triggers.onRefreshTrigger(cb);
    doc.dispatchEvent(new Event("visibilitychange"));
    clock = 30_000;
    doc.dispatchEvent(new Event("visibilitychange"));
    expect(cb).toHaveBeenCalledTimes(1);
    expect(cb).toHaveBeenCalledWith("visible");
    clock = 61_000;
    win.dispatchEvent(new Event("online"));
    expect(cb).toHaveBeenLastCalledWith("online");
    clock = 130_000;
    triggers.shiftOpened();
    expect(cb).toHaveBeenLastCalledWith("shift_open");
    expect(cb).toHaveBeenCalledTimes(3);
    off();
    clock = 500_000;
    win.dispatchEvent(new Event("online"));
    expect(cb).toHaveBeenCalledTimes(3);
  });

  it("a hidden page does not trigger", () => {
    const doc = fakeDoc();
    doc.visibilityState = "hidden";
    const cb = vi.fn();
    createRefreshTriggers({ win: new EventTarget(), doc, now: () => 0 }).onRefreshTrigger(cb);
    doc.dispatchEvent(new Event("visibilitychange"));
    expect(cb).not.toHaveBeenCalled();
  });
});

describe("pin.verify", () => {
  it("checks the cached bcrypt hash; 5 wrong PINs lock the member for 5 minutes", async () => {
    const db = await freshDb();
    let clock = 1_000_000;
    const pin = createPinGuard({ db, now: () => clock });
    expect(await pin.verify(IDS.manager, "4321")).toBe(true);
    for (let k = 0; k < 5; k++) expect(await pin.verify(IDS.manager, "0000")).toBe(false);
    expect(await pin.lockedUntil(IDS.manager)).toBe(clock + 5 * 60_000);
    expect(await pin.verify(IDS.manager, "4321")).toBe(false); // locked, even with the right PIN
    expect(await pin.verify(IDS.cashier, "1234")).toBe(true); // another member is not affected
    clock += 5 * 60_000 + 1;
    expect(await pin.verify(IDS.manager, "4321")).toBe(true);
    expect(await pin.lockedUntil(IDS.manager)).toBeNull();
  });

  it("an unknown member or one without a POS PIN never passes", async () => {
    const db = await freshDb();
    const pin = createPinGuard({ db, now: () => 0 });
    expect(await pin.verify("00000000-0000-4000-8000-00000000ffff", "1234")).toBe(false);
    expect(await pin.verify(IDS.owner, "1234")).toBe(false); // the owner set no POS PIN
  });

  it("E2-C3: only the POS PIN hash counts; an approval-PIN hash in the cache is never used", async () => {
    const db = await freshDb();
    const bcrypt = (await import("bcryptjs")).default;
    await db.users.update(IDS.owner, { pin_hash: bcrypt.hashSync("9999", 4) } as never);
    expect(await createPinGuard({ db, now: () => 0 }).verify(IDS.owner, "9999")).toBe(false);
  });

  it("E3-M9: wrong PINs checked at the same time are all counted", async () => {
    const db = await freshDb();
    const pin = createPinGuard({ db, now: () => 1_000 });
    await Promise.all(Array.from({ length: 5 }, () => pin.verify(IDS.manager, "0000")));
    expect(await pin.lockedUntil(IDS.manager)).toBe(1_000 + 5 * 60_000);
  });
});
