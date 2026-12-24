import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/anon", async () => (await import("./paper")).mocks.supabase);
vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("next/server", async (real) => ({ ...(await real<object>()), connection: async () => {} }));
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import PurchaseInvoicePage from "@/app/(app)/[companyId]/purchases/invoices/[id]/page";
import SharePage from "@/app/share/[token]/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, paperOf, reset, route } from "./paper";

// T009 C: the customer's order number on the paper and the link of a sales invoice and a quote, the date on the supplier's own invoice on the purchase
// invoice's paper. A document without the field prints as before.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const company = { name: "الاسم التجاري", legal_name: null, name_en: null, tax_number: null, commercial_registration: null, address: null, city: null, country: null, phone: null, email: null };
const PO = /رقم أمر شراء العميل|PO number/;

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) };
});

describe("the customer's order number", () => {
  const shared = async (type: "sales_invoice" | "sales_quote", po: object) => {
    db.rpc.public_document_view = { type, company, branch: null, customer: { name: "عميل" }, payments: [],
      document: { number: "N-1", date: "2026-12-05", due_date: null, valid_until: null, expired: false, status: type === "sales_quote" ? "sent" : "posted", currency: "SDG", subtotal: 25, discount_total: 0, tax_total: 0, total: 25,
        paid_amount: 25, balance_due: 0, open_amount: 0, change_amount: 0, notes: null, ...po },
      lines: [{ line_no: 1, item_name_ar: "سكر", item_name_en: null, unit_name_ar: "كيس", unit_name_en: null, qty: 1, unit_price: 25, discount: 0, tax_amount: 0, line_total: 25 }] };
    return paperOf(await route(SharePage, { token: "t" }));
  };
  it.each(["sales_invoice", "sales_quote"] as const)("a %s: beside its name in the document's box, once", async (type) => {
    const p = await shared(type, { customer_po_number: "PO-7731" });
    expect(p.boxes[0]).toContain("رقم أمر شراء العميل: PO-7731");
    expect(JSON.stringify(p).match(/PO-7731/g)).toHaveLength(1);
  });
  it.each(["sales_invoice", "sales_quote"] as const)("a %s without one: no line", async (type) => {
    expect(JSON.stringify(await shared(type, {}))).not.toMatch(PO);
  });
});

describe("the supplier's invoice date", () => {
  const purchase = async (over: object) => {
    db.tables = { companies: [{ id: C, ...company, logo_path: null, timezone: "Africa/Khartoum" }], warehouses: [{ id: "w1", code: "W1", name_ar: "المخزن", branch_id: sampleShell.branches[0].id, is_active: true }],
      branches: [], company_members: [], batches: [], suppliers: [{ id: "s1", name: "المورد", is_active: true, payment_terms_days: 30 }], document_attachments: [],
      purchase_invoices: [{ id: D, number: "PI-9", status: "posted", supplier_id: "s1", supplier_invoice_no: null, supplier_invoice_date: null, invoice_date: "2026-12-20", due_date: "2027-01-19", currency: "SDG", exchange_rate: 1,
        subtotal: 10, discount_total: 0, tax_total: 0, total: 10, balance_due: 10, paid_amount: 0, extra_costs_total: 0, supplier_extra_amount: 0, total_base: 10, warehouse_id: "w1", branch_id: sampleShell.branches[0].id, order_id: null, notes: null,
        draft_payments: null, party_snapshot: null, cancel_reason: null, created_at: "2026-12-20T08:00:00Z", created_by: null, ...over }],
      purchase_invoice_lines: [], purchase_invoice_extra_costs: [], document_payments: [] };
    db.rpc.report_ap_aging = { branch_scoped: false, truncated: false, rows: [] };
    return paperOf(await route(PurchaseInvoicePage, { companyId: C, id: D }));
  };
  it("its own line, beside the day of recording and the due date", async () => {
    const box = (await purchase({ supplier_invoice_date: "2026-12-02", due_date: "2027-01-01" })).boxes[0];
    expect(box).toEqual(expect.arrayContaining(["تاريخ الفاتورة: 20/12/2026", "تاريخ الاستحقاق: 01/01/2027", "تاريخ فاتورة المورد: 02/12/2026"]));
  });
  it("none: no line", async () => {
    expect(JSON.stringify(await purchase({}))).not.toContain("تاريخ فاتورة المورد");
  });
});
