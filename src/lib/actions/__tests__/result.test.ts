import { describe, expect, it } from "vitest";
import { fail, ok, toActionError, validationFailed } from "../result";

describe("toActionError", () => {
  it("keeps DRAFT_NOT_OWN (S7), not UNKNOWN", () => {
    expect(toActionError({ code: "P0001", message: "DRAFT_NOT_OWN" })).toEqual({ code: "DRAFT_NOT_OWN" });
  });

  it("keeps INSUFFICIENT_BATCH_QTY with its quantities (purchase_return_post, T005 Task 5)", () => {
    expect(
      toActionError({
        code: "P0001",
        message: "INSUFFICIENT_BATCH_QTY",
        details: '{"line":1,"item_id":"i","batch_id":"b","warehouse_id":"w","available":7,"requested":8}',
      }),
    ).toEqual({
      code: "INSUFFICIENT_BATCH_QTY",
      detail: { line: 1, item_id: "i", batch_id: "b", warehouse_id: "w", available: 7, requested: 8 },
    });
  });

  it("keeps MFA_REQUIRED (an admin_* RPC without a two-step session, T005 Task 13b), not UNKNOWN", () => {
    expect(toActionError({ code: "P0001", message: "MFA_REQUIRED" })).toEqual({ code: "MFA_REQUIRED" });
  });

  it("reads message as the error code", () => {
    expect(toActionError({ message: "NOT_A_MEMBER" })).toEqual({ code: "NOT_A_MEMBER" });
  });

  it("parses details JSON into detail", () => {
    expect(
      toActionError({
        code: "P0001",
        message: "INSUFFICIENT_PERMISSION",
        details: '{"permission":"settings.manage"}',
      }),
    ).toEqual({ code: "INSUFFICIENT_PERMISSION", detail: { permission: "settings.manage" } });
  });

  it("maps PT429 to RATE_LIMITED with retry_after", () => {
    expect(
      toActionError({ code: "PT429", message: "RATE_LIMITED", details: '{"retry_after":12}' }),
    ).toEqual({ code: "RATE_LIMITED", detail: { retry_after: 12 } });
  });

  it("maps HTTP 429 auth errors to RATE_LIMITED", () => {
    expect(toActionError({ message: "slow down", status: 429 }).code).toBe("RATE_LIMITED");
  });

  it("maps an HTTP 429 without a PT429 body to RATE_LIMITED", () => {
    expect(toActionError({ message: "Too Many Requests", status: 429 })).toEqual({
      code: "RATE_LIMITED",
    });
  });

  it("maps PT413 to UNKNOWN (PAYLOAD_TOO_LARGE is not in TRD 03 section 1)", () => {
    expect(toActionError({ code: "PT413", message: "PAYLOAD_TOO_LARGE" }).code).toBe("UNKNOWN");
  });

  it("maps unknown messages to UNKNOWN without leaking the message", () => {
    expect(toActionError({ message: 'relation "x" does not exist' })).toEqual({ code: "UNKNOWN" });
  });

  it("keeps a non-JSON details string as is", () => {
    expect(toActionError({ message: "DUPLICATE", details: "plain" })).toEqual({
      code: "DUPLICATE",
      detail: "plain",
    });
  });
});

describe("result helpers", () => {
  it("builds ok and fail results", () => {
    expect(ok(1)).toEqual({ ok: true, data: 1, warnings: [] });
    expect(fail("NOT_FOUND")).toEqual({ ok: false, code: "NOT_FOUND" });
  });

  it("maps zod issues to VALIDATION_FAILED errors", () => {
    expect(validationFailed({ issues: [{ path: ["a", 0], code: "too_small" }] })).toEqual({
      ok: false,
      code: "VALIDATION_FAILED",
      detail: { errors: [{ field: "a.0", code: "too_small" }] },
    });
  });
});
