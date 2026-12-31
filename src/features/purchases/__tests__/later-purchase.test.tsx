import { NextIntlClientProvider, createTranslator } from "next-intl";
import type { ComponentProps } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { errorMessage } from "@/lib/actions/error-message";
import { fail } from "@/lib/actions/result";
import { documentPlace } from "@/lib/branch/document-default";
import { loose } from "@/lib/export/route";
import type { OrderDetail, PurchaseInvoiceDetail, PurchaseInvoiceRow, StoredPurchase, SupplierRow } from "@/types/purchases";
import { PurchaseInvoiceForm } from "../components/PurchaseInvoiceForm";
import { ReceiptModeFields } from "../components/InvoiceFullParts";
import { purchaseErrorsOf } from "../components/purchase-errors";
import { purchaseInvoicesTable } from "../export";
import { receiptWord } from "../purchase-model";

vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
const { invoicePayload, samePurchase } = await import("../service");
const { invoiceSchema } = await import("../schemas");

// T013: a purchase received later says so itself; an older page says nothing, and nothing is filled in for it.
const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
/** What the form of main a96867b8 sends (T013-1): the lines' warehouses, and no word of the receipt. */
const oldPage = { requestId: U(1), warehouseId: U(2), supplierId: U(3), dueDate: null, supplierInvoiceDate: null, lines: [{ itemId: U(4), unitId: U(5), qty: "10", unitCost: "5", warehouseId: null }], extraCosts: [], payments: [] };
const sent = (body: object) => { const p = invoicePayload(invoiceSchema.parse(body)); if (!p.ok) throw new Error("refused"); return p.payload as Record<string, unknown>; };

describe("the payload", () => {
  it("an older page's body reaches the server without the two keys: that is how the server knows it", () => {
    const p = sent(oldPage);
    expect(p).not.toHaveProperty("receipt_mode");
    expect(p).not.toHaveProperty("expected_arrival_date");
  });
  it("this page's says how it is received, and when it is awaited, as said", () => {
    expect(sent({ ...oldPage, receiptMode: "immediate", expectedArrivalDate: null })).toMatchObject({ receipt_mode: "immediate", expected_arrival_date: null });
    expect(sent({ ...oldPage, receiptMode: "later", expectedArrivalDate: "2027-02-01" })).toMatchObject({ receipt_mode: "later", expected_arrival_date: "2027-02-01" });
    expect(invoiceSchema.safeParse({ ...oldPage, receiptMode: "soon" }).success).toBe(false);
    expect(invoiceSchema.safeParse({ ...oldPage, receiptMode: "later", expectedArrivalDate: "01/02/2027" }).success).toBe(false);
  });
});

describe("a lost answer: is the stored invoice the one on the form?", () => {
  const stored = { status: "posted", number: "PUR-1", mine: true, warehouseId: U(2), supplierId: U(3), supplierInvoiceNo: null, invoiceDate: "2027-01-05", dueDate: null, exchangeRate: null, orderId: null, notes: null, currency: "SDG",
    auto: { date: "2027-01-05", dueDate: null, rate: null, extraBox: null }, extraCosts: [], payments: [],
    lines: [{ itemId: U(4), unitId: U(5), qty: 10, unitCost: 5, discount: 0, taxId: null, batchNo: null, expiryDate: null, orderLineId: null, warehouseId: null }] } satisfies StoredPurchase;
  const same = (body: object, s: Partial<StoredPurchase>) => samePurchase(invoiceSchema.parse({ ...oldPage, ...body }), { ...stored, ...s });
  it("later and immediate are never the same, whichever page asks; nor two arrival dates", () => {
    expect(same({ receiptMode: "later", expectedArrivalDate: null }, { receiptMode: "later" })).toBe(true);
    expect(same({ receiptMode: "immediate", expectedArrivalDate: null }, { receiptMode: "later" })).toBe(false);
    expect(same({ receiptMode: "later", expectedArrivalDate: null }, { receiptMode: "immediate" })).toBe(false);
    expect(same({}, { receiptMode: "later" })).toBe(false);
    expect(same({}, { receiptMode: "immediate" })).toBe(true);
    expect(same({ receiptMode: "later", expectedArrivalDate: "2027-02-01" }, { receiptMode: "later", expectedArrivalDate: "2027-02-02" })).toBe(false);
  });
});

