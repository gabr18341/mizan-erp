import { CLOSED_HEADER, CLOSED_REASON, knownOver } from "./closed-session";

// T010: a form pressed on a device whose session was closed elsewhere. The page must stay: what was typed in it is nowhere else. Every form of the app sends through
// fetch, whatever it does with the answer, so the answer is listened to in one place, and the dialog of ClosedSession.tsx says what happened and how to go on.

export const CLOSED_EVENT = "mizan:session-closed";

/** Pages that answer it themselves: the till (it stops selling and says so) and the invitation (it needs no session). */
const OWN_WORDS = /^\/(pos|invite)(\/|$)/;
/** Posts that nobody pressed: the pictures of a list. */
const NOT_PRESSED = /^\/api\/(pos\/|inventory\/item-images$)/;

/** Does this answer say that a press was refused because the session is over? Not while Supabase Auth is only busy: the form says its own refusal then. */
export async function tellsClosed(input: RequestInfo | URL, init: RequestInit | undefined, res: Response, page: URL, cookies = ""): Promise<boolean> {
  const method = init?.method ?? (input instanceof Request ? input.method : "GET");
  const url = new URL(input instanceof Request ? input.url : String(input), page);
  if (method.toUpperCase() !== "POST" || url.origin !== page.origin || OWN_WORDS.test(page.pathname)) return false;
  if (new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined)).has("next-action")) {
    return res.headers.has(CLOSED_HEADER) || (await res.clone().text().catch(() => "")).includes(`"${CLOSED_REASON}"`);
  }
  return knownOver(res, cookies) && url.pathname.startsWith("/api/") && !NOT_PRESSED.test(url.pathname);
}

/**
 * Refused for want of a session, and Next drew the page again with the answer: the session was dropped on the way without anybody saying so (Supabase Auth, or something in
 * front of it, answered 4xx with no JSON), and the form may be gone. The code is read as an answer writes it: the page drawn again carries every message by its name.
 */
async function pageLost(input: RequestInfo | URL, init: RequestInit | undefined, res: Response, page: URL): Promise<boolean> {
  if (!res.headers.has("x-action-revalidated") || OWN_WORDS.test(page.pathname) || new URL(input instanceof Request ? input.url : String(input), page).origin !== page.origin) return false;
  return (await res.clone().text().catch(() => "")).includes('"code":"NOT_AUTHENTICATED"');
}

/** Listens from now on; the answers themselves pass untouched. */
export function watchClosed(win: Window & typeof globalThis): () => void {
  const real = win.fetch;
  const listening: typeof fetch = async (input, init) => {
    // asked before it goes: a page drawn again with the answer takes the form away, and with it what waited (PX-11)
    const maybeSaved = unanswered() || undefined;
    const res = await real.call(win, input, init);
    const page = new URL(win.location.href);
    void Promise.all([tellsClosed(input, init, res, page, win.document?.cookie), pageLost(input, init, res, page)])
      .then(([closed, lost]) => { if (closed || lost) win.dispatchEvent(new CustomEvent(CLOSED_EVENT, { detail: { lost, maybeSaved } })); }, () => undefined);
    return res;
  };
  win.fetch = listening;
  return () => { if (win.fetch === listening) win.fetch = real; };
}

/** The presses on the screen whose answer never came (T013): one of them may have been recorded, so the dialog may not say that nothing was. */
const waiting = new Set<symbol>();
/** From now until the returned function is called. */
export function holdUnanswered(): () => void {
  const mine = Symbol();
  waiting.add(mine);
  return () => { waiting.delete(mine); };
}
export const unanswered = (): boolean => waiting.size > 0;
