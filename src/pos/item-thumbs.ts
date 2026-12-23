// The items' small pictures on the device (T009): the till draws its cards from here, offline too. A picture is never needed to sell:
//  * they live in a database of their own (mizan-pos-images-<company>): the sales database keeps its version, so a till that still runs an older cached
//    build opens it as before, and losing or clearing the pictures loses nothing else;
//  * they are downloaded in the background after a bootstrap or a delta, a few at a time, never while documents are being uploaded, and nothing waits for
//    them: a failure (offline, a slow link, a full disk) ends the round quietly, and the next contact goes on from there;
//  * a picture's address changes with it (item_upsert), so what is kept is never asked for again, and what no item names any more is deleted;
//  * the bytes decide the type, the size is bounded, and what the device keeps in all is bounded too: a sale's own storage is never squeezed.
import Dexie from "dexie";
import type { Table } from "dexie";
import { isItemImagePath, ITEM_THUMB_MAX_BYTES, ITEM_THUMBS_PER_REQUEST, sniffImage } from "@/lib/inventory/item-image";
import { offered } from "./catalog";
import type { PosDb } from "./local-repository";

export const THUMBS_MAX = 2000;
export const THUMBS_MAX_BYTES = 20_000_000;

type ThumbRow = { path: string; size: number; url: string };
export class ThumbDb extends Dexie {
  thumbs!: Table<ThumbRow, string>;
  constructor(companyId: string) {
    super(`mizan-pos-images-${companyId}`);
    this.version(1).stores({ thumbs: "path, size" });
  }
}

export type FetchThumbs = (paths: string[]) => Promise<{ path: string; base64: string }[]>;
export type ThumbStore = {
  /** the pictures the device has of these paths, as data URLs; never throws */
  get: (paths: string[]) => Promise<Record<string, string>>;
  /** tells when new pictures arrived */
  subscribe: (cb: () => void) => () => void;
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

export function createThumbs({ companyId, db, fetchThumbs, mayLoad, roomLeft, wait = (ms) => new Promise((r) => setTimeout(r, ms)) }: {
  companyId: string; db: PosDb; fetchThumbs: FetchThumbs;
  /** now: go on; later: something more important is running (an upload); no: offline, stopped, or the person saves data */
  mayLoad: () => "now" | "later" | "no";
  /** false = the browser's storage for this site is nearly full */
  roomLeft?: () => Promise<boolean>;
  wait?: (ms: number) => Promise<void>;
}) {
  const store = new ThumbDb(companyId);
  const listeners = new Set<() => void>();
  /** asked for and not given in this page load (deleted, refused, not a picture): not asked for again until the next one */
  const missing = new Set<string>();
  let running: Promise<void> | null = null;
  let again = false;

  async function round(): Promise<void> {
    const wanted = await wantedThumbs(db, companyId);
    const keep = new Set(wanted);
    const have = new Set((await store.thumbs.toCollection().primaryKeys()) as string[]);
    const gone = [...have].filter((p) => !keep.has(p));
    if (gone.length > 0) await store.thumbs.bulkDelete(gone);
    const todo = wanted.filter((p) => !have.has(p) && !missing.has(p));
    if (todo.length === 0) return;
    let used = 0;
    await store.thumbs.orderBy("size").eachKey((size) => { used += Number(size); });
    for (let i = 0; i < todo.length; i += ITEM_THUMBS_PER_REQUEST) {
      while (mayLoad() === "later") await wait(1000);
      if (mayLoad() === "no" || used >= THUMBS_MAX_BYTES || (roomLeft && !(await roomLeft()))) return;
      const paths = todo.slice(i, i + ITEM_THUMBS_PER_REQUEST);
      const got = await fetchThumbs(paths); // a failure ends the round: the next contact goes on
      if (mayLoad() === "no") return; // blocked or closed meanwhile
      const rows: ThumbRow[] = [];
      for (const path of paths) {
        const pic = thumbUrl(got.find((g) => g.path === path)?.base64 ?? "");
        if (!pic) missing.add(path);
        else if (used + pic.size <= THUMBS_MAX_BYTES) { rows.push({ path, ...pic }); used += pic.size; }
      }
      if (rows.length > 0) {
        await store.thumbs.bulkPut(rows);
        for (const l of listeners) l();
      }
    }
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
    subscribe(cb: () => void): () => void {
      listeners.add(cb);
      return () => listeners.delete(cb);
    },
    /** Brings the pictures in line with the items on the device, in the background: one round at a time, another after it when asked meanwhile. */
    refresh(): Promise<void> {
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
            // offline, the server is away, or storage refused: the cards keep their placeholder
          }
        } while (again && mayLoad() !== "no");
        running = null;
      })();
      return running;
    },
    /** the device is no longer this company's till (or this member's): the pictures go too */
    async clear(): Promise<void> {
      try {
        await store.thumbs.clear();
        for (const l of listeners) l();
      } catch {
        // nothing kept, nothing lost
      }
    },
  };
}
