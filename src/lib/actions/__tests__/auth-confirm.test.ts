import { describe, expect, it } from "vitest";
import { confirmTarget, OTP_TYPES, parseOtpType, recoveryRedirectUrl, signupRedirectUrl } from "../auth-confirm";

describe("parseOtpType", () => {
  it("accepts exactly the six email OTP types", () => {
    for (const t of OTP_TYPES) expect(parseOtpType(t)).toBe(t);
    expect(OTP_TYPES).toEqual(["signup", "email", "recovery", "email_change", "invite", "magiclink"]);
  });

  it("rejects everything else", () => {
    for (const t of [null, undefined, "", "sms", "phone_change", "RECOVERY", "signup ", "__proto__"]) {
      expect(parseOtpType(t)).toBeNull();
    }
  });
});

describe("confirmTarget (safeNext reuse at /auth/confirm)", () => {
  it("goes to the safe next for sign-up, email, email_change, invite and magiclink", () => {
    for (const t of ["signup", "email", "email_change", "invite", "magiclink"] as const) {
      expect(confirmTarget(t, "/onboarding")).toBe("/onboarding");
      expect(confirmTarget(t, "/co-1/settings?tab=a")).toBe("/co-1/settings?tab=a");
    }
  });

  it("recovery always goes to /reset-password, whatever next says", () => {
    expect(confirmTarget("recovery", "/onboarding")).toBe("/reset-password");
    expect(confirmTarget("recovery", "https://evil.example")).toBe("/reset-password");
    expect(confirmTarget("recovery", null)).toBe("/reset-password");
  });

  it("falls back to / for a missing next", () => {
    expect(confirmTarget("signup", null)).toBe("/");
    expect(confirmTarget("signup", undefined)).toBe("/");
  });

  it("never redirects off-site (open-redirect cases)", () => {
    const evil = [
      "https://evil.example",
      "//evil.example",
      "///evil.example",
      "/\\evil.example",
      "\\\\evil.example",
      "/%2fevil.example",
      "/%5cevil.example",
      "/\t/evil.example",
      "/\n/evil.example",
      " /onboarding",
      "javascript:alert(1)",
      "evil.example",
    ];
    for (const next of evil) expect(confirmTarget("signup", next), next).toBe("/");
  });
});

describe("redirect URLs", () => {
  it("sign-up: <origin>/auth/confirm?next=<safe next>, default /onboarding", () => {
    expect(signupRedirectUrl("https://app.example", undefined)).toBe("https://app.example/auth/confirm?next=%2Fonboarding");
    expect(signupRedirectUrl("https://app.example", "/")).toBe("https://app.example/auth/confirm?next=%2Fonboarding");
    expect(signupRedirectUrl("https://app.example", "/invite/abc")).toBe("https://app.example/auth/confirm?next=%2Finvite%2Fabc");
    expect(signupRedirectUrl("https://app.example", "//evil.example")).toBe("https://app.example/auth/confirm?next=%2Fonboarding");
  });

  it("recovery: type=recovery and next=/reset-password", () => {
    expect(recoveryRedirectUrl("https://app.example")).toBe(
      "https://app.example/auth/confirm?type=recovery&next=%2Freset-password",
    );
  });
});
