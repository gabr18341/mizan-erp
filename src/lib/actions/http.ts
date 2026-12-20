import type { ActionResult } from "./result";

// JSON responses of the route handlers that wrap an RPC read (private: per-user data, never cached by a proxy).
export const PRIVATE_HEADERS = { "Cache-Control": "private, no-store" } as const;

const FORBIDDEN = new Set(["INSUFFICIENT_PERMISSION", "NOT_A_MEMBER", "BRANCH_OUT_OF_SCOPE", "TERMINAL_NOT_ACTIVE", "MFA_REQUIRED"]);

/** An ActionResult as a response: 200 on success, 401 / 403 / 429 for those errors, 400 for the rest. */
export function actionResponse<T>(res: ActionResult<T>): Response {
  if (res.ok) return Response.json(res, { headers: PRIVATE_HEADERS });
  const status = res.code === "NOT_AUTHENTICATED" ? 401 : FORBIDDEN.has(res.code) ? 403 : res.code === "RATE_LIMITED" ? 429 : 400;
  return Response.json(res, { status, headers: PRIVATE_HEADERS });
}
