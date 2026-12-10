import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "../client-service";
import { handOverStep } from "../hand-over";
import {
  addOutbox, docOwner, foreignQueue, getMeta, openPosDb, pendingOutbox, reconcileOpenShift, saveBootstrap, setMeta, setSignedIn, signedInMember,
} from "../local-repository";
import type { PosDb } from "../local-repository";
import { UPLOADER_CHANGED } from "../protocol";
import type { SyncBatch, SyncResponse } from "../protocol";
import { createSyncWorker } from "../sync-worker";
import { createTerminal } from "../terminal";
import type { PosShiftDoc } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// Owner decision O41 (nav N6 server, N4b device): selling under cashier rotation is forbidden. The till sells only as the account signed
// in on the device; a device never uploads one member's documents under another member's session, and nothing is sold behind them.

const NOW = () => new Date("2026-12-06T09:00:00Z");
const CASH = [{ method: "cash" as const, amount: "5000", currency: "SDG" as const }];
const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });
const posted = (b: SyncBatch): ActionResult<SyncResponse> =>
  ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) });

/** a sale by `cashier` (its own till, its account signed in), left unsent */
async function sellAs(db: PosDb, cashier: string, user: string, openShift = true) {
  await setSignedIn(db, user);
  const pos = createPosClient({ db, cashierMemberId: cashier, now: NOW });
  if (openShift) await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  return { pos, invoice: await pos.checkout(CASH) };
}

const uploaderOf = (db: PosDb) => async () => {
  const userId = await getMeta<string | null>(db, "me");
  return userId ? { userId, memberId: await signedInMember(db) } : null;
};

describe("O41: every document carries the member signed in on the device", () => {
  it("the shift, the sale, the drawer movement and the close are the signed-in member's; a till opened for anyone else writes nothing", async () => {
    const db = await freshDb({}, "u1");
    const { pos, invoice } = await sellAs(db, IDS.cashier, "u1");
    expect(invoice.cashier_member_id).toBe(IDS.cashier);
    const rows = await pendingOutbox(db, 50);
    expect((rows[0].doc as PosShiftDoc).cashier_member_id).toBe(IDS.cashier);
    await pos.cashMovement("out", "100", IDS.expense);
    for (const r of await pendingOutbox(db, 50)) expect(await docOwner(db, r)).toBe(IDS.cashier);

    // the account signed in changes (a delta's `me`): the till still open for the cashier may not write one more document
    await setSignedIn(db, "u2");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await expect(pos.checkout(CASH)).rejects.toMatchObject({ code: "NOT_SIGNED_IN" });
    await expect(pos.cashMovement("in", "10", IDS.expense)).rejects.toMatchObject({ code: "NOT_SIGNED_IN" });
    await expect(pos.closeShift("0")).rejects.toMatchObject({ code: "NOT_SIGNED_IN" });
  });

  it("the signed-in member is known after a block wiped the member list (meta meMember), and not for another user id", async () => {
    const db = await freshDb({}, null);
    await setSignedIn(db, "u2");
    expect(await signedInMember(db)).toBe(IDS.manager);
    await db.users.clear();
    expect(await signedInMember(db)).toBe(IDS.manager);
    await setMeta(db, "me", "u9");
    expect(await signedInMember(db)).toBeNull();
  });
});

describe("O41: the hand-over order", () => {
  it("offline first (keep selling), then close the shift, then upload, then sign out", () => {
    expect(handOverStep({ online: false, shiftOpen: true, unsent: 3 })).toBe("offline");
    expect(handOverStep({ online: false, shiftOpen: false, unsent: 0 })).toBe("offline");
    expect(handOverStep({ online: true, shiftOpen: true, unsent: 3 })).toBe("close_shift");
    expect(handOverStep({ online: true, shiftOpen: false, unsent: 1 })).toBe("upload");
    expect(handOverStep({ online: true, shiftOpen: false, unsent: 0 })).toBe("sign_out");
  });
});

