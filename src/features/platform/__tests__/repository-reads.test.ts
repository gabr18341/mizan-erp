import { beforeEach, describe, expect, it, vi } from "vitest";

type Result = { data: unknown; error: { code: string } | null };
const db = vi.hoisted(() => ({
  claims: vi.fn(),
  tables: {} as Record<string, Result>,
  signIn: vi.fn(),
  signUp: vi.fn(),
  signOut: vi.fn(),
}));

// Chainable stand-in for the PostgREST builder: every table resolves to the configured result.
function builder(table: string) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "order"]) b[m] = () => b;
  b.maybeSingle = () => {
    const r = db.tables[table];
    return Promise.resolve(Array.isArray(r.data) ? { ...r, data: r.data[0] ?? null } : r);
  };
  b.then = (ok: (r: Result) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve(db.tables[table]).then(ok, bad);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({
    auth: { getClaims: db.claims, signInWithPassword: db.signIn, signUp: db.signUp, signOut: db.signOut },
    from: builder,
  }),
}));

import { platformRepo } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const ok = (data: unknown): Result => ({ data, error: null });

function seed(over: Partial<Record<string, Result>> = {}) {
  db.tables = {
    companies: ok([{ id: C, name: "الأمل", status: "trial", trial_ends_at: "2026-12-01T00:00:00Z" }]),
    company_members: ok([{ role: "cashier", all_branches: false }]),
    branches: ok([{ id: "b1", code: "MAIN", name_ar: "الرئيسي", name_en: null, is_active: true }]),
    role_permissions: ok([{ permission: "pos.use" }]),
    ...over,
  } as Record<string, Result>;
}

beforeEach(() => {
  vi.resetAllMocks();
  db.claims.mockResolvedValue({ data: { claims: { sub: "u1" } }, error: null });
  seed();
});

describe("platformRepo.shellData", () => {
  it("is null without a session", async () => {
    db.claims.mockResolvedValue({ data: null, error: null });
    expect(await platformRepo.shellData(C)).toBeNull();
  });

  it("is null for a non-member (no active membership row)", async () => {
    seed({ company_members: ok([]) });
    expect(await platformRepo.shellData(C)).toBeNull();
  });

  it("is null when RLS hides the company", async () => {
    seed({ companies: ok([]) });
    expect(await platformRepo.shellData(C)).toBeNull();
  });

  it("derives can.* from the role's permissions and maps branches", async () => {
    const cashier = await platformRepo.shellData(C);
    expect(cashier?.can).toEqual({ settings: false, members: false, terminals: false });
    expect(cashier?.branches).toEqual([{ id: "b1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, isActive: true }]);
    expect(cashier?.allBranches).toBe(false);

    seed({
      company_members: ok([{ role: "owner", all_branches: true }]),
      role_permissions: ok([{ permission: "settings.manage" }, { permission: "members.manage" }, { permission: "terminals.manage" }]),
    });
    expect((await platformRepo.shellData(C))?.can).toEqual({ settings: true, members: true, terminals: true });
  });

  it("throws a generic error (no details) when a read fails", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    seed({ branches: { data: null, error: { code: "42501" } } });
    await expect(platformRepo.shellData(C)).rejects.toThrow("read failed: branches");
  });
});

describe("list reads", () => {
  it("listMembers joins member_branches and never selects secrets", async () => {
    seed({
      company_members: ok([{ id: "m1", user_id: null, invited_email: "a@b.co", role: "cashier", status: "invited", all_branches: false }]),
      member_branches: ok([{ member_id: "m1", branch_id: "b1" }, { member_id: "other", branch_id: "b2" }]),
    });
    expect(await platformRepo.listMembers(C)).toEqual([
      { id: "m1", userId: null, email: "a@b.co", role: "cashier", status: "invited", allBranches: false, branchIds: ["b1"] },
    ]);
  });

  it("listBranches and listTerminals map columns to view models", async () => {
    seed({
      branches: ok([{ id: "b1", code: "KH", name_ar: "ا", name_en: "K", address: "x", phone: "1", is_active: false }]),
      pos_terminals: ok([{ id: "t1", code: "KH1", name: "جهاز", status: "pending", branch_id: "b1", last_seen_at: null }]),
    });
    expect(await platformRepo.listBranches(C)).toEqual([
      { id: "b1", code: "KH", nameAr: "ا", nameEn: "K", address: "x", phone: "1", isActive: false },
    ]);
    expect(await platformRepo.listTerminals(C)).toEqual([
      { id: "t1", code: "KH1", name: "جهاز", status: "pending", branchId: "b1", lastSeenAt: null },
    ]);
  });
});

describe("auth error mapping", () => {
  it("bad credentials are one NOT_AUTHENTICATED answer", async () => {
    db.signIn.mockResolvedValue({ error: { code: "invalid_credentials", message: "x", status: 400 } });
    expect(await platformRepo.signIn("a@b.co", "pw")).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
  });

  it("an unconfirmed email says so (detail.reason) instead of UNKNOWN", async () => {
    db.signIn.mockResolvedValue({ error: { code: "email_not_confirmed", message: "x", status: 400 } });
    expect(await platformRepo.signIn("a@b.co", "pw")).toEqual({
      ok: false,
      code: "NOT_AUTHENTICATED",
      detail: { reason: "email_not_confirmed" },
    });
  });

  it("maps 429 to RATE_LIMITED and success to ok", async () => {
    db.signIn.mockResolvedValue({ error: { code: "over_request_rate_limit", message: "x", status: 429 } });
    expect(await platformRepo.signIn("a@b.co", "pw")).toMatchObject({ code: "RATE_LIMITED" });
    db.signIn.mockResolvedValue({ error: null });
    expect(await platformRepo.signIn("a@b.co", "pw")).toMatchObject({ ok: true });
  });

  it("signUp: weak password, existing user, and signedIn flag", async () => {
    db.signUp.mockResolvedValue({ data: {}, error: { code: "weak_password", message: "x", status: 422 } });
    expect(await platformRepo.signUp("a@b.co", "123")).toMatchObject({ code: "VALIDATION_FAILED" });
    db.signUp.mockResolvedValue({ data: {}, error: { code: "user_already_exists", message: "x", status: 422 } });
    expect(await platformRepo.signUp("a@b.co", "12345678")).toMatchObject({ code: "DUPLICATE" });
    db.signUp.mockResolvedValue({ data: { session: null }, error: null });
    expect(await platformRepo.signUp("a@b.co", "12345678")).toMatchObject({ ok: true, data: { signedIn: false } });
    db.signUp.mockResolvedValue({ data: { session: {} }, error: null });
    expect(await platformRepo.signUp("a@b.co", "12345678")).toMatchObject({ data: { signedIn: true } });
  });

  it("signOut surfaces a failure instead of pretending it worked", async () => {
    db.signOut.mockResolvedValue({ error: { code: "x", message: "x", status: 500 } });
    expect(await platformRepo.signOut()).toMatchObject({ ok: false });
  });
});
