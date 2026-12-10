import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createPosClient } from "../client-service";
import { pendingOutbox } from "../local-repository";
import type { PosDb } from "../local-repository";
import { docBytes } from "../protocol";
import type { SyncBatch, SyncResponse, SyncResult } from "../protocol";
import { createSyncLock } from "../sync-lock";
import { backoffMs, createSyncWorker } from "../sync-worker";
import type { PosShiftCloseDoc } from "../types";
import { freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const CASH = [{ method: "cash" as const, amount: "5000", currency: "SDG" as const }];
const nap = async () => {};

async function withInvoices(n: number) {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  await pos.openShift("0");
  const invoices = [];
  for (let k = 0; k < n; k++) {
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    invoices.push(await pos.checkout(CASH));
  }
  return { db, pos, invoices };
}

const uuidOf = (d: SyncBatch["docs"][number]) =>
  d.kind === "shift_close" ? (d.payload as PosShiftCloseDoc).shift_client_uuid : (d.payload as { client_uuid: string }).client_uuid;
const answer = (b: SyncBatch, status: (d: SyncBatch["docs"][number]) => Partial<SyncResult> = () => ({ status: "posted" })): ActionResult<SyncResponse> => ({
  ok: true,
  warnings: [],
  data: {
    results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: uuidOf(d), status: "posted" as const, ...status(d) })),
    server_time: "2026-12-06T09:00:30Z",
  },
});
const synced = async (db: PosDb) => (await db.outbox.toArray()).filter((r) => r.status === "synced").length;

