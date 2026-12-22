import { beforeEach, describe, expect, it, vi } from "vitest";

// The suppliers list for the Excel export (T007 Task 15): the suppliers screen's own filters and order, read whole in pages of 1000 up to
// 10,000 suppliers; more is reported (`cut`), never dropped silently. Bank data is another table: this read never names it.
type Row = Record<string, unknown>;
const db = vi.hoisted(() => ({ rows: [] as Row[], ranges: [] as [number, number][], eqs: [] as unknown[][], ors: [] as string[], tables: [] as string[] }));

function builder(table: string) {
  db.tables.push(table);
  const b: Record<string, unknown> = {};
  b.select = () => b;
  b.order = () => b;
  b.eq = (...a: unknown[]) => { db.eqs.push(a); return b; };
  b.or = (f: string) => { db.ors.push(f); return b; };
  b.range = (from: number, to: number) => { db.ranges.push([from, to]); return Promise.resolve({ data: db.rows.slice(from, to + 1), error: null }); };
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { purchasesRepo } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const raw = (i: number): Row => ({ id: `s${i}`, code: `S${i}`, name: `مورد ${i}`, phone: null, address: null, currency: "SDG", payment_terms_days: null, notes: null, is_active: true,
  tax_number: null, commercial_registration: null, contact_name: null, email: null });
const many = (n: number) => Array.from({ length: n }, (_, i) => raw(i));

beforeEach(() => { db.rows = []; db.ranges = []; db.eqs = []; db.ors = []; db.tables = []; });

describe("suppliersAll", () => {
  it("the page's filters: the company, active by default, the search", async () => {
    await purchasesRepo.suppliersAll(C, {});
    expect(db.eqs).toContainEqual(["company_id", C]);
    expect(db.eqs).toContainEqual(["is_active", true]);
    db.eqs = [];
    await purchasesRepo.suppliersAll(C, { status: "inactive", q: "مورد" });
    expect(db.eqs).toContainEqual(["is_active", false]);
    expect(db.ors).toHaveLength(1);
    db.eqs = [];
    await purchasesRepo.suppliersAll(C, { status: "all" });
    expect(db.eqs.some((e) => e[0] === "is_active")).toBe(false);
  });
  it("reads only the suppliers table (the bank data is another table)", async () => {
    await purchasesRepo.suppliersAll(C, {});
    expect(new Set(db.tables)).toEqual(new Set(["suppliers"]));
  });
  it("reads past PostgREST's 1000 rows; 10,000 suppliers are the whole list, 10,001 are cut", async () => {
    db.rows = many(2500);
    expect((await purchasesRepo.suppliersAll(C, {})).rows).toHaveLength(2500);
    expect(db.ranges).toEqual([[0, 999], [1000, 1999], [2000, 2999]]);
    db.rows = many(10_000);
    expect(await purchasesRepo.suppliersAll(C, {})).toMatchObject({ cut: false });
    db.rows = many(10_001);
    const cut = await purchasesRepo.suppliersAll(C, {});
    expect(cut.cut).toBe(true);
    expect(cut.rows).toHaveLength(10_000);
  });
});
