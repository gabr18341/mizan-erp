import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { createThumbs, ThumbDb, thumbUrl, wantedThumbs, THUMBS_MAX, THUMBS_MAX_BYTES } from "../item-thumbs";
import type { FetchThumbs } from "../item-thumbs";
import { createThumbView } from "../thumb-view";
import { sameCard } from "@/components/ui/PosCatalog";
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
const quick = async () => {}; // no pause between the requests of a test
type May = "now" | "later" | "no";

describe("what is kept", () => {
  it("twenty at a time, the quick buttons' items first; once kept never asked for again; read back as data URLs", async () => {
    const c = uuid();
    const items = Array.from({ length: 45 }, (_, n) => ({ ...item(n), thumb_path: path(c, n) }));
    const db = await device(c, items, { quick_buttons: [{ id: "q", item_id: item(44).id, item_unit_id: null, position: 1, label: null }] });
    const fetchThumbs = vi.fn(async (p: string[]) => answer(p));
    const seen = vi.fn();
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
    thumbs.subscribe(seen);
    await thumbs.refresh();
    expect(fetchThumbs.mock.calls.map(([p]) => p.length)).toEqual([20, 20, 5]);
    expect(fetchThumbs.mock.calls[0][0][0]).toBe(path(c, 44));
    expect(seen.mock.calls.map(([p]) => p.size)).toEqual([20, 25]); // the first request at once, the rest together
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
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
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
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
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
  /** a till whose clock and retry timer the test holds */
  function held(c: string, db: Awaited<ReturnType<typeof three>>, fetchThumbs: FetchThumbs) {
    let at = 1_000_000;
    const timers: { fn: () => void; due: number }[] = [];
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick, now: () => at, later: (fn, ms) => { const t = { fn, due: at + ms }; timers.push(t); return () => { timers.splice(timers.indexOf(t), 1); }; } });
    return { thumbs, timers, pass: (ms: number) => { at += ms; }, ring: async () => { const t = timers.shift()!; at = Math.max(at, t.due); t.fn(); await thumbs.refresh(); } };
  }
  it("a dead line: one request, then again by itself after a pause that doubles, five times, and never more than once a pause however often it is asked", async () => {
    const c = uuid(), db = await three(c);
    const fetchThumbs = vi.fn<FetchThumbs>(async () => { throw new Error("offline"); });
    const t = held(c, db, fetchThumbs);
    await expect(t.thumbs.refresh()).resolves.toBeUndefined();
    const pauses: number[] = [];
    for (let n = 1; n <= 6; n++) {
      for (let i = 0; i < 5; i++) await t.thumbs.refresh(); // deltas meanwhile ask nobody
      expect(fetchThumbs).toHaveBeenCalledTimes(n);
      if (t.timers.length === 0) break;
      const before = t.timers[0].due;
      await t.ring();
      if (t.timers.length > 0) pauses.push((t.timers[0].due - before) / 60_000);
    }
    expect(pauses).toEqual([2, 4, 8, 16]);
    expect(t.timers).toEqual([]); // no more by itself
    await t.thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(6);
    t.pass(30 * 60_000);
    fetchThumbs.mockImplementation(async (p) => answer(p)); // the line is back: the next contact brings them
    await t.thumbs.refresh();
    expect(Object.keys(await t.thumbs.get([1, 2, 3].map((n) => path(c, n))))).toHaveLength(3);
  });
  it("one picture that could not be read is asked for again without a reload; the others are kept, one that is not there is not asked for", async () => {
    const c = uuid(), db = await three(c);
    const fetchThumbs = vi.fn<FetchThumbs>(async (p) => p.filter((x) => x !== path(c, 3)).map((x) => (x === path(c, 2) ? { path: x, failed: true } : { path: x, base64: PNG })));
    const t = held(c, db, fetchThumbs);
    await t.thumbs.refresh();
    expect(Object.keys(await t.thumbs.get([1, 2, 3].map((n) => path(c, n))))).toEqual([path(c, 1)]);
    fetchThumbs.mockImplementation(async (p) => answer(p));
    await t.ring();
    expect(fetchThumbs.mock.calls.map(([p]) => p)).toEqual([[1, 2, 3].map((n) => path(c, n)), [path(c, 2)]]);
    expect(Object.keys(await t.thumbs.get([path(c, 2)]))).toHaveLength(1);
    expect(t.timers).toEqual([]);
  });
  it("a clock set back does not silence the retries: a pause longer than the longest is over, and the timer asks whatever the clock says", async () => {
    const c = uuid(), db = await three(c);
    const fetchThumbs = vi.fn<FetchThumbs>(async () => { throw new Error("offline"); });
    const t = held(c, db, fetchThumbs);
    await t.thumbs.refresh();
    t.pass(-10 * 60_000); // ten minutes back: within the longest pause, so a contact still waits
    await t.thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(1);
    const early = t.timers.shift()!; // it rings while the clock says not yet
    early.fn();
    await t.thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(2);
    t.pass(-24 * 60 * 60_000); // a day back: the next contact asks
    await t.thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(3);
  });
  it("a till that is closed asks for nothing by itself", async () => {
    const c = uuid(), db = await three(c);
    const t = held(c, db, async () => { throw new Error("offline"); });
    await t.thumbs.refresh();
    expect(t.timers).toHaveLength(1);
    t.thumbs.stop();
    expect(t.timers).toEqual([]);
  });
  const many = async (c: string, n: number, from = 0) => device(c, Array.from({ length: n }, (_, i) => ({ ...item(i + from), thumb_path: path(c, i + from) })));
  it("a dead line with sixty pictures wanted: the round ends with its first request", async () => {
    const c = uuid(), db = await many(c, 60);
    const fetchThumbs = vi.fn<FetchThumbs>(async (p) => p.map((x) => ({ path: x, failed: true })));
    await held(c, db, fetchThumbs).thumbs.refresh();
    expect(fetchThumbs.mock.calls.map(([p]) => p.length)).toEqual([20]);
  });
  it("a device that refuses to keep them downloads one request and stops there, at every later round too", async () => {
    const c = uuid(), db = await many(c, 60);
    const fetchThumbs = vi.fn<FetchThumbs>(async (p) => answer(p));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
    const put = IDBObjectStore.prototype.put;
    const refuse = vi.spyOn(IDBObjectStore.prototype, "put").mockImplementation(function (this: IDBObjectStore, ...a) {
      if (this.name === "thumbs") throw new DOMException("no room", "QuotaExceededError");
      return put.apply(this, a);
    });
    try { for (let i = 0; i < 4; i++) await thumbs.refresh(); } finally { refuse.mockRestore(); }
    expect(fetchThumbs).toHaveBeenCalledTimes(1);
  });
  it("at the bound: what does not fit ends the round and is not downloaded again; when a picture kept is let go it goes on", async () => {
    const c = uuid(), db = await many(c, 40);
    const store = new ThumbDb(c);
    // what is there already leaves room for thirty small ones
    const filler = path(c, 900), room = 30 * PNG.length;
    await saveBootstrap(db, bootstrap({ items: [{ ...item(900), thumb_path: filler }, ...Array.from({ length: 40 }, (_, i) => ({ ...item(i), thumb_path: path(c, i) }))] }), "x");
    await store.thumbs.put({ path: filler, size: THUMBS_MAX_BYTES - room, url: "" });
    const fetchThumbs = vi.fn<FetchThumbs>(async (p) => answer(p));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
    for (let i = 0; i < 4; i++) await thumbs.refresh();
    expect(fetchThumbs).toHaveBeenCalledTimes(2);
    expect(await store.thumbs.count()).toBe(31);
    await saveBootstrap(db, bootstrap({ items: Array.from({ length: 40 }, (_, i) => ({ ...item(i), thumb_path: path(c, i) })) }), "x");
    await thumbs.refresh();
    expect(await store.thumbs.count()).toBe(40);
    expect(fetchThumbs).toHaveBeenCalledTimes(3);
  });
  it("asked again while a round runs: one round at a time, then one more", async () => {
    const c = uuid(), db = await three(c);
    let on = 0, most = 0;
    const fetchThumbs = vi.fn(async (p: string[]) => { on += 1; most = Math.max(most, on); await settle(); on -= 1; return p.slice(0, 1).map((x) => ({ path: x, base64: PNG })); });
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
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
  it("a till that is closed takes its pictures' retry with it", async () => {
    const set = vi.spyOn(globalThis, "setTimeout"), cleared = vi.spyOn(globalThis, "clearTimeout");
    try {
      const t = till(uuid(), async () => { throw new Error("offline"); });
      const mine = () => set.mock.calls.flatMap(([f, ms], i) => (ms === 60_000 && String(f).includes("refresh") ? [set.mock.results[i].value] : []));
      await t.start();
      await vi.waitFor(() => expect(mine()).toHaveLength(1), 4000);
      expect(cleared).not.toHaveBeenCalledWith(mine()[0]);
      t.stop();
      expect(cleared).toHaveBeenCalledWith(mine()[0]);
    } finally { set.mockRestore(); cleared.mockRestore(); }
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

describe("the cards on screen", () => {
  it("600 pictures arriving: 30 requests, 4 announcements, and only what is on screen and not held is read, each once", async () => {
    const c = uuid();
    const db = await device(c, Array.from({ length: 600 }, (_, n) => ({ ...item(n), thumb_path: path(c, n) })));
    const fetchThumbs = vi.fn<FetchThumbs>(async (p) => answer(p));
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs, mayLoad: () => "now", wait: quick });
    const get = vi.spyOn(thumbs, "get");
    const notices = vi.fn();
    thumbs.subscribe(notices);
    const drawn = vi.fn();
    const view = createThumbView(thumbs, drawn);
    const screen = (await wantedThumbs(db, c)).slice(100, 220); // the cards on screen: they arrive with the 6th to the 11th request
    view.show(screen);
    await thumbs.refresh();
    await settle();
    expect([fetchThumbs.mock.calls.length, notices.mock.calls.length]).toEqual([30, 4]);
    expect(get).toHaveBeenCalledTimes(2); // when they are first shown, and at the one announcement that has them
    expect(get.mock.calls[1][0]).toEqual(screen);
    expect(drawn).toHaveBeenCalledTimes(1);
    view.show(screen.slice(0, 60)); // a search: all of it is held
    view.show([...screen.slice(0, 60), path(c, 5)]);
    await settle();
    expect(get.mock.calls.slice(2)).toEqual([[[path(c, 5)]]]);
    view.stop();
  });
  it("let go: the cards go back to their placeholder", async () => {
    const c = uuid(), db = await device(c, [{ ...item(1), thumb_path: path(c, 1) }]);
    const thumbs = createThumbs({ companyId: c, db, fetchThumbs: async (p) => answer(p), mayLoad: () => "now", wait: quick });
    await thumbs.refresh();
    const drawn = vi.fn();
    const view = createThumbView(thumbs, drawn);
    view.show([path(c, 1)]);
    await settle();
    await thumbs.clear();
    expect(drawn.mock.calls.map(([u]) => Object.keys(u).length)).toEqual([1, 0]);
    view.stop();
  });
  it("a picture that arrives draws its own card again and no other", () => {
    const f = () => {}, pointer = { current: "mouse" as const };
    const card = (n: number, src: string | null) => ({ view: { key: `i:${n}`, name: "أ", code: "A", price: "1", picture: { path: `p${n}` } }, src, index: n, tabbable: false, priceMissing: "", withUnits: false, register: f, pointer, onAdd: f, onUnits: f, onFocusAt: f });
    expect(sameCard(card(1, null), card(1, null))).toBe(true); // another view object of the same card
    expect(sameCard(card(1, null), card(1, "data:x"))).toBe(false);
  });
});
