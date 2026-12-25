import "server-only";
import { cookies } from "next/headers";
import { CLOSED_COOKIE, isAuthCookie } from "@/lib/actions/closed-session";

/** What is left of a session on this device, gone (a server action or a route handler; the session itself is not asked about). */
export async function forgetSession(): Promise<void> {
  const store = await cookies();
  for (const { name } of store.getAll()) if (isAuthCookie(name) || name === CLOSED_COOKIE) store.delete(name);
}
