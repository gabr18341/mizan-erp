import { beforeEach, describe, expect, it, vi } from "vitest";

type Result = { data: unknown; error: { code: string } | null };
const db = vi.hoisted(() => ({
  claims: vi.fn(),
  tables: {} as Record<string, Result>,
  rpcs: {} as Record<string, Result>,
  rpcCalls: [] as { name: string; args: unknown }[],
  read: [] as string[],
  verifyOtp: vi.fn(),
  signOut: vi.fn(),
  getUser: vi.fn(),
  asked: [] as unknown[],
}));

// Chainable stand-in for the PostgREST builder: every table resolves to the configured result.
function builder(table: string) {
  db.read.push(table);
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
  createServerClient: async (o?: unknown) => ({
    auth: { getClaims: db.claims, verifyOtp: db.verifyOtp, signOut: db.signOut, getUser: () => { db.asked.push(o); return db.getUser(); } },
    from: builder,
    rpc: (name: string, args: unknown) => { db.rpcCalls.push({ name, args }); return Promise.resolve(db.rpcs[name] ?? { data: null, error: { code: "PGRST202" } }); },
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
    ...over,
  } as Record<string, Result>;
  db.rpcs = { my_effective_permissions: ok({ role: "cashier", permissions: ["pos.use"], all_branches: false, branch_ids: ["b1"] }) };
}
/** The caller's effective permissions as my_effective_permissions answers them (role defaults with the company's overrides). */
function perms(...keys: string[]) {
  db.rpcs = { my_effective_permissions: ok({ role: "x", permissions: keys, all_branches: true, branch_ids: [] }) };
}

beforeEach(() => {
  vi.resetAllMocks();
  db.claims.mockResolvedValue({ data: { claims: { sub: "u1" } }, error: null });
  db.read = []; db.rpcCalls = [];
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
    expect(cashier?.can).toEqual({
      settings: false, members: false, terminals: false, posUse: true, posSyncResolve: false, auditView: false, discountApprove: false, creditOverride: false, priceOverride: false, accounts: false, journal: false, periods: false,
      accountingSettings: false, opening: false, vouchers: false, expense: false, rates: false, reports: false,
      inventory: true, itemsManage: false, pricesManage: false, costView: false, // the cashier (pos.use) may open the catalog, without cost
      stockTransfer: false, stockCount: false, stockCountPost: false, stockAdjust: false, stockOpening: false, stockVoucher: false, stockVoucherPost: false, deliveryPost: false, goodsReceiptPost: false,
      salesCreate: false, salesPost: false, receiptPost: false, returnPost: false, customersView: false, customersManage: false, salesCancel: false,
      // T005 Task 11: a cashier holds no purchases right
      suppliersManage: false, purchaseInvoice: false, purchaseOrder: false, purchasePayment: false, purchaseReturn: false, purchaseRate: false,
      // T005 Task 12: nor any HR right
      hrView: false, hrEmployees: false, hrAttendance: false, hrAdvances: false, hrPayrollView: false, hrPayrollPrepare: false, hrPayrollPost: false,
    });
    expect(cashier?.branches).toEqual([{ id: "b1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, isActive: true }]);
    expect(cashier?.allBranches).toBe(false);

    seed({ company_members: ok([{ role: "owner", all_branches: true }]) });
    perms("settings.manage", "members.manage", "terminals.manage", "cash.expense.post", "rates.manage", "reports.profit.view", "sales.customers.manage");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({
      customersManage: true, customersView: false,
      settings: true, members: true, terminals: true, expense: true, rates: true, reports: true, journal: false,
      inventory: false, itemsManage: false, pricesManage: false, costView: false,
    });
  });

  it("derives the purchases hints from the purchases permissions (T005 Task 11)", async () => {
    seed({ company_members: ok([{ role: "branch_manager", all_branches: false }]) });
    perms("purchases.invoice.post", "purchases.order.create", "purchases.return.post", "purchases.suppliers.manage");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({
      purchaseInvoice: true, purchaseOrder: true, purchaseReturn: true, suppliersManage: true, purchasePayment: false, purchaseRate: false, costView: false,
    });
    // T005 Task 12: the branch manager records attendance and reads no pay (carry 3)
    seed({ company_members: ok([{ role: "branch_manager", all_branches: false }]) });
    perms("hr.attendance.manage");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({ hrAttendance: true, hrView: false, hrEmployees: false, hrPayrollView: false, hrAdvances: false });
  });

  it("derives the POS review hints: pos.sync.resolve opens the board, the approval rights close its reviews (fix wave 6)", async () => {
    seed({ company_members: ok([{ role: "accountant", all_branches: true }]) });
    perms("pos.sync.resolve");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({ posSyncResolve: true, discountApprove: false, creditOverride: false, priceOverride: false });
    perms("pos.sync.resolve", "sales.discount.approve", "sales.credit.override", "pos.price.override");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({ posSyncResolve: true, discountApprove: true, creditOverride: true, priceOverride: true });
  });

  it("derives the inventory hints from inventory.* permissions (T003 Task 9)", async () => {
    seed({ company_members: ok([{ role: "branch_manager", all_branches: true }]) });
    perms("inventory.cost.view", "inventory.transfer");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({
      inventory: true, itemsManage: false, pricesManage: false, costView: true,
    });
    seed({ company_members: ok([{ role: "owner", all_branches: true }]) });
    perms("inventory.items.manage", "inventory.prices.manage");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({
      inventory: true, itemsManage: true, pricesManage: true, costView: false,
    });
  });

  it("derives the stock document hints (T003 Task 9b): one flag per permission, opening needs inventory.opening", async () => {
    seed({ company_members: ok([{ role: "storekeeper", all_branches: false }]) });
    perms("inventory.transfer", "inventory.count");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({
      inventory: true, costView: false, stockTransfer: true, stockCount: true, stockCountPost: false, stockAdjust: false, stockOpening: false,
    });
    seed({ company_members: ok([{ role: "owner", all_branches: true }]) });
    perms("inventory.adjust", "inventory.count.post", "inventory.opening");
    expect((await platformRepo.shellData(C))?.can).toMatchObject({ stockAdjust: true, stockCountPost: true, stockOpening: true, stockTransfer: false });
  });

  it("takes the caller's EFFECTIVE permissions from my_effective_permissions, never the role's defaults (9c carry)", async () => {
    seed({ company_members: ok([{ role: "branch_manager", all_branches: false }]) });
    // the owner granted items.manage to branch managers and took cost.view away from them
    perms("inventory.items.manage", "inventory.transfer", "inventory.adjust");
    const can = (await platformRepo.shellData(C))?.can;
    expect(can).toMatchObject({ itemsManage: true, costView: false, stockTransfer: true, stockAdjust: true, inventory: true });
    expect(db.rpcCalls).toEqual([{ name: "my_effective_permissions", args: { p_company_id: C } }]);
    expect(db.read).not.toContain("role_permissions");
  });

  it("when the effective permissions cannot be read, the shell still opens with the MOST restrictive hints and says so (I3)", async () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    db.rpcs = { my_effective_permissions: { data: null, error: { code: "57014" } } };
    const shell = await platformRepo.shellData(C);
    expect(shell).not.toBeNull();
    expect(shell!.permissionsUnavailable).toBe(true);
    expect(Object.values(shell!.can).every((v) => v === false)).toBe(true);
    expect(err).toHaveBeenCalled(); // logged (code only) for the operators
  });
  it("a normal read says nothing about unavailable permissions", async () => {
    perms("inventory.transfer");
    expect((await platformRepo.shellData(C))!.permissionsUnavailable).toBeUndefined();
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
      company_members: ok([{ id: "m1", user_id: null, invited_email: "a@example.com", role: "cashier", status: "invited", all_branches: false }]),
      member_branches: ok([{ member_id: "m1", branch_id: "b1" }, { member_id: "other", branch_id: "b2" }]),
    });
    expect(await platformRepo.listMembers(C)).toEqual([
      { id: "m1", userId: null, email: "a@example.com", role: "cashier", status: "invited", allBranches: false, branchIds: ["b1"] },
    ]);
  });

  it("listBranches and listTerminals map columns to view models", async () => {
    seed({
      branches: ok([{ id: "b1", code: "KH", name_ar: "ا", name_en: "K", address: "x", phone: "1", is_active: false, settings: { max_discount_pct: 7.5 } },
        { id: "b2", code: "OM", name_ar: "ب", name_en: null, address: null, phone: null, is_active: true, settings: { max_discount_pct: "bad" } }]),
      pos_terminals: ok([{ id: "t1", code: "KH1", name: "جهاز", status: "pending", branch_id: "b1", last_seen_at: null }]),
    });
    expect(await platformRepo.listBranches(C)).toEqual([
      { id: "b1", code: "KH", nameAr: "ا", nameEn: "K", address: "x", phone: "1", isActive: false, maxDiscountPct: "7.5" },
      // nav round N4 item 4: a value the readers would ignore shows as no limit
      { id: "b2", code: "OM", nameAr: "ب", nameEn: null, address: null, phone: null, isActive: true, maxDiscountPct: null },
    ]);
    expect(await platformRepo.listTerminals(C)).toEqual([
      { id: "t1", code: "KH1", name: "جهاز", status: "pending", branchId: "b1", lastSeenAt: null },
    ]);
  });
});

