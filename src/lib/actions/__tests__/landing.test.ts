import { describe, expect, it } from "vitest";
import { adminProbe, landingPath } from "../landing";

const C = "11111111-1111-4111-8111-111111111111";

describe("adminProbe (T005 Task 14: the caller's own answer from an admin_* RPC)", () => {
  it("success => a platform admin with the second step done", () => {
    expect(adminProbe({ ok: true })).toBe("admin");
  });
  it("MFA_REQUIRED => a platform admin signed in with the password alone (only ever said to an admin)", () => {
    expect(adminProbe({ ok: false, code: "MFA_REQUIRED" })).toBe("admin_two_step");
  });
  it("INSUFFICIENT_PERMISSION, NOT_AUTHENTICATED or any failure => not an admin (the merchant landing as before)", () => {
    expect(adminProbe({ ok: false, code: "INSUFFICIENT_PERMISSION" })).toBe("none");
    expect(adminProbe({ ok: false, code: "NOT_AUTHENTICATED" })).toBe("none");
    expect(adminProbe({ ok: false, code: "UNKNOWN" })).toBe("none");
  });
});

describe("landingPath (the default landing after sign-in: '/')", () => {
  it("a platform admin lands on the platform panel, even when he is also a member of a company", () => {
    expect(landingPath({ admin: "admin", firstCompanyId: C })).toBe("/admin");
    expect(landingPath({ admin: "admin", firstCompanyId: null })).toBe("/admin");
  });
  it("an admin without the second step goes straight to the code, then /admin (one hop, no merchant page between)", () => {
    expect(landingPath({ admin: "admin_two_step", firstCompanyId: C })).toBe("/two-step?next=%2Fadmin");
  });
  it("everyone else: unchanged (the first company, or onboarding)", () => {
    expect(landingPath({ admin: "none", firstCompanyId: C })).toBe(`/${C}`);
    expect(landingPath({ admin: "none", firstCompanyId: null })).toBe("/onboarding");
  });
});
