import { beforeEach, describe, expect, it, vi } from "vitest";

type Result = { data: unknown; error: { code: string } | null; count?: number };
const db = vi.hoisted(() => ({
  tables: {} as Record<string, unknown>,
  filters: [] as { table: string; op: string; args: unknown[] }[],
  rpcCalls: [] as { name: string; args: unknown }[],
  rpc: null as Result | null,
}));

function builder(table: string) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "neq", "lt", "in", "order", "limit"]) b[m] = (...args: unknown[]) => { db.filters.push({ table, op: m, args }); return b; };
  const result = (): Result => ({ data: db.tables[table] ?? [], error: null, count: Array.isArray(db.tables[table]) ? (db.tables[table] as unknown[]).length : 0 });
  b.maybeSingle = () => Promise.resolve({ ...result(), data: (result().data as unknown[])[0] ?? null });
  b.then = (ok: (r: Result) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve(result()).then(ok, bad);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({
    from: builder,
    rpc: (name: string, args: unknown) => { db.rpcCalls.push({ name, args }); return Promise.resolve(db.rpc); },
  }),
}));

import { issueRowOf, posReviewRepo } from "../repository";
import type { IssueRecord } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const rec = (over: Partial<IssueRecord> = {}): IssueRecord => ({
  id: "x1", branch_id: "b1", terminal_id: "t1", doc_type: "invoice", client_uuid: "c1", kind: "rejected", status: "open", error_code: "INSUFFICIENT_STOCK",
  error_detail: null, payload: { number: "T1-7", cashier_member_id: "m1", shift_client_uuid: "s1", totals: { total: "1500" } }, device_payload: {},
  uploader_member_id: "m2", invoice_id: null, created_at: "2026-12-10T08:00:00Z", resolved_at: null, resolved_by_member_id: null, resolution: null, resolution_note: null,
  ...over,
});

beforeEach(() => { db.tables = {}; db.filters = []; db.rpcCalls = []; db.rpc = null; });

describe("issueRowOf: a sync_issues record as a row of the board", () => {
  it("maps the figures, the people and the codes", () => {
    const row = issueRowOf(rec(), new Map([["t1", "T1 · الكاشير 1"]]), new Map(), new Map());
    expect(row).toEqual({
      id: "x1", branchId: "b1", terminalId: "t1", terminal: "T1 · الكاشير 1", docType: "invoice", kind: "rejected", status: "open", createdAt: "2026-12-10T08:00:00Z",
      codes: ["INSUFFICIENT_STOCK"], number: "T1-7", amount: "1500", cashierMemberId: "m1", uploaderMemberId: "m2", invoiceId: null,
      resolution: null, resolvedAt: null, resolvedByMemberId: null, resolutionNote: null,
    });
  });

  it("a review shows its warning codes and the posted invoice's number; a movement's cashier is its shift's", () => {
    const review = issueRowOf(rec({ kind: "review", error_code: "DISCOUNT_UNAPPROVED", error_detail: { warnings: [{ code: "DISCOUNT_UNAPPROVED" }, { code: "RATE_OUT_OF_RANGE" }] }, invoice_id: "inv1" }),
      new Map(), new Map(), new Map([["inv1", "T1-8"]]));
    expect(review).toMatchObject({ codes: ["DISCOUNT_UNAPPROVED", "RATE_OUT_OF_RANGE"], number: "T1-8", terminal: null });
    const move = issueRowOf(rec({ doc_type: "cash_movement", payload: { amount: "40", shift_client_uuid: "s1" } }), new Map(), new Map([["s1", "m7"]]), new Map());
    expect(move).toMatchObject({ number: null, amount: "40", cashierMemberId: "m7" });
  });
});

describe("posReviewRepo reads under RLS", () => {
  it("an open view filters kind and status (oldest first), the closed view every closed issue (latest first), in the chosen branch", async () => {
    db.tables = { sync_issues: [rec()], pos_terminals: [{ id: "t1", code: "T1", name: "الكاشير 1" }], pos_shifts: [{ id: "s1", cashier_member_id: "m1", opened_at: "x", status: "open", closed_at: null }] };
    const rows = await posReviewRepo.list(C, "rejected", "b1");
    expect(rows[0]).toMatchObject({ terminal: "T1 · الكاشير 1", amount: "1500" });
    const ops = db.filters.filter((f) => f.table === "sync_issues").map((f) => `${f.op}:${f.args.slice(0, 2).join("=")}`);
    expect(ops).toEqual(expect.arrayContaining(["eq:company_id=" + C, "eq:branch_id=b1", "eq:status=open", "eq:kind=rejected", "order:created_at=[object Object]"]));
    db.filters = [];
    await posReviewRepo.list(C, "done", null);
    const done = db.filters.filter((f) => f.table === "sync_issues").map((f) => `${f.op}:${String(f.args[0])}`);
    expect(done).toContain("neq:status");
    expect(done).toContain("order:resolved_at");
    expect(done).not.toContain("eq:branch_id");
  });

  it("names members without reading any PIN column", async () => {
    db.tables = { company_members: [{ id: "m1", invited_email: "a@example.com", role: "cashier" }] };
    expect(await posReviewRepo.people(C)).toEqual({ m1: { email: "a@example.com", role: "cashier" } });
    const select = db.filters.find((f) => f.table === "company_members" && f.op === "select")!.args[0] as string;
    expect(select).not.toMatch(/pin/);
  });

  it("who may close: members whose role grants every right and who cover the branch", async () => {
    db.tables = {
      role_permissions: [
        { role_code: "branch_manager", permission: "pos.sync.resolve" }, { role_code: "branch_manager", permission: "sales.discount.approve" },
        { role_code: "accountant", permission: "pos.sync.resolve" },
      ],
      company_members: [
        { id: "m1", user_id: "u1", invited_email: "mgr@example.com", role: "branch_manager", all_branches: false },
        { id: "m2", user_id: "u2", invited_email: "mgr2@example.com", role: "branch_manager", all_branches: false },
      ],
      member_branches: [{ member_id: "m1" }],
    };
    const h = await posReviewRepo.holders(C, "b1", ["pos.sync.resolve", "sales.discount.approve"]);
    expect(h).toEqual([{ memberId: "m1", email: "mgr@example.com", role: "branch_manager" }]);
    const roles = db.filters.find((f) => f.table === "company_members" && f.op === "in")!.args;
    expect(roles).toEqual(["role", ["branch_manager"]]);
  });

  it("resolve sends only what is given and maps a POS refusal to its code", async () => {
    db.rpc = { data: { id: "x1", status: "discarded" }, error: null };
    expect(await posReviewRepo.resolve(C, "x1", "discard", null, "money returned")).toEqual({ ok: true, data: { id: "x1", status: "discarded" }, warnings: [] });
    expect(db.rpcCalls[0]).toEqual({ name: "sync_issue_resolve", args: { p_company_id: C, p_issue_id: "x1", p_action: "discard", p_reason: "money returned" } });
    db.rpc = { data: null, error: { code: "P0001", message: "TOTAL_MISMATCH", details: '{"device_total":1}' } as never };
    expect(await posReviewRepo.resolve(C, "x1", "retry", { number: "T1-9" }, null))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { doc_code: "TOTAL_MISMATCH", doc_detail: { device_total: 1 } } });
    expect(db.rpcCalls[1].args).toEqual({ p_company_id: C, p_issue_id: "x1", p_action: "retry", p_payload: { number: "T1-9" } });
  });
});
