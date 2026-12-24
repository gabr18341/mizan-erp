import { redirect } from "next/navigation";
import { CLOSED_REASON, closedExit, isClosed } from "@/lib/actions/closed-session";

type ReadError = { code?: string; details?: string | null };

/** A page whose reads the API refuses because this device's session was closed leaves for the sign-in page. Anything else: nothing. */
export function leaveIfClosed(error: { details?: string | null }): void {
  const to = closedExit(error);
  if (to) redirect(to);
}

/** A read that failed: never logs what was read, and never returns. */
export function readFailed(what: string, error: ReadError): never {
  leaveIfClosed(error);
  if (!isClosed(error)) console.error("read failed", { what, code: error.code });
  // the digest is all that reaches the browser of an error: a pressed form hears why (closed-watch.ts)
  throw Object.assign(new Error(`read failed: ${what}`), isClosed(error) ? { digest: CLOSED_REASON } : {});
}
