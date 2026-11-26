const ORIGIN = "http://mizan.invalid"; // placeholder base: only used to prove the target stays same-origin

/**
 * Post-login redirect target: a same-origin relative path or the fallback.
 * Rejects control characters and whitespace (browsers strip tab/CR/LF inside URLs, turning `/\t/evil.com`
 * into `//evil.com`), backslashes, `//` prefixes (also percent-encoded), and anything that re-parses
 * to another origin. Returns `pathname + search` of the parsed URL only.
 */
export function safeNext(next: string | null | undefined, fallback = "/"): string {
  if (!next || next !== next.trim()) return fallback;
  if (/[\u0000-\u001f\u007f\s\\]/.test(next)) return fallback;
  if (!/^\/[^/\\]/.test(next) && next !== "/") return fallback;
  if (/^\/(%2f|%5c)/i.test(next)) return fallback;
  try {
    const url = new URL(next, ORIGIN);
    return url.origin === ORIGIN ? url.pathname + url.search : fallback;
  } catch {
    return fallback;
  }
}
