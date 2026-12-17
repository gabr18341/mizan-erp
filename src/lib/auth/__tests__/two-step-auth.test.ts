import { describe, expect, it, vi } from "vitest";
import { createTwoStepAuth } from "../two-step-auth";

type Auth = Parameters<typeof createTwoStepAuth>[0] extends (() => infer A) | undefined ? A : never;
const setup = (mfa: Record<string, unknown>, refreshSession = vi.fn().mockResolvedValue({ error: null })) =>
  createTwoStepAuth(() => ({ mfa, refreshSession }) as unknown as Auth);

describe("two-step verification in the browser (T005 Task 13b)", () => {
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
    expect(await setup(m).twoStepStatus()).toEqual({ ok: true, warnings: [], data: { factorId: "v", aal: "aal1" } });
  });

  it("enroll clears an abandoned setup first, then returns the QR and the key", async () => {
    const m = mfa();
    const res = await setup(m).twoStepEnroll();
    expect(m.unenroll).toHaveBeenCalledWith({ factorId: "old" });
    expect(m.enroll).toHaveBeenCalledWith(expect.objectContaining({ factorType: "totp", issuer: "Mizan" }));
    expect(res).toMatchObject({ ok: true, data: { factorId: "f1", secret: "S3CR3T" } });
  });

  it("verify sends the normalized code; a malformed code never reaches GoTrue; a wrong code is the field `code`", async () => {
    const m = mfa();
    const api = setup(m);
    expect(await api.twoStepVerify("f1", "١٢٣ ٤٥٦")).toMatchObject({ ok: true });
    expect(m.challengeAndVerify).toHaveBeenLastCalledWith({ factorId: "f1", code: "123456" });
    expect(await api.twoStepVerify("f1", "12")).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "code", code: "invalid" }] } });
    expect(m.challengeAndVerify).toHaveBeenCalledTimes(1);
    const wrong = setup(mfa({ challengeAndVerify: vi.fn().mockResolvedValue({ error: { code: "mfa_verification_failed", message: "x", status: 422 } }) }));
    expect(await wrong.twoStepVerify("f1", "000000")).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "code" }] } });
  });

  it("disable needs a fresh code first: a wrong code removes nothing; then it unenrolls and refreshes the session", async () => {
    const bad = mfa({ challengeAndVerify: vi.fn().mockResolvedValue({ error: { code: "mfa_verification_failed", message: "x", status: 422 } }) });
    expect(await setup(bad).twoStepDisable("f1", "000000")).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(bad.unenroll).not.toHaveBeenCalled();
    const m = mfa();
    const refreshSession = vi.fn().mockResolvedValue({ error: null });
    expect(await setup(m, refreshSession).twoStepDisable("f1", "123456")).toMatchObject({ ok: true });
    expect(m.unenroll).toHaveBeenCalledWith({ factorId: "f1" });
    expect(refreshSession).toHaveBeenCalled();
  });

  it("GoTrue's own refusals: no aal2 => MFA_REQUIRED; TOTP switched off on the server => a readable reason", async () => {
    const noAal = mfa({ unenroll: vi.fn().mockResolvedValue({ error: { code: "insufficient_aal", message: "x", status: 403 } }) });
    expect(await setup(noAal).twoStepDisable("f1", "123456")).toMatchObject({ code: "MFA_REQUIRED" });
    const off = mfa({ enroll: vi.fn().mockResolvedValue({ data: null, error: { code: "mfa_totp_enroll_not_enabled", message: "x", status: 422 } }) });
    expect(await setup(off).twoStepEnroll()).toMatchObject({ ok: false, detail: { reason: "mfa_disabled" } });
  });
});
