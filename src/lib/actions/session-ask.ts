/**
 * «Is somebody signed in here?», asked by the dialog of a session that ended (ClosedSessionDialog.tsx). Asked with the dead session, the answer also takes its cookie away
 * (proxy.ts), and a cookie goes by its name: an answer that arrives after a sign-in in another tab would take the new session (PX-1). The server cannot see that, so the
 * question is cut here before he can sign in: `drop`, or `within` ms. An answer that is cut writes no cookie. One question at a time.
 */
export function sessionAsk(send: typeof fetch = (...a) => fetch(...a)) {
  let going: AbortController | null = null;
  const drop = () => { going?.abort(); going = null; };
  const ask = async (within?: number): Promise<boolean> => {
    drop();
    const mine = (going = new AbortController());
    const timer = within === undefined ? undefined : setTimeout(() => mine.abort(), within);
    const res = await send("/api/pos/session", { credentials: "same-origin", cache: "no-store", signal: mine.signal }).catch(() => null);
    clearTimeout(timer);
    if (going === mine) going = null;
    return res?.ok === true && !mine.signal.aborted;
  };
  return { ask, drop };
}
