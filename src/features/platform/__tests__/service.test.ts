import { describe, expect, it, vi } from "vitest";
import { ok, fail } from "@/lib/actions/result";
import { makePlatformService } from "../service";
import type { PlatformRepo } from "../repository";

const B = "11111111-1111-4111-8111-111111111111";
const C = "22222222-2222-4222-8222-222222222222";

function fakeRepo() {
  return {
    onboardingCreateCompany: vi.fn(async () => ok({ company_id: C, branch_id: B })),
    createdCompany: vi.fn(async () => ({ name: "Acme", branchName: "Main", activityType: "other", usdRate: 2500, taxEnabled: false })),
    memberInvite: vi.fn(async () => ok({ member_id: B })),
    memberSuspend: vi.fn(async () => fail("INSUFFICIENT_PERMISSION")),
    branchUpsert: vi.fn(async () => ok({ id: B })),
    memberUpdate: vi.fn(async () => ok({ id: B })),
    platformAdminProbe: vi.fn(async () => fail("INSUFFICIENT_PERMISSION")),
  } as unknown as PlatformRepo & Record<string, ReturnType<typeof vi.fn>>;
}

describe("platformService", () => {
  it("homePath: signed out -> /login, no company -> /onboarding, otherwise the first company", async () => {
    const currentUserId = vi.fn<() => Promise<string | null>>(async () => null);
    const myCompanies = vi.fn<PlatformRepo["myCompanies"]>(async () => []);
    const repo = { ...fakeRepo(), currentUserId, myCompanies } as unknown as PlatformRepo;
    const svc = makePlatformService(repo);
    expect(await svc.homePath()).toBe("/login");
    expect(myCompanies).not.toHaveBeenCalled();
    currentUserId.mockResolvedValue(B);
    expect(await svc.homePath()).toBe("/onboarding");
    myCompanies.mockResolvedValue([{ id: C, name: "Acme", status: "trial" }, { id: B, name: "Other", status: "trial" }]);
    expect(await svc.homePath()).toBe(`/${C}`);
  });

  it("homePath (T005 Task 14): a platform admin lands on /admin, through /two-step when his session has the password alone", async () => {
    const currentUserId = vi.fn<() => Promise<string | null>>(async () => null);
    const myCompanies = vi.fn<PlatformRepo["myCompanies"]>(async () => [{ id: C, name: "Acme", status: "trial" }]);
    const platformAdminProbe = vi.fn<PlatformRepo["platformAdminProbe"]>(async () => fail("INSUFFICIENT_PERMISSION"));
    const svc = makePlatformService({ ...fakeRepo(), currentUserId, myCompanies, platformAdminProbe } as unknown as PlatformRepo);
    expect(await svc.homePath()).toBe("/login");
    expect(platformAdminProbe).not.toHaveBeenCalled(); // signed out: nothing is asked
    currentUserId.mockResolvedValue(B);
    expect(await svc.homePath()).toBe(`/${C}`); // a member: unchanged
    platformAdminProbe.mockResolvedValue(fail("MFA_REQUIRED"));
    expect(await svc.homePath()).toBe("/two-step?next=%2Fadmin");
    platformAdminProbe.mockResolvedValue(ok(null));
    expect(await svc.homePath()).toBe("/admin");
  });

  it("createCompany maps form fields to the RPC payload", async () => {
    const repo = fakeRepo();
    const res = await makePlatformService(repo).createCompany({
      requestId: B,
      name: "Acme",
      branchName: "Main",
      usdRate: 2500,
    });
    expect(repo.onboardingCreateCompany).toHaveBeenCalledWith({
      request_id: B,
      name: "Acme",
      branch_name: "Main",
      activity_type: undefined,
      usd_rate: 2500,
      tax_enabled: undefined,
    });
    expect(res).toEqual({ ok: true, data: { company_id: C, branch_id: B }, warnings: [] });
    // a company just made is not read again to know it
    expect(repo.createdCompany).not.toHaveBeenCalled();
    vi.mocked(repo.onboardingCreateCompany).mockResolvedValue({ ok: true, data: { company_id: C, branch_id: B, replayed: true }, warnings: [] });
    expect(await makePlatformService(repo).createCompany({ requestId: B, name: "Acme", branchName: "Main", usdRate: 2500 })).toMatchObject({ ok: true });
    // the answer was lost, the name was changed: the RPC gives back the first company; it is named, never opened as the one on the screen
    expect(await makePlatformService(repo).createCompany({ requestId: B, name: "Acme 2", branchName: "Main", usdRate: 2500 }))
      .toMatchObject({ ok: false, detail: { recorded: { id: C, label: "Acme", status: "company" } } });
    // what was made could not be read: no answer, never «it is this one»
    vi.mocked(repo.createdCompany).mockRejectedValueOnce(new Error("read failed"));
    await expect(makePlatformService(repo).createCompany({ requestId: B, name: "Acme 2", branchName: "Main" })).rejects.toThrow();
  });

  it("passes the company id through to the RPC without deciding on it", async () => {
    const repo = fakeRepo();
    await makePlatformService(repo).inviteMember({
      companyId: C,
      email: "a@example.com",
      role: "cashier",
      branchIds: [B],
    });
    expect(repo.memberInvite).toHaveBeenCalledWith(C, "a@example.com", "cashier", [B]);
  });

  it("returns repository errors unchanged", async () => {
    const res = await makePlatformService(fakeRepo()).suspendMember({ companyId: C, memberId: B });
    expect(res).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
  });

  describe("shellData trialDaysLeft", () => {
    const shell = (status: string, trialEndsAt: string) => ({
      userId: "u",
      company: { id: C, name: "x", status, trialEndsAt },
      companies: [],
      role: "owner",
      allBranches: true,
      branches: [],
      can: { settings: true, members: true, terminals: true },
    });
    const run = async (status: string, ends: string, now: string) => {
      vi.useFakeTimers();
      vi.setSystemTime(new Date(now));
      try {
        const repo = { shellData: vi.fn(async () => shell(status, ends)) } as unknown as PlatformRepo;
        return (await makePlatformService(repo).shellData(C))?.trialDaysLeft;
      } finally {
        vi.useRealTimers();
      }
    };

    it("T005 10b: the renewal banner is decided here (7 days before the end, the grace, read-only), none earlier", async () => {
      const renewal = async (status: string, ends: string, now: string) => {
        vi.useFakeTimers();
        vi.setSystemTime(new Date(now));
        try {
          const repo = { shellData: vi.fn(async () => shell(status, ends)) } as unknown as PlatformRepo;
          return (await makePlatformService(repo).shellData(C))?.renewal;
        } finally {
          vi.useRealTimers();
        }
      };
      expect(await renewal("trial", "2026-12-20T00:00:00Z", "2026-12-09T00:00:00Z")).toBeNull();
      expect(await renewal("trial", "2026-12-12T00:00:00Z", "2026-12-09T00:00:00Z")).toEqual({ key: "trialEnding", tone: "warn", days: 3 });
      expect(await renewal("trial", "2026-12-08T00:00:00Z", "2026-12-09T00:00:00Z")).toEqual({ key: "grace", tone: "warn", days: 2 });
      expect(await renewal("trial", "2026-12-01T00:00:00Z", "2026-12-09T00:00:00Z")).toEqual({ key: "readOnly", tone: "error", days: 0 });
    });

    it("rounds partial days up and reaches 0 at the end", async () => {
      expect(await run("trial", "2026-12-10T00:00:00Z", "2026-12-09T12:00:00Z")).toBe(1);
      expect(await run("trial", "2026-12-10T00:00:00Z", "2026-12-10T00:00:00Z")).toBe(0);
      expect(await run("trial", "2026-12-10T00:00:00Z", "2026-11-26T00:00:00Z")).toBe(14);
    });

    it("goes negative after the end and is null when not on trial", async () => {
      expect(await run("trial", "2026-12-10T00:00:00Z", "2026-12-12T00:00:00Z")).toBe(-2);
      expect(await run("active", "2026-12-10T00:00:00Z", "2026-12-01T00:00:00Z")).toBeNull();
    });

    it("passes null through for a non-member", async () => {
      const repo = { shellData: vi.fn(async () => null) } as unknown as PlatformRepo;
      expect(await makePlatformService(repo).shellData(C)).toBeNull();
    });
  });

  it("revokeTerminal passes company and terminal ids to the RPC wrapper", async () => {
    const repo = { terminalRevoke: vi.fn(async () => ok({ id: B })) } as unknown as PlatformRepo;
    await makePlatformService(repo).revokeTerminal({ companyId: C, terminalId: B });
    expect(repo.terminalRevoke).toHaveBeenCalledWith(C, B);
  });

  it("branchUpsert JSON payload has no id key when creating, and null clears on edit", async () => {
    const repo = { branchUpsert: vi.fn(async () => ok({ id: B })) } as unknown as PlatformRepo;
    const svc = makePlatformService(repo);
    await svc.upsertBranch({ companyId: C, code: "KH", nameAr: "فرع" });
    const created = JSON.parse(JSON.stringify((repo.branchUpsert as ReturnType<typeof vi.fn>).mock.calls[0][1]));
    expect(created).toEqual({ code: "KH", name_ar: "فرع" }); // no id:null, no empty optionals
    await svc.upsertBranch({ companyId: C, id: B, nameAr: "فرع", phone: null });
    const edited = JSON.parse(JSON.stringify((repo.branchUpsert as ReturnType<typeof vi.fn>).mock.calls[1][1]));
    expect(edited).toEqual({ id: B, name_ar: "فرع", phone: null });
    // nav round N4 item 4: the discount limit as a JSON number; null removes it (limit 0)
    await svc.upsertBranch({ companyId: C, id: B, nameAr: "فرع", maxDiscountPct: "12.5" });
    expect(JSON.parse(JSON.stringify((repo.branchUpsert as ReturnType<typeof vi.fn>).mock.calls[2][1]))).toEqual({ id: B, name_ar: "فرع", max_discount_pct: 12.5 });
    await svc.upsertBranch({ companyId: C, id: B, nameAr: "فرع", maxDiscountPct: null });
    expect(JSON.parse(JSON.stringify((repo.branchUpsert as ReturnType<typeof vi.fn>).mock.calls[3][1]))).toEqual({ id: B, name_ar: "فرع", max_discount_pct: null });
  });
});
