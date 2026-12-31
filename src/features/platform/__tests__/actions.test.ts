import { beforeEach, describe, expect, it, vi } from "vitest";

const next = vi.hoisted(() => ({ del: vi.fn(), redirect: vi.fn((to: string) => { throw new Error(`NEXT_REDIRECT:${to}`); }) }));
vi.mock("next/headers", () => ({ cookies: async () => ({ delete: next.del }) }));
vi.mock("next/navigation", () => ({ redirect: next.redirect }));

const repo = vi.hoisted(() => ({
  currentUserId: vi.fn<() => Promise<string | null>>(),
  myCompanies: vi.fn<() => Promise<{ id: string; name: string; status: string }[]>>(),
  // T005 Task 14: not a platform admin (the RPC's answer to anyone else)
  myInvitations: vi.fn(async () => ({ ok: true as const, data: { invitations: [] as unknown[], has_password: true, name: null }, warnings: [] })),
  platformAdminProbe: vi.fn(async () => ({ ok: false as const, code: "INSUFFICIENT_PERMISSION" as const })),
  onboardingCreateCompany: vi.fn(),
  createdCompany: vi.fn(async () => ({ name: "", branchName: "", activityType: "other", usdRate: null as number | null, taxEnabled: false })),
  memberSetPin: vi.fn(),
  memberClearPosPin: vi.fn(),
  terminalApprove: vi.fn(),
  adminSubscriptionExtend: vi.fn(),
  adminCompanies: vi.fn(),
  adminMemberClearPins: vi.fn(),
  adminMemberFind: vi.fn(),
}));
vi.mock("../repository", () => ({ platformRepo: repo }));

