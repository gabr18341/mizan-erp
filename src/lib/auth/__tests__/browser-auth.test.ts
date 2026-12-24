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
    verifyOtp: vi.fn().mockResolvedValue({ error: null }),
    ...over,
  };
  return { auth, api: createBrowserAuth(() => auth as unknown as Auth, () => "https://app.example") };
}
const cred = { email: "a@example.com", password: "12345678" };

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
      email: "a@example.com",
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
    await api.requestPasswordReset("a@example.com", "tok-3");
    expect(auth.resetPasswordForEmail.mock.lastCall?.[1].captchaToken).toBe("tok-3");
    await api.resendSignup("a@example.com", { captchaToken: "tok-4" });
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
    expect(await api.resendSignup("a@example.com")).toMatchObject({ ok: true });
    expect(auth.resend).toHaveBeenCalledWith({
      type: "signup",
      email: "a@example.com",
      options: { emailRedirectTo: "https://app.example/onboarding" },
    });
  });

  it("recovery uses redirectTo = <origin>/auth/confirm?type=recovery&next=/reset-password", async () => {
    const { auth, api } = setup();
    await api.requestPasswordReset("a@example.com");
    expect(auth.resetPasswordForEmail).toHaveBeenCalledWith("a@example.com", {
      redirectTo: "https://app.example/auth/confirm?type=recovery&next=%2Freset-password",
    });
  });

  it("forgot-password stays neutral: the per-account email 429 is a success, the per-IP 429 is an error", async () => {
    const failing = (code: string) =>
      setup({ resetPasswordForEmail: vi.fn().mockResolvedValue({ error: { code, message: "x", status: 429 } }) }).api;
    expect(await failing("over_email_send_rate_limit").requestPasswordReset("a@example.com")).toMatchObject({ ok: true });
    expect(await failing("over_request_rate_limit").requestPasswordReset("a@example.com")).toMatchObject({ ok: false, code: "RATE_LIMITED" });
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

  it("updatePassword without the authenticator's code (insufficient_aal) is MFA_REQUIRED and signs nobody out", async () => {
    const noAal = setup({ updateUser: vi.fn().mockResolvedValue({ error: { code: "insufficient_aal", message: "x", status: 401 } }) });
    expect(await noAal.api.updatePassword("new-password-1")).toEqual({ ok: false, code: "MFA_REQUIRED" });
    expect(noAal.auth.signOut).not.toHaveBeenCalled();
  });

  it("updatePassword maps a reused password", async () => {
    const { api } = setup();
    void api;
    const same = setup({ updateUser: vi.fn().mockResolvedValue({ error: { code: "same_password", message: "x", status: 422 } }) });
    expect(await same.api.updatePassword("old")).toMatchObject({ code: "VALIDATION_FAILED" });
  });
});

describe("browser auth: the invitation page (T010)", () => {
  const who = { ...cred, name: "سارة أحمد" };
  const failing = (code: string, status = 422) => vi.fn().mockResolvedValue({ data: { session: null }, error: { code, message: "x", status } });

  it("a new account carries the name; its e-mail's link comes back to /invite, without the invitation's token", async () => {
    const { auth, api } = setup();
    expect(await api.signUpInvited(who, "tok")).toMatchObject({ ok: true, data: { signedIn: false } });
    expect(auth.signUp).toHaveBeenCalledWith({ ...cred, options: { emailRedirectTo: "https://app.example/invite", data: { full_name: "سارة أحمد" }, captchaToken: "tok" } });
  });
  it("a second sign-up within the minute is «the code is on its way»; any other limit is an error", async () => {
    expect(await setup({ signUp: failing("over_email_send_rate_limit", 429) }).api.signUpInvited(who)).toMatchObject({ ok: true, data: { signedIn: false, codeAlreadySent: true } });
    expect(await setup({ signUp: failing("over_request_rate_limit", 429) }).api.signUpInvited(who)).toMatchObject({ ok: false, code: "RATE_LIMITED" });
  });
  it("the code: Arabic-Indic digits and spaces are read; anything but six digits is refused before the network; a wrong or old one is the field's error", async () => {
    const { auth, api } = setup();
    expect(await api.verifySignupCode("a@example.com", " ٤٨٢ ٩١٣ ")).toMatchObject({ ok: true });
    expect(auth.verifyOtp).toHaveBeenCalledWith({ email: "a@example.com", token: "482913", type: "signup" });
    expect(await api.verifySignupCode("a@example.com", "4829")).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "code", code: "invalid" }] } });
    expect(auth.verifyOtp).toHaveBeenCalledTimes(1);
    expect(await setup({ verifyOtp: failing("otp_expired", 403) }).api.verifySignupCode("a@example.com", "482913")).toMatchObject({ detail: { errors: [{ field: "code" }] } });
  });
  it("the password typed here is the account's: the same one is a success, a changed one signs the other sessions out", async () => {
    const changed = setup();
    expect(await changed.api.settlePassword("his-own-pass", "سارة")).toMatchObject({ ok: true });
    expect(changed.auth.updateUser).toHaveBeenCalledWith({ password: "his-own-pass", data: { full_name: "سارة" } });
    expect(changed.auth.signOut).toHaveBeenCalledWith({ scope: "others" });
    const same = setup({ updateUser: failing("same_password") });
    expect(await same.api.settlePassword("his-own-pass")).toMatchObject({ ok: true });
    expect(same.auth.signOut).not.toHaveBeenCalled();
    expect(await setup({ updateUser: failing("weak_password") }).api.settlePassword("12345678")).toMatchObject({ code: "VALIDATION_FAILED" });
  });
});
