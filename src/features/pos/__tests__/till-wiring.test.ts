import "fake-indexeddb/auto";
import { beforeEach, describe, expect, it, vi } from "vitest";

// N4b round 1, C1 / D3: the till's REAL upload path (PosApp's transport tillSend → syncPosBatchAction → pos_sync) under a session that is
// not the account the device has cached. The reviewer's probe: a slow start-up delta, then a sync that read the cached `me` sent the
// previous cashier's queue under the new session, where the server refused it for good (CASHIER_NOT_UPLOADER).
const session = vi.hoisted(() => ({ rpc: vi.fn(), getClaims: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({ rpc: session.rpc, auth: { getClaims: session.getClaims } }),
}));

import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "@/pos/client-service";
import { openPosDb, pendingOutbox, saveBootstrap, setSignedIn } from "@/pos/local-repository";
import { createTerminal } from "@/pos/terminal";
import { bootstrap, IDS, ITEMS } from "@/pos/__tests__/fixtures";
import { syncPosBatchAction } from "../actions";
import { tillSend } from "../components/till-transport";

const UA = "00000000-0000-4000-8000-0000000000a1"; // the cashier, whose queue it is
const UB = "00000000-0000-4000-8000-0000000000b1"; // the manager, signed in on the browser now
const NOW = () => new Date("2026-12-06T09:00:00Z");
const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });
const b = () => {
  const x = bootstrap();
  return { ...x, users: x.users.map((u) => (u.member_id === IDS.cashier ? { ...u, user_id: UA } : u.member_id === IDS.manager ? { ...u, user_id: UB } : u)) };
};

function fakeWin() {
  const win = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
  win.navigator = { onLine: true };
  win.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
  return win as unknown as Window;
}

/** a device whose fresh cache says the cashier is signed in, with the cashier's shift and a sale unsent */
async function deviceOfCashier(company: string) {
  const db = openPosDb(company);
  await saveBootstrap(db, b(), NOW().toISOString());
  await setSignedIn(db, UA);
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
  db.close();
}

/** the server's answers: the delta names `me` after `latency` ms */
const server = (me: string, latency: number) => async (url: string): Promise<ActionResult<unknown>> => {
  await new Promise((r) => setTimeout(r, latency));
  const x = b();
  if (url.startsWith("/api/pos/delta")) return ok({ ...x, items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me });
  return ok({ ...x, me });
};

let n = 0;
const company = () => `00000000-0000-4000-8000-00000000c${String(++n).padStart(3, "0")}`;

beforeEach(() => {
  vi.resetAllMocks();
  session.rpc.mockImplementation(async (_fn: string, args: { p_batch: { docs: { kind: string; seq: number }[] } }) => ({
    data: { server_time: "2026-12-06T09:00:30Z", results: args.p_batch.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" })) },
    error: null, status: 200,
  }));
});

describe("the till's real upload path (N4b round 1, C1)", () => {
  it("PosApp's transport passes the uploader to the action", async () => {
    const action = vi.fn(async () => ok({ results: [], server_time: "t" }));
    const send = tillSend(IDS.company, IDS.terminal, action);
    await send({ docs: [] }, UA);
    expect(action).toHaveBeenCalledWith({ companyId: IDS.company, terminalId: IDS.terminal, batch: { docs: [] }, uploaderUserId: UA });
  });

  it("probe C1: another member signed in, a slow start-up delta: the previous cashier's queue is never sent under the new session", async () => {
    const c = company();
    await deviceOfCashier(c);
    session.getClaims.mockResolvedValue({ data: { claims: { sub: UB } }, error: null });
    const term = createTerminal({ companyId: c, terminalId: IDS.terminal, send: tillSend(c, IDS.terminal, syncPosBatchAction), win: fakeWin(),
      fetchJson: server(UB, 50), now: NOW, locks: null, storage: null, session: null });
    await term.start();
    expect(term.status().identity).toBe("unconfirmed"); // the lock screen shows no name yet
    term.afterSave(); // a sale's upload request while the delta is still out
    await new Promise((r) => setTimeout(r, 150));
    await term.retry();
    const sent = session.rpc.mock.calls.filter(([fn, a]) => fn === "pos_sync" && (a as { p_batch: { docs: unknown[] } }).p_batch.docs.length > 0);
    expect(sent).toEqual([]);
    expect(term.status()).toMatchObject({ identity: "confirmed", me: IDS.manager, foreign: { owner: IDS.cashier, count: 2 } });
    expect(await pendingOutbox(term.db, 50)).toHaveLength(2);
    term.stop();
  });

  it("the cashier's own session: confirmed first, then the queue goes with the cashier as its named uploader", async () => {
    const c = company();
    await deviceOfCashier(c);
    session.getClaims.mockResolvedValue({ data: { claims: { sub: UA } }, error: null });
    const term = createTerminal({ companyId: c, terminalId: IDS.terminal, send: tillSend(c, IDS.terminal, syncPosBatchAction), win: fakeWin(),
      fetchJson: server(UA, 20), now: NOW, locks: null, storage: null, session: null });
    await term.start();
    await new Promise((r) => setTimeout(r, 100));
    await term.retry();
    expect(session.rpc.mock.calls.filter(([fn]) => fn === "pos_sync").length).toBeGreaterThan(0);
    expect(await pendingOutbox(term.db, 50)).toHaveLength(0);
    term.stop();
  });

  it("the session changed in another tab after the till confirmed: the action refuses, nothing posts under the new account", async () => {
    const c = company();
    await deviceOfCashier(c);
    session.getClaims.mockResolvedValue({ data: { claims: { sub: UA } }, error: null });
    let me = UA;
    const term = createTerminal({ companyId: c, terminalId: IDS.terminal, send: tillSend(c, IDS.terminal, syncPosBatchAction), win: fakeWin(),
      fetchJson: (url) => server(me, 0)(url), now: NOW, locks: null, storage: null, session: null });
    // the cashier's session: confirmed, the queue goes; then the session becomes the manager's (another tab) while the till stays open
    await term.start();
    // wait for the real conditions, not a fixed delay: the delta confirmed the account and the first queue has gone
    await vi.waitFor(async () => {
      expect(term.status().identity).toBe("confirmed");
      expect(await pendingOutbox(term.db, 50)).toHaveLength(0);
    }, { timeout: 5000, interval: 10 });
    session.rpc.mockClear();
    const pos = createPosClient({ db: term.db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
    session.getClaims.mockResolvedValue({ data: { claims: { sub: UB } }, error: null });
    me = UB;
    await term.retry();
    expect(session.rpc.mock.calls.filter(([fn]) => fn === "pos_sync")).toEqual([]);
    expect(term.status()).toMatchObject({ me: IDS.manager, foreign: { owner: IDS.cashier, count: 1 } });
    term.stop();
  });
});
