import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "../client-service";
import { applySyncResults, getBlocked, getMeta, saveBootstrap, setMeta } from "../local-repository";
import { buildSyncBatch, matchResults } from "../protocol";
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

type Send = (b: SyncBatch) => Promise<ActionResult<SyncResponse>>;
type Fetch = (url: string) => Promise<ActionResult<unknown>>;
let n = 0;
function terminal(send: Send, fetchJson: Fetch, storage: { persist?: () => Promise<boolean>; persisted?: () => Promise<boolean> } | null = null) {
  n += 1;
  const win = fakeWin();
  const t = createTerminal({ companyId: `${IDS.company}-t${n}-${Math.random()}`, terminalId: IDS.terminal, send, win, fetchJson, now: NOW, locks: null, storage });
  return Object.assign(t, { win });
}
const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });
const posted: Send = async (b) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) });
/** the routes: bootstrap ok; delta and session as given */
const routes = (delta: () => ActionResult<unknown>, session: () => ActionResult<unknown> = () => ok({ signed_in: true })): Fetch => async (url) =>
  url.startsWith("/api/pos/bootstrap") ? ok({ ...bootstrap(), me: "u1" }) : url.startsWith("/api/pos/delta") ? delta() : session();

async function sellOne(t: ReturnType<typeof terminal>) {
  await setMeta(t.db, "me", "u1");
  const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
  if (!(await pos.currentShift())) await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  return pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]);
}
const settle = () => new Promise((r) => setTimeout(r, 30));

describe("terminal: a blocked device (E3-I10, round 1 I-1)", () => {
  it("item 8: a revoked terminal stops selling at the next contact and says why; the queue is kept", async () => {
    const t = terminal(async () => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }), routes(() => ok({})));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE"));
    expect(await getBlocked(t.db)).toMatchObject({ code: "TERMINAL_NOT_ACTIVE" });
    expect(await t.db.users.count()).toBe(0); // the PIN hashes are gone
    expect(await t.db.outbox.where("status").equals("pending").count()).toBe(2);
    const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toMatchObject({ code: "BLOCKED" });
    t.stop();
  });

  it("probe P1: the delta blocks, the queue is empty, a trigger fires: the till stays blocked (no contact lifts nothing)", async () => {
    let deltaAnswer: ActionResult<unknown> = { ok: false, code: "INSUFFICIENT_PERMISSION" };
    const send = vi.fn<Send>(async () => ({ ok: false, code: "INSUFFICIENT_PERMISSION" }));
    const t = terminal(send, routes(() => deltaAnswer));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString()); // fresh cache: start() asks for a delta
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("INSUFFICIENT_PERMISSION"));
    t.win.dispatchEvent(new Event("online"));
    await settle();
    expect(t.status().blocked).toBe("INSUFFICIENT_PERMISSION");
    // the empty probe went to the server and was refused: still blocked; nothing was uploaded
    expect(send.mock.calls.every((c) => c[0].docs.length === 0)).toBe(true);
    const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
    await expect(pos.openShift("0")).rejects.toMatchObject({ code: "BLOCKED" });
    // a positive answer (the delta ok: pos.use at the branch again) lifts it
    deltaAnswer = ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
    await t.refresh();
    expect(t.status().blocked).toBeUndefined();
    t.stop();
  });

  it("a read-only subscription is lifted only by a write the server accepted, never by a read", async () => {
    let readOnly = true;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => (readOnly ? { ok: false, code: "SUBSCRIPTION_READ_ONLY" } : posted(b)));
    const delta = () => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
    const t = terminal(send, routes(delta));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY"));
    await t.refresh(); // the delta is a read: allowed on a read-only subscription, proves nothing
    expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY");
    readOnly = false;
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBeUndefined());
    expect(t.status().pending).toBe(0);
    t.stop();
  });

  it("a session that ended wipes nothing; the next upload the server accepts lifts it", async () => {
    let signedOut = true;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => (signedOut ? { ok: false, code: "NOT_AUTHENTICATED" } : posted(b)));
    const t = terminal(send, routes(() => ok({})));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("NOT_AUTHENTICATED"));
    expect(await t.db.users.count()).toBe(3);
    signedOut = false;
    t.afterSave();
    await vi.waitFor(() => expect(t.status().pending).toBe(0));
    expect(t.status().blocked).toBeUndefined();
    t.stop();
  });
});