import {
  adminClearPinsAction,
  adminFindMemberAction,
  adminExtendAction,
  approveTerminalAction,
  clearPosPinAction,
  clearRecoveryAction,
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
    repo.createdCompany.mockResolvedValue({ name: valid.name, branchName: valid.branchName, activityType: "other", usdRate: null, taxEnabled: false });
    repo.onboardingCreateCompany.mockResolvedValue({
      ok: true,
      data: { company_id: ID, branch_id: ID },
      warnings: [],
    });
    expect(await createCompanyAction(valid)).toEqual({
      ok: true,
      data: { company_id: ID, branch_id: ID },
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

  it("fix wave 3 round 1: the owner clears a member's POS PIN (member_clear_pos_pin authorizes members.manage)", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    expect(await clearPosPinAction({ companyId: ID, memberId: "x" })).toMatchObject({ code: "VALIDATION_FAILED" });
    expect(repo.memberClearPosPin).not.toHaveBeenCalled();
    repo.memberClearPosPin.mockResolvedValue({ ok: true, data: { ok: true, member_id: ID, had_pos_pin: true }, warnings: [] });
    expect(await clearPosPinAction({ companyId: ID, memberId: ID })).toMatchObject({ ok: true, data: { had_pos_pin: true } });
    expect(repo.memberClearPosPin).toHaveBeenCalledWith(ID, ID);
    repo.memberClearPosPin.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(await clearPosPinAction({ companyId: ID, memberId: ID })).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
  });

  it("surfaces RPC errors from the repository", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    repo.terminalApprove.mockResolvedValue({ ok: false, code: "NOT_FOUND" });
    expect(await approveTerminalAction({ companyId: ID, terminalId: ID })).toEqual({
      ok: false,
      code: "NOT_FOUND",
    });
  });

  it("admin actions need a session and pass the note through", async () => {
    repo.currentUserId.mockResolvedValue(null);
    expect(await adminExtendAction({ companyId: ID, months: 1, endsAt: null })).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    repo.currentUserId.mockResolvedValue("user-1");
    repo.adminSubscriptionExtend.mockResolvedValue({ ok: true, data: {}, warnings: [] });
    const press = { companyId: ID, months: 3, paymentNote: "cash", endsAt: "2027-01-22T00:00:00Z", requestId: ID };
    await adminExtendAction(press);
    expect(repo.adminSubscriptionExtend).toHaveBeenCalledWith(ID, { months: 3, payment_note: "cash", expected_ends_at: "2027-01-22T00:00:00Z", request_id: ID });
    // the answer was lost: the same press again is that extension, a success
    repo.adminSubscriptionExtend.mockResolvedValue({ ok: true, data: { replayed: true }, warnings: [] } as never);
    expect(await adminExtendAction(press)).toMatchObject({ ok: true, data: { replayed: true } });
    // another admin extended since the page was read, or other months under the same id: the end now is said, and nothing is added
    for (const detail of [{ errors: [{ field: "expected_ends_at", code: "changed", ends_at: "2027-04-22T00:00:00Z" }] }, { errors: [{ field: "request_id", code: "conflict" }], kept: { subscription_ends_at: "2027-04-22T00:00:00Z" } }]) {
      repo.adminSubscriptionExtend.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail } as never);
      expect(await adminExtendAction(press)).toMatchObject({ ok: false, detail: { endsAt: "2027-04-22T00:00:00Z", recorded: { label: "2027-04-22", status: "extended" } } });
    }
    // any other refusal is its own
    repo.adminSubscriptionExtend.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "plan_code", code: "required" }] } } as never);
    expect(await adminExtendAction(press)).toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "plan_code", code: "required" }] } });
  });

  it("the support PIN reset (T005 task 2) needs a member id and a reason of at most 400 characters, and passes them through", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    expect(await adminClearPinsAction({ companyId: ID, memberId: "x", reason: "نسي" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await adminClearPinsAction({ companyId: ID, memberId: ID, reason: "x".repeat(401) })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(repo.adminMemberClearPins).not.toHaveBeenCalled();
    repo.adminMemberClearPins.mockResolvedValue({ ok: true, data: { ok: true }, warnings: [] });
    await adminClearPinsAction({ companyId: ID, memberId: ID, reason: "المالك نسي رموزه" });
    expect(repo.adminMemberClearPins).toHaveBeenCalledWith(ID, ID, "المالك نسي رموزه");
  });

  it("fix round 1 (I4): the member lookup needs a query, passes it through and answers the matches (an empty list when none)", async () => {
    repo.currentUserId.mockResolvedValue("user-1");
    expect(await adminFindMemberAction({ companyId: ID, query: "  " })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(repo.adminMemberFind).not.toHaveBeenCalled();
    const m = { member_id: ID, role: "owner", status: "active", full_name: "أحمد", email: "a@example.com", has_pin: true, has_pos_pin: false };
    repo.adminMemberFind.mockResolvedValue({ ok: true, data: { members: [m] }, warnings: [] });
    expect(await adminFindMemberAction({ companyId: ID, query: " a@example.com " })).toEqual({ ok: true, data: [m], warnings: [] });
    expect(repo.adminMemberFind).toHaveBeenCalledWith(ID, "a@example.com");
    repo.adminMemberFind.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(await adminFindMemberAction({ companyId: ID, query: "a@example.com" })).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
  });

  // Not via "/": its prerendered shell is empty, so the "password changed" message would be swapped for a blank page
  // (and hidden by the router) after one round trip, long before the destination renders (e2e/mailbox.spec.ts).
  it("clearRecoveryAction deletes the recovery cookie at Path=/reset-password and redirects straight to onboarding", async () => {
    repo.currentUserId.mockResolvedValue(ID);
    repo.myCompanies.mockResolvedValue([]);
    await expect(clearRecoveryAction()).rejects.toThrow("NEXT_REDIRECT:/onboarding");
    expect(next.del).toHaveBeenCalledWith({ name: "mz_recovery", path: "/reset-password" });
    expect(next.redirect).toHaveBeenCalledTimes(1);
    expect(next.redirect).toHaveBeenCalledWith("/onboarding");
  });

  it("clearRecoveryAction sends a member straight to their first company", async () => {
    repo.currentUserId.mockResolvedValue(ID);
    repo.myCompanies.mockResolvedValue([{ id: "c1", name: "Acme", status: "trial" }]);
    await expect(clearRecoveryAction()).rejects.toThrow("NEXT_REDIRECT:/c1");
    expect(next.redirect).toHaveBeenCalledWith("/c1");
  });
});
