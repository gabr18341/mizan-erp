import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "../client-service";
import { getBlocked, getMeta, saveBootstrap, setMeta } from "../local-repository";
import type { SyncBatch, SyncResponse } from "../protocol";
import { createTerminal } from "../terminal";
import { bootstrap, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");

/** a window with the parts the terminal uses */
function fakeWin(onLine = true) {
  const win = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
  win.navigator = { onLine };
  win.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
  return win as unknown as Window;
}

let n = 0;
function terminal(send: (b: SyncBatch) => Promise<ActionResult<SyncResponse>>, fetchJson: (url: string) => Promise<ActionResult<unknown>>,
  storage: { persist?: () => Promise<boolean>; persisted?: () => Promise<boolean> } | null = null) {
  n += 1;
  return createTerminal({ companyId: `${IDS.company}-t${n}-${Math.random()}`, terminalId: IDS.terminal, send, win: fakeWin(), fetchJson, now: NOW, locks: null, storage });
}
const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });

async function sellOne(t: ReturnType<typeof terminal>) {
  await setMeta(t.db, "me", "u1");
  const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
  if (!(await pos.currentShift())) await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  return pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
}

describe("terminal (fix wave 3)", () => {
  it("item 8: a revoked terminal stops selling at the next contact and says why; the queue is kept", async () => {
    const t = terminal(async () => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }), async () => ok({ ...bootstrap(), me: "u1" }));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE"));
    expect(await getBlocked(t.db)).toMatchObject({ code: "TERMINAL_NOT_ACTIVE" });
    expect(await t.db.users.count()).toBe(0); // the PIN hashes are gone
    expect(await t.db.outbox.where("status").equals("pending").count()).toBe(2); // the shift and the sale are kept
    const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toMatchObject({ code: "BLOCKED" });
    t.stop();
  });

  it("item 8: a successful contact lifts the block and the queue uploads", async () => {
    let revoked = true;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => revoked ? { ok: false, code: "NOT_AUTHENTICATED" }
      : ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) }));
    const t = terminal(send, async () => ok({ ...bootstrap(), me: "u1" }));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("NOT_AUTHENTICATED"));
    expect(await t.db.users.count()).toBe(3); // a session that ended wipes nothing
    revoked = false;
    t.afterSave();
    await vi.waitFor(() => expect(t.status().pending).toBe(0));
    expect(t.status().blocked).toBeUndefined();
    t.stop();
  });

  it("item 9: a stale server action makes an update ready, not 'offline'", async () => {
    const t = terminal(async () => {
      throw new Error("Failed to find Server Action \"abc\". This request might be from an older or newer deployment.");
    }, async () => ok({ ...bootstrap(), me: "u1" }));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().updateReady).toBe(true));
    expect(t.status().pending).toBe(2);
    t.stop();
  });

  it("E3-M10: a failed re-bootstrap after 7 days opens on the cached data", async () => {
    const t = terminal(async () => ({ ok: false, code: "UNKNOWN" }), async () => ({ ok: false, code: "RATE_LIMITED" }));
    await saveBootstrap(t.db, bootstrap(), "2026-11-20T00:00:00Z"); // 16 days old
    await t.start();
    expect(t.status().phase).toBe("ready");
    t.stop();
  });

  it("E3-I9: storage is made persistent, the server's last number and open shift are taken on bootstrap", async () => {
    const persist = vi.fn(async () => true);
    const b = bootstrap();
    const open = { id: "00000000-0000-7000-8000-0000000000cc", opened_at: "2026-12-06T07:00:00Z", opening_cash: 0, cashier_member_id: IDS.cashier };
    const t = terminal(async () => ({ ok: false, code: "UNKNOWN" }),
      async () => ok({ ...b, terminal: { ...b.terminal, last_number: 7 }, open_shift: open, me: "u1" }), { persist, persisted: async () => false });
    await t.start();
    await vi.waitFor(() => expect(t.status().persisted).toBe(true));
    expect(persist).toHaveBeenCalled();
    expect(await t.db.shifts.get(open.id)).toMatchObject({ status: "open" });
    const inv = await sellOne(t);
    expect(inv.number).toBe("MAIN1-000008");
    expect(inv.shift_client_uuid).toBe(open.id);
    expect(await getMeta(t.db, "me")).toBe("u1");
    t.stop();
  });

  it("tells the cashier when the browser refuses persistent storage", async () => {
    const t = terminal(async () => ({ ok: false, code: "UNKNOWN" }), async () => ok({ ...bootstrap(), me: "u1" }),
      { persist: async () => false, persisted: async () => false });
    await t.start();
    await vi.waitFor(() => expect(t.status().persisted).toBe(false));
    t.stop();
  });
});
