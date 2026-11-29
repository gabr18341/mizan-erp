import { describe, expect, it } from "vitest";
import { isRecoverySession, RECOVERY_MAX_AGE_SECONDS } from "../auth-recovery";

const NOW = 1_800_000_000;

describe("isRecoverySession (amr claim)", () => {
  it("accepts a fresh recovery entry, also next to other methods", () => {
    expect(isRecoverySession([{ method: "recovery", timestamp: NOW - 30 }], NOW)).toBe(true);
    expect(isRecoverySession([{ method: "password", timestamp: NOW - 9999 }, { method: "recovery", timestamp: NOW - 60 }], NOW)).toBe(true);
  });

  it("rejects an old recovery entry (a refreshed token keeps the claim, so age matters)", () => {
    expect(isRecoverySession([{ method: "recovery", timestamp: NOW - RECOVERY_MAX_AGE_SECONDS - 1 }], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "recovery", timestamp: NOW - RECOVERY_MAX_AGE_SECONDS }], NOW)).toBe(true);
  });

  it("rejects an ordinary session, otp, no claim, or a missing/future timestamp", () => {
    expect(isRecoverySession([{ method: "password", timestamp: NOW }], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "otp", timestamp: NOW }], NOW)).toBe(false);
    expect(isRecoverySession(undefined, NOW)).toBe(false);
    expect(isRecoverySession([], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "recovery" }], NOW)).toBe(false);
    expect(isRecoverySession([{ method: "recovery", timestamp: NOW + 100_000 }], NOW)).toBe(false);
  });

  it("the RFC 8176 string form has no timestamp: presence is accepted, other strings are not", () => {
    expect(isRecoverySession(["recovery"], NOW)).toBe(true);
    expect(isRecoverySession(["password", "otp"], NOW)).toBe(false);
  });
});
