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
    expect(db.rpc).toHaveBeenCalledWith("cash_checked_post", { p_company_id: C, p_action: "voucher_post", p_args: { voucher_id: "v" }, p_options: {} });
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

  it("reads a stored entry of the company to compare a repeat with: its lines in order, those the posting adds marked", async () => {
    const calls: [string, ...unknown[]][] = [];
    const rows: Record<string, unknown> = {
      journal_entries: { status: "posted", number: "JV-MAIN-000003", posted_by: "me", branch_id: "b", entry_date: "2026-12-01", description: "x" },
      journal_lines: [{ account_id: "a1", debit: 100, amount_currency: 100, memo: null, branch_id: "b", counterparty_branch_id: null }, { account_id: "r", debit: 0, amount_currency: 0.01, memo: null, branch_id: "b", counterparty_branch_id: null }],
      accounts: [{ id: "r" }],
    };
    const table = (name: string) => {
      const b: Record<string, unknown> = {};
      for (const m of ["select", "eq", "order"]) b[m] = (...a: unknown[]) => { calls.push([`${name}.${m}`, ...a]); return b; };
      b.maybeSingle = async () => ({ data: rows[name], error: null });
      b.then = (f: (r: unknown) => unknown) => Promise.resolve({ data: rows[name], error: null }).then(f);
      return b;
    };
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ from: table, auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } } as never);
    expect(await accountingRepo.storedJournal(C, "e1")).toMatchObject({ status: "posted", number: "JV-MAIN-000003", mine: true, branchId: "b", entryDate: "2026-12-01",
      lines: [{ accountId: "a1", debit: true, amount: 100, engine: false }, { accountId: "r", debit: false, amount: 0.01, engine: true }] });
    for (const t of Object.keys(rows)) expect(calls).toContainEqual([`${t}.eq`, "company_id", C]);
    expect(calls).toContainEqual(["journal_entries.eq", "id", "e1"]);
  });

  it("reads accounts with the control flag (T003 Task CA)", async () => {
    const reads: string[] = [];
    const table = (name: string) => {
      const b: Record<string, unknown> = {};
      b.select = (cols: string) => { reads.push(`${name}:${cols}`); return b; };
      b.eq = () => b;
      b.order = async () => ({ data: [{ id: "a1", parent_id: null, code: "1141", name_ar: "المستودع", name_en: null, type: "asset", is_group: false,
        currency: "SDG", normal_balance: "debit", system_key: "inventory", is_control: true, is_active: true }], error: null });
      (b as { then?: unknown }).then = (res: (v: unknown) => void) => res({ data: [], error: null });
      return b;
    };
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ from: table } as never);
    const rows = await accountingRepo.listAccounts(C);
    expect(rows[0]).toMatchObject({ code: "1141", isControl: true, systemKey: "inventory", isCashBox: false });
    expect(reads.find((r) => r.startsWith("accounts:"))).toContain("is_control");
  });

  it("calls opening_balances_undo with the reason", async () => {
    db.rpc.mockResolvedValue({ data: { reversed: 1, entry_ids: ["e"] }, error: null });
    expect(await accountingRepo.openingBalancesUndo(C, "سبب")).toMatchObject({ ok: true, data: { reversed: 1 } });
    expect(db.rpc).toHaveBeenCalledWith("opening_balances_undo", { p_company_id: C, p_reason: "سبب" });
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
  it("T009: the words are looked for in the number, the name, the reference and the notes, beside the branch; characters of the filter are not passed", async () => {
    const calls: [string, ...unknown[]][] = [];
    const b: Record<string, unknown> = {};
    for (const m of ["select", "eq", "in", "or", "order", "limit"]) b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
    b.then = (okf: (r: unknown) => unknown) => Promise.resolve({ data: [{ id: "bx", amount: 5, counterparty_name: "بدر الدين", party_type: null }], error: null }).then(okf);
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ from: () => b } as never);
    const rows = await accountingRepo.listVouchers(C, { limit: 10, branchId: "br", q: ' بدر,(الدين)%"' });
    expect(calls.filter(([m]) => m === "or").map(([, f]) => f)).toEqual(["branch_id.eq.br,to_cash_account_id.in.(bx)", "بدر  الدين"].map((w, i) => (i === 0 ? w : ["number", "counterparty_name", "reference", "notes"].map((c) => `${c}.ilike.%${w}%`).join(","))));
    expect(rows[0]).toMatchObject({ counterpartyName: "بدر الدين", hasParty: false });
    calls.length = 0;
    await accountingRepo.listVouchers(C, { limit: 10, q: " %, " });
    expect(calls.some(([m]) => m === "or")).toBe(false);
  });
});

describe("accountingRepo.storedVoucher", () => {
  it("reads one voucher of the company, and whether the reader posted it", async () => {
    const calls: [string, ...unknown[]][] = [];
    const b: Record<string, unknown> = {};
    for (const m of ["select", "eq"]) b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
    b.maybeSingle = async () => ({ data: { status: "posted", number: "EXP-MAIN-000007", posted_by: "other", type: "expense", amount: "5.0000" }, error: null });
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ from: () => b, auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } } as never);
    expect(await accountingRepo.storedVoucher(C, "v1")).toMatchObject({ number: "EXP-MAIN-000007", mine: false, amount: 5 });
    expect(calls).toContainEqual(["eq", "company_id", C]);
    expect(calls).toContainEqual(["eq", "id", "v1"]);
  });
});

describe("accountingRepo.listJournals", () => {
  it("one call of journal_list, with the branch when one is chosen; the totals are the RPC's, a draft has none", async () => {
    const rpc = vi.fn<(...a: unknown[]) => Promise<unknown>>(async () => ({ error: null, data: { has_more: false, rows: [
      { id: "e1", number: "JV-1", entry_date: "2026-11-01", status: "posted", source_type: "manual", description: null, branch_id: "b", created_at: "x", total: 1000000.1 },
      { id: "e2", number: null, entry_date: "2026-11-02", status: "draft", source_type: "manual", description: "d", branch_id: "b", created_at: "x", total: null },
    ] } }));
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ rpc } as never);
    const rows = await accountingRepo.listJournals(C, { limit: 100, branchId: "b" });
    expect(rows.map((r) => [r.id, r.status, r.total])).toEqual([["e1", "posted", "1000000.10"], ["e2", "draft", null]]);
    await accountingRepo.listJournals(C, { limit: 100, branchId: null });
    expect(rpc.mock.calls).toEqual([["journal_list", { p_company_id: C, p_filters: { limit: 100, branch_id: "b" } }], ["journal_list", { p_company_id: C, p_filters: { limit: 100 } }]]);
  });
  it("a list that could not be read is an error, never an empty list", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    const server = await import("@/lib/supabase/server");
    vi.spyOn(server, "createServerClient").mockResolvedValue({ rpc: async () => ({ data: null, error: { code: "P0001", message: "NOT_FOUND" } }) } as never);
    await expect(accountingRepo.listJournals(C, { limit: 100 })).rejects.toThrow("journal_list");
  });
});
