import { beforeEach, describe, expect, it, vi } from "vitest";

// M7 (20270121000007): a sales document page shows its customer as the document was issued (party_snapshot), and the customer as he is now
// only when the document has none (a draft, a document of before M7). Never his national ID (not in the snapshot, not read live).
type Result = { data: unknown; error: { code: string } | null };
const db = vi.hoisted(() => ({ tables: {} as Record<string, unknown[]>, selects: [] as { table: string; cols: string }[] }));

function builder(table: string) {
  const b: Record<string, unknown> = {};
  for (const m of ["eq", "neq", "in", "gte", "order", "limit"]) b[m] = () => b;
  b.select = (cols: string) => { db.selects.push({ table, cols }); return b; };
  b.maybeSingle = () => Promise.resolve({ data: (db.tables[table] ?? [])[0] ?? null, error: null });
  b.then = (ok: (r: Result) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve({ data: db.tables[table] ?? [], error: null }).then(ok, bad);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { salesRepo } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const LIVE = { name: "شركة النيل الجديدة", phone: "0912", is_cash_customer: false, tax_number: "999", commercial_registration: null };
const SNAP = { v: 1, kind: "customer", code: "C-1", name: "شركة النيل", customer_type: "company", tax_number: "300-111", commercial_registration: "CR-77",
  contact_name: null, phone: "0912", email: null, address: null, is_cash_customer: false };
const ret = (over: Record<string, unknown> = {}) => ({
  id: "r1", number: "RET-1", return_date: "2026-12-10", status: "posted", customer_id: "c1", currency: "SDG", total: 100, subtotal: 100, discount_total: 0,
  tax_total: 0, cash_refund: 0, balance_credit: 100, notes: null, original_invoice_id: null, party_snapshot: SNAP, customers: LIVE, ...over,
});

beforeEach(() => { db.tables = { sales_return_lines: [], document_payments: [] }; db.selects = []; });

describe("sales documents show the customer as issued", () => {
  it("a return: the snapshot's name, tax number and registration, not the customer's live data", async () => {
    db.tables.sales_returns = [ret()];
    expect(await salesRepo.returnDoc(C, "r1")).toMatchObject({ customerName: "شركة النيل", customerPhone: "0912",
      partyIdentity: { taxNumber: "300-111", commercialRegistration: "CR-77" } });
  });

  it("T009: what is sent on WhatsApp goes to his WhatsApp number, and to his phone when he has none", async () => {
    db.tables.sales_returns = [ret({ customers: { ...LIVE, whatsapp: "0999" } })];
    expect(await salesRepo.returnDoc(C, "r1")).toMatchObject({ customerPhone: "0999", customerPhoneIs: "whatsapp" });
    db.tables.sales_returns = [ret({ customers: { ...LIVE, whatsapp: null } })];
    const doc = await salesRepo.returnDoc(C, "r1");
    expect(doc).toMatchObject({ customerPhone: "0912" });
    expect(doc).not.toHaveProperty("customerPhoneIs");
  });

  it("a return without a snapshot: the customer as he is now", async () => {
    db.tables.sales_returns = [ret({ party_snapshot: null })];
    expect(await salesRepo.returnDoc(C, "r1")).toMatchObject({ customerName: "شركة النيل الجديدة", partyIdentity: { taxNumber: "999", commercialRegistration: null } });
  });

  it("reads the snapshot and the two live numbers, never the national ID", async () => {
    db.tables.sales_returns = [ret()];
    await salesRepo.returnDoc(C, "r1");
    const cols = db.selects.find((s) => s.table === "sales_returns")!.cols;
    expect(cols).toContain("party_snapshot");
    expect(cols).toContain("tax_number");
    expect(cols).not.toContain("national_id");
  });
});