describe("platformRepo.listWarehouses", () => {
  it("maps columns to view models, reads normal warehouses only through the user's client, and drops a row without a branch", async () => {
    seed({
      warehouses: ok([
        { id: "w1", branch_id: "b1", code: "MAIN", name_ar: "الرئيسي", name_en: null, is_default_sales: true, is_active: true },
        { id: "w2", branch_id: "b1", code: "OLD", name_ar: "قديم", name_en: "Old", is_default_sales: false, is_active: false },
        { id: "wt", branch_id: null, code: "TRANSIT", name_ar: "عبور", name_en: null, is_default_sales: false, is_active: true },
      ]),
    });
    expect(await platformRepo.listWarehouses(C)).toEqual([
      { id: "w1", branchId: "b1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, isDefaultSales: true, isActive: true },
      { id: "w2", branchId: "b1", code: "OLD", nameAr: "قديم", nameEn: "Old", isDefaultSales: false, isActive: false },
    ]);
    expect(db.read).toEqual(["warehouses"]);
  });

  it("a failed read throws (the page shows the error boundary, not an empty list)", async () => {
    seed({ warehouses: { data: null, error: { code: "42501" } } });
    await expect(platformRepo.listWarehouses(C)).rejects.toThrow("read failed: warehouses");
  });
});

describe("auth (server side)", () => {
  it("hasRecoverySession needs a fresh otp amr AND the cookie equal to the session_id", async () => {
    const now = Math.floor(Date.now() / 1000);
    const claims = (method: string, sid = "s-1") => ({ data: { claims: { sub: "u", session_id: sid, amr: [{ method, timestamp: now - 10 }] } }, error: null });
    db.claims.mockResolvedValue(claims("otp"));
    expect(await platformRepo.hasRecoverySession("s-1")).toBe(true);
    expect(await platformRepo.hasRecoverySession(undefined)).toBe(false);
    expect(await platformRepo.hasRecoverySession("other-session")).toBe(false);
    db.claims.mockResolvedValue(claims("password"));
    expect(await platformRepo.hasRecoverySession("s-1")).toBe(false);
    db.claims.mockResolvedValue({ data: null, error: { message: "x" } });
    expect(await platformRepo.hasRecoverySession("s-1")).toBe(false);
  });

  it("verifyOtp passes the token hash and type to the server client; success is ok", async () => {
    db.verifyOtp.mockResolvedValue({ error: null });
    db.claims.mockResolvedValue({ data: { claims: { session_id: "s-9" } }, error: null });
    expect(await platformRepo.verifyOtp("hash-1", "recovery")).toMatchObject({ ok: true, data: { sessionId: "s-9" } });
    expect(db.verifyOtp).toHaveBeenCalledWith({ token_hash: "hash-1", type: "recovery" });
  });

  it("verifyOtp maps an expired or used link to a failure", async () => {
    db.verifyOtp.mockResolvedValue({ error: { code: "otp_expired", message: "x", status: 403 } });
    expect(await platformRepo.verifyOtp("hash-1", "signup")).toMatchObject({ ok: false });
    db.verifyOtp.mockResolvedValue({ error: { code: "over_request_rate_limit", message: "x", status: 429 } });
    expect(await platformRepo.verifyOtp("hash-1", "signup")).toMatchObject({ code: "RATE_LIMITED" });
  });

  it("signOut surfaces a failure instead of pretending it worked", async () => {
    db.signOut.mockResolvedValue({ error: { code: "x", message: "x", status: 500 } });
    expect(await platformRepo.signOut()).toMatchObject({ ok: false });
  });
  it("signOut is of this device: a phone signed out does not close the laptop, nor a till with its sales (T010)", async () => {
    db.signOut.mockResolvedValue({ error: null });
    await platformRepo.signOut();
    expect(db.signOut).toHaveBeenLastCalledWith({ scope: "local" });
    db.getUser.mockResolvedValue({ data: { user: { id: "u" } }, error: null });
    await platformRepo.signOut("global"); // «sign out of all devices»
    expect(db.signOut).toHaveBeenLastCalledWith({ scope: "global" });
  });
  it("«all devices» on a session that is over: nothing is closed, so it does not say done; it asks without touching his cookies (T010)", async () => {
    db.signOut.mockReset().mockResolvedValue({ error: null });
    db.getUser.mockResolvedValue({ data: { user: null }, error: { name: "AuthSessionMissingError", status: 400 } });
    expect(await platformRepo.signOut("global")).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(db.asked.at(-1)).toEqual({ keep: true });
    for (const error of [{ name: "AuthRetryableFetchError", status: 503 }, { name: "AuthApiError", status: 429 }]) {
      db.getUser.mockResolvedValue({ data: { user: null }, error });
      const res = await platformRepo.signOut("global");
      expect([res.ok, !res.ok && res.code === "NOT_AUTHENTICATED"]).toEqual([false, false]);
    }
    expect(db.signOut).not.toHaveBeenCalled();
  });
  it("sessionHere: Supabase Auth that does not answer is not «closed»: /auth/closed clears nothing then (T010)", async () => {
    db.claims.mockResolvedValueOnce({ data: null, error: { name: "AuthRetryableFetchError" } });
    expect(await platformRepo.sessionHere()).toBe("unknown");
    db.claims.mockResolvedValueOnce({ data: null, error: { name: "AuthApiError", status: 429 } }); // busy
    expect(await platformRepo.sessionHere()).toBe("unknown");
    db.claims.mockResolvedValueOnce({ data: null, error: null });
    expect(await platformRepo.sessionHere()).toBe("over");
    db.claims.mockResolvedValueOnce({ data: null, error: { name: "AuthSessionMissingError" } });
    expect(await platformRepo.sessionHere()).toBe("over");
  });
});