/** pos_sync after the write window (fix round 1, I1): the held documents are in `held`, never in `results` */
function readOnlyAnswer(b: SyncBatch, hold: (d: SyncBatch["docs"][number]) => boolean): SyncResponse {
  const held = b.docs.filter(hold);
  return {
    server_time: "2026-12-06T09:00:30Z", read_only: true, window_ends_at: "2026-12-06T08:00:00Z", accepted_until: "2026-12-06T08:00:00Z",
    results: b.docs.filter((d) => !held.includes(d)).map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })),
    held: held.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "rejected" as const, error_code: "SUBSCRIPTION_READ_ONLY", error_detail: { retryable: true } })),
  };
}

describe("terminal: offline sales uploaded after the subscription ended (T005 task 2, pos_sync 20270120000001)", () => {
  it("read-only after grace still drains older sales: the sale made inside the window goes up, the later one waits and selling stops", async () => {
    // the server: the shift and the first sale were made inside the write window (posted); a later sale is held for the document alone
    let renewed = false;
    let invoices = 0;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => {
      if (renewed) return posted(b);
      if (b.docs.length === 0) return { ok: false, code: "SUBSCRIPTION_READ_ONLY" }; // the empty probe: refused whole
      return ok(readOnlyAnswer(b, (d) => d.kind === "invoice" && ++invoices > 1));
    });
    const delta = () => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
    const t = terminal(send, routes(delta));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await sellOne(t);
    await sellOne(t); // two sales queued offline (with the shift open)
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY"));
    // partial: the shift and the older sale are on the server; the later sale is still in the queue, not refused
    expect(t.status().readOnlyPartial).toBe(true);
    expect(await getBlocked(t.db)).toMatchObject({ code: "SUBSCRIPTION_READ_ONLY", partial: true });
    expect(await t.db.outbox.where("status").equals("synced").count()).toBe(2);
    expect(await t.db.outbox.where("status").equals("rejected").count()).toBe(0);
    const left = await t.db.outbox.filter((r) => r.status === "pending" || r.status === "sending").toArray();
    expect(left.map((r) => r.kind)).toEqual(["invoice"]);
    expect(t.status().rejected).toBe(0);
    expect(await getMeta(t.db, "lastServerAt")).toBe("2026-12-06T09:00:30Z"); // the clock check's reference (fix round 1, I2)
    // no new sale
    const pos = createPosClient({ db: t.db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await expect(pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }])).rejects.toMatchObject({ code: "BLOCKED" });
    // sent again before a renewal: still held, still partial (a read lifts nothing)
    await t.refresh();
    t.afterSave();
    await settle();
    expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY");
    expect(t.status().readOnlyPartial).toBe(true);
    // renewed: the held sale uploads and the block is lifted
    renewed = true;
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBeUndefined());
    expect(t.status().readOnlyPartial).toBeUndefined();
    expect(t.status().pending).toBe(0);
    t.stop();
  });

  it("fix round 1 (I1): a till of the old protocol finds no result for a held document and keeps it in place (never marks it rejected)", async () => {
    const t = terminal(posted, routes(() => ok({})));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await sellOne(t);
    const rows = await t.db.outbox.orderBy("seq").toArray(); // the shift and the sale
    const res = readOnlyAnswer(buildSyncBatch(rows), (d) => d.kind === "invoice");
    // what the released till did with an answer: match `results` only, apply them, and stop on the first row without an answer
    const matched = matchResults(rows, { results: res.results, server_time: res.server_time });
    await applySyncResults(t.db, matched, res.server_time);
    expect(matched.map((m) => m.row.kind)).toEqual(["shift"]);
    expect((await t.db.outbox.get(rows[1].key))?.status).toBe("pending"); // unanswered: NO_RESULT, retried in its place
    t.stop();
  });

  it("fix round 1 (I1): rows a first-T005 till marked rejected for SUBSCRIPTION_READ_ONLY go back to the queue at start and upload after a renewal", async () => {
    const send = vi.fn<Send>(posted);
    const t = terminal(send, routes(() => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" })));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await sellOne(t);
    await sellOne(t);
    const rows = await t.db.outbox.orderBy("seq").toArray(); // the shift, sale 1, sale 2
    await t.db.outbox.update(rows[0].key, { status: "synced", syncedAt: "2026-12-06T08:30:00Z" });
    await t.db.outbox.update(rows[1].key, { status: "rejected", lastError: "VALIDATION_FAILED", issueId: "issue-1" }); // a real refusal
    await t.db.outbox.update(rows[2].key, { status: "rejected", lastError: "SUBSCRIPTION_READ_ONLY" }); // held, no issue
    await t.start();
    await vi.waitFor(() => expect(send).toHaveBeenCalled());
    await vi.waitFor(async () => expect((await t.db.outbox.get(rows[2].key))?.status).toBe("synced"));
    expect((await t.db.outbox.get(rows[1].key))?.status).toBe("rejected"); // a refusal with an issue is left for the back office
    t.stop();
  });

  it("fix round 1 (m1): an upload the server takes whole while saying read_only keeps the till in the partial block", async () => {
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> =>
      (b.docs.length === 0 ? { ok: false, code: "SUBSCRIPTION_READ_ONLY" } : ok(readOnlyAnswer(b, () => false))));
    const t = terminal(send, routes(() => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" })));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await sellOne(t);
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY"));
    expect(t.status().readOnlyPartial).toBe(true);
    expect(t.status().pending).toBe(0);
    // nothing left: the empty probe is refused whole, the block stays partial (the earlier sales did go up)
    t.afterSave();
    await settle();
    expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY");
    expect(t.status().readOnlyPartial).toBe(true);
    t.stop();
  });

  it("the whole request refused SUBSCRIPTION_READ_ONLY (more than 30 days after the window) is the full block, not the partial one", async () => {
    const send = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({ ok: false, code: "SUBSCRIPTION_READ_ONLY" }));
    const t = terminal(send, routes(() => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" })));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("SUBSCRIPTION_READ_ONLY"));
    expect(t.status().readOnlyPartial).toBeUndefined();
    expect((await getBlocked(t.db))?.partial).toBeUndefined();
    expect(await t.db.outbox.where("status").equals("pending").count()).toBe(2);
    t.stop();
  });
});

describe("terminal: blocks after the wave-3 re-review (fix wave 6 round 1, new minors 1 and 2)", () => {
  it("lifting a block that wiped the device loads everything again: the customers are back at once, not after the weekly bootstrap", async () => {
    let deltaAnswer: ActionResult<unknown> = { ok: false, code: "TERMINAL_NOT_ACTIVE" };
    const fetchJson = vi.fn(routes(() => deltaAnswer));
    const t = terminal(async () => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }), fetchJson);
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString()); // fresh cache: start() asks for a delta
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE"));
    expect(await t.db.customers.count()).toBe(0);
    expect(await t.db.users.count()).toBe(0);
    // reinstated: the delta answers ok but carries no unchanged customer
    deltaAnswer = ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
    const before = fetchJson.mock.calls.filter((c) => c[0].startsWith("/api/pos/bootstrap")).length;
    await t.refresh();
    expect(t.status().blocked).toBeUndefined();
    expect(fetchJson.mock.calls.filter((c) => c[0].startsWith("/api/pos/bootstrap")).length).toBe(before + 1);
    expect(await t.db.customers.count()).toBe(bootstrap().customers.length);
    expect(bootstrap().customers.length).toBeGreaterThan(0);
    t.stop();
  });

  it("the bootstrap after a wiping block fails once: no unhandled rejection, the till stays blocked and the next contact brings the customers back (final wave S2)", async () => {
    let reinstated = false;
    let bootstrapFails = false;
    const fetchJson: Fetch = async (url) => {
      if (url.startsWith("/api/pos/bootstrap")) {
        if (bootstrapFails) throw new Error("network down");
        return ok({ ...bootstrap(), me: "u1" });
      }
      // the delta answers as the server does: refused while the terminal is revoked, ok (naming `me`) once it is reinstated
      if (url.startsWith("/api/pos/delta")) {
        return reinstated ? ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" }) : { ok: false, code: "TERMINAL_NOT_ACTIVE" };
      }
      return ok({ signed_in: true });
    };
    const send: Send = async () => (reinstated ? ok({ server_time: "2026-12-06T09:20:00Z", results: [] }) : { ok: false, code: "TERMINAL_NOT_ACTIVE" });
    const t = terminal(send, fetchJson);
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE"));
    expect(await t.db.customers.count()).toBe(0);
    reinstated = true;
    bootstrapFails = true;
    await expect(t.retry()).resolves.toBeUndefined(); // the failed bootstrap does not escape the sync run
    expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE");
    expect(await getBlocked(t.db)).toMatchObject({ code: "TERMINAL_NOT_ACTIVE" });
    expect(await t.db.customers.count()).toBe(0);
    bootstrapFails = false;
    await t.retry();
    expect(t.status().blocked).toBeUndefined();
    expect(await t.db.customers.count()).toBe(bootstrap().customers.length);
    t.stop();
  });

  it("a block without a wipe is lifted by the delta alone (no extra bootstrap)", async () => {
    let deltaAnswer: ActionResult<unknown> = { ok: false, code: "INSUFFICIENT_PERMISSION" };
    const fetchJson = vi.fn(routes(() => deltaAnswer));
    const t = terminal(async () => ({ ok: false, code: "INSUFFICIENT_PERMISSION" }), fetchJson);
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await t.start();
    await vi.waitFor(() => expect(t.status().blocked).toBe("INSUFFICIENT_PERMISSION"));
    deltaAnswer = ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u1" });
    await t.refresh();
    expect(t.status().blocked).toBeUndefined();
    expect(fetchJson.mock.calls.some((c) => c[0].startsWith("/api/pos/bootstrap"))).toBe(false);
    t.stop();
  });

  it("one run: a request answered ok, then the session ends: the NOT_AUTHENTICATED block stands (the earlier success does not lift it)", async () => {
    let calls = 0;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => {
      calls += 1;
      if (calls === 1) return posted(b); // the shift open (it ends its request)
      throw new Error("Failed to find Server Action \"abc\". This request might be from an older or newer deployment.");
    });
    const t = terminal(send, routes(() => ok({}), () => ({ ok: false, code: "NOT_AUTHENTICATED" })));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(2));
    await settle();
    expect(t.status().blocked).toBe("NOT_AUTHENTICATED");
    expect(await getBlocked(t.db)).toMatchObject({ code: "NOT_AUTHENTICATED" });
    t.stop();
  });
});

