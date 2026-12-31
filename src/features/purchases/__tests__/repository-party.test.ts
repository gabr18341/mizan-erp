import { beforeEach, describe, expect, it, vi } from "vitest";

// M7 (20270121000007): a purchase document page shows its supplier as the document was issued (party_snapshot), and the supplier as he is
// now only when the document has none (a draft, a document of before M7). The order, the invoice, the return and the payment read alike.
type Result = { data: unknown; error: { code: string } | null };
const db = vi.hoisted(() => ({ tables: {} as Record<string, unknown[]> }));

function builder(table: string) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "neq", "in", "gte", "order", "limit"]) b[m] = () => b;
  b.maybeSingle = () => Promise.resolve({ data: (db.tables[table] ?? [])[0] ?? null, error: null });
  b.then = (ok: (r: Result) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve({ data: db.tables[table] ?? [], error: null }).then(ok, bad);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { purchasesRepo } from "../repository";

const C = "22222222-2222-4222-8222-222222222222";
const SUPPLIER = { id: "s1", name: "مورد الخرطوم الجديد", phone: "0911", is_active: true, payment_terms_days: 30, tax_number: "999", commercial_registration: null };
const SNAP = { v: 1, kind: "supplier", code: "S-1", name: "مورد الخرطوم", tax_number: "300-444", commercial_registration: "CR-S1", contact_name: null,
  phone: "0911", email: null, address: null };
const voucher = (over: Record<string, unknown> = {}) => ({
  id: "v1", number: "PAY-1", status: "posted", party_id: "s1", voucher_date: "2026-12-10", currency: "SDG", amount: 400, discount_amount: 0, reference: null,
  attachment_path: null, notes: null, exchange_rate: null, cash_account_id: "box", party_snapshot: SNAP, ...over,
});
const order = (over: Record<string, unknown> = {}) => ({
  id: "o1", number: "PO-1", status: "sent", source: "manual", supplier_id: "s1", order_date: "2026-12-10", expected_date: null, currency: "SDG",
  warehouse_id: "w", branch_id: "b", notes: null, close_reason: null, party_snapshot: SNAP, ...over,
});

beforeEach(() => { db.tables = { suppliers: [SUPPLIER], cash_accounts: [{ name: "الخزينة" }], voucher_allocations: [], warehouses: [] }; });

describe("purchase documents show the supplier as issued", () => {
  it("a payment: the snapshot's name, tax number and registration, not the supplier's live data", async () => {
    db.tables.vouchers = [voucher()];
    const p = await purchasesRepo.payment(C, "v1");
    expect(p).toMatchObject({ supplierName: "مورد الخرطوم", partyIdentity: { taxNumber: "300-444", commercialRegistration: "CR-S1" } });
  });

  it("a payment without a snapshot (before M7): the supplier as he is now", async () => {
    db.tables.vouchers = [voucher({ party_snapshot: null })];
    const p = await purchasesRepo.payment(C, "v1");
    expect(p).toMatchObject({ supplierName: "مورد الخرطوم الجديد", partyIdentity: { taxNumber: "999", commercialRegistration: null } });
  });

  it("an order: the snapshot first; a draft (none) shows the supplier now", async () => {
    db.tables.purchase_orders = [order()];
    db.tables.purchase_order_lines = [];
    expect(await purchasesRepo.order(C, "o1")).toMatchObject({ supplierName: "مورد الخرطوم", partyIdentity: { taxNumber: "300-444" } });
    db.tables.purchase_orders = [order({ status: "draft", party_snapshot: null })];
    expect(await purchasesRepo.order(C, "o1")).toMatchObject({ supplierName: "مورد الخرطوم الجديد", partyIdentity: { taxNumber: "999", commercialRegistration: null } });
  });

  it("an unreadable supplier and no snapshot: an empty name and no numbers, never a throw", async () => {
    db.tables.suppliers = [];
    db.tables.vouchers = [voucher({ party_snapshot: null })];
    expect(await purchasesRepo.payment(C, "v1")).toMatchObject({ supplierName: "", partyIdentity: { taxNumber: null, commercialRegistration: null } });
  });
});

describe("an order whose items an invoice names (T013)", () => {
  it("says so, and an order nobody invoiced does not: «عدّل الأمر» is offered on it alone", async () => {
    db.tables.purchase_orders = [order()];
    db.tables.purchase_order_lines = [{ id: "l1", item_id: "i", unit_id: "u", line_no: 1, qty: 1, unit_cost: 1, received_qty: 0 }];
    db.tables.purchase_invoice_lines = [];
    expect(await purchasesRepo.order(C, "o1")).toMatchObject({ invoiced: false });
    db.tables.purchase_invoice_lines = [{ id: "p1", purchase_invoices: { status: "draft" } }];
    expect(await purchasesRepo.order(C, "o1")).toMatchObject({ invoiced: true });
  });
});
