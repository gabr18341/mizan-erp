// After a deploy, a page loaded before it (or a shell from the service worker's cache) still calls the OLD server-action ids. Next.js
// then throws `Server Action "<id>" was not found on the server` (or answers "Failed to find Server Action" as text). That is not a
// network failure and retrying never helps: the page must be reloaded to get the new build (E4-I9).
const STALE = /Server Action .* was not found on the server|Failed to find Server Action/i;

/** True when a thrown action call failed because the page is older than the server's build. */
export function isStaleActionError(error: unknown): boolean {
  const message = error instanceof Error ? error.message : typeof error === "string" ? error : "";
  return STALE.test(message);
}
