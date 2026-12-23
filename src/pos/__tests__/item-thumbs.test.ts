import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createThumbs, ThumbDb, thumbUrl, wantedThumbs, THUMBS_MAX } from "../item-thumbs";
import { openPosDb, saveBootstrap } from "../local-repository";
import { createTerminal } from "../terminal";
import type { PosBootstrap, ServerItem } from "../types";
import { bootstrap, IDS, ITEMS } from "./fixtures";

// T009: the pictures the till keeps. Nothing waits for them, nothing fails for them, and what is kept is bounded.
const PNG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, ...Array.from({ length: 40 }, (_, i) => i)]).toString("base64");
const item = (n: number): ServerItem => ({ ...ITEMS.a, id: `00000000-0000-4000-8000-0000000${String(n).padStart(5, "0")}`, code: `P${n}`, units: ITEMS.a.units });
const path = (company: string, n: number, v = 1) => `${company}/items/${item(n).id}/00000000-0000-4000-8000-${String(v).padStart(12, "0")}.webp`;
const uuid = () => crypto.randomUUID();
const settle = () => new Promise((r) => setTimeout(r, 20));

async function device(company: string, items: ServerItem[], over: Partial<PosBootstrap> = {}) {
  const db = openPosDb(company);
  await saveBootstrap(db, bootstrap({ items, ...over }), "2026-12-06T08:00:00Z");
  return db;
}
const answer = (paths: string[]) => paths.map((p) => ({ path: p, base64: PNG }));
type May = "now" | "later" | "no";

describe("what is kept", () => {
  it("twenty at a time, the quick buttons' items first; once kept never asked for again; read back as data URLs", async () => {
    const c = uuid();
    const items = Array.from({ length: 45 }, (_, n) => ({ ...item(n), thumb_path: path(c, n) }));
    const db = await device(c, items, { quick_buttons: [{ id: "q", item_id: item(44).id, item_unit_id: null, position: 1, label: null }] });
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p));
    const seen = vi.fn();
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now" });
    thumbs.subscribe(seen);
    await thumbs.refresh();
    expect(fetchThumbs.mock.calls.map(([p]) => p.length)).toEqual([20, 20, 5]);
    expect(fetchThumbs.mock.calls[0][0][0]).toBe(path(c, 44));
    expect(seen).toHaveBeenCalledTimes(3);
    await thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(3);
    expect(await thumbs.get([path(c, 3), path(c, 99)])).toEqual({ [path(c, 3)]: `data:image/png;base64,${PNG}` });
    // the sales database is not touched: same version, no new store
    expect(db.verno).toBe(1);
    expect(db.tables.map((t) => t.name)).not.toContain("thumbs");
  });
  it("a changed picture replaces the old one; an item without one, stopped or not for sale gives its place up; another company's path is never asked for", async () => {
    const c = uuid();
    const at = (n: number, over: Partial<ServerItem> = {}) => ({ ...item(n), thumb_path: path(c, n), ...over });
    const db = await device(c, [at(1), at(2), at(3), at(4), at(5, { thumb_path: path(uuid(), 5) }), at(6, { thumb_path: "https://x.test/a.png" })]);
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now" });
    await thumbs.refresh();
    expect(fetchThumbs.mock.calls.flat(2).sort()).toEqual([1, 2, 3, 4].map((n) => path(c, n)));
    await saveBootstrap(db, bootstrap({ items: [at(1, { thumb_path: path(c, 1, 2) }), at(2, { thumb_path: null }), at(3, { is_active: false }), at(4, { is_sellable: false })] }), "x");
    await thumbs.refresh();
    expect(await new ThumbDb(c).thumbs.toCollection().primaryKeys()).toEqual([path(c, 1, 2)]);
  });
  it("a file that is no picture, too large, or not given is left out and not asked for again", async () => {
    const c = uuid();
    const db = await device(c, [1, 2, 3, 4].map((n) => ({ ...item(n), thumb_path: path(c, n) })));
    const bad: Record<string, string> = { [path(c, 1)]: Buffer.from("<svg onload=alert(1)>").toString("base64"), [path(c, 2)]: PNG + "A".repeat(40_000), [path(c, 3)]: PNG };
    const fetchThumbs = vi.fn(async (p: string[]) => p.filter((x) => bad[x]).map((x) => ({ path: x, base64: bad[x] })));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now" });
    await thumbs.refresh();
    await thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(1);
    expect(Object.keys(await thumbs.get([1, 2, 3, 4].map((n) => path(c, n))))).toEqual([path(c, 3)]);
    expect([thumbUrl(""), thumbUrl("!!!"), thumbUrl(`${PNG}"`)]).toEqual([null, null, null]);
  });
  it("no more than THUMBS_MAX", async () => {
    const c = uuid();
    const db = await device(c, []);
    await db.items.bulkPut(Array.from({ length: THUMBS_MAX + 5 }, (_, n) => ({ ...item(n), thumb_path: path(c, n), units: [] })));
    expect(await wantedThumbs(db, c)).toHaveLength(THUMBS_MAX);
  });
});

