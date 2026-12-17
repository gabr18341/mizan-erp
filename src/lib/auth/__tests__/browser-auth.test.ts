import { describe, expect, it, vi } from "vitest";
import { createBrowserAuth } from "../browser-auth";

type Auth = Parameters<typeof createBrowserAuth>[0] extends (() => infer A) | undefined ? A : never;

function setup(over: Record<string, unknown> = {}) {
  const auth = {
    signInWithPassword: vi.fn().mockResolvedValue({ error: null }),
    signUp: vi.fn().mockResolvedValue({ data: { session: null }, error: null }),
    resend: vi.fn().mockResolvedValue({ error: null }),
    resetPasswordForEmail: vi.fn().mockResolvedValue({ error: null }),
    updateUser: vi.fn().mockResolvedValue({ error: null }),
    signOut: vi.fn().mockResolvedValue({ error: null }),
    ...over,
  };
  return { auth, api: createBrowserAuth(() => auth as unknown as Auth, () => "https://app.example") };
}
const cred = { email: "a@b.co", password: "12345678" };

describe("browser auth: sign-up branching", () => {
  it("a returned session (confirmation off) means signedIn", async () => {
    const { api } = setup({ signUp: vi.fn().mockResolvedValue({ data: { session: { access_token: "t" } }, error: null }) });
    expect(await api.signUp(cred)).toMatchObject({ ok: true, data: { signedIn: true } });
  });

  it("no session (confirmation on) means not signed in: the page goes to /check-email", async () => {
    const { api } = setup();
    expect(await api.signUp(cred)).toMatchObject({ ok: true, data: { signedIn: false } });
  });

  it("passes emailRedirectTo = <origin><safe next path>; unsafe next becomes /onboarding", async () => {
    const { auth, api } = setup();
    await api.signUp(cred, { next: "/invite/xyz" });
    expect(auth.signUp).toHaveBeenLastCalledWith({
      email: "a@b.co",
      password: "12345678",
      options: { emailRedirectTo: "https://app.example/invite/xyz" },
    });
    await api.signUp(cred, { next: "https://evil.example" });
    expect(auth.signUp.mock.lastCall?.[0].options.emailRedirectTo).toBe("https://app.example/onboarding");
  });

  it("maps weak password, existing user and rate limit", async () => {
    const fail = (code: string, status: number) => setup({ signUp: vi.fn().mockResolvedValue({ data: {}, error: { code, message: "x", status } }) }).api;
    expect(await fail("weak_password", 422).signUp(cred)).toMatchObject({ code: "VALIDATION_FAILED" });
    expect(await fail("user_already_exists", 422).signUp(cred)).toMatchObject({ code: "DUPLICATE" });
    expect(await fail("over_request_rate_limit", 429).signUp(cred)).toMatchObject({ code: "RATE_LIMITED" });
  });
});

describe("browser auth: sign-in", () => {
  it("success is ok; wrong credentials, unconfirmed email and 429 map like before", async () => {
    expect(await setup().api.signIn(cred)).toMatchObject({ ok: true });
    const failing = (code: string, status = 400) => setup({ signInWithPassword: vi.fn().mockResolvedValue({ error: { code, message: "x", status } }) }).api;
    expect(await failing("invalid_credentials").signIn(cred)).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(await failing("email_not_confirmed").signIn(cred)).toEqual({
      ok: false,
      code: "NOT_AUTHENTICATED",
      detail: { reason: "email_not_confirmed" },
    });
    expect(await failing("over_request_rate_limit", 429).signIn(cred)).toMatchObject({ code: "RATE_LIMITED" });
  });
});

