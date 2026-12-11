import type { Instrumentation } from "next";

/** The company id when the route path carries one (/{companyId}/...). A UUID is not personal data; nothing else is read. */
const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i;

export function errorLogLine(
  err: unknown,
  request: { path: string },
  context: { routePath: string; routeType: string },
): string {
  const digest =
    typeof err === "object" && err !== null && "digest" in err ? String((err as { digest: unknown }).digest) : undefined;
  // request.path may carry a query string (tokens, search text): only the path part is looked at.
  const pathOnly = request.path.split("?")[0] ?? "";
  const companyId = pathOnly.match(UUID)?.[0];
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
