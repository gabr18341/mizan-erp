import { describe, expect, it } from "vitest";
import { authReason, mapAuthError } from "../auth-errors";

const err = (code: string, status = 400) => ({ code, message: "x", status });

describe("mapAuthError", () => {
  it("bad credentials are one NOT_AUTHENTICATED answer (no account oracle)", () => {
    expect(mapAuthError(err("invalid_credentials"))).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
  });

  it("an unconfirmed email carries detail.reason instead of becoming UNKNOWN", () => {
    const res = mapAuthError(err("email_not_confirmed"));
    expect(res).toEqual({ ok: false, code: "NOT_AUTHENTICATED", detail: { reason: "email_not_confirmed" } });
    expect(authReason(res)).toBe("email_not_confirmed");
  });

  it("maps 429 (both Supabase rate-limit codes) to RATE_LIMITED", () => {
    expect(mapAuthError(err("over_request_rate_limit", 429))).toMatchObject({ code: "RATE_LIMITED" });
    expect(mapAuthError(err("over_email_send_rate_limit", 429))).toMatchObject({ code: "RATE_LIMITED" });
  });

  it("weak password, same password, existing user", () => {
    expect(mapAuthError(err("weak_password", 422))).toMatchObject({ code: "VALIDATION_FAILED" });
    expect(mapAuthError(err("same_password", 422))).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "password", code: "same" }] } });
    expect(authReason(mapAuthError(err("reauthentication_needed", 400)))).toBe("reauthenticate");
    expect(mapAuthError(err("session_not_found", 403))).toMatchObject({ code: "NOT_AUTHENTICATED" });
    expect(mapAuthError(err("user_already_exists", 422))).toEqual({ ok: false, code: "DUPLICATE", detail: { field: "email" } });
  });

  it("a failed CAPTCHA is told apart from a bad field", () => {
    const res = mapAuthError(err("captcha_failed"));
    expect(res).toMatchObject({ code: "VALIDATION_FAILED", detail: { reason: "captcha" } });
    expect(authReason(res)).toBe("captcha");
  });

  it("a password change without the second step (insufficient_aal) is MFA_REQUIRED, not «sign in again»", () => {
    expect(mapAuthError(err("insufficient_aal", 401))).toEqual({ ok: false, code: "MFA_REQUIRED" });
  });

  it("anything else is UNKNOWN; ok results have no reason", () => {
    expect(mapAuthError(err("something_new", 500))).toEqual({ ok: false, code: "UNKNOWN" });
    expect(authReason({ ok: true, data: null, warnings: [] })).toBeUndefined();
    expect(authReason(mapAuthError(err("invalid_credentials")))).toBeUndefined();
  });
});
