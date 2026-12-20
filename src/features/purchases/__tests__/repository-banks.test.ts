import { beforeEach, describe, expect, it, vi } from "vitest";

// M6 (20270121000006): purchasesRepo.supplierBanks reads supplier_bank under RLS with who last entered or changed it. The owner's member
// row has no invited e-mail: the role is read with it, so the screens name the owner by role (the house rule: email ?? role label).
type Result = { data: unknown; error: { code: string } | null };
const db = vi.hoisted(() => ({
  tables: {} as Record<string, unknown[]>,
  filters: [] as { table: string; op: string; args: unknown[] }[],
}));

function builder(table: string) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "in", "gte", "order", "limit"]) b[m] = (...args: unknown[]) => { db.filters.push({ table, op: m, args }); return b; };
  b.then = (ok: (r: Result) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve({ data: db.tables[table] ?? [], error: null }).then(ok, bad);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { purchasesRepo } from "../repository";
import { bankChangeNotice } from "../supplier-identity-model";

const C = "22222222-2222-4222-8222-222222222222";
const bankRow = (over: Record<string, unknown> = {}) => ({
  supplier_id: "s1", bank_name: "بنك الخرطوم", bank_account_no: "1234567", iban: null, bank_changed_at: "2026-12-10T08:00:00Z",
  bank_changed_by: "u-owner", bank_first_entry: false, ...over,
});

beforeEach(() => { db.tables = {}; db.filters = []; });

describe("purchasesRepo.supplierBanks: who entered or changed the bank data", () => {
  it("reads the member's role with the e-mail: the owner, who has none, is named by the role's label", async () => {
    db.tables = {
      supplier_bank: [bankRow()],
      company_members: [{ user_id: "u-owner", invited_email: null, role: "owner" }],
    };
    const bank = (await purchasesRepo.supplierBanks(C, { supplierId: "s1" })).get("s1");
    expect(bank).toMatchObject({ changedBy: "u-owner", changedByName: null, changedByRole: "owner", firstEntry: false });
    expect(db.filters.find((f) => f.table === "company_members" && f.op === "select")?.args[0]).toContain("role");
    const roleLabel = (r: string) => ({ owner: "المالك" })[r] ?? r;
    expect(bankChangeNotice(bank, new Date("2026-12-19T12:00:00Z"), { roleLabel })).toEqual({ at: "2026-12-10T08:00:00Z", by: "المالك", kind: "changed" });
  });

  it("an invited member is named by the e-mail; a first entry is told from a change; an unknown member is not named", async () => {
    db.tables = {
      supplier_bank: [bankRow({ supplier_id: "s1", bank_changed_by: "u-acc", bank_first_entry: true }), bankRow({ supplier_id: "s2", bank_changed_by: "u-gone" })],
      company_members: [{ user_id: "u-acc", invited_email: "acc@example.com", role: "accountant" }],
    };
    const banks = await purchasesRepo.supplierBanks(C, { changedSince: "2026-11-19T12:00:00Z" });
    expect(banks.get("s1")).toMatchObject({ changedByName: "acc@example.com", changedByRole: "accountant", firstEntry: true });
    expect(banks.get("s2")).toMatchObject({ changedByName: null, changedByRole: null, firstEntry: false });
    expect(db.filters.filter((f) => f.table === "supplier_bank").map((f) => f.op)).toContain("gte");
    expect(db.filters.find((f) => f.table === "supplier_bank" && f.op === "select")?.args[0]).toContain("bank_first_entry");
  });
});
