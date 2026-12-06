import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createPosClient } from "../client-service";
import { pendingOutbox } from "../local-repository";
import { backoffMs, createSyncWorker } from "../sync-worker";
import type { PosBatch, SyncResponse } from "../types";
import type { ActionResult } from "@/lib/actions/result";
import { freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");

async function withInvoices(n: number) {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  const invoices = [];
  for (let k = 0; k < n; k++) {
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    invoices.push(await pos.checkout([{ method: "cash", amount: "5000", currency: "SDG" }]));
  }
  return { db, invoices };
}

const posted = (b: PosBatch): ActionResult<SyncResponse> => ({
  ok: true,
  warnings: [],
  data: { results: (b.invoices ?? []).map((i) => ({ client_uuid: i.client_uuid, status: "posted", id: i.client_uuid, number: i.number })), server_time: "" },
});

describe("syncWorker.run", () => {
  it("sends the same batch again after a network error, then marks the documents synced", async () => {
    const { db, invoices } = await withInvoices(2);
    const sleep = vi.fn(async () => {});
    const sent: string[] = [];
    const send = vi.fn(async (b: PosBatch) => {
      sent.push(JSON.stringify(b));
      if (sent.length === 1) throw new TypeError("Failed to fetch");
      return posted(b);
    });
    const worker = createSyncWorker({ db, send, sleep, random: () => 0.5, now: NOW });
    const out = await worker.run();
    expect(send).toHaveBeenCalledTimes(2);
    expect(sent[1]).toBe(sent[0]); // the same request, as it was (idempotent by client_uuid)
    expect(sleep).toHaveBeenCalledWith(2000); // first retry after 2 s (jitter 0.5 = none)
    expect(out).toMatchObject({ posted: 2, rejected: 0 });
    expect(await pendingOutbox(db, 50)).toHaveLength(0);
    expect((await db.outbox.get(invoices[0].client_uuid))?.status).toBe("synced");
  });

  it("a duplicate is final: nothing is sent again", async () => {
    const { db, invoices } = await withInvoices(1);
    const send = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({
      ok: true, warnings: [],
      data: { results: [{ client_uuid: invoices[0].client_uuid, status: "duplicate", id: invoices[0].client_uuid }], server_time: "" },
    }));
    const worker = createSyncWorker({ db, send, sleep: async () => {}, now: NOW });
    await worker.run();
    await worker.run();
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("keeps a rejected document on the device with its issue, and goes on", async () => {
    const { db, invoices } = await withInvoices(2);
    const send = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({
      ok: true, warnings: [],
      data: { results: [
        { client_uuid: invoices[0].client_uuid, status: "rejected", issue_id: "iss", error_code: "INSUFFICIENT_STOCK" },
        { client_uuid: invoices[1].client_uuid, status: "posted", id: invoices[1].client_uuid },
      ], server_time: "" },
    }));
    const out = await createSyncWorker({ db, send, sleep: async () => {}, now: NOW }).run();
    expect(out).toMatchObject({ posted: 1, rejected: 1 });
    expect(await db.outbox.get(invoices[0].client_uuid)).toMatchObject({ status: "rejected", issueId: "iss", lastError: "INSUFFICIENT_STOCK" });
  });

  it("sends at most 50 documents per request, in order", async () => {
    const { db, invoices } = await withInvoices(55);
    const sizes: number[] = [];
    const send = vi.fn(async (b: PosBatch) => {
      sizes.push(b.invoices?.length ?? 0);
      return posted(b);
    });
    await createSyncWorker({ db, send, sleep: async () => {}, now: NOW }).run();
    expect(sizes).toEqual([50, 5]);
    expect(send.mock.calls[0][0].invoices?.[0].number).toBe(invoices[0].number);
  }, 20000);

  it("waits retry_after on RATE_LIMITED and stops on an error that a retry cannot fix", async () => {
    const { db } = await withInvoices(1);
    const sleep = vi.fn(async () => {});
    let k = 0;
    const send = vi.fn(async (b: PosBatch): Promise<ActionResult<SyncResponse>> => {
      k += 1;
      return k === 1 ? { ok: false, code: "RATE_LIMITED", detail: { retry_after: 12 } } : posted(b);
    });
    await createSyncWorker({ db, send, sleep, now: NOW }).run();
    expect(sleep).toHaveBeenCalledWith(12000);

    const { db: db2 } = await withInvoices(1);
    const stop = vi.fn(async (): Promise<ActionResult<SyncResponse>> => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }));
    const out = await createSyncWorker({ db: db2, send: stop, sleep, now: NOW }).run();
    expect(out).toMatchObject({ stopped: "TERMINAL_NOT_ACTIVE" });
    expect(stop).toHaveBeenCalledTimes(1);
    expect(await pendingOutbox(db2, 50)).toHaveLength(1);
  });

  it("one run at a time", async () => {
    const { db } = await withInvoices(1);
    const send = vi.fn(async (b: PosBatch) => posted(b));
    const worker = createSyncWorker({ db, send, sleep: async () => {}, now: NOW });
    await Promise.all([worker.run(), worker.run()]);
    expect(send).toHaveBeenCalledTimes(1);
  });
});

describe("backoffMs", () => {
  it("2, 4, 8 … seconds up to 5 minutes, with ±20% jitter", () => {
    expect([1, 2, 3, 8, 9, 20].map((a) => backoffMs(a, () => 0.5))).toEqual([2000, 4000, 8000, 256000, 300000, 300000]);
    expect(backoffMs(1, () => 0)).toBe(1600);
    expect(backoffMs(1, () => 1)).toBe(2400);
  });
});
