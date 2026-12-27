import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
const svc = await import("../service");
const { invoiceSchema } = await import("../schemas");
// the inputs as the schemas produce them (absent optional keys); the builders only read what is there
const invoicePayload = (x: object) => svc.invoicePayload(x as Parameters<typeof svc.invoicePayload>[0]);
const orderPayload = (x: object) => svc.orderPayload(x as Parameters<typeof svc.orderPayload>[0]);
const paymentPayload = (x: object) => svc.paymentPayload(x as Parameters<typeof svc.paymentPayload>[0]);
const returnPayload = (x: object) => svc.returnPayload(x as Parameters<typeof svc.returnPayload>[0]);
const supplierPayload = (x: object) => svc.supplierPayload(x as Parameters<typeof svc.supplierPayload>[0]);

const line = { itemId: "11111111-1111-4111-8111-111111111111", unitId: "22222222-2222-4222-8222-222222222222", qty: "10", unitCost: "10" };
const base = { requestId: "33333333-3333-4333-8333-333333333333", warehouseId: "44444444-4444-4444-8444-444444444444", supplierId: "55555555-5555-4555-8555-555555555555", extraCosts: [], payments: [] };

describe("the purchase invoice payload (20270120000004 D)", () => {
  it("sends the discount typed as a percent as the fraction the RPC stores (carry 4)", () => {
    const p = invoicePayload({ ...base, lines: [{ ...line, discountPercent: "12.5" }, line] });
    expect(p.ok && (p.payload as { lines: Record<string, unknown>[] }).lines).toEqual([
      { item_id: line.itemId, unit_id: line.unitId, qty: 10, unit_cost: 10, discount: "0.125" },
      { item_id: line.itemId, unit_id: line.unitId, qty: 10, unit_cost: 10 },
    ]);
  });
  it("refuses a percent the column cannot hold with the server's own shape, on its line", () => {
    expect(invoicePayload({ ...base, lines: [line, { ...line, discountPercent: "100" }] })).toEqual({ ok: false, errors: [{ line: 2, field: "discount", code: "invalid" }] });
  });
  it("extra costs in pounds, the box only when paid in cash; payments and the rate override as numbers", () => {
    const p = invoicePayload({ ...base, exchangeRate: "2600", lines: [line],
      extraCosts: [{ amount: "26000", paidBy: "cash", cashAccountId: "66666666-6666-4666-8666-666666666666" }, { amount: "500", paidBy: "supplier", cashAccountId: "66666666-6666-4666-8666-666666666666" }],
      payments: [{ method: "bank", amount: "50", cashAccountId: "77777777-7777-4777-8777-777777777777", reference: "BK1" }] });
    const pl = (p.ok ? p.payload : {}) as Record<string, unknown>;
    expect(pl.exchange_rate).toBe(2600);
    expect(pl.extra_costs).toEqual([{ amount: 26000, paid_by: "cash", cash_account_id: "66666666-6666-4666-8666-666666666666" }, { amount: 500, paid_by: "supplier" }]);
    expect(pl.payments).toEqual([{ method: "bank", amount: 50, cash_account_id: "77777777-7777-4777-8777-777777777777", reference: "BK1" }]);
    expect(pl.request_id).toBe(base.requestId);
  });
  it("the due date (M2): a day is sent as it is, null = automatic again, absent = the draft keeps its own (not sent stays)", () => {
    const due = (x: object) => { const p = invoicePayload({ ...base, lines: [line], ...x }); return p.ok ? (p.payload as Record<string, unknown>) : null; };
    expect(due({ dueDate: "2027-01-05" })?.due_date).toBe("2027-01-05");
    expect(due({ dueDate: null })).toHaveProperty("due_date", null);
    expect(due({})).not.toHaveProperty("due_date");
  });
  it("the schema takes a day or null for the due date, nothing else", () => {
    const parse = (dueDate: unknown) => invoiceSchema.safeParse({ ...base, lines: [line], dueDate }).success;
    expect(parse("2027-01-05")).toBe(true);
    expect(parse(null)).toBe(true);
    expect(parse(undefined)).toBe(true);
    expect(parse("05/01/2027")).toBe(false);
    expect(parse(5)).toBe(false);
  });
});