describe("O41: a member never uploads or sells on another member's queue", () => {
  it("the cashier's unsent sale: the manager's session uploads nothing and sells nothing; the cashier's session uploads it", async () => {
    const db = await freshDb({}, "u1");
    await sellAs(db, IDS.cashier, "u1");
    await setSignedIn(db, "u2"); // the manager signed in on the device
    expect(await foreignQueue(db, IDS.manager)).toMatchObject({ owner: IDS.cashier, count: 2 });
    const send = vi.fn(async (b: SyncBatch, user?: string) => (user ? posted(b) : posted(b)));
    const worker = createSyncWorker({ db, send, uploader: uploaderOf(db), sleep: async () => {} });
    expect(await worker.run()).toMatchObject({ foreign: true, posted: 0 });
    expect(send).not.toHaveBeenCalled();
    // nothing is written under the manager behind the cashier's documents
    const mgr = createPosClient({ db, cashierMemberId: IDS.manager, now: NOW });
    await expect(mgr.openShift("0")).rejects.toMatchObject({ code: "FOREIGN_QUEUE" });

    await setSignedIn(db, "u1");
    expect(await worker.run()).toMatchObject({ posted: 2 });
    expect(send).toHaveBeenCalledTimes(2); // the shift open ends its request
    expect(send.mock.calls.map((c) => c[1])).toEqual(["u1", "u1"]); // each request names the user it is meant for
    expect(await foreignQueue(db, IDS.cashier)).toBeNull();
  });

  it("an install from before O41 (cashiers switched by PIN): each member uploads only their own documents, in queue order", async () => {
    const db = await freshDb({}, "u1");
    // the cashier's shift, sale and close; then the manager's shift and sale (the released PIN switch, one account signed in)
    const c = await sellAs(db, IDS.cashier, "u1");
    await c.pos.closeShift("5000");
    // what the released build wrote after a PIN switch to the manager (the device code refuses it now)
    const at = "2026-12-06T09:05:00.000Z";
    await addOutbox(db, "shift", "s-mgr", { client_uuid: "s-mgr", cashier_member_id: IDS.manager, opened_at: at, opening_cash: "0.00" });
    await db.shifts.put({ client_uuid: "s-mgr", cashier_member_id: IDS.manager, opened_at: at, opening_cash: "0.00", status: "open" });
    await addOutbox(db, "invoice", "i-mgr", { ...c.invoice, client_uuid: "i-mgr", number: "MAIN1-000002", shift_client_uuid: "s-mgr", cashier_member_id: IDS.manager });
    await setMeta(db, "me", "u1");
    const owners = await Promise.all((await pendingOutbox(db, 50)).map((r) => docOwner(db, r)));
    expect(owners).toEqual([IDS.cashier, IDS.cashier, IDS.cashier, IDS.manager, IDS.manager]);
    const sent: { kinds: string[]; user?: string }[] = [];
    const send = vi.fn(async (b: SyncBatch, user?: string) => {
      sent.push({ kinds: b.docs.map((d) => d.kind), user });
      return posted(b);
    });
    const worker = createSyncWorker({ db, send, uploader: uploaderOf(db), sleep: async () => {} });
    const first = await worker.run();
    expect(first).toMatchObject({ posted: 3, foreign: true });
    expect(sent.flatMap((s) => s.kinds)).toEqual(["shift", "invoice", "shift_close"]);
    expect(await foreignQueue(db, IDS.cashier)).toMatchObject({ owner: IDS.manager, count: 2 });
    await setMeta(db, "me", "u2");
    expect(await worker.run()).toMatchObject({ posted: 2 });
    expect(sent.slice(-2)).toEqual([{ kinds: ["shift"], user: "u2" }, { kinds: ["invoice"], user: "u2" }]);
  });

  it("a supervisor uploads another member's documents on purpose (for the review board); never without asking", async () => {
    const db = await freshDb({}, "u1");
    await sellAs(db, IDS.cashier, "u1");
    await setSignedIn(db, "u2");
    const send = vi.fn(async (b: SyncBatch) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({
      kind: d.kind, seq: d.seq, client_uuid: "x", status: "rejected" as const, issue_id: `i${d.seq}`, error_code: "CASHIER_NOT_UPLOADER" })) }));
    const worker = createSyncWorker({ db, send, uploader: uploaderOf(db), sleep: async () => {} });
    // ruling D5 (round 1): ALL of the other member's documents go, past its refused (held) shift open: every one lands on the board
    expect(await worker.run({ allowForeign: true })).toMatchObject({ rejected: 2, foreignSent: 2, foreignSkipped: 0 });
    expect((await db.outbox.orderBy("seq").toArray()).map((r) => [r.kind, r.status, r.lastError])).toEqual([
      ["shift", "rejected", "CASHIER_NOT_UPLOADER"], ["invoice", "rejected", "CASHIER_NOT_UPLOADER"],
    ]);
  });
});

