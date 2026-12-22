import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ client: null as unknown }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => db.client }));

import { accountingRepo } from "@/features/accounting/repository";
import { hrRepo } from "@/features/hr/repository";
import { hrService } from "@/features/hr/service";
import { stockRepo } from "@/features/inventory/repository";
import { platformRepo } from "@/features/platform/repository";
import { purchasesRepo } from "@/features/purchases/repository";
import { salesRepo } from "@/features/sales/repository";
import { restDouble } from "./rest-double";

const C = "11111111-1111-4111-8111-111111111111";
const [A, B] = ["aaaaaaaa-0000-4000-8000-000000000001", "bbbbbbbb-0000-4000-8000-000000000002"];
type Row = Record<string, unknown>;
type Read = (branchId: string | null) => Promise<string[]>;
const ids = (rows: { id: string }[]) => rows.map((r) => r.id);

let urls: string[] = [];
function given(tables: Record<string, Row[]>) {
  const d = restDouble(Object.fromEntries(Object.entries(tables).map(([t, rows]) => [t, rows.map((r) => ({ company_id: C, ...r }))])));
  db.client = d.client;
  urls = d.urls;
}
beforeEach(() => { urls = []; });

/** A document of each branch: `newer` ones of A come first, so a condition applied after a limit would lose B's. */
const both = (over: Row = {}): Row[] => [
  ...Array.from({ length: 5 }, (_, i) => ({ id: `a${i}`, branch_id: A, created_at: `2026-12-2${i}`, posted_at: `2026-12-2${i}`, ...over })),
  { id: "b1", branch_id: B, created_at: "2026-01-01", posted_at: "2026-01-01", ...over },
];
const ONE: { name: string; table: string; rows: Row; read: Read }[] = [
  { name: "sales invoices", table: "sales_invoices", rows: { status: "posted" }, read: async (b) => ids(await salesRepo.invoices(C, { branchId: b, limit: 3 })) },
  { name: "sales drafts", table: "sales_invoices", rows: { status: "draft" }, read: async (b) => ids(await salesRepo.invoices(C, { status: "draft", branchId: b, limit: 3 })) },
  { name: "sales returns", table: "sales_returns", rows: { status: "posted", original_invoice_id: null }, read: async (b) => ids(await salesRepo.returns(C, { branchId: b, limit: 3 })) },
  { name: "receipts", table: "vouchers", rows: { type: "receipt", party_type: "customer", status: "posted", cash_account_id: "x" }, read: async (b) => ids(await salesRepo.receipts(C, { branchId: b, limit: 3 })) },
  { name: "purchase invoices", table: "purchase_invoices", rows: { status: "posted" }, read: async (b) => ids(await purchasesRepo.invoices(C, { branchId: b, limit: 3 })) },
  { name: "purchase orders", table: "purchase_orders", rows: { status: "sent" }, read: async (b) => ids(await purchasesRepo.orders(C, { open: true, branchId: b, limit: 3 })) },
  { name: "purchase returns", table: "purchase_returns", rows: {}, read: async (b) => ids(await purchasesRepo.returns(C, { branchId: b, limit: 3 })) },
  { name: "supplier payments", table: "vouchers", rows: { type: "payment", party_type: "supplier", status: "posted" }, read: async (b) => ids(await purchasesRepo.payments(C, { branchId: b, limit: 3 })) },
  { name: "latest expenses", table: "vouchers", rows: { type: "expense", status: "posted" }, read: async (b) => ids(await accountingRepo.listVouchers(C, { types: ["expense"], branchId: b, limit: 3 })) },
];

describe("a list of documents of one branch each follows the shell's branch, in its query", () => {
  for (const l of ONE) {
    it(`${l.name}: B chosen = B's alone, though newer ones of A fill the limit`, async () => {
      given({ [l.table]: both(l.rows) });
      expect(await l.read(B)).toEqual(["b1"]);
    });
    it(`${l.name}: none chosen = the query of before, with no word of a branch`, async () => {
      given({ [l.table]: both(l.rows) });
      expect(await l.read(null)).toHaveLength(3);
      for (const u of urls) expect(u.replace(/select=[^&]*/, "")).not.toMatch(/branch/);
    });
  }
  it("cash boxes and warehouses: B's on their own pages, all of them where no branch is given", async () => {
    given({ cash_accounts: both(), warehouses: both({ kind: "normal" }) });
    expect(ids(await accountingRepo.listCashAccounts(C, B))).toEqual(["b1"]);
    expect(ids(await accountingRepo.listCashAccounts(C))).toHaveLength(6);
    expect(ids(await platformRepo.listWarehouses(C, B))).toEqual(["b1"]);
    expect(ids(await platformRepo.listWarehouses(C))).toHaveLength(6);
  });
});