describe("browser auth: CAPTCHA token", () => {
  it("is sent as options.captchaToken only when given", async () => {
    const { auth, api } = setup();
    await api.signIn(cred);
    expect(auth.signInWithPassword.mock.lastCall?.[0].options).toEqual({});
    await api.signIn(cred, "tok-1");
    expect(auth.signInWithPassword.mock.lastCall?.[0].options).toEqual({ captchaToken: "tok-1" });
    await api.signUp(cred, { captchaToken: "tok-2" });
    expect(auth.signUp.mock.lastCall?.[0].options.captchaToken).toBe("tok-2");
    await api.requestPasswordReset("a@b.co", "tok-3");
    expect(auth.resetPasswordForEmail.mock.lastCall?.[1].captchaToken).toBe("tok-3");
    await api.resendSignup("a@b.co", { captchaToken: "tok-4" });
    expect(auth.resend.mock.lastCall?.[0].options.captchaToken).toBe("tok-4");
  });

  it("a rejected token is reported as a captcha reason", async () => {
    const { api } = setup({ signInWithPassword: vi.fn().mockResolvedValue({ error: { code: "captcha_failed", message: "x", status: 400 } }) });
    expect(await api.signIn(cred, "bad")).toMatchObject({ detail: { reason: "captcha" } });
  });
});

describe("browser auth: resend, recovery, new password", () => {
  it("resend asks for a signup email with the confirm redirect", async () => {
    const { auth, api } = setup();
    expect(await api.resendSignup("a@b.co")).toMatchObject({ ok: true });
    expect(auth.resend).toHaveBeenCalledWith({
      type: "signup",
      email: "a@b.co",
      options: { emailRedirectTo: "https://app.example/onboarding" },
    });
  });

  it("recovery uses redirectTo = <origin>/auth/confirm?type=recovery&next=/reset-password", async () => {
    const { auth, api } = setup();
    await api.requestPasswordReset("a@b.co");
    expect(auth.resetPasswordForEmail).toHaveBeenCalledWith("a@b.co", {
      redirectTo: "https://app.example/auth/confirm?type=recovery&next=%2Freset-password",
    });
  });

  it("forgot-password stays neutral: the per-account email 429 is a success, the per-IP 429 is an error", async () => {
    const failing = (code: string) =>
      setup({ resetPasswordForEmail: vi.fn().mockResolvedValue({ error: { code, message: "x", status: 429 } }) }).api;
    expect(await failing("over_email_send_rate_limit").requestPasswordReset("a@b.co")).toMatchObject({ ok: true });
    expect(await failing("over_request_rate_limit").requestPasswordReset("a@b.co")).toMatchObject({ ok: false, code: "RATE_LIMITED" });
  });

  it("updatePassword calls updateUser({ password }), then signs the other sessions out", async () => {
    const { auth, api } = setup();
    expect(await api.updatePassword("new-password-1")).toMatchObject({ ok: true });
    expect(auth.updateUser).toHaveBeenCalledWith({ password: "new-password-1" });
    expect(auth.signOut).toHaveBeenCalledWith({ scope: "others" });
  });

  it("a failed updateUser signs nobody out; a failed signOut(others) does not turn success into failure", async () => {
    const bad = setup({ updateUser: vi.fn().mockResolvedValue({ error: { code: "same_password", message: "x", status: 422 } }) });
    await bad.api.updatePassword("x");
    expect(bad.auth.signOut).not.toHaveBeenCalled();
    const flaky = setup({ signOut: vi.fn().mockRejectedValue(new Error("network")) });
    expect(await flaky.api.updatePassword("new-password-1")).toMatchObject({ ok: true });
  });

  it("updatePassword maps a reused password", async () => {
    const { api } = setup();
    void api;
    const same = setup({ updateUser: vi.fn().mockResolvedValue({ error: { code: "same_password", message: "x", status: 422 } }) });
    expect(await same.api.updatePassword("old")).toMatchObject({ code: "VALIDATION_FAILED" });
  });
});