describe("O41: the session ended and another account signed in (an expired session)", () => {
  function fakeWin() {
    const win = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
    win.navigator = { onLine: true };
    win.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
    return win as unknown as Window;
  }

  it("the device still thinks the cashier is signed in: the action refuses the request, the delta says who is, nothing uploads", async () => {
    const company = `${IDS.company}-o41-${Math.random()}`;
    const db = openPosDb(company);
    await saveBootstrap(db, bootstrap(), NOW().toISOString());
    await sellAs(db, IDS.cashier, "u1");
    db.close();
    // the browser's session is now the manager's: the upload action compares the named user with the session
    const send = vi.fn(async (b: SyncBatch, user?: string): Promise<ActionResult<SyncResponse>> =>
      user === "u2" ? posted(b) : { ok: false, code: "VALIDATION_FAILED", detail: UPLOADER_CHANGED });
    const b = bootstrap();
    const fetchJson = async (url: string): Promise<ActionResult<unknown>> =>
      url.startsWith("/api/pos/delta") ? ok({ ...b, items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u2" })
        : ok({ ...b, me: "u2" });
    const term = createTerminal({ companyId: company, terminalId: IDS.terminal, send, win: fakeWin(), fetchJson, now: NOW, locks: null, storage: null });
    await term.start();
    await term.retry();
    // the first request (named u1) was refused; after the delta the device knows u2 is signed in and sends nothing of the cashier's
    expect(send.mock.calls.every((c) => c[1] !== "u2")).toBe(true);
    expect(term.status()).toMatchObject({ me: IDS.manager, foreign: { owner: IDS.cashier, count: 2 }, pending: 2 });
    term.stop();
  });
});

describe("O41: the server closed the device's shift (a supervisor's online close)", () => {
  it("a shift the server knows and no longer has open is closed on the device; one not uploaded yet, or posted after the answer, is not", async () => {
    const db = await freshDb({}, "u1");
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    const shift = await pos.openShift("0");
    // not uploaded yet: the server cannot have closed it
    expect(await reconcileOpenShift(db, null, "2026-12-06T10:00:00Z")).toBeNull();
    await db.outbox.update(shift.client_uuid, { status: "synced", syncedAt: "2026-12-06T09:30:00Z" });
    // an answer computed before the open posted says nothing about it
    expect(await reconcileOpenShift(db, null, "2026-12-06T09:20:00Z")).toBeNull();
    // still open on the server
    expect(await reconcileOpenShift(db, { id: shift.client_uuid, opened_at: shift.opened_at, opening_cash: "0", cashier_member_id: IDS.cashier }, "2026-12-06T10:00:00Z")).toBeNull();
    const closed = await reconcileOpenShift(db, null, "2026-12-06T10:00:00Z");
    expect(closed).toMatchObject({ client_uuid: shift.client_uuid, status: "closed", closed_remotely: true });
    expect(await pos.currentShift()).toBeUndefined();
    expect(await db.outbox.get(`close:${shift.client_uuid}`)).toBeUndefined(); // no close of the device goes to the server
  });

  it("another member's open shift on the device: nothing is sold in it", async () => {
    const db = await freshDb({}, "u1");
    await addOutbox(db, "shift", "s-old", { client_uuid: "s-old", cashier_member_id: IDS.manager, opened_at: NOW().toISOString(), opening_cash: "0.00" });
    await db.outbox.update("s-old", { status: "synced", syncedAt: "2026-12-06T08:30:00Z" });
    await db.shifts.put({ client_uuid: "s-old", cashier_member_id: IDS.manager, opened_at: NOW().toISOString(), opening_cash: "0.00", status: "open" });
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await expect(pos.checkout(CASH)).rejects.toMatchObject({ code: "SHIFT_FOREIGN" });
    await expect(pos.closeShift("0")).rejects.toMatchObject({ code: "SHIFT_FOREIGN" });
    await expect(pos.openShift("0")).rejects.toMatchObject({ code: "SHIFT_OPEN" });
    expect((await pendingOutbox(db, 50)).filter((r) => r.kind === "invoice")).toEqual([]);
  });
});


// ---------------------------------------------------------------- N4b round 1
import { forgetSignedIn, heldBehind } from "../local-repository";
import { forgetTillSession, rememberTillSession, TILL_SESSION_KEY } from "@/lib/pos/till-session";

function memStore() {
  const m = new Map<string, string>();
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k), m };
}
function win(online: boolean) {
  const w = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
  w.navigator = { onLine: online };
  w.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
  return w as unknown as Window;
}