describe("a record of two branches shows in each, once", () => {
  it("a transfer of stock: from B, to B, not between others", async () => {
    given({ stock_transfers: [
      { id: "from", source_branch_id: B, dest_branch_id: A }, { id: "to", source_branch_id: A, dest_branch_id: B },
      { id: "inside", source_branch_id: B, dest_branch_id: B }, { id: "other", source_branch_id: A, dest_branch_id: A }] });
    expect(ids(await stockRepo.transfers(C, { eitherBranchId: B, limit: 100 })).sort()).toEqual(["from", "inside", "to"]);
    expect(ids(await stockRepo.transfers(C, { limit: 100 }))).toHaveLength(4);
    expect(urls[1]).not.toMatch(/or=|branch_id=/);
  });
  it("a transfer between cash boxes: of the paying box's branch and of the receiving one's", async () => {
    given({ cash_accounts: [{ id: "boxA", branch_id: A }, { id: "boxB", branch_id: B }], vouchers: [
      { id: "out", type: "transfer", branch_id: B, to_cash_account_id: "boxA" }, { id: "in", type: "transfer", branch_id: A, to_cash_account_id: "boxB" },
      { id: "own", type: "receipt", branch_id: B, to_cash_account_id: null }, { id: "other", type: "receipt", branch_id: A, to_cash_account_id: null }] });
    expect(ids(await accountingRepo.listVouchers(C, { types: ["receipt", "transfer"], branchId: B, limit: 100 })).sort()).toEqual(["in", "out", "own"]);
  });
  it("a branch with no box yet: its vouchers are read all the same", async () => {
    given({ cash_accounts: [], vouchers: [{ id: "x", type: "transfer", branch_id: A, to_cash_account_id: null }] });
    expect(await accountingRepo.listVouchers(C, { types: ["transfer"], branchId: B, limit: 100 })).toEqual([]);
  });
  it("an opening stock document of several branches", async () => {
    given({ stock_openings: [{ id: "ab", branch_ids: [A, B] }, { id: "a", branch_ids: [A] }] });
    expect(ids(await stockRepo.openings(C, 20, B))).toEqual(["ab"]);
    expect(ids(await stockRepo.openings(C, 20))).toHaveLength(2);
  });
});

describe("journals: the header's branch or a line's", () => {
  const entry = (id: string, branch: string, lines: string[], over: Row = {}): Row => ({ id, branch_id: branch, status: "posted", source_type: "manual", entry_date: "2026-12-01", created_at: `2026-12-01T00:00:${id.slice(-2)}`, draft_lines: null, lines, ...over });
  function book(entries: Row[]) {
    given({
      journal_entries: entries,
      journal_lines: entries.flatMap((e) => (e.lines as string[]).map((b, i) => ({ entry_id: e.id, line_no: i + 1, branch_id: b, entry_date: e.entry_date, debit: 1, journal_entries: e }))),
    });
  }
  const list = async (b: string | null, limit = 100) => ids(await accountingRepo.listJournals(C, { limit, branchId: b }));
  it("an entry with lines in A and B shows in both, once; its lines need no inter-branch pair", async () => {
    book([entry("e01", A, [A, A, B, B]), entry("e02", A, [A, A]), entry("e03", B, [B, B])]);
    expect(await list(B)).toEqual(["e03", "e01"]);
    expect(await list(A)).toEqual(["e02", "e01"]);
  });
  it("a draft: by its header or by a line not posted yet", async () => {
    book([entry("e01", A, [], { status: "draft", draft_lines: [{ account_id: "x" }, { account_id: "y", branch_id: B }] }), entry("e02", A, [], { status: "draft", draft_lines: [{ account_id: "x" }] }), entry("e03", B, [], { status: "draft", draft_lines: [] })]);
    expect(await list(B)).toEqual(["e03", "e01"]);
  });
  it("the latest are the latest of the branch, whatever the others hold and however long an entry is", async () => {
    book([
      entry("e01", A, [B, A], { entry_date: "2026-10-01" }),
      ...Array.from({ length: 4 }, (_, i) => entry(`e1${i}`, A, [A], { entry_date: "2026-12-20" })),
      // one entry of 1,000+ lines of B fills the first page of lines; the older ones are still found
      entry("e20", B, Array.from({ length: 1000 }, () => B), { entry_date: "2026-12-10" }),
      entry("e21", A, [B], { entry_date: "2026-11-01" }),
    ]);
    expect(await list(B, 2)).toEqual(["e20", "e21"]);
    expect(await list(B, 3)).toEqual(["e20", "e21", "e01"]);
  });
  it("none chosen: one read of the entries, no branch in it", async () => {
    book([entry("e01", A, [A]), entry("e02", B, [B])]);
    expect(await list(null)).toHaveLength(2);
    expect(urls).toHaveLength(2); // the entries, the sums of their lines
    expect(urls[0].replace(/select=[^&]*/, "")).not.toMatch(/branch|or=/);
  });
});

