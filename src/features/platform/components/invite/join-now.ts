import type { ActionResult } from "@/lib/actions/result";
import { browserAuth } from "@/lib/auth/browser-auth";
import { JOINED_KEY, stillAsked } from "./invite-steps";

/**
 * The last act of both ways in (T010): every other session of the account is signed out, and then the door. The door looks for itself: a session that came in between the
 * two is refused there, and closed by going round once more. `others`: they could not be closed; the password is set already, and pressing again goes on from here.
 */
export async function joinNow<T>(door: () => Promise<ActionResult<T>>, auth: Pick<typeof browserAuth, "closeOthers"> = browserAuth): Promise<ActionResult<T> | "others" | undefined> {
  for (let round = 0; ; round += 1) {
    const out = await auth.closeOthers().catch(() => undefined);
    if (!out?.ok) return "others";
    const res = await door().catch(() => undefined);
    if (stillAsked(res) !== "others") return res;
    if (round === 1) return "others";
  }
}

/** Remembered in this tab for the company's first page. */
export function rememberJoined(): void {
  try { sessionStorage.setItem(JOINED_KEY, "1"); } catch { /* a browser that keeps nothing: the line is not shown */ }
}
