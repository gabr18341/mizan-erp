import { describe, expect, it } from "vitest";
import { isRecoverySession, RECOVERY_MAX_AGE_SECONDS, recoveryGate } from "../auth-recovery";

const NOW = 1_800_000_000;

describe("isRecoverySession (amr claim)", () => {
  it("accepts a fresh otp entry (what GoTrue reports for a recovery link) and a fresh recovery entry", () => {
    expect(isRecoverySession([{ method: "otp", timestamp: NOW - 30 }], NOW)).toBe(true);
    expect(isRecoverySession([{ method: "recovery", timestamp: NOW - 30 }], NOW)).toBe(true);
    expect(isRecoverySession([{ method: "password", timestamp: NOW - 9999 }, { method: "otp", timestamp: NOW - 60 }], NOW)).toBe(true);
  });

  it("rejects an old entry (a refreshed token keeps the claim, so age matters)", () => {
    expect(isRecoverySession([{ method: "otp", timestamp: NOW - RECOVERY_MAX_AGE_SECONDS - 1 }], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "otp", timestamp: NOW - RECOVERY_MAX_AGE_SECONDS }], NOW)).toBe(true);
  });

  it("password sign-ins never pass, however fresh", () => {
    expect(isRecoverySession([{ method: "password", timestamp: NOW }], NOW)).toBe(false);
    expect(isRecoverySession(["password"], NOW)).toBe(false);
  });

  it("rejects no claim, an empty claim, a missing or future timestamp", () => {
    expect(isRecoverySession(undefined, NOW)).toBe(false);
    expect(isRecoverySession([], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "otp" }], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "otp", timestamp: NOW + 100_000 }], NOW)).toBe(false);
  });

  it("the RFC 8176 string form has no timestamp: presence of otp/recovery is accepted", () => {
    expect(isRecoverySession(["otp"], NOW)).toBe(true);
    expect(isRecoverySession(["recovery"], NOW)).toBe(true);
    expect(isRecoverySession(["password", "sso"], NOW)).toBe(false);
  });
});

describe("recoveryGate (amr AND cookie bound to the session)", () => {
  const amr = [{ method: "otp", timestamp: NOW - 10 }];

  it("opens with a fresh otp amr and a cookie equal to the session_id", () => {
    expect(recoveryGate({ amr, sessionId: "s-1", cookie: "s-1", nowSeconds: NOW })).toBe(true);
  });

  it("refuses a missing cookie, an empty one, or one bound to another session", () => {
    expect(recoveryGate({ amr, sessionId: "s-1", cookie: undefined, nowSeconds: NOW })).toBe(false);
    expect(recoveryGate({ amr, sessionId: "s-1", cookie: "", nowSeconds: NOW })).toBe(false);
    expect(recoveryGate({ amr, sessionId: "s-1", cookie: "s-2", nowSeconds: NOW })).toBe(false);
  });

  it("refuses when the session has no session_id, even if the cookie is empty too", () => {
    expect(recoveryGate({ amr, sessionId: undefined, cookie: undefined, nowSeconds: NOW })).toBe(false);
    expect(recoveryGate({ amr, sessionId: undefined, cookie: "s-1", nowSeconds: NOW })).toBe(false);
  });

  it("refuses a matching cookie when the amr is a password sign-in or too old", () => {
    expect(recoveryGate({ amr: [{ method: "password", timestamp: NOW }], sessionId: "s-1", cookie: "s-1", nowSeconds: NOW })).toBe(false);
    expect(recoveryGate({ amr: [{ method: "otp", timestamp: NOW - 3600 }], sessionId: "s-1", cookie: "s-1", nowSeconds: NOW })).toBe(false);
  });
});
