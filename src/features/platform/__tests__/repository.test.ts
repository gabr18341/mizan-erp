import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ getClaims: vi.fn(), rpc: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({ auth: { getClaims: db.getClaims }, rpc: db.rpc }),
}));

import { platformRepo } from "../repository";

beforeEach(() => vi.resetAllMocks());
afterEach(() => vi.restoreAllMocks());

describe("platformRepo.currentUserId", () => {
  it("returns null when getClaims reports an error", async () => {
    db.getClaims.mockResolvedValue({ data: null, error: new Error("bad jwt") });
    expect(await platformRepo.currentUserId()).toBeNull();
  });

  it("returns null when there are no claims", async () => {
    db.getClaims.mockResolvedValue({ data: null, error: null });
    expect(await platformRepo.currentUserId()).toBeNull();
  });

  it("returns the verified sub", async () => {
    db.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    expect(await platformRepo.currentUserId()).toBe("user-1");
  });
});

describe("platformRepo.currentAccount", () => {
  it("returns null when signed out or the claims are bad", async () => {
    db.getClaims.mockResolvedValue({ data: null, error: new Error("bad jwt") });
    expect(await platformRepo.currentAccount()).toBeNull();
    db.getClaims.mockResolvedValue({ data: null, error: null });
    expect(await platformRepo.currentAccount()).toBeNull();
  });

  it("returns the verified id and email (shown on the invite page)", async () => {
    db.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1", email: "a@example.com" } }, error: null });
    expect(await platformRepo.currentAccount()).toEqual({ id: "user-1", email: "a@example.com" });
  });

  it("an account without an email claim still counts as signed in", async () => {
    db.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    expect(await platformRepo.currentAccount()).toEqual({ id: "user-1", email: null });
  });
});

describe("platformRepo rpc wrapper", () => {
  it("returns ok data on success", async () => {
    db.rpc.mockResolvedValue({ data: { id: "x" }, error: null, status: 200 });
    expect(await platformRepo.memberSuspend("c", "m")).toEqual({
      ok: true,
      data: { id: "x" },
      warnings: [],
    });
    expect(db.rpc).toHaveBeenCalledWith("member_suspend", { p_company_id: "c", p_member_id: "m" });
  });

  it("maps a P0001 error to its code and parsed detail without logging", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    db.rpc.mockResolvedValue({
      data: null,
      error: { code: "P0001", message: "INSUFFICIENT_PERMISSION", details: '{"permission":"p"}' },
      status: 400,
    });
    expect(await platformRepo.memberSuspend("c", "m")).toEqual({
      ok: false,
      code: "INSUFFICIENT_PERMISSION",
      detail: { permission: "p" },
    });
    expect(log).not.toHaveBeenCalled();
  });

  it("maps a bare HTTP 429 to RATE_LIMITED", async () => {
    db.rpc.mockResolvedValue({
      data: null,
      error: { code: "", message: "Too Many Requests", details: null },
      status: 429,
    });
    expect(await platformRepo.memberSuspend("c", "m")).toMatchObject({
      ok: false,
      code: "RATE_LIMITED",
    });
  });

  it("logs only code and status for UNKNOWN errors, never message, details or arguments", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    db.rpc.mockResolvedValue({
      data: null,
      error: {
        code: "XX000",
        message: "boom invite-token-123 cookie=abc",
        details: "pin 654321",
        hint: "secret-hint",
      },
      status: 500,
    });
    const res = await platformRepo.memberSetPin("c", "654321");
    expect(res).toEqual({ ok: false, code: "UNKNOWN" });
    expect(log).toHaveBeenCalledOnce();
    const logged = JSON.stringify(log.mock.calls);
    expect(logged).toContain("XX000");
    for (const secret of ["654321", "invite-token-123", "cookie=abc", "secret-hint"]) {
      expect(logged).not.toContain(secret);
    }
  });
});