describe("browser auth: two-step verification (T005 Task 13b)", () => {
  const mfa = (over: Record<string, unknown> = {}) => ({
    listFactors: vi.fn().mockResolvedValue({ data: { all: [{ id: "old", factor_type: "totp", status: "unverified" }] }, error: null }),
    getAuthenticatorAssuranceLevel: vi.fn().mockResolvedValue({ data: { currentLevel: "aal1", nextLevel: "aal1" }, error: null }),
    enroll: vi.fn().mockResolvedValue({ data: { id: "f1", totp: { qr_code: "data:image/svg+xml;utf-8,<svg/>", secret: "S3CR3T", uri: "otpauth://x" } }, error: null }),
    unenroll: vi.fn().mockResolvedValue({ data: {}, error: null }),
    challengeAndVerify: vi.fn().mockResolvedValue({ data: {}, error: null }),
    ...over,
  });

  it("status: the verified authenticator and the session's level", async () => {
    const m = mfa({ listFactors: vi.fn().mockResolvedValue({ data: { all: [{ id: "v", factor_type: "totp", status: "verified" }] }, error: null }) });
    expect(await setup({ mfa: m }).api.twoStepStatus()).toEqual({ ok: true, warnings: [], data: { factorId: "v", aal: "aal1" } });
  });

  it("enroll clears an abandoned setup first, then returns the QR and the key", async () => {
    const m = mfa();
    const res = await setup({ mfa: m }).api.twoStepEnroll();
    expect(m.unenroll).toHaveBeenCalledWith({ factorId: "old" });
    expect(m.enroll).toHaveBeenCalledWith(expect.objectContaining({ factorType: "totp", issuer: "Mizan" }));
    expect(res).toMatchObject({ ok: true, data: { factorId: "f1", secret: "S3CR3T" } });
  });

  it("verify sends the normalized code; a malformed code never reaches GoTrue; a wrong code is the field `code`", async () => {
    const m = mfa();
    const api = setup({ mfa: m }).api;
    expect(await api.twoStepVerify("f1", "١٢٣ ٤٥٦")).toMatchObject({ ok: true });
    expect(m.challengeAndVerify).toHaveBeenLastCalledWith({ factorId: "f1", code: "123456" });
    expect(await api.twoStepVerify("f1", "12")).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "code", code: "invalid" }] } });
    expect(m.challengeAndVerify).toHaveBeenCalledTimes(1);
    const wrong = setup({ mfa: mfa({ challengeAndVerify: vi.fn().mockResolvedValue({ error: { code: "mfa_verification_failed", message: "x", status: 422 } }) }) }).api;
    expect(await wrong.twoStepVerify("f1", "000000")).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "code" }] } });
  });

  it("disable needs a fresh code first: a wrong code removes nothing; then it unenrolls and refreshes the session", async () => {
    const bad = mfa({ challengeAndVerify: vi.fn().mockResolvedValue({ error: { code: "mfa_verification_failed", message: "x", status: 422 } }) });
    expect(await setup({ mfa: bad }).api.twoStepDisable("f1", "000000")).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(bad.unenroll).not.toHaveBeenCalled();
    const m = mfa();
    const refreshSession = vi.fn().mockResolvedValue({ error: null });
    expect(await setup({ mfa: m, refreshSession }).api.twoStepDisable("f1", "123456")).toMatchObject({ ok: true });
    expect(m.unenroll).toHaveBeenCalledWith({ factorId: "f1" });
    expect(refreshSession).toHaveBeenCalled();
  });

  it("GoTrue's own refusals: no aal2 => MFA_REQUIRED; TOTP switched off on the server => a readable reason", async () => {
    const noAal = mfa({ unenroll: vi.fn().mockResolvedValue({ error: { code: "insufficient_aal", message: "x", status: 403 } }) });
    expect(await setup({ mfa: noAal }).api.twoStepDisable("f1", "123456")).toMatchObject({ code: "MFA_REQUIRED" });
    const off = mfa({ enroll: vi.fn().mockResolvedValue({ data: null, error: { code: "mfa_totp_enroll_not_enabled", message: "x", status: 422 } }) });
    expect(await setup({ mfa: off }).api.twoStepEnroll()).toMatchObject({ ok: false, detail: { reason: "mfa_disabled" } });
  });
});