describe("N4b round 1: the supervisor's upload for review (I1, ruling D5)", () => {
  it("probe I: every other-member document goes past the held shift open; a movement of a shift the server never had stays; nothing is wiped", async () => {
    const db = await freshDb({}, "u1");
    const { pos } = await sellAs(db, IDS.cashier, "u1");
    await pos.cashMovement("out", "100", IDS.expense);
    await pos.closeShift("4900");
    await setSignedIn(db, "u2");
    const calls: string[][] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      calls.push(b.docs.map((d) => d.kind));
      return ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({
        kind: d.kind, seq: d.seq, client_uuid: "x", status: "rejected" as const, issue_id: `i${d.seq}`, error_code: "CASHIER_NOT_UPLOADER" })) });
    });
    const worker = createSyncWorker({ db, send, uploader: uploaderOf(db), sleep: async () => {} });
    const out = await worker.run({ allowForeign: true });
    expect(out).toMatchObject({ foreignSent: 3, foreignSkipped: 1, rejected: 3 });
    expect(calls.flat()).toEqual(["shift", "invoice", "shift_close"]);
    // the drawer movement of a shift the server never had would post on the supervisor (SHIFT_UNKNOWN): it stays for its own cashier
    const left = await pendingOutbox(db, 50);
    expect(left.map((r) => r.kind)).toEqual(["cash_movement"]);
    expect(await db.outbox.count()).toBe(4); // refused documents stay on the device with their answer
    // a second press sends nothing more and says so
    expect(await worker.run({ allowForeign: true })).toMatchObject({ foreignSkipped: 1 });
    expect(send).toHaveBeenCalledTimes(1);
  });
});

