/** Post-login redirect target: same-origin paths only (blocks `//evil.com`, `/\evil.com` and absolute URLs). */
export function safeNext(next: string | null | undefined, fallback = "/"): string {
  if (!next || !next.startsWith("/") || next.startsWith("//") || next.includes("\\")) return fallback;
  return next;
}