describe("syncWorker.run: the protocol", () => {
  it("E3-C1: an offline handover (close A, open B, B's cash and sales, close B) travels as ONE list in outbox order", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("1000");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout(CASH);
    await pos.closeShift("6000");
    await pos.openShift("2000");
    await pos.cashMovement("in", "500", IDS.expense);
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout(CASH);
    await pos.closeShift("7500");
    const sent: SyncBatch[] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      sent.push(b);
      return answer(b);
    });
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    // one list per request, in outbox order; a shift open or close ends its request (round 1, I-2)
    expect(sent.every((b) => Object.keys(b).join() === "docs")).toBe(true);
    expect(sent.map((b) => b.docs.map((d) => d.kind))).toEqual([["shift"], ["invoice", "shift_close"], ["shift"], ["cash_movement", "invoice", "shift_close"]]);
    const all = sent.flatMap((b) => b.docs);
    const seqs = all.map((d) => d.seq);
    expect(seqs).toEqual([...seqs].sort((a, b) => a - b));
    expect(new Set(seqs).size).toBe(seqs.length);
    // every document names its shift
    const [shiftA, invA, , shiftB, moveB, invB] = all.map((d) => d.payload as unknown as Record<string, string>);
    expect(invA.shift_client_uuid).toBe(shiftA.client_uuid);
    expect(moveB.shift_client_uuid).toBe(shiftB.client_uuid);
    expect(invB.shift_client_uuid).toBe(shiftB.client_uuid);
    expect(out).toMatchObject({ posted: 7, rejected: 0 });
    expect(await synced(db)).toBe(7);
  });

  it("matches the answers by (kind, seq): a shift and its close share a client uuid", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("0");
    await pos.closeShift("0");
    const send = vi.fn(async (b: SyncBatch) => answer(b, (d) => (d.kind === "shift_close" ? { status: "rejected", error_code: "VALIDATION_FAILED", issue_id: "i1" } : {})));
    await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    const rows = await db.outbox.toArray();
    expect(rows.find((r) => r.kind === "shift")?.status).toBe("synced");
    expect(rows.find((r) => r.kind === "shift_close")).toMatchObject({ status: "rejected", issueId: "i1", lastError: "VALIDATION_FAILED" });
  });

  it("sends the same batch again after a network error, then marks the documents synced with the server's time", async () => {
    const { db, invoices } = await withInvoices(2);
    const sleep = vi.fn(nap);
    const sent: string[] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      sent.push(JSON.stringify(b));
      if (sent.length === 1) throw new TypeError("Failed to fetch");
      return answer(b);
    });
    const out = await createSyncWorker({ db, send, sleep, random: () => 0.5, now: NOW }).run();
    expect(send).toHaveBeenCalledTimes(3); // the shift (failed, then again), then the two sales
    expect(sent[1]).toBe(sent[0]); // the same request, as it was (idempotent by client_uuid)
    expect(sleep).toHaveBeenCalledWith(2000);
    expect(out).toMatchObject({ posted: 3, rejected: 0 });
    expect(await pendingOutbox(db, 50)).toHaveLength(0);
    expect(await db.outbox.get(invoices[0].client_uuid)).toMatchObject({ status: "synced", syncedAt: "2026-12-06T09:00:30Z" });
  });

  it("a duplicate is final: nothing is sent again", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async (b: SyncBatch) => answer(b, () => ({ status: "duplicate" })));
    const worker = createSyncWorker({ db, send, sleep: nap, now: NOW });
    await worker.run();
    await worker.run();
    expect(send).toHaveBeenCalledTimes(2); // the shift, then the sale; nothing on the second run
  });

  it("keeps a rejected document with its issue, records a posted one's review codes, and goes on", async () => {
    const { db, invoices } = await withInvoices(2);
    const send = vi.fn(async (b: SyncBatch) => answer(b, (d) => {
      const id = (d.payload as { client_uuid?: string }).client_uuid;
      if (id === invoices[0].client_uuid) return { status: "rejected", issue_id: "iss", error_code: "INSUFFICIENT_STOCK" };
      if (id === invoices[1].client_uuid) return { issue_id: "rev", warnings: [{ code: "DISCOUNT_DEVICE_APPROVED" }, { code: "CLOCK_SKEW" }] };
      return {};
    }));
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ posted: 2, rejected: 1, review: 1 });
    expect(await db.outbox.get(invoices[0].client_uuid)).toMatchObject({ status: "rejected", issueId: "iss", lastError: "INSUFFICIENT_STOCK" });
    expect(await db.outbox.get(invoices[1].client_uuid)).toMatchObject({ status: "synced", issueId: "rev", reviewCodes: ["DISCOUNT_DEVICE_APPROVED"] });
  });

  it("sends at most 50 documents per request, in order", async () => {
    const { db, invoices } = await withInvoices(55);
    const sizes: number[] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      sizes.push(b.docs.length);
      return answer(b);
    });
    await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(sizes).toEqual([1, 50, 5]);
    expect((send.mock.calls[1][0].docs[0].payload as { number: string }).number).toBe(invoices[0].number);
  }, 20000);

  it("E3-I2: caps a request by bytes as well as by count", async () => {
    const { db } = await withInvoices(10);
    const rows = await pendingOutbox(db, 50);
    const maxBytes = docBytes(rows[1]) * 3 + 40; // about three invoices
    const sizes: number[] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      sizes.push(b.docs.length);
      expect(new TextEncoder().encode(JSON.stringify(b)).length).toBeLessThanOrEqual(maxBytes);
      return answer(b);
    });
    await createSyncWorker({ db, send, sleep: nap, now: NOW, maxBytes }).run();
    expect(sizes.every((n) => n <= 3)).toBe(true);
    expect(sizes.reduce((a, b) => a + b, 0)).toBe(11);
  });

  it("waits retry_after on RATE_LIMITED and stops on an error that a retry cannot fix", async () => {
    const { db } = await withInvoices(1);
    const sleep = vi.fn(nap);
    let k = 0;
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => {
      k += 1;
      return k === 1 ? { ok: false, code: "RATE_LIMITED", detail: { retry_after: 12 } } : answer(b);
    });
    await createSyncWorker({ db, send, sleep, now: NOW }).run();
    expect(sleep).toHaveBeenCalledWith(12000);

    const { db: db2 } = await withInvoices(1);
    const stop = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }));
    const out = await createSyncWorker({ db: db2, send: stop, sleep, now: NOW }).run();
    expect(out).toMatchObject({ stopped: "TERMINAL_NOT_ACTIVE" });
    expect(stop).toHaveBeenCalledTimes(1);
    expect(await pendingOutbox(db2, 50)).toHaveLength(2);
  });
});