describe("it never stands in the way", () => {
  const three = async (c: string) => device(c, [1, 2, 3].map((n) => ({ ...item(n), thumb_path: path(c, n) })));
  it("offline: nothing is asked for; an upload running: it waits; a full disk: it stops", async () => {
    const c = uuid(), db = await three(c);
    let may: May = "no";
    let room = false;
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p));
    const wait = vi.fn(async () => { may = "now"; });
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => may, roomLeft: async () => room, wait });
    await thumbs.refresh();
    may = "later";
    await thumbs.refresh();
    expect(wait).toHaveBeenCalledTimes(1);
    expect(fetchThumbs).not.toHaveBeenCalled(); // no room
    room = true;
    await thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(1);
  });
  it("a failed request ends the round without an error; the next one goes on", async () => {
    const c = uuid(), db = await three(c);
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p)).mockRejectedValueOnce(new Error("offline"));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now" });
    await expect(thumbs.refresh()).resolves.toBeUndefined();
    expect(await thumbs.get([path(c, 1)])).toEqual({});
    await thumbs.refresh();
    expect(Object.keys(await thumbs.get([path(c, 1)]))).toHaveLength(1);
  });
  it("asked again while a round runs: one round at a time, then one more", async () => {
    const c = uuid(), db = await three(c);
    let on = 0, most = 0;
    const fetchThumbs = vi.fn(async (p: string[]) => { on += 1; most = Math.max(most, on); await settle(); on -= 1; return p.slice(0, 1).map((x) => ({ path: x, base64: PNG })); });
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now" });
    await Promise.all([thumbs.refresh(), thumbs.refresh(), thumbs.refresh()]);
    expect([fetchThumbs.mock.calls.length, most]).toEqual([1, 1]); // the second round found nothing left to ask for
  });

  const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });
  function win(connection?: { saveData: boolean }) {
    const w = new EventTarget() as EventTarget & { navigator: unknown; document: unknown };
    w.navigator = { onLine: true, connection };
    w.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
    return w as unknown as Window;
  }
  const till = (c: string, fetchThumbs: (p: string[]) => Promise<{ path: string; base64: string }[]>, o: { w?: Window; delta?: () => ActionResult<unknown> } = {}) => createTerminal({
    companyId: c, terminalId: IDS.terminal, win: o.w ?? win(), locks: null, storage: null, fetchThumbs, now: () => new Date("2026-12-06T09:00:00Z"),
    send: async (b) => ok({ server_time: "2026-12-06T09:00:30Z", results: b.docs.map((d) => ({ kind: d.kind, seq: d.seq, client_uuid: "x", status: "posted" as const })) }),
    fetchJson: async (url) => (url.startsWith("/api/pos/bootstrap") ? ok({ ...bootstrap({ items: [{ ...item(1), thumb_path: path(c, 1) }] }), me: "u1" }) : url.startsWith("/api/pos/delta") && o.delta ? o.delta() : ok({ signed_in: true })),
  });
  it("the till opens, and uploads, while the pictures never answer", async () => {
    const fetchThumbs = vi.fn(() => new Promise<never>(() => {}));
    const t = till(uuid(), fetchThumbs);
    await t.start();
    expect(t.status().phase).toBe("ready");
    await vi.waitFor(() => expect(fetchThumbs).toHaveBeenCalledTimes(1), 4000); // after the first upload run
    await t.retry();
    expect(t.status().syncing).toBe(false);
    t.stop();
  });
  it("a connection that saves data asks for none", async () => {
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p));
    const t = till(uuid(), fetchThumbs, { w: win({ saveData: true }) });
    await t.start();
    await settle();
    expect(fetchThumbs).not.toHaveBeenCalled();
    t.stop();
  });
  it("a terminal the server revoked forgets its pictures", async () => {
    const c = uuid();
    const t = till(c, async (p) => answer(p), { delta: () => ({ ok: false, code: "TERMINAL_NOT_ACTIVE" }) });
    await t.start();
    await vi.waitFor(async () => expect(Object.keys(await t.thumbs!.get([path(c, 1)]))).toHaveLength(1), 4000);
    await t.refresh();
    await vi.waitFor(async () => expect(await t.thumbs!.get([path(c, 1)])).toEqual({}));
    expect(t.status().blocked).toBe("TERMINAL_NOT_ACTIVE");
    t.stop();
  });
});