describe("advances: the RPC's own filter", () => {
  const row = (over: Row): Row => ({ id: "x", employee_id: "e1", employee_name: "علي", ...over });
  const rpc = vi.fn();
  function answers(rows: Row[], employees: Row[]) {
    const d = restDouble({ employees: employees.map((e) => ({ company_id: C, ...e })) });
    urls = d.urls;
    rpc.mockReset().mockResolvedValue({ data: { rows }, error: null, status: 200 });
    db.client = { from: (t: string) => d.client.from(t), rpc };
  }
  it("B chosen: the advances paid in B; one whose employee has moved since keeps the name the reader may read", async () => {
    answers([row({}), row({ id: "y", employee_id: "e2", employee_name: null }), row({ id: "z", employee_id: "e3", employee_name: null })], [{ id: "e2", full_name: "حسن" }]);
    const res = await hrService.advances(C, { status: "active", branchId: B });
    expect(rpc).toHaveBeenCalledWith("report_advances", { p_company_id: C, p_filters: { status: "active", branch_ids: [B] } });
    expect(res.data!.rows.map((r) => r.employee_name)).toEqual(["علي", "حسن", null]); // e3 is not his to read
  });
  it("none chosen: the call of before, and no other read", async () => {
    answers([row({ employee_name: null })], []);
    await hrService.advances(C, { status: "settled", branchId: null });
    expect(rpc).toHaveBeenCalledWith("report_advances", { p_company_id: C, p_filters: { status: "settled" } });
    expect(urls).toEqual([]);
  });
});

describe("a record of no branch shows whatever is chosen", () => {
  it("a payroll run of every branch", async () => {
    given({ payroll_runs: [{ id: "all", branch_id: null, month: "2026-12-01" }, { id: "a", branch_id: A, month: "2026-12-01" }, { id: "b", branch_id: B, month: "2026-12-01" }] });
    expect(ids(await hrRepo.runs(C, { branchId: B })).sort()).toEqual(["all", "b"]);
    expect(ids(await hrRepo.runs(C))).toHaveLength(3);
  });
  it("a customer open to every branch; one limited to others is left out, the page and its Excel alike", async () => {
    const cust = (id: string, over: Row): Row => ({ id, code: id, name: id, is_active: true, is_cash_customer: false, all_branches: false, customer_branches: [], ...over });
    given({ customers: [
      ...Array.from({ length: 4 }, (_, i) => cust(`a${i}`, { customer_branches: [{ branch_id: A }] })), cust("open", { all_branches: true }),
      cust("two", { customer_branches: [{ branch_id: A }, { branch_id: B }] }), cust("z", { customer_branches: [{ branch_id: B }] })] });
    const page = await salesRepo.customerList(C, { branchId: B, limit: 2 });
    expect([ids(page.rows), page.more]).toEqual([["open", "two"], true]);
    // the row still names every branch he is open to
    expect(page.rows[1].branchIds).toEqual([A, B]);
    expect(ids((await salesRepo.customerListAll(C, { branchId: B })).rows)).toEqual(["open", "two", "z"]);
    expect(ids((await salesRepo.customerList(C, { branchId: B, q: "tw" })).rows)).toEqual(["two"]); // his search AND the branch
    expect(ids((await salesRepo.customerList(C, {})).rows)).toHaveLength(7);
    expect(urls.at(-1)).not.toMatch(/or=/);
  });
});