describe("syncWorker.run: a request the server cannot take whole (E3-I2, M15)", () => {
  it("halves the batch on a statement timeout and never resends the same failing request", async () => {
    const { db } = await withInvoices(7); // the shift, then 7 sales
    const sizes: number[] = [];
    const send = vi.fn(async (b: SyncBatch): Promise<ActionResult<SyncResponse>> => {
      sizes.push(b.docs.length);
      return b.docs.length > 2 ? { ok: false, code: "UNKNOWN", detail: { reason: "statement_timeout" } } : answer(b);
    });
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(sizes.slice(0, 4)).toEqual([1, 7, 3, 1]); // the shift open travels alone, then 7 sales -> 3 -> 1
    expect(out.posted).toBe(8);
    expect(await pendingOutbox(db, 50)).toHaveLength(0);
  });

  it("halves after a request the transport refused (a body over the server-action limit)", async () => {
    const { db } = await withInvoices(3);
    const send = vi.fn(async (b: SyncBatch) => {
      if (b.docs.length > 1) throw new Error("Body exceeded 1 MB limit");
      return answer(b);
    });
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ posted: 4 });
    expect(send.mock.calls.map((c) => c[0].docs.length)).toEqual([1, 3, 1, 2, 1, 1]);
  });

  it("one document that still times out is counted and stays in its place; the run stops (an outage parks nothing)", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({ ok: false, code: "UNKNOWN", detail: { reason: "statement_timeout" } }));
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ stuck: "TIMEOUT", stuckAttempts: 1 });
    expect(send).toHaveBeenCalledTimes(1); // the shift open, alone
    expect(await pendingOutbox(db, 50)).toHaveLength(2);
  });

  it("round 1 I-2 (probe P3): an envelope refusal parks nothing, stops the run after ONE request and says so", async () => {
    const { db } = await withInvoices(6);
    const send = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "batch.docs", code: "custom" }] } }));
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ stuck: "ENVELOPE", posted: 0 });
    expect(send).toHaveBeenCalledTimes(1);
    const rows = await db.outbox.toArray();
    expect(rows.every((r) => r.status === "pending")).toBe(true);
    // an envelope error naming a line parks nothing either
    send.mockResolvedValueOnce({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "docs", line: 1, code: "invalid" }] } });
    expect(await createSyncWorker({ db, send, sleep: nap, now: NOW }).run()).toMatchObject({ stuck: "ENVELOPE" });
    expect((await pendingOutbox(db, 50)).length).toBe(7);
  });

  it("a document larger than any request stops the queue at it: never sent, never skipped", async () => {
    const { db, invoices } = await withInvoices(2);
    const rows = await pendingOutbox(db, 50);
    const send = vi.fn(async (b: SyncBatch) => answer(b));
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW, maxBytes: docBytes(rows[0]) + 30 }).run();
    expect(out).toMatchObject({ posted: 1, stuck: "TOO_LARGE", stuckKey: invoices[0].client_uuid });
    expect(await db.outbox.get(invoices[1].client_uuid)).toMatchObject({ status: "pending" }); // the next sale did not overtake it
  });

  it("E3-M15: a document the server never answers for stays in its place and is reported, nothing overtakes it", async () => {
    const { db, invoices } = await withInvoices(2);
    const send = vi.fn(async (b: SyncBatch) => {
      const r = answer(b);
      if (r.ok) r.data.results = r.data.results.filter((x) => x.client_uuid !== invoices[0].client_uuid);
      return r;
    });
    const worker = createSyncWorker({ db, send, sleep: nap, now: NOW });
    expect(await worker.run()).toMatchObject({ stuck: "NO_RESULT", stuckAttempts: 1 });
    expect(await worker.run()).toMatchObject({ stuck: "NO_RESULT", stuckAttempts: 2 });
    expect(await db.outbox.get(invoices[0].client_uuid)).toMatchObject({ status: "pending", attempts: 2, lastError: "NO_RESULT" });
  });

  it("fix wave 3 item 9: a stale server action (a deploy) is reported as such, never as offline, and not retried", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async () => {
      throw new Error('Server Action "7f3a" was not found on the server.');
    });
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ stale: true });
    expect(out.offline).toBeUndefined();
    expect(send).toHaveBeenCalledTimes(1);
    expect(await pendingOutbox(db, 50)).toHaveLength(2);
  });
});

