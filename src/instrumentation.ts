import type { Instrumentation } from "next";

/** The company id when the first path segment is a UUID (/{companyId}/...). A UUID is not personal data; nothing else is read. */
const FIRST_SEGMENT_UUID = /^\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:\/|$)/i;

export function errorLogLine(
  err: unknown,
  request: { path: string } | undefined,
  context: { routePath: string; routeType: string },
): string {
  const rawDigest =
    typeof err === "object" && err !== null && "digest" in err ? (err as { digest: unknown }).digest : undefined;
  const digest = rawDigest == null ? undefined : String(rawDigest);
  // request.path may carry a query string (tokens, search text): only the path part is looked at.
  const pathOnly = (request?.path ?? "").split("?")[0] ?? "";
  // Only the first segment counts: /pos/<terminalId> or /share/<id> carry other ids that are not a company.
  const companyId = pathOnly.match(FIRST_SEGMENT_UUID)?.[1];
  // Message and stack are left out on purpose: they can carry customer names or amounts. The digest ties this
  // line to the full error in the same Vercel Runtime Logs entry.
  return JSON.stringify({
    level: "error",
    event: "request_error",
    route: context.routePath,
    routeType: context.routeType,
    digest,
    ...(companyId ? { companyId } : {}),
  });
}

// Error monitoring is Vercel Runtime Logs: one JSON line per server error, no third-party service (ruling R10).
export const onRequestError: Instrumentation.onRequestError = async (err, request, context) => {
  console.error(errorLogLine(err, request, context));
};
