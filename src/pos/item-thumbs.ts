// The items' small pictures on the device (T009): the till draws its cards from here, offline too. A picture is never needed to sell:
//  * they live in a database of their own (mizan-pos-images-<company>): the sales database keeps its version, so a till that still runs an older cached
//    build opens it as before, and losing or clearing the pictures loses nothing else;
//  * they are downloaded in the background after a bootstrap or a delta, a few at a time, never while documents are being uploaded, and nothing waits for
//    them. A picture that is not there is not asked for again in this page load; one that could not be read is, after a pause that doubles (a minute, two,
//    four... half an hour), by itself a few times and then with the next contact; a round in which a whole request fails ends there;
//  * a device that has no more room (the bound below, or the browser refuses the write) ends the round and downloads nothing until a picture kept is let go;
//  * new pictures are announced after the first request and then once in a while, not after each: the screen that sells reads and draws seldom;
//  * a picture's address changes with it (item_upsert), so what is kept is never asked for again, and what no item names any more is deleted;
//  * the bytes decide the type, the size is bounded, and what the device keeps in all is bounded too: a sale's own storage is never squeezed.
import Dexie from "dexie";
import type { Table } from "dexie";
import { isItemImagePath, ITEM_THUMB_MAX_BYTES, ITEM_THUMBS_PER_REQUEST, sniffImage } from "@/lib/inventory/item-image";
import type { ThumbAnswer } from "@/lib/inventory/item-image";
import { offered } from "./catalog";
import type { PosDb } from "./local-repository";

export const THUMBS_MAX = 2000;
export const THUMBS_MAX_BYTES = 20_000_000;
/** the pause between two requests of a round, and how many requests one announcement covers after the first */
export const THUMBS_PAUSE_MS = 250;
export const THUMBS_PER_NOTICE = 10;
const RETRY_FIRST_MS = 60_000, RETRY_MOST_MS = 30 * 60_000;
/** how many times in a row a failed picture is asked for again by itself; after that only with a contact (a delta) */
export const THUMBS_RETRIES = 5;

type ThumbRow = { path: string; size: number; url: string };
export class ThumbDb extends Dexie {
  thumbs!: Table<ThumbRow, string>;
  constructor(companyId: string) {
    super(`mizan-pos-images-${companyId}`);
    this.version(1).stores({ thumbs: "path, size" });
  }
}

export type FetchThumbs = (paths: string[]) => Promise<ThumbAnswer[]>;
export type ThumbStore = {
  /** the pictures the device has of these paths, as data URLs; never throws */
  get: (paths: string[]) => Promise<Record<string, string>>;
  /** tells which pictures arrived; null = they were all let go */
  subscribe: (cb: (arrived: ReadonlySet<string> | null) => void) => () => void;
};

/** What a till keeps, the quick buttons' items first: the small pictures of the items it offers, up to THUMBS_MAX. */
export async function wantedThumbs(db: PosDb, companyId: string): Promise<string[]> {
  const [items, quick] = await Promise.all([db.items.toArray(), db.quickButtons.toArray()]);
  const first = new Set(quick.map((q) => q.item_id));
  const mine = items.filter((i) => offered(i) && isItemImagePath(companyId, i.thumb_path));
  return [...new Set([...mine.filter((i) => first.has(i.id)), ...mine.filter((i) => !first.has(i.id))].map((i) => i.thumb_path!))].slice(0, THUMBS_MAX);
}

/** The data URL of a small picture; null = not one this app made (another kind of file, empty, or too large). */
export function thumbUrl(base64: string): { url: string; size: number } | null {
  if (typeof base64 !== "string" || base64.length === 0 || base64.length > Math.ceil(ITEM_THUMB_MAX_BYTES / 3) * 4) return null;
  try {
    const type = sniffImage(Uint8Array.from(atob(base64.slice(0, 24)), (c) => c.charCodeAt(0)));
    return type && /^[A-Za-z0-9+/]+={0,2}$/.test(base64) ? { url: `data:${type};base64,${base64}`, size: base64.length } : null;
  } catch {
    return null;
  }
}

const soon = (fn: () => void, ms: number) => {
  const t = setTimeout(fn, ms);
  (t as { unref?: () => void }).unref?.(); // Node (tests): never keeps the process alive
  return () => clearTimeout(t);
};

