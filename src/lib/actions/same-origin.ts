/**
 * Same-origin check for a route handler's POST (a server action has its own): the Origin header must match the host the visitor reached us on. When Origin is
 * absent (some browsers omit it) or "null", the unforgeable `Sec-Fetch-Site: same-origin` is accepted instead.
 */
export function sameOrigin(request: { headers: Headers; url: string }): boolean {
  const origin = request.headers.get("origin");
  if (!origin || origin === "null") return request.headers.get("sec-fetch-site") === "same-origin";
  const host = request.headers.get("x-forwarded-host") ?? request.headers.get("host") ?? new URL(request.url).host;
  try {
    return new URL(origin).host === host;
  } catch {
    return false;
  }
}
