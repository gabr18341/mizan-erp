import { beforeEach, describe, expect, it, vi } from "vitest";

const repo = vi.hoisted(() => ({
  currentUserId: vi.fn<() => Promise<string | null>>(),
  onboardingCreateCompany: vi.fn(),
  memberSetPin: vi.fn(),
  terminalApprove: vi.fn(),
}));
vi.mock("../repository", () => ({ platformRepo: repo }));

import {
  approveTerminalAction,
  createCompanyAction,
  setPinAction,
} from "../actions";

const ID = "11111111-1111-4111-8111-111111111111";
const valid = { requestId: ID, name: "Acme", branchName: "Main" };

beforeEach(() => vi.resetAllMocks());

describe("platform actions", () => {
  it("rejects invalid input before touching session or repo", async () => {
    const res = await createCompanyAction({ name: "" } as never);
    expect(res).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(repo.currentUserId).not.toHaveBeenCalled();
    expect(repo.onboardingCreateCompany).not.toHaveBeenCalled();
  });

  it("returns NOT_AUTHENTICATED without a session", async () => {
    repo.currentUserId.mockResolvedValue(null);
    expect(await createCompanyAction(valid)).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(repo.onboardingCreateCompany).not.toHaveBeenCalled();
  });

  it("calls the service and returns the unified result with a session", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    repo.onboardingCreateCompany.mockResolvedValue({
      ok: true,
      data: { company_id: ID },
      warnings: [],
    });
    expect(await createCompanyAction(valid)).toEqual({
      ok: true,
      data: { company_id: ID },
      warnings: [],
    });
    expect(repo.onboardingCreateCompany).toHaveBeenCalledOnce();
  });

  it("validates the PIN format", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    expect(await setPinAction({ companyId: ID, pin: "12" })).toMatchObject({
      code: "VALIDATION_FAILED",
    });
    expect(repo.memberSetPin).not.toHaveBeenCalled();
  });

  it("surfaces RPC errors from the repository", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    repo.terminalApprove.mockResolvedValue({ ok: false, code: "NOT_FOUND" });
    expect(await approveTerminalAction({ companyId: ID, terminalId: ID })).toEqual({
      ok: false,
      code: "NOT_FOUND",
    });
  });
});