describe("order after a refusal (round 1, I-2)", () => {
  it("a refused shift open holds its sales, its close and the next shift: nothing overtakes it", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("1000");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout(CASH);
    await pos.closeShift("6000");
    await pos.openShift("2000");
    const sent: SyncBatch[] = [];
    const send = vi.fn(async (b: SyncBatch) => {
      sent.push(b);
      return answer(b, (d) => (d.kind === "shift" ? { status: "rejected", error_code: "CASHIER_NOT_ALLOWED", issue_id: "i1" } : {}));
    });
    const worker = createSyncWorker({ db, send, sleep: nap, now: NOW });
    const out = await worker.run();
    expect(sent.map((b) => b.docs.map((d) => d.kind))).toEqual([["shift"]]); // the open went alone, and nothing after it
    expect(out).toMatchObject({ rejected: 1, stuck: "SHIFT_HELD" });
    expect(await pendingOutbox(db, 50)).toHaveLength(3); // sale, close, next open: still queued, in order
    expect(await worker.run()).toMatchObject({ stuck: "SHIFT_HELD", posted: 0 });
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("the offline handover: a refused close holds the next shift open; once resolved, the queue goes on in order", async () => {
    const db = await freshDb();
    const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
    await pos.openShift("1000");
    await pos.closeShift("1000");
    await pos.openShift("2000");
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.checkout(CASH);
    const sent: string[][] = [];
    let refuse = true;
    const send = vi.fn(async (b: SyncBatch) => {
      sent.push(b.docs.map((d) => d.kind));
      return answer(b, (d) => (refuse && d.kind === "shift_close" ? { status: "rejected", error_code: "VALIDATION_FAILED", issue_id: "c1" } : {}));
    });
    const worker = createSyncWorker({ db, send, sleep: nap, now: NOW });
    expect(await worker.run()).toMatchObject({ stuck: "SHIFT_HELD" });
    expect(sent).toEqual([["shift"], ["shift_close"]]);
    // the back office retries the close: the delta marks it synced
    const close = (await db.outbox.toArray()).find((r) => r.kind === "shift_close")!;
    await db.outbox.update(close.key, { status: "synced" });
    refuse = false;
    expect(await worker.run()).toMatchObject({ posted: 2 });
    expect(sent.slice(2)).toEqual([["shift"], ["invoice"]]);
  });

  it("a refused invoice does not hold the sales after it", async () => {
    const { db, invoices } = await withInvoices(3);
    const send = vi.fn(async (b: SyncBatch) => answer(b, (d) =>
      (d.payload as { client_uuid?: string }).client_uuid === invoices[0].client_uuid ? { status: "rejected", error_code: "INSUFFICIENT_STOCK", issue_id: "x" } : {}));
    const out = await createSyncWorker({ db, send, sleep: nap, now: NOW }).run();
    expect(out).toMatchObject({ posted: 3, rejected: 1 });
    expect(out.stuck).toBeUndefined();
  });
});

describe("one upload at a time (E3-I1)", () => {
  it("one run at a time per worker", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async (b: SyncBatch) => answer(b));
    const worker = createSyncWorker({ db, send, sleep: nap, now: NOW });
    await Promise.all([worker.run(), worker.run()]);
    expect(send).toHaveBeenCalledTimes(2); // one run: the shift, then the sale
  });

  it("two tabs (two workers, one database, the IndexedDB lease): one uploads, the other stands aside", async () => {
    const { db } = await withInvoices(3);
    let release: () => void = () => {};
    const gate = new Promise<void>((r) => (release = r));
    const send = vi.fn(async (b: SyncBatch) => {
      await gate;
      return answer(b);
    });
    const tab = (owner: string) => createSyncWorker({ db, send, sleep: nap, now: NOW, lock: createSyncLock({ db, name: "x", locks: null, owner }) });
    const first = tab("tab-a").run();
    await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(1));
    const second = await tab("tab-b").run();
    expect(second).toMatchObject({ busy: true, posted: 0 });
    release();
    expect(await first).toMatchObject({ posted: 4 });
    expect(send).toHaveBeenCalledTimes(2);
    // the lease is released: the other tab may upload now (nothing left)
    expect(await tab("tab-b").run()).toMatchObject({ posted: 0 });
    expect(send).toHaveBeenCalledTimes(2);
  });

  it("round 1 m1 (probe P2): the lease does not run out while one tab sits in a long backoff", async () => {
    const { db } = await withInvoices(1);
    let clock = 0;
    const now = () => clock;
    let calls = 0;
    let tabB: Promise<unknown> | null = null;
    const sendA = vi.fn(async (b: SyncBatch) => {
      calls += 1;
      if (calls <= 6) throw new TypeError("Failed to fetch");
      return answer(b);
    });
    const sendB = vi.fn(async (b: SyncBatch) => answer(b));
    const lockOf = (owner: string) => createSyncLock({ db, name: "x", locks: null, owner, now });
    // A waits 2+4+8+16+32+64 s (126 s, more than the old 120 s lease); B tries in the middle of each wait
    const sleep = async (ms: number) => {
      clock += ms;
      tabB = createSyncWorker({ db, send: sendB, sleep: nap, now: NOW, lock: lockOf("tab-b") }).run();
      await tabB;
    };
    const out = await createSyncWorker({ db, send: sendA, sleep, random: () => 0.5, now: NOW, lock: lockOf("tab-a") }).run();
    expect(out.posted).toBe(2);
    expect(sendB).not.toHaveBeenCalled();
  });

  it("navigator.locks when present: the request is made ifAvailable, and an unavailable lock skips the run", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async (b: SyncBatch) => answer(b));
    const held = { request: vi.fn(async (_n: string, _o: { ifAvailable: boolean }, cb: (l: unknown) => Promise<unknown>) => cb(null)) };
    expect(await createSyncWorker({ db, send, sleep: nap, now: NOW, lock: createSyncLock({ db, name: "n", locks: held }) }).run()).toMatchObject({ busy: true });
    expect(held.request).toHaveBeenCalledWith("n", { ifAvailable: true }, expect.any(Function));
    expect(send).not.toHaveBeenCalled();
    const free = { request: vi.fn(async (_n: string, _o: { ifAvailable: boolean }, cb: (l: unknown) => Promise<unknown>) => cb({})) };
    expect(await createSyncWorker({ db, send, sleep: nap, now: NOW, lock: createSyncLock({ db, name: "n", locks: free }) }).run()).toMatchObject({ posted: 2 });
  });

  it("a late second answer never turns a synced document back to rejected", async () => {
    const { db, invoices } = await withInvoices(1);
    const posted = vi.fn(async (b: SyncBatch) => answer(b));
    await createSyncWorker({ db, send: posted, sleep: nap, now: NOW }).run();
    const { applySyncResults } = await import("../local-repository");
    const row = (await db.outbox.get(invoices[0].client_uuid))!;
    await applySyncResults(db, [{ row, result: { kind: "invoice", seq: row.seq, client_uuid: row.key, status: "rejected", error_code: "VALIDATION_FAILED" } }], "t");
    expect(await db.outbox.get(invoices[0].client_uuid)).toMatchObject({ status: "synced" });
  });
});

describe("backoffMs", () => {
  it("2, 4, 8 … seconds up to 5 minutes, with ±20% jitter", () => {
    expect([1, 2, 3, 8, 9, 20].map((a) => backoffMs(a, () => 0.5))).toEqual([2000, 4000, 8000, 256000, 300000, 300000]);
    expect(backoffMs(1, () => 0)).toBe(1600);
    expect(backoffMs(1, () => 1)).toBe(2400);
  });
});