describe("the other payloads", () => {
  it("a supplier: only the keys given, null clears", () => {
    expect(supplierPayload({ id: "x", phone: null, paymentTermsDays: 30 })).toEqual({ id: "x", phone: null, payment_terms_days: 30 });
  });
  it("a supplier: the M6 keys under the server's names, only those present (null clears)", () => {
    expect(supplierPayload({ id: "x", taxNumber: "300", commercialRegistration: null, contactName: "سامي", email: "a@example.com", bankName: "بنك",
      bankAccountNo: "123", iban: null })).toEqual({ id: "x", tax_number: "300", commercial_registration: null, contact_name: "سامي", email: "a@example.com",
      bank_name: "بنك", bank_account_no: "123", iban: null });
    expect(supplierPayload({ id: "x", name: "ن" })).toEqual({ id: "x", name: "ن" });
  });
  it("an order: a status-only change carries no lines", () => {
    expect(orderPayload({ id: "o", requestId: "r", status: "sent" })).toEqual({ id: "o", request_id: "r", status: "sent" });
    expect(orderPayload({ requestId: "r", warehouseId: "w", supplierId: "s", lines: [{ itemId: "i", unitId: "u", qty: "3", unitCost: undefined, note: undefined }] }))
      .toEqual({ request_id: "r", warehouse_id: "w", supplier_id: "s", lines: [{ item_id: "i", unit_id: "u", qty: 3 }] });
  });
  it("T013: a line names its warehouse exactly when the page did, null for the invoice's", () => {
    const p = invoicePayload({ ...base, lines: [{ ...line, warehouseId: null }, { ...line, warehouseId: "w2" }] });
    expect(p.ok && (p.payload as { lines: { warehouse_id: string | null }[] }).lines.map((l) => l.warehouse_id)).toEqual([null, "w2"]);
    const parsed = invoiceSchema.safeParse({ ...base, lines: [{ ...line, warehouseId: base.warehouseId }] });
    expect(parsed.success && parsed.data.lines[0].warehouseId).toBe(base.warehouseId);
  });
  it("T013: the body of a page older than the system reaches the server WITHOUT the key, so the server refuses to undo a draft of several warehouses (ref 44)", () => {
    // what invoiceBody() of 6d35decb sends for a saved draft: `undefined` where it has nothing to say, and no word of a line's warehouse
    const old = { id: "99999999-9999-4999-8999-999999999999", version: "2026-12-27T10:00:00+00:00", warehouseId: base.warehouseId, supplierId: base.supplierId, supplierInvoiceNo: undefined, supplierInvoiceDate: null, invoiceDate: undefined,
      dueDate: null, orderId: undefined, notes: undefined, lines: [{ itemId: line.itemId, unitId: line.unitId, qty: "10", unitCost: "100" }, { itemId: line.itemId, unitId: line.unitId, qty: "5", unitCost: "130", batchNo: "B1", expiryDate: "2031-01-31" }],
      extraCosts: [{ amount: "180", paidBy: "supplier" }], payments: [], requestId: base.requestId };
    const parsed = invoiceSchema.parse(old), p = svc.invoicePayload(parsed);
    const lines = p.ok ? (p.payload as { lines: object[] }).lines : [];
    expect(lines).toHaveLength(2);
    for (const l of lines) expect(l).not.toHaveProperty("warehouse_id");
    // and the page of today, whose every line says null or its own, is told apart from it after the schema
    const now = svc.invoicePayload(invoiceSchema.parse({ ...old, lines: old.lines.map((l) => ({ ...l, warehouseId: null })) }));
    expect(now.ok && (now.payload as { lines: object[] }).lines.every((l) => "warehouse_id" in l)).toBe(true);
  });
  it("T013: an old page's return without a warehouse stays without one: nothing is filled in for it", () => {
    expect(returnPayload({ kind: "goods", invoiceId: "i", lines: [{ originalLineId: "l", qty: "2" }] })).toEqual({ kind: "goods", invoice_id: "i", lines: [{ original_line_id: "l", qty: 2 }] });
  });
  it("T013: a return of an invoice's goods names the warehouse they leave", () => {
    expect(returnPayload({ kind: "goods", invoiceId: "i", warehouseId: "w2", lines: [{ originalLineId: "l", qty: "2" }] })).toEqual({ kind: "goods", invoice_id: "i", warehouse_id: "w2", lines: [{ original_line_id: "l", qty: 2 }] });
  });
  it("a return sends only the keys of its kind (a key of the other kind is refused not_allowed)", () => {
    expect(returnPayload({ kind: "goods", invoiceId: "i", supplierId: "s", lines: [{ originalLineId: "l", qty: "2" }] }))
      .toEqual({ kind: "goods", invoice_id: "i", lines: [{ original_line_id: "l", qty: 2 }] });
    expect(returnPayload({ kind: "price_credit", supplierId: "s", branchId: "b", amount: "100", lines: [{ originalLineId: "l", qty: "2" }] }))
      .toEqual({ kind: "price_credit", supplier_id: "s", branch_id: "b", amount: 100 });
  });
  it("a payment: absent allocations = the server's plan, [] = on account, named otherwise", () => {
    const p = { requestId: "r", supplierId: "s", cashAccountId: "c", amount: "900" };
    expect(paymentPayload(p)).toEqual({ request_id: "r", supplier_id: "s", cash_account_id: "c", amount: 900 });
    expect(paymentPayload({ ...p, allocations: [] })).toMatchObject({ allocations: [] });
    expect(paymentPayload({ ...p, confirmSurplus: "8000.00" })).toEqual({ request_id: "r", supplier_id: "s", cash_account_id: "c", amount: 900, confirm_surplus: 8000 });
    expect(paymentPayload({ ...p, discountEarned: "100", allocations: [{ documentType: "supplier_credit", documentId: "k", amount: "1000" }] }))
      .toMatchObject({ discount_earned: 100, allocations: [{ document_type: "supplier_credit", document_id: "k", amount: 1000 }] });
  });
});
