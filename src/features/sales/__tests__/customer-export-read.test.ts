import { beforeEach, describe, expect, it, vi } from "vitest";

// The customers list for the Excel export (T007 Task 15): the customers screen's own query, filters and branch rule, read whole in pages
// of 1000 up to 10,000 customers; more than that is reported (`cut`), never dropped silently. The database is a fake that proves the filters.
type Row = Record<string, unknown>;
const db = vi.hoisted(() => ({ rows: [] as Row[], ranges: [] as [number, number][], eqs: [] as unknown[][], ors: [] as string[], selects: [] as string[] }));

function builder() {
  const b: Record<string, unknown> = {};
  b.select = (cols: string) => { db.selects.push(cols); return b; };
  b.order = () => b;
  b.eq = (...a: unknown[]) => { db.eqs.push(a); return b; };
  b.or = (f: string) => { db.ors.push(f); return b; };
  b.range = (from: number, to: number) => { db.ranges.push([from, to]); return Promise.resolve({ data: db.rows.slice(from, to + 1), error: null }); };
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { salesRepo } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const B1 = "11111111-1111-4111-8111-111111111111";
const raw = (i: number, over: Row = {}): Row => ({
  id: `c${i}`, code: `C${i}`, name: `عميل ${i}`, phone: null, currency: "SDG", is_cash_customer: false, price_list_id: null, is_active: true, credit_limit: null,
  all_branches: true, customer_type: "individual", tax_number: null, commercial_registration: null, customer_branches: [], ...over,
});
const many = (n: number) => Array.from({ length: n }, (_, i) => raw(i));

beforeEach(() => { db.rows = []; db.ranges = []; db.eqs = []; db.ors = []; db.selects = []; });

describe("customerListAll", () => {
  // which customers it keeps is proved on the real URL: src/lib/branch/__tests__/branch-queries.test.ts
  it("a branch is a condition of every page's query, so `cut` counts its customers alone; none chosen adds nothing", async () => {
    db.rows = many(1500);
    const { rows, cut } = await salesRepo.customerListAll(C, { branchId: B1 });
    expect([rows.length, cut]).toEqual([1500, false]);
    expect(db.eqs.filter((e) => e[0] === "here.branch_id")).toEqual([["here.branch_id", B1], ["here.branch_id", B1]]);
    expect(db.ors).toEqual(Array(2).fill("all_branches.is.true,here.not.is.null"));
    db.eqs = []; db.ors = [];
    await salesRepo.customerListAll(C, {});
    expect([db.eqs.filter((e) => String(e[0]).startsWith("here")), db.ors]).toEqual([[], []]);
  });
  it("the page's filters: the company, active by default, every search word", async () => {
    await salesRepo.customerListAll(C, { q: "محمد أحمد", status: "inactive" });
    expect(db.eqs).toContainEqual(["company_id", C]);
    expect(db.eqs).toContainEqual(["is_active", false]);
    expect(db.ors).toHaveLength(2); // one or-filter per word: PostgREST ANDs them
    db.eqs = [];
    await salesRepo.customerListAll(C, {});
    expect(db.eqs).toContainEqual(["is_active", true]);
    db.eqs = [];
    await salesRepo.customerListAll(C, { status: "all" });
    expect(db.eqs.some((e) => e[0] === "is_active")).toBe(false);
  });
  it("reads past PostgREST's 1000 rows, page after page", async () => {
    db.rows = many(2500);
    const { rows } = await salesRepo.customerListAll(C, {});
    expect(rows).toHaveLength(2500);
    expect(db.ranges).toEqual([[0, 999], [1000, 1999], [2000, 2999]]);
  });
  it("10,000 customers are the whole list; 10,001 are cut, and it says so", async () => {
    db.rows = many(10_000);
    expect(await salesRepo.customerListAll(C, {})).toMatchObject({ cut: false });
    expect((await salesRepo.customerListAll(C, {})).rows).toHaveLength(10_000);
    db.rows = many(10_001);
    const cut = await salesRepo.customerListAll(C, {});
    expect(cut.cut).toBe(true);
    expect(cut.rows).toHaveLength(10_000);
  });
  it("the national ID is not even selected: it is a separate RPC for who manages customers, never a column of the list", async () => {
    await salesRepo.customerListAll(C, {});
    expect(db.selects.length).toBeGreaterThan(0);
    for (const cols of db.selects) expect(cols).not.toMatch(/national|iban|bank/i);
  });
});