const tr = (l: "ar" | "en", namespace: "purchases.errors" | "errors") => createTranslator({ locale: l, messages: (l === "ar" ? ar : en) as typeof ar, namespace }) as unknown as ErrorsTranslator;
const errors = (l: "ar" | "en", e: object) => purchaseErrorsOf(tr(l, "purchases.errors"), tr(l, "errors"), fail("VALIDATION_FAILED", { errors: [e] }));

describe("the refusals", () => {
  it("each reason has its own sentence, with the documents; without one (an older page's word) it says to refresh", () => {
    for (const l of ["ar", "en"] as const) {
      const plain = errors(l, { field: "lines", code: "stale" }).form;
      const said = [{ reason: "has_receipts", numbers: ["GRN-1", "GRN-2"] }, { reason: "later_invoice" }, { reason: "has_invoices", numbers: ["PUR-7"], draft: false }, { reason: "has_invoices", numbers: ["PUR-7"], draft: true }]
        .map((x) => errors(l, { field: "lines", code: "stale", ...x }).form);
      expect(new Set([...said, plain]).size).toBe(5);
      expect(said[0]).toContain("GRN-1, GRN-2");
      expect(said[3]).toContain("PUR-7");
      for (const s of said) expect(s).not.toMatch(/[{}]|purchases\./);
    }
    expect(errors("ar", { field: "lines", code: "stale", reason: "a_reason_of_tomorrow" }).form).toBe(errors("ar", { field: "lines", code: "stale" }).form);
  });
  it("the batch of a later line, the mode and the arrival date; and an older server's «unknown»", () => {
    expect(purchaseErrorsOf(tr("ar", "purchases.errors"), tr("ar", "errors"), fail("VALIDATION_FAILED", { errors: [{ line: 2, field: "batch_no", code: "chosen_at_receipt" }] })).lines[2]).toBe("رقم التشغيلة يُكتب عند الاستلام.");
    for (const [field, code] of [["receipt_mode", "invalid"], ["receipt_mode", "unknown"], ["expected_arrival_date", "invalid"], ["expected_arrival_date", "later_only"]]) for (const l of ["ar", "en"] as const) expect(tr(l, "purchases.errors").has(`${field}.${code}`)).toBe(true);
  });
  it("goods on the way keep the item, its units, the warehouse and the branch as they are, and the refusal names the invoices", () => {
    for (const [field, reason] of [["is_active", "open_documents"], ["base_unit_id", "open_documents"], ["track_batches", "open_documents"], ["kind", "open_documents"], ["is_weighed", "open_documents"], ["allows_fractions", "fractions_in_use"]]) {
      for (const l of ["ar", "en"] as const) expect(errorMessage(tr(l, "errors"), fail("IN_USE", { field, reason, kind: "purchase_open", documents: ["PUR-3"], balances: 0 })), field).toMatch(/PUR-3.*(استلمها أو أغلقها بمطالبة أولاً|receive them first, or close them with a claim)/);
    }
  });
});

const wh = (id: string, name: string) => ({ id, code: id, name, branchId: "b", isDefaultSales: id === "w1" });
const branches = [{ id: "b", code: "B", isActive: true, createdAt: "2026-12-01T09:00:00Z", nameAr: "الرئيسي" }];
const suppliers = [{ id: "s1", code: "S1", name: "مورد", currency: "SDG", isActive: true, paymentTermsDays: null }] as unknown as SupplierRow[];
const line = { id: "l1", lineNo: 1, itemId: "i1", itemCode: "C1", itemName: "دواء", unitId: "u", unitName: "حبة", qty: 10, factor: 1, baseQty: 10, unitCost: 5, discount: 0, taxId: null, batchNo: null, expiryDate: null, orderLineId: null, trackBatches: true, warehouseId: "w1", warehouseName: "المعرض" };
const draft = (receiptMode: string) => ({ id: "d", number: null, status: "draft", receiptMode, warehouseId: "w1", warehouseName: "المعرض", branchId: "b", supplierId: "s1", currency: "SDG", lines: [line], extraCosts: [], draftPayments: [], returnedBase: {} }) as unknown as PurchaseInvoiceDetail;
const html = (el: React.ReactElement) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">{el}</NextIntlClientProvider>);
const form = (p: Partial<ComponentProps<typeof PurchaseInvoiceForm>>) => html(<PurchaseInvoiceForm companyId="c1" mode="full" suppliers={suppliers} warehouses={[wh("w1", "المعرض")]} defaultWarehouseId="w1" place={documentPlace(branches, null, "ar")} boxes={[]} taxes={[]}
  usdRate={null} today="2026-12-27" can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} {...p} />);

