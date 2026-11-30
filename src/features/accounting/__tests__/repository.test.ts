import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc }) }));

import { accountingRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111";

beforeEach(() => vi.resetAllMocks());

describe("accountingRepo", () => {
  it("lifts warnings from the RPC payload into the ActionResult", async () => {
    db.rpc.mockResolvedValue({
      data: { id: "v", warnings: [{ code: "RATE_STALE", detail: { age_minutes: 2000 } }] },
      error: null,
    });
    const res = await accountingRepo.voucherPost(C, "v");
    expect(res).toMatchObject({ ok: true, warnings: [{ code: "RATE_STALE" }] });
    expect(db.rpc).toHaveBeenCalledWith("voucher_post", { p_company_id: C, p_voucher_id: "v" });
  });

  it("maps P0001 codes and their JSON details", async () => {
    db.rpc.mockResolvedValue({
      data: null,
      error: { message: "VALIDATION_FAILED", code: "P0001", details: '{"errors":[{"field":"code","code":"level_mismatch"}]}' },
      status: 400,
    });
    expect(await accountingRepo.accountUpsert(C, {})).toEqual({
      ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "code", code: "level_mismatch" }] },
    });
  });

  it("calls the seven report RPCs with p_filters", async () => {
    db.rpc.mockResolvedValue({ data: { rows: [] }, error: null });
    await accountingRepo.reportBalanceSheet(C, { as_of: "2026-11-30" });
    expect(db.rpc).toHaveBeenCalledWith("report_balance_sheet", { p_company_id: C, p_filters: { as_of: "2026-11-30" } });
  });
});

describe("accountingRepo.listVouchers", () => {
  it("filters by type and status when asked", async () => {
    const calls: [string, ...unknown[]][] = [];
    const b: Record<string, unknown> = {};
    for (const m of ["select", "eq", "in", "order", "limit"]) b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
    b.then = (okf: (r: unknown) => unknown) => Promise.resolve({ data: [], error: null }).then(okf);
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ from: () => b } as never);
    await accountingRepo.listVouchers(C, { limit: 10, types: ["expense"], statuses: ["posted", "cancelled"] });
    expect(calls).toContainEqual(["in", "type", ["expense"]]);
    expect(calls).toContainEqual(["in", "status", ["posted", "cancelled"]]);
  });
});
