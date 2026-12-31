// What became of a receive request whose answer was lost: asked of the server (T013, P2-20). In the page's first load: what it says decides what the person may press.
import { onLeaving } from "@/lib/actions/session-ask";
import type { RequestNote } from "@/types/receipt";

type Ids = { companyId: string; invoiceId: string; requestId: string };
/** The note the request made; null = the server proved that there is none now; undefined = not known. */
export async function askKept(at: Ids, signal?: AbortSignal, send: typeof fetch = (...a) => fetch(...a)): Promise<RequestNote | null | undefined> {
  try {
    const res = await send(`/api/inventory/receipts/request?company=${at.companyId}&invoice=${at.invoiceId}&request=${at.requestId}`, { credentials: "same-origin", cache: "no-store", signal });
    const said = res.ok ? ((await res.json()) as { ok?: boolean; data?: { recorded?: RequestNote | null } } | null) : null;
    return said?.ok === true ? said.data?.recorded : undefined;
  } catch {
    return undefined;
  }
}
/**
 * One question, given up when the person leaves the page (session-ask.ts: why), after 15 s, or by the function handed to `hand` (the form is gone). It always ends, and
 * whatever breaks in it is «not known»: a form waits for it. One controller for all the reasons (AbortSignal.any is too new for the phones in use).
 */
export async function askKeptHere(at: Ids, hand: (stop: () => void) => void, send?: typeof fetch): Promise<RequestNote | null | undefined> {
  let end = () => {};
  try {
    const mine = new AbortController(), cut = () => mine.abort(), left = onLeaving(cut), timer = setTimeout(cut, 15_000);
    end = () => { clearTimeout(timer); left(); };
    hand(cut);
    return await askKept(at, mine.signal, send);
  } catch {
    return undefined;
  } finally {
    end();
  }
}
/** Asks now, and again whenever the person comes back to the page, until it is known. Cut when they leave it. */
export function watchKept(at: Ids, tell: (recorded: RequestNote | null) => void, doc: Document = document, send?: typeof fetch, win: Window = window): () => void {
  let going: AbortController | null = null, known = false;
  const cut = () => { going?.abort(); going = null; };
  const look = async () => {
    cut();
    if (known || doc.visibilityState !== "visible") return;
    const mine = (going = new AbortController());
    const was = await askKept(at, mine.signal, send);
    if (was === undefined || mine.signal.aborted) return;
    known = true;
    tell(was);
  };
  const back = () => void look().catch(() => {});
  back();
  const stay = onLeaving(cut, win, doc);
  doc.addEventListener("visibilitychange", back);
  win.addEventListener("focus", back);
  return () => { known = true; cut(); stay(); doc.removeEventListener("visibilitychange", back); win.removeEventListener("focus", back); };
}