describe("the form", () => {
  it("a later draft asks for no batch (it is written on receipt); an immediate one does", () => {
    expect(form({ draft: draft("later") })).toContain("رقم التشغيلة وتاريخ انتهائها يُكتبان عند الاستلام.");
    expect(form({ draft: draft("later") })).not.toContain("تشغيلة دواء");
    expect(form({ draft: draft("immediate") })).toContain("تشغيلة دواء");
  });
  it("its arrival is asked for only once it is chosen; nothing is put off to a later update any more", () => {
    const parts = (later: boolean) => html(<ReceiptModeFields later={later} arrival="" errors={{}} onChange={() => {}} />);
    for (const later of [false, true]) expect(parts(later)).not.toContain("التحديث القادم");
    expect(parts(false)).not.toContain("الوصول المتوقع");
    expect(parts(true)).toContain("الوصول المتوقع");
  });
  it("the quick form leads to the full one, and asks nothing", () => {
    expect(form({ mode: "quick" })).toContain("تستلمها لاحقًا؟ استعمل الفاتورة الكاملة");
    expect(form({ mode: "quick" })).not.toContain("استلام لاحق");
  });
  it("an order brings only what no posted purchase brings: not the received, nor what is on the way", () => {
    const ol = (id: string, name: string, receivedQty: number, inTransitQty: number) => ({ ...line, id, itemName: name, itemCode: id, qty: 100, receivedQty, inTransitQty, trackBatches: false });
    const h = form({ order: { id: "o", number: "PO-1", supplierId: "s1", warehouseId: "w1", lines: [ol("A", "سكر", 20, 30), ol("B", "أرز", 40, 60)] } as unknown as OrderDetail });
    expect(h).toContain('data-testid="pline-A"');
    expect(h).toContain('value="50"');
    expect(h).not.toContain('data-testid="pline-B"');
  });
});

describe("how far it has come", () => {
  const s = (status: "none" | "partial" | "done", received: number, short = 0) => ({ status, ordered: 100, received, short });
  it("the five words", () => {
    expect([s("none", 0), s("partial", 40), s("done", 100), s("done", 95, 5), s("done", 0, 100)].map(receiptWord)).toEqual(["none", "partial", "done", "short", "closed"]);
  });
  it("the Excel list says it in a column of its own, only when an invoice of it is received later", () => {
    const row = { number: "PUR-1", status: "posted", supplierName: "م", currency: "SDG", total: 5, invoiceDate: "2026-12-27", createdAt: "2026-12-27", dueDate: null, supplierTermsDays: null } as unknown as PurchaseInvoiceRow;
    const t = (namespace: string) => loose(createTranslator({ locale: "ar", messages: ar, namespace: namespace as "purchases.status" }) as never);
    const table = (rows: PurchaseInvoiceRow[]) => purchaseInvoicesTable(rows, { invoices: t("purchases.invoices"), status: t("purchases.status"), exports: t("exports"), receipt: t("purchases.receipt.state") }, "2026-12-27");
    expect(table([row]).header).toHaveLength(9);
    const later = table([row, { ...row, receipt: s("partial", 40) }]);
    expect(later.header).toHaveLength(10);
    expect(later.rows.map((r) => r[9])).toEqual(["", "استُلمت جزئيًا (40 من 100)"]);
  });
});