export function createThumbs({ companyId, db, fetchThumbs, mayLoad, roomLeft, wait = (ms) => new Promise((r) => setTimeout(r, ms)), now = Date.now, later = soon }: {
  companyId: string; db: PosDb; fetchThumbs: FetchThumbs;
  /** now: go on; later: something more important is running (an upload); no: offline, stopped, or the person saves data */
  mayLoad: () => "now" | "later" | "no";
  /** false = the browser's storage for this site is nearly full */
  roomLeft?: () => Promise<boolean>;
  wait?: (ms: number) => Promise<void>;
  now?: () => number;
  /** runs `fn` after `ms`; the answer cancels it */
  later?: (fn: () => void, ms: number) => () => void;
}) {
  const store = new ThumbDb(companyId);
  const listeners = new Set<(arrived: ReadonlySet<string> | null) => void>();
  const tell = (arrived: ReadonlySet<string> | null) => { for (const l of listeners) l(arrived); };
  /** not there, or no picture: not asked for again until the next page load */
  const missing = new Set<string>();
  /** could not be read: asked for again from `failedUntil` on */
  const failed = new Set<string>();
  let failures = 0;
  let failedUntil = 0;
  /** the last request brought nothing at all: nobody is asked before `failedUntil` */
  let dead = false;
  let cancelRetry: (() => void) | null = null;
  /** what was kept when the device had no more room: nothing is downloaded while it still keeps that much */
  let fullAt: number | null = null;
  let running: Promise<void> | null = null;
  let again = false;

  async function round(): Promise<void> {
    const wanted = await wantedThumbs(db, companyId);
    const keep = new Set(wanted);
    const have = new Set((await store.thumbs.toCollection().primaryKeys()) as string[]);
    const gone = [...have].filter((p) => !keep.has(p));
    if (gone.length > 0) await store.thumbs.bulkDelete(gone);
    let used = 0;
    await store.thumbs.orderBy("size").eachKey((size) => { used += Number(size); });
    if (fullAt !== null && used >= fullAt) return;
    fullAt = null;
    const left = failedUntil - now();
    const due = left <= 0 || left > RETRY_MOST_MS; // further ahead than any pause: the device's clock was set back
    if (dead && !due) return;
    for (const p of failed) if (!keep.has(p)) failed.delete(p);
    const todo = wanted.filter((p) => !have.has(p) && !missing.has(p) && (due || !failed.has(p)));
    const arrived = new Set<string>();
    let failing = false;
    try {
      for (let i = 0, n = 0; i < todo.length; i += ITEM_THUMBS_PER_REQUEST, n += 1) {
        if (n > 0) await wait(THUMBS_PAUSE_MS);
        while (mayLoad() === "later") await wait(1000);
        if (mayLoad() === "no" || (roomLeft && !(await roomLeft()))) return;
        const paths = todo.slice(i, i + ITEM_THUMBS_PER_REQUEST);
        const got = await fetchThumbs(paths).catch((): ThumbAnswer[] => paths.map((path) => ({ path, failed: true })));
        if (mayLoad() === "no") return; // blocked, offline or closed meanwhile
        const rows: ThumbRow[] = [];
        let bad = 0;
        for (const path of paths) {
          const one = got.find((g) => g.path === path);
          if (one && "failed" in one) { failed.add(path); bad += 1; continue; }
          failed.delete(path);
          const pic = thumbUrl(one?.base64 ?? "");
          if (!pic) missing.add(path);
          else if (used + pic.size <= THUMBS_MAX_BYTES) { rows.push({ path, ...pic }); used += pic.size; }
          else fullAt = used;
        }
        failing ||= bad > 0;
        dead = bad === paths.length;
        if (fullAt !== null) fullAt = used;
        try {
          if (rows.length > 0) await store.thumbs.bulkPut(rows);
        } catch {
          fullAt = used - rows.reduce((a, r) => a + r.size, 0); // the browser refuses to keep more
          return;
        }
        for (const r of rows) arrived.add(r.path);
        if (arrived.size > 0 && n % THUMBS_PER_NOTICE === 0) { tell(new Set(arrived)); arrived.clear(); }
        if (fullAt !== null || dead) return;
      }
    } finally {
      if (arrived.size > 0) tell(arrived);
      if (failing) {
        const pause = Math.min(RETRY_FIRST_MS * 2 ** failures, RETRY_MOST_MS);
        failures += 1;
        failedUntil = now() + pause;
        cancelRetry?.();
        // the timer's own word is enough: a clock set back, or one that rings early, does not lose the retry
        cancelRetry = failures <= THUMBS_RETRIES ? later(() => { cancelRetry = null; failedUntil = 0; void refresh(); }, pause) : null;
      } else if (failed.size === 0) failures = 0;
    }
  }

  /** Brings the pictures in line with the items on the device, in the background: one round at a time, another after it when asked meanwhile. */
  function refresh(): Promise<void> {
    if (running) {
      again = true;
      return running;
    }
    running = (async () => {
      do {
        again = false;
        try {
          await round();
        } catch {
          // storage refused a read: the cards keep their placeholder
        }
      } while (again && mayLoad() !== "no");
      running = null;
    })();
    return running;
  }

  return {
    async get(paths: string[]): Promise<Record<string, string>> {
      try {
        const rows = await store.thumbs.bulkGet(paths);
        return Object.fromEntries(rows.flatMap((r) => (r ? [[r.path, r.url]] : [])));
      } catch {
        return {};
      }
    },
    subscribe(cb: (arrived: ReadonlySet<string> | null) => void): () => void {
      listeners.add(cb);
      return () => listeners.delete(cb);
    },
    refresh,
    /** no retry by itself any more (the till is closed) */
    stop(): void {
      cancelRetry?.();
      cancelRetry = null;
    },
    /** the device is no longer this company's till (or this member's): the pictures go too */
    async clear(): Promise<void> {
      try {
        await store.thumbs.clear();
        fullAt = null;
        tell(null);
      } catch {
        // nothing kept, nothing lost
      }
    },
  };
}