describe("terminal: after a deploy, and an ended session (item 9, round 1 m5)", () => {
  const staleSend: Send = async () => {
    throw new Error("Failed to find Server Action \"abc\". This request might be from an older or newer deployment.");
  };

  it("a stale server action makes an update ready, not 'offline'", async () => {
    const t = terminal(staleSend, routes(() => ok({})));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().updateReady).toBe(true));
    expect(t.status().pending).toBe(2);
    expect(t.status().blocked).toBeUndefined();
    t.stop();
  });

  it("the same failure with the session gone (the proxy sent the POST to /login) says «sign in again», not «update ready»", async () => {
    const t = terminal(staleSend, routes(() => ok({}), () => ({ ok: false, code: "NOT_AUTHENTICATED" })));
    await t.start();
    await sellOne(t);
    t.afterSave();
    await vi.waitFor(() => expect(t.status().blocked).toBe("NOT_AUTHENTICATED"));
    expect(t.status().updateReady).toBeFalsy();
    t.stop();
  });
});

describe("terminal: the queue standing still (round 1, I-2 / m2)", () => {
  it("shows a stuck queue at once for an envelope refusal, after three tries for a transient one", async () => {
    const envelope = terminal(async () => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "batch.docs", code: "custom" }] } }), routes(() => ok({})));
    await envelope.start();
    await sellOne(envelope);
    envelope.afterSave();
    await vi.waitFor(() => expect(envelope.status().stuck).toEqual({ code: "ENVELOPE" }));
    envelope.stop();

    const timeout = terminal(async () => ({ ok: false, code: "UNKNOWN", detail: { reason: "statement_timeout" } }), routes(() => ok({})));
    await timeout.start();
    await sellOne(timeout);
    for (let k = 0; k < 2; k++) await timeout.retry();
    expect(timeout.status().stuck).toBeUndefined();
    await timeout.retry();
    expect(timeout.status().stuck).toEqual({ code: "TIMEOUT" });
    timeout.stop();
  });
});

describe("terminal: opening", () => {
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

  it("round 1 m4: the delta refreshes the account signed in on the device", async () => {
    const delta = () => ok({ ...bootstrap(), items: [], deleted_items: [], customers: [], issues: [], server_time: "2026-12-06T09:10:00Z", me: "u2" });
    const t = terminal(posted, routes(delta));
    await saveBootstrap(t.db, bootstrap(), NOW().toISOString());
    await setMeta(t.db, "me", "u1");
    await t.start();
    await t.refresh();
    expect(await getMeta(t.db, "me")).toBe("u2");
    t.stop();
  });

  it("tells the cashier when the browser refuses persistent storage", async () => {
    const t = terminal(async () => ({ ok: false, code: "UNKNOWN" }), routes(() => ok({})), { persist: async () => false, persisted: async () => false });
    await t.start();
    await vi.waitFor(() => expect(t.status().persisted).toBe(false));
    t.stop();
  });
});
