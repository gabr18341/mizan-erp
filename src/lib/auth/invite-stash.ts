// The invitation this browser is in the middle of (T010), in localStorage: a person who leaves the page for his mailbox comes back in another tab (the
// confirmation e-mail's own link), to a page his phone reloaded, or from «forgot your password». Supabase puts the address it returns to in an
// e-mail and a query, so it can only be «/invite», without the invitation's token. The token waits here instead: on this device only, a day at
// most, and gone once he joined or the invitation is dead. It opens nothing by itself (the acceptance needs the invited e-mail's session).

export const STASH_KEY = "mizan:invite";
const DAY = 24 * 3600_000;

/** `signup`: he made his account here and his code or his password is not settled yet. */
export type InviteStash = { token: string; email: string; signup: boolean; at: number };

export function parseStash(raw: string | null, now: number): InviteStash | null {
  if (!raw) return null;
  try {
    const v = JSON.parse(raw) as Partial<InviteStash>;
    const at = typeof v.at === "number" ? v.at : 0;
    if (typeof v.token !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(v.token) || typeof v.email !== "string" || at > now + 60_000 || now - at > DAY) return null;
    return { token: v.token, email: v.email, signup: v.signup === true, at };
  } catch {
    return null;
  }
}

export function readStash(now: number = Date.now()): InviteStash | null {
  try {
    return parseStash(localStorage.getItem(STASH_KEY), now);
  } catch {
    return null; // storage blocked: the link in his message still works
  }
}

export function writeStash(s: Omit<InviteStash, "at">, now: number = Date.now()): void {
  try {
    localStorage.setItem(STASH_KEY, JSON.stringify({ ...s, at: now }));
  } catch {
    // as above
  }
}

export function dropStash(): void {
  try {
    localStorage.removeItem(STASH_KEY);
  } catch {
    // nothing was kept
  }
}
