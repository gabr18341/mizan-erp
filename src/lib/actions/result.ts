// Unified action result and error mapping (TRD 03 §1, TRD 08 §2).

/** Error codes of TRD 03 §1, plus UNKNOWN for anything the catalog does not list. */
export const ERROR_CODES = [
  "NOT_AUTHENTICATED",
  "NOT_A_MEMBER",
  "INSUFFICIENT_PERMISSION",
  "BRANCH_OUT_OF_SCOPE",
  "SUBSCRIPTION_READ_ONLY",
  "VALIDATION_FAILED",
  "NOT_FOUND",
  "DOCUMENT_NOT_DRAFT",
  "DRAFT_NOT_OWN",
  "PERIOD_CLOSED",
  "UNBALANCED_ENTRY",
  "CREDIT_LIMIT_EXCEEDED",
  "BATCH_REQUIRED",
  "INSUFFICIENT_BATCH_QTY",
  "INSUFFICIENT_STOCK",
  "EXPIRED_BATCH",
  "APPROVAL_REQUIRED",
  "INVALID_APPROVER",
  "TERMINAL_NOT_ACTIVE",
  "DUPLICATE",
  "IN_USE",
  "RATE_LIMITED",
  // T005 Task 13b: a platform admin whose session has no second step (aal2); the app sends him to /two-step
  "MFA_REQUIRED",
  "UNKNOWN",
] as const;

export type ErrorCode = (typeof ERROR_CODES)[number];

/** Non-blocking warning, e.g. NEGATIVE_STOCK (TRD 03 §1). */
export type Warning = { code: string; detail?: unknown };

export type ActionResult<T> =
  | { ok: true; data: T; warnings: Warning[] }
  | { ok: false; code: ErrorCode; detail?: unknown };

/** Structural subset shared by PostgrestError and AuthError. */
export type ErrorLike = {
  message: string;
  code?: string;
  details?: string | null;
  status?: number;
};

export function ok<T>(data: T, warnings: Warning[] = []): ActionResult<T> {
  return { ok: true, data, warnings };
}

export function fail<T = never>(
  code: ErrorCode,
  detail?: unknown,
): ActionResult<T> {
  return detail === undefined ? { ok: false, code } : { ok: false, code, detail };
}

const KNOWN = new Set<string>(ERROR_CODES);

function parseDetails(details: string | null | undefined): unknown {
  if (details == null || details === "") return undefined;
  try {
    return JSON.parse(details);
  } catch {
    return details;
  }
}

/**
 * Postgres errors arrive with `message` = the CODE string and `details` = the JSON detail.
 * PT429 / HTTP 429 => RATE_LIMITED. PT413 (payload too large) is not in TRD 03 §1 => UNKNOWN.
 */
export function toActionError(e: ErrorLike): { code: ErrorCode; detail?: unknown } {
  const detail = parseDetails(e.details);
  const withDetail = (code: ErrorCode) =>
    detail === undefined ? { code } : { code, detail };

  if (e.code === "PT429" || e.status === 429 || e.code === "over_request_rate_limit") {
    return withDetail("RATE_LIMITED");
  }
  if (KNOWN.has(e.message) && e.message !== "UNKNOWN") {
    return withDetail(e.message as ErrorCode);
  }
  if (e.status === 401) return { code: "NOT_AUTHENTICATED" };
  return { code: "UNKNOWN" };
}

/** Maps a zod error to the VALIDATION_FAILED shape `detail.errors: [{field, code}]`. */
export function validationFailed(error: {
  issues: ReadonlyArray<{ path: ReadonlyArray<PropertyKey>; code: string }>;
}): ActionResult<never> {
  return fail("VALIDATION_FAILED", {
    errors: error.issues.map((i) => ({
      field: i.path.map(String).join("."),
      code: i.code,
    })),
  });
}
