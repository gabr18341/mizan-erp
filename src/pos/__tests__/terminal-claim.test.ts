import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "../client-service";
import { getMeta, openPosDb, saveBootstrap, setMeta } from "../local-repository";
import type { SyncBatch, SyncResponse } from "../protocol";
import { createTerminal } from "../terminal";
import { bootstrap, IDS, ITEMS } from "./fixtures";

// nav round N3: the device database is one per company and its outbox carries no terminal id, so a page opened as ANOTHER terminal
// would upload the old terminal's documents under the new id. The database records its terminal; the switch is refused while
// documents wait, and starts clean otherwise.
const NOW = () => new Date("2026-12-06T09:00:00Z");
const OTHER = "00000000-0000-4000-8000-0000000000aa";

function fakeWin() {
  const win = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
  win.navigator = { onLine: true };
  win.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
  return win as unknown as Window;
}

const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });

/** bootstrap answers for whichever terminal asks (the fixture with that terminal's id and code) */
const fetchFor = (fetched: string[]) => async (url: string): Promise<ActionResult<unknown>> => {
  fetched.push(url);
  const terminal = new URLSearchParams(url.split("?")[1]).get("terminal") ?? IDS.terminal;
  const b = bootstrap();
  if (url.startsWith("/api/pos/bootstrap")) {
    return ok({ ...b, terminal: { ...b.terminal, id: terminal, code: terminal === IDS.terminal ? "MAIN1" : "MAIN2" }, me: "u1" });
  }
  if (url.startsWith("/api/pos/delta")) return ok({ ...b, items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
  return ok({ signed_in: true });
};

let n = 0;
function companyId() {
  n += 1;
  return `${IDS.company}-claim${n}-${Math.random()}`;
}

function open(company: string, terminalId: string, send: (b: SyncBatch) => Promise<ActionResult<SyncResponse>>, fetched: string[] = []) {
  return createTerminal({ companyId: company, terminalId, send, win: fakeWin(), fetchJson: fetchFor(fetched), now: NOW, locks: null, storage: null });
}

/** a sale left in the outbox of `company`'s database while it is the fixture terminal's (nothing uploaded: offline) */
async function leaveUnsentSale(company: string) {
  const db = openPosDb(company);
  await saveBootstrap(db, bootstrap(), NOW().toISOString());
  await setMeta(db, "me", "u1");
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
  db.close();
}

describe("terminal: the device database belongs to one terminal (nav round N3)", () => {
  it("opened as another terminal while documents of the old one wait: refused, says which terminal and how many, uploads nothing", async () => {
    const company = companyId();
    await leaveUnsentSale(company);
    const send = vi.fn(async (b: SyncBatch) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) }));
    const fetched: string[] = [];
    const t = open(company, OTHER, send, fetched);
    await t.start();
    expect(t.status()).toMatchObject({
      phase: "failed", error: "TERMINAL_SWITCH_PENDING",
      switchRefused: { terminal: { id: IDS.terminal, code: "MAIN1", name: "جهاز 1" }, unsent: 2 }, // the shift open and the sale
    });
    // nothing left the device, not even on a later "online" event; the old terminal's data is untouched
    t.refresh();
    await t.retry();
    expect(send).not.toHaveBeenCalled();
    expect(fetched).toEqual([]);
    expect(await t.db.outbox.where("status").equals("pending").count()).toBe(2);
    expect((await getMeta<{ id: string }>(t.db, "terminal"))?.id).toBe(IDS.terminal);
    t.stop();

    // the old terminal's own address still opens and uploads them
    const back = open(company, IDS.terminal, send);
    await back.start();
    expect(back.status().phase).toBe("ready");
    await vi.waitFor(() => expect(send).toHaveBeenCalled());
    back.stop();
  });

  it("opened as another terminal with nothing left to upload: the old data is wiped and the new terminal bootstraps", async () => {
    const company = companyId();
    const db = openPosDb(company);
    await saveBootstrap(db, bootstrap(), NOW().toISOString());
    await setMeta(db, "numberCounter", 41);
    await db.held.put({ id: "h1" } as never);
    await db.outbox.add({ key: "old", kind: "invoice", doc: {} as never, status: "synced", attempts: 1, seq: 1, syncedAt: "2026-12-05T00:00:00Z" });
    db.close();
    const send = vi.fn(async () => ok({ server_time: "2026-12-06T09:00:30Z", results: [] }));
    const fetched: string[] = [];
    const t = open(company, OTHER, send, fetched);
    await t.start();
    expect(t.status().phase).toBe("ready");
    expect(fetched.some((u) => u.startsWith("/api/pos/bootstrap") && u.includes(OTHER))).toBe(true);
    expect(await getMeta<string>(t.db, "owner")).toBe(OTHER);
    expect((await getMeta<{ id: string; code: string }>(t.db, "terminal"))).toMatchObject({ id: OTHER, code: "MAIN2" });
    expect(await getMeta(t.db, "numberCounter")).toBeUndefined(); // the new terminal numbers its own series
    expect(await t.db.held.count()).toBe(0);
    // review N3 m-7: the page says what the switch cleared
    expect(t.status().switched).toMatchObject({ from: { id: IDS.terminal, code: "MAIN1" }, heldCleared: 1, shiftOpen: false });
    expect(await t.db.outbox.count()).toBe(0);
    t.stop();
  });

  it("an install from before the record: it counts the terminal of its last bootstrap, and a database with nothing adopts the page's terminal", async () => {
    // nothing at all: adopted, no reset needed
    const fresh = companyId();
    const t1 = open(fresh, OTHER, vi.fn());
    await t1.start();
    expect(await getMeta<string>(t1.db, "owner")).toBe(OTHER);
    expect(t1.status().phase).toBe("ready");
    t1.stop();

    // an existing install (bootstrap of the fixture terminal, no owner record) opened as that same terminal: adopts it, keeps its data
    const existing = companyId();
    await leaveUnsentSale(existing);
    const send = vi.fn(async (b: SyncBatch) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) }));
    const t2 = open(existing, IDS.terminal, send);
    await t2.start();
    expect(t2.status().phase).toBe("ready");
    expect(await getMeta<string>(t2.db, "owner")).toBe(IDS.terminal);
    await vi.waitFor(() => expect(send).toHaveBeenCalled());
    t2.stop();
  });

  it("another tab took the database for another terminal: this page stops uploading and says so", async () => {
    const company = companyId();
    const send = vi.fn(async () => ok({ server_time: "2026-12-06T09:00:30Z", results: [] }));
    const t = open(company, IDS.terminal, send);
    await t.start();
    expect(t.status().phase).toBe("ready");
    // a second tab opens the device as another terminal (nothing waits to upload: it resets and takes the database)
    const other = open(company, OTHER, vi.fn(async () => ok({ server_time: "2026-12-06T09:00:30Z", results: [] })));
    await other.start();
    expect(other.status().phase).toBe("ready");
    await vi.waitFor(() => expect(t.status()).toMatchObject({ phase: "failed", error: "TERMINAL_SWITCHED" }));
    send.mockClear();
    await t.retry();
    expect(send).not.toHaveBeenCalled();
    other.stop();
    t.stop();
  });

  it("without the tabs' signal, the record is read again before a delta writes: the page stops", async () => {
    const company = companyId();
    const fetched: string[] = [];
    const t = open(company, IDS.terminal, vi.fn(), fetched);
    await t.start();
    await setMeta(t.db, "owner", OTHER); // what another tab's claim leaves
    fetched.length = 0;
    await t.refresh();
    expect(fetched).toEqual([]);
    expect(t.status()).toMatchObject({ phase: "failed", error: "TERMINAL_SWITCHED" });
    t.stop();
  });
});
