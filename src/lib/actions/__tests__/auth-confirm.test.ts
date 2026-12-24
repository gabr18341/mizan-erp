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

const ORIGIN = "https://app.example";

describe("confirmTarget (safeNext reuse at /auth/confirm)", () => {
  it("goes to the normalized next for sign-up, email, email_change, invite and magiclink", () => {
    for (const t of ["signup", "email", "email_change", "invite", "magiclink"] as const) {
      expect(confirmTarget(t, "/onboarding", ORIGIN)).toBe("/onboarding");
      expect(confirmTarget(t, "/co-1/settings?tab=a", ORIGIN)).toBe("/co-1/settings?tab=a");
    }
  });

  it("accepts a same-origin ABSOLUTE url (the template's {{ .RedirectTo }}) and keeps path + search", () => {
    expect(confirmTarget("signup", "https://app.example/invite/abc", ORIGIN)).toBe("/invite/abc");
    expect(confirmTarget("signup", "https://app.example/x?y=1", ORIGIN)).toBe("/x?y=1");
    expect(confirmTarget("signup", "https://app.example", ORIGIN)).toBe("/");
    expect(confirmTarget("signup", "https://app.example/onboarding#frag", ORIGIN)).toBe("/onboarding");
  });

  it("recovery always goes to /reset-password, whatever next says", () => {
    expect(confirmTarget("recovery", "/onboarding", ORIGIN)).toBe("/reset-password");
    expect(confirmTarget("recovery", "https://evil.example", ORIGIN)).toBe("/reset-password");
    expect(confirmTarget("recovery", null, ORIGIN)).toBe("/reset-password");
  });

  it("falls back to / for a missing next", () => {
    expect(confirmTarget("signup", null, ORIGIN)).toBe("/");
    expect(confirmTarget("signup", undefined, ORIGIN)).toBe("/");
  });

  it("never redirects off-site (open-redirect cases)", () => {
    const evil = [
      "https://evil.example",
      "https://evil.example/invite/abc", // foreign host
      "https://app.example.evil.example/invite/abc", // look-alike host (suffix)
      "https://evil-app.example/invite/abc", // look-alike host (prefix)
      "https://app.example@evil.example/invite/abc", // userinfo: the real host is evil.example
      "https://app.example:pw@app.example/invite/abc", // userinfo on our own host
      "http://app.example/invite/abc", // other scheme = other origin
      "https://app.example//evil.example", // absolute url whose path starts with //
      "https://app.example/%2fevil.example",
      "https://app.example/%5cevil.example",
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
    for (const next of evil) expect(confirmTarget("signup", next, ORIGIN), next).toBe("/");
  });
});

describe("redirect URLs", () => {
  it("sign-up: <origin><safe next path>, default /onboarding", () => {
    expect(signupRedirectUrl("https://app.example", undefined)).toBe("https://app.example/onboarding");
    expect(signupRedirectUrl("https://app.example", "/")).toBe("https://app.example/onboarding");
    expect(signupRedirectUrl("https://app.example", "/invite/abc")).toBe("https://app.example/invite/abc");
    // the mark of the code-only e-mail: an ordinary sign-up never carries it, it would have no field to type the code in
    for (const n of ["/invite", "/invite/", "/invite?x=1"]) expect(signupRedirectUrl("https://app.example", n)).toBe("https://app.example/onboarding");
    expect(signupRedirectUrl("https://app.example", "//evil.example")).toBe("https://app.example/onboarding");
  });

  it("a next that would corrupt the unencoded template link (&) falls back to onboarding; a fragment is dropped by safeNext", () => {
    expect(signupRedirectUrl("https://app.example", "/x?a=1&b=2")).toBe("https://app.example/onboarding");
    expect(signupRedirectUrl("https://app.example", "/x#y")).toBe("https://app.example/x");
  });

  it("recovery: type=recovery and next=/reset-password", () => {
    expect(recoveryRedirectUrl("https://app.example")).toBe(
      "https://app.example/auth/confirm?type=recovery&next=%2Freset-password",
    );
  });
});
