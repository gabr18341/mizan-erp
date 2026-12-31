import { knownOver } from "./closed-session";

/** How long the dialog's first question may take (ms), and how long an answer that says «signed out» is acted on: too short to sign in by hand in another window meanwhile. */
export const ASK_WITHIN = 3_000;
/**
 * Calls `cut` when the person leaves the page for somewhere they may sign in: another tab, another window, another page. A question asked with a session that is over may
 * not be answered after that. While they look at this page, a slow answer harms nothing, and is waited for. Returns the end of it.
 */
export function onLeaving(cut: () => void, win: Window = window, doc: Document = document): () => void {
  const hidden = () => { if (doc.visibilityState !== "visible") cut(); };
  win.addEventListener("blur", cut);
  win.addEventListener("pagehide", cut);
  doc.addEventListener("visibilitychange", hidden);
  return () => { win.removeEventListener("blur", cut); win.removeEventListener("pagehide", cut); doc.removeEventListener("visibilitychange", hidden); };
}
/** `unknown`: no answer, or one that says only that nobody could tell (Supabase Auth is busy). */
export type SessionState = "in" | "over" | "unknown";

/**
 * «Is somebody signed in here?», asked by the dialog of a session that ended (ClosedSessionDialog.tsx) and by a page its person comes back to (useFocusRefresh.ts). Asked with the dead session, the answer also takes its cookie away
 * (proxy.ts), and a cookie goes by its name: an answer that arrives after a sign-in in another tab would take the new session (PX-1). The server cannot see that, so the
 * question is cut here before he can sign in: `drop`, or `within` ms. An answer that is cut writes no cookie. One question at a time.
 */
export function sessionAsk(send: typeof fetch = (...a) => fetch(...a)) {
  let going: AbortController | null = null;
  const drop = () => { going?.abort(); going = null; };
  const state = async (within?: number): Promise<SessionState> => {
    drop();
    const mine = (going = new AbortController());
    const timer = within === undefined ? undefined : setTimeout(() => mine.abort(), within);
    const res = await send("/api/pos/session", { credentials: "same-origin", cache: "no-store", signal: mine.signal }).catch(() => null);
    clearTimeout(timer);
    if (going === mine) going = null;
    if (!res || mine.signal.aborted) return "unknown";
    return res.ok ? "in" : knownOver(res, globalThis.document?.cookie ?? "") ? "over" : "unknown";
  };
  const ask = async (within?: number): Promise<boolean> => (await state(within)) === "in";
  return { state, ask, drop };
}