describe("N4b round 1: the hand-over never ends past a held shift document (I2)", () => {
  it("a refused shift close holds the queue: the step is 'held', never 'sign_out'", async () => {
    expect(handOverStep({ online: true, shiftOpen: false, unsent: 0, held: true })).toBe("held");
    expect(handOverStep({ online: false, shiftOpen: false, unsent: 0, held: true })).toBe("offline");
    const db = await freshDb({}, "u1");
    const { pos } = await sellAs(db, IDS.cashier, "u1");
    await pos.closeShift("5000");
    const close = (await pendingOutbox(db, 50)).find((r) => r.kind === "shift_close")!;
    await db.outbox.update(close.key, { status: "rejected", lastError: "VALIDATION_FAILED" });
    expect(await heldBehind(db)).toMatchObject({ kind: "shift_close" });
  });

  it("the terminal counts a held close as unsent and reports it", async () => {
    const company = `${IDS.company}-held-${Math.random()}`;
    const db = openPosDb(company);
    await saveBootstrap(db, bootstrap(), NOW().toISOString());
    const { pos } = await sellAs(db, IDS.cashier, "u1");
    await pos.closeShift("5000");
    const rows = await pendingOutbox(db, 50);
    for (const r of rows) await db.outbox.update(r.key, r.kind === "shift_close" ? { status: "rejected" } : { status: "synced", syncedAt: "2026-12-06T09:00:10Z" });
    db.close();
    const b = bootstrap();
    const term = createTerminal({ companyId: company, terminalId: IDS.terminal, send: async (x: SyncBatch) => posted(x), win: win(true),
      fetchJson: async (url) => ok(url.startsWith("/api/pos/delta") ? { ...b, items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" } : { ...b, me: "u1" }),
      now: NOW, locks: null, storage: null, session: null });
    await term.start();
    await term.retry();
    expect(term.status()).toMatchObject({ pending: 0, unsent: 1, held: { kind: "shift_close", owner: IDS.cashier } });
    term.stop();
  });
});

describe("N4b round 1: whose account the till trusts (I4, ruling D3)", () => {
  async function device(company: string) {
    const db = openPosDb(company);
    await saveBootstrap(db, bootstrap(), NOW().toISOString());
    await setSignedIn(db, "u1");
    db.close();
  }
  const open = (company: string, online: boolean, store: ReturnType<typeof memStore>, fetchJson: (u: string) => Promise<ActionResult<unknown>>) =>
    createTerminal({ companyId: company, terminalId: IDS.terminal, send: async (x: SyncBatch) => posted(x), win: win(online), fetchJson, now: NOW, locks: null, storage: null, session: store });
  const never = async (): Promise<ActionResult<unknown>> => { throw new TypeError("offline"); };

  it("offline: the cached account only while the marker says its session is still the browser's; else locked", async () => {
    const c1 = `${IDS.company}-trust1-${Math.random()}`;
    await device(c1);
    const store = memStore();
    rememberTillSession(store, "u1");
    const t1 = open(c1, false, store, never);
    await t1.start();
    expect(t1.status()).toMatchObject({ identity: "cached", me: IDS.cashier });
    t1.stop();
    // a sign-in or sign-out happened in the browser since: the marker is gone, the cached account cannot unlock
    forgetTillSession(store);
    const t2 = open(c1, false, store, never);
    await t2.start();
    expect(t2.status().identity).toBe("unconfirmed");
    t2.stop();
    // another account's marker: the same
    store.setItem(TILL_SESSION_KEY, "u2");
    const t3 = open(c1, false, store, never);
    await t3.start();
    expect(t3.status().identity).toBe("unconfirmed");
    t3.stop();
  });

  it("online: unconfirmed until the server names the account; then confirmed and remembered for an offline reload", async () => {
    const c = `${IDS.company}-trust2-${Math.random()}`;
    await device(c);
    const store = memStore();
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    const b = bootstrap();
    const t = open(c, true, store, async (url) => {
      await gate;
      return ok(url.startsWith("/api/pos/delta") ? { ...b, items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u2" } : { ...b, me: "u2" });
    });
    await t.start();
    expect(t.status().identity).toBe("unconfirmed");
    release();
    await vi.waitFor(() => expect(t.status().identity).toBe("confirmed"));
    expect(t.status().me).toBe(IDS.manager);
    expect(store.getItem(TILL_SESSION_KEY)).toBe("u2");
    t.stop();
  });

  it("online but the server does not answer: the cache is trusted only as offline (the marker)", async () => {
    const c = `${IDS.company}-trust3-${Math.random()}`;
    await device(c);
    const t = open(c, true, memStore(), never);
    await t.start();
    await vi.waitFor(() => expect(t.status().identity).toBe("unconfirmed"));
    t.stop();
  });

  it("the till's sign-out forgets the account and the parked carts (D4)", async () => {
    const db = await freshDb({}, "u1");
    const { pos } = await sellAs(db, IDS.cashier, "u1");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.hold();
    expect(await forgetSignedIn(db)).toBe(1);
    expect(await signedInMember(db)).toBeNull();
    expect(await getMeta(db, "meMember")).toBeUndefined();
    expect(await db.held.count()).toBe(0);
  });
});

describe("N4b round 1: a parked cart of another member keeps no approvals (minor 2)", () => {
  it("the manager's approved discount does not ride into the cashier's sale", async () => {
    const db = await freshDb({}, "u2");
    const mgr = createPosClient({ db, cashierMemberId: IDS.manager, now: NOW });
    await mgr.openShift("0");
    const l = await mgr.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await mgr.applyDiscount(l!.id, "20", { approverMemberId: IDS.owner }); // the manager holds the right: clean, no approval stored
    await mgr.hold();
    const h = (await db.held.toArray())[0];
    expect(h.member).toBe(IDS.manager);
    // an older build's cart with an approval by the manager, resumed by the cashier: the approval is dropped
    await db.held.put({ ...h, member: undefined, cart: { ...(h.cart as object), approvals: { discount: { by: IDS.manager, pct: "20", review: true } } } });
    await setSignedIn(db, "u1");
    const csh = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await csh.resume(h.id);
    expect(csh.reviewFlags()).toEqual([]);
  });
});

// ---------------------------------------------------------------- N4b round 2
import { parkedMovements } from "../local-repository";

describe("N4b round 2: a drawer movement of a shift the server never had is parked (I-N1)", () => {
  it("reviewer's reproduction: supervisor's upload, the shift open discarded on the board: the manager sells and uploads; the movement waits for its cashier", async () => {
    const db = await freshDb({}, "u1");
    const a = await sellAs(db, IDS.cashier, "u1"); // A's shift open and a sale
    await a.pos.cashMovement("out", "100", IDS.expense); // a payout from the drawer
    await setSignedIn(db, "u2"); // A left; the manager signs in
    const refused = (b: SyncBatch) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({
      kind: d.kind, seq: d.seq, client_uuid: "x", status: "rejected" as const, issue_id: `i${d.seq}`, error_code: "CASHIER_NOT_UPLOADER" })) });
    const sup = createSyncWorker({ db, send: async (b: SyncBatch) => refused(b), uploader: uploaderOf(db), sleep: async () => {} });
    expect(await sup.run({ allowForeign: true })).toMatchObject({ rejected: 2, foreignSkipped: 1 });
    // the board discards A's shift open (the next delta says so)
    const open = (await db.outbox.orderBy("seq").toArray()).find((r) => r.kind === "shift")!;
    await db.outbox.update(open.key, { status: "discarded" });
    // the movement is parked: not a foreign queue, shown with its owner and amount
    expect(await foreignQueue(db, IDS.manager)).toBeNull();
    expect(await parkedMovements(db, IDS.manager)).toEqual([{ key: expect.any(String), owner: IDS.cashier, kind: "out", amount: "100.00" }]);
    // the manager sells and uploads
    await db.shifts.update(open.key, { status: "closed", closed_remotely: true }); // what reconcileOpenShift does for a discarded open
    const mgr = createPosClient({ db, cashierMemberId: IDS.manager, now: NOW });
    await mgr.openShift("0");
    await mgr.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await mgr.checkout(CASH);
    const sent: string[] = [];
    const own = createSyncWorker({ db, send: async (b: SyncBatch, user?: string) => { sent.push(...b.docs.map((d) => `${d.kind}:${user}`)); return posted(b); },
      uploader: uploaderOf(db), sleep: async () => {} });
    expect(await own.run()).toMatchObject({ posted: 2 });
    expect(sent).toEqual(["shift:u2", "invoice:u2"]);
    // the parked movement is still on the device, pending, and goes when its own cashier signs in (posting on A: SHIFT_UNKNOWN)
    expect((await pendingOutbox(db, 50)).map((r) => r.kind)).toEqual(["cash_movement"]);
    await setSignedIn(db, "u1");
    expect(await parkedMovements(db, IDS.cashier)).toEqual([]);
    const back: string[] = [];
    const theirs = createSyncWorker({ db, send: async (b: SyncBatch, user?: string) => { back.push(...b.docs.map((d) => `${d.kind}:${user}`)); return posted(b); },
      uploader: uploaderOf(db), sleep: async () => {} });
    await theirs.run();
    expect(back).toEqual(["cash_movement:u1"]);
  });

  it("not parked while its shift open is still pending, or once the server holds the shift", async () => {
    const db = await freshDb({}, "u1");
    const a = await sellAs(db, IDS.cashier, "u1");
    await a.pos.cashMovement("out", "100", IDS.expense);
    await setSignedIn(db, "u2");
    expect(await parkedMovements(db, IDS.manager)).toEqual([]); // the open is pending: it may still post
    const open = (await db.outbox.orderBy("seq").toArray()).find((r) => r.kind === "shift")!;
    await db.outbox.update(open.key, { status: "synced", syncedAt: "2026-12-06T09:00:10Z" });
    expect(await parkedMovements(db, IDS.manager)).toEqual([]); // the server has the shift: a normal foreign document
    expect(await foreignQueue(db, IDS.manager)).toMatchObject({ owner: IDS.cashier });
  });
});

describe("N4b round 2: another tab changes the session (minor 2)", () => {
  function storageWin() {
    const w = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
    w.navigator = { onLine: false };
    w.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
    return w;
  }
  const storageEvent = (newValue: string | null) => Object.assign(new Event("storage"), { key: TILL_SESSION_KEY, newValue });

  it("a till already open locks at once when the marker is removed (sign-out) or names another account (sign-in), offline too", async () => {
    const company = `${IDS.company}-storage-${Math.random()}`;
    const db = openPosDb(company);
    await saveBootstrap(db, bootstrap(), NOW().toISOString());
    await setSignedIn(db, "u1");
    db.close();
    const store = memStore();
    rememberTillSession(store, "u1");
    const w = storageWin();
    const t = createTerminal({ companyId: company, terminalId: IDS.terminal, send: async (x: SyncBatch) => posted(x), win: w as unknown as Window,
      fetchJson: async () => { throw new TypeError("offline"); }, now: NOW, locks: null, storage: null, session: store });
    await t.start();
    expect(t.status().identity).toBe("cached");
    w.dispatchEvent(storageEvent("u1")); // the same account written again: nothing changes
    expect(t.status().identity).toBe("cached");
    w.dispatchEvent(storageEvent(null)); // another tab signed out
    expect(t.status().identity).toBe("unconfirmed");
    t.stop();
    // a till confirmed earlier, another tab signs in as someone else
    const t2 = createTerminal({ companyId: company, terminalId: IDS.terminal, send: async (x: SyncBatch) => posted(x), win: w as unknown as Window,
      fetchJson: async () => { throw new TypeError("offline"); }, now: NOW, locks: null, storage: null, session: store });
    rememberTillSession(store, "u1");
    await t2.start();
    expect(t2.status().identity).toBe("cached");
    w.dispatchEvent(storageEvent("u2"));
    expect(t2.status().identity).toBe("unconfirmed");
    t2.stop();
  });
});
