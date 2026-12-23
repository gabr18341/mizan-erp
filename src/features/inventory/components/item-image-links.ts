import type { ActionResult } from "@/lib/actions/result";
import { ITEM_LINKS_MAX } from "@/lib/inventory/item-image";

// The links of the items' pictures (T009). Every picture that comes on screen asks for its own; what is asked within a moment goes in ONE request, and a link
// is used again until shortly before it ends, so a list of fifty is one request and typing in a search asks only for pictures not seen yet. A row never waits
// for any of this: it is drawn with the box, and the picture comes after.
const WAIT_MS = 40;
/** the server's links are good for 60 minutes */
const KEEP_MS = 50 * 60_000;
/** a picture that has no link (gone, or the request failed) is asked for again only after this */
const RETRY_MS = 60_000;

type Entry = { url: string | null; until: number };
type Fetcher = (companyId: string, paths: string[]) => Promise<Record<string, string>>;

async function fetchLinks(companyId: string, paths: string[]): Promise<Record<string, string>> {
  const res = await fetch("/api/inventory/item-images", { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json" }, body: JSON.stringify({ company: companyId, paths }) });
  const r = (await res.json()) as ActionResult<Record<string, string>>;
  return r.ok ? r.data : {};
}

export function createImageLinks(fetcher: Fetcher = fetchLinks, now: () => number = Date.now, wait = WAIT_MS) {
  const known = new Map<string, Entry>();
  const asked = new Map<string, Promise<string | null>>();
  let batch: { companyId: string; path: string; done: (url: string | null) => void }[] = [];
  let timer: ReturnType<typeof setTimeout> | null = null;

  function flush() {
    timer = null;
    const all = batch;
    batch = [];
    for (const companyId of new Set(all.map((b) => b.companyId))) {
      const mine = all.filter((b) => b.companyId === companyId);
      for (let i = 0; i < mine.length; i += ITEM_LINKS_MAX) {
        const part = mine.slice(i, i + ITEM_LINKS_MAX);
        void fetcher(companyId, part.map((b) => b.path)).catch(() => ({}) as Record<string, string>).then((urls) => {
          for (const b of part) {
            const url = urls[b.path] ?? null;
            known.set(b.path, { url, until: now() + (url ? KEEP_MS : RETRY_MS) });
            asked.delete(b.path);
            b.done(url);
          }
        });
      }
    }
  }

  /** the link already held (null = known to have none now); undefined = not asked yet, or too old */
  const peek = (path: string): string | null | undefined => {
    const e = known.get(path);
    return e && e.until > now() ? e.url : undefined;
  };
  return {
    peek,
    link(companyId: string, path: string): Promise<string | null> {
      const held = peek(path);
      if (held !== undefined) return Promise.resolve(held);
      const under = asked.get(path);
      if (under) return under;
      const p = new Promise<string | null>((done) => {
        batch.push({ companyId, path, done });
        timer ??= setTimeout(flush, wait);
      });
      asked.set(path, p);
      return p;
    },
  };
}

export const imageLinks = createImageLinks();
