import { describe, expect, it } from "vitest";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { loose } from "@/lib/export/route";
import type { PurchaseInvoiceRow, StoredPurchase } from "@/types/purchases";
import { purchaseInvoicesTable } from "../export";
import { autoAllocations, autoDueDate, dueDateProblem, dueFrom, invoiceDueShown, supplierDateProblem } from "../purchase-model";
import type { ApItem } from "../purchase-model";
import { invoiceSchema } from "../schemas";
import type { PurchaseInvoiceInput } from "../schemas";
import { invoicePayload, samePurchase } from "../service";

// T009 C (20270123000021): the date on the supplier's own invoice moves the due date only.
const T = "2026-12-20";
describe("what the form counts, as the server does", () => {
  it("the terms count from the supplier's date when there is one, else from the day of recording; no terms: that day", () => {
    expect(autoDueDate(dueFrom("2026-12-01", "2026-12-15"), T, 30)).toBe("2026-12-31");
    expect(autoDueDate(dueFrom("", "2026-12-15"), T, 30)).toBe("2027-01-14");
    expect(autoDueDate(dueFrom("2026-12-01", ""), T, null)).toBe("2026-12-01");
    expect(autoDueDate(dueFrom("", ""), T, 30)).toBe("2027-01-19");
  });
  it("its limits: a real day, not after today, at most ten years before the recording; after the recording is fine", () => {
    expect(supplierDateProblem("", "2026-12-15", T)).toBeNull();
    expect(supplierDateProblem(T, "2026-12-15", T)).toBeNull();
    expect(supplierDateProblem("2026-12-21", "", T)).toBe("future");
    expect(supplierDateProblem("2026-02-30", "", T)).toBe("invalid");
    expect(supplierDateProblem("2016-12-22", "", T)).toBeNull();
    expect(supplierDateProblem("2016-12-21", "", T)).toBe("tooOld");
  });
  it("a chosen due date is judged against the supplier's date: a debt overdue already on the day of recording is written as it is", () => {
    const chosen = { dueDate: "2026-12-10", touched: true };
    expect(dueDateProblem(chosen, dueFrom("2026-12-01", "2026-12-15"), T)).toBeNull();
    expect(dueDateProblem(chosen, dueFrom("", "2026-12-15"), T)).toBe("before");
    expect(dueDateProblem(chosen, dueFrom("2026-12-11", "2026-12-01"), T)).toBe("before");
  });
  it("a saved draft shows it; a posted invoice shows what was stored", () => {
    const d = { status: "draft" as const, number: null, dueDate: null, invoiceDate: "2026-12-15", supplierInvoiceDate: "2026-12-01" };
    expect(invoiceDueShown(d, 30, T)).toEqual({ date: "2026-12-31", auto: true });
    expect(invoiceDueShown({ ...d, supplierInvoiceDate: null }, 30, T)).toEqual({ date: "2027-01-14", auto: true });
    expect(invoiceDueShown({ ...d, status: "posted", number: "P", dueDate: "2027-01-05" }, 30, T)).toEqual({ date: "2027-01-05", auto: false });
  });
  it("posted without terms: nothing stored, due on the supplier's date whatever his terms became; without the date as before", () => {
    const p = { status: "posted" as const, number: "P", dueDate: null, invoiceDate: "2026-12-15", supplierInvoiceDate: "2026-12-01", knownDueDate: "2026-12-01" };
    for (const terms of [null, 30]) expect(invoiceDueShown(p, terms, T)).toEqual({ date: "2026-12-01", auto: false });
    expect(invoiceDueShown({ ...p, supplierInvoiceDate: null, knownDueDate: null }, null, T).date).toBe("2026-12-15");
    expect(invoiceDueShown({ ...p, supplierInvoiceDate: null, knownDueDate: null }, 30, T).date).toBe("2027-01-14");
  });
  it("a payment's plan takes the debts in the server's order (due_date), not by the day shown", () => {
    const debt = (id: string, doc_date: string, effective_due_date?: string) => ({ kind: "invoice", invoice_id: id, credit_id: null, number: id, currency: "SDG", doc_date, due_date: null, effective_due_date, owed: 100, open: 100 }) as ApItem;
    const list = [debt("D", "2026-12-20", "2026-10-13"), debt("C", "2026-12-17", "2026-12-12"), debt("B", "2026-12-02"), debt("A", "2026-11-02")];
    expect(autoAllocations(list, "240", "10")!.allocations.map((a) => [a.documentId, a.amount])).toEqual([["A", "100.00"], ["B", "100.00"], ["C", "50.00"]]);
  });
});

const U = (n: number) => `0b0e7a10-0000-4000-8000-${String(n).padStart(12, "0")}`;
const input = (over: object = {}): PurchaseInvoiceInput => invoiceSchema.parse({ requestId: U(1), warehouseId: U(2), supplierId: U(3), dueDate: null, lines: [{ itemId: U(4), unitId: U(5), qty: "1", unitCost: "5" }], ...over });
describe("what is sent, and a lost answer", () => {
  it("a day, null to clear it, and no key from a form that does not show it", () => {
    const sent = (o: object) => { const r = invoicePayload(input(o)); return r.ok ? r.payload as Record<string, unknown> : {}; };
    expect(sent({ supplierInvoiceDate: "2026-12-01" }).supplier_invoice_date).toBe("2026-12-01");
    expect(sent({ supplierInvoiceDate: null }).supplier_invoice_date).toBeNull();
    expect(sent({})).not.toHaveProperty("supplier_invoice_date");
    expect(invoiceSchema.safeParse({ ...input(), supplierInvoiceDate: "1/12/2026" }).success).toBe(false);
  });
  it("the invoice an earlier press recorded is the one on the screen only with the same date", () => {
    const p: StoredPurchase = { status: "posted", number: "P", mine: true, warehouseId: U(2), supplierId: U(3), supplierInvoiceNo: null, supplierInvoiceDate: "2026-12-01", invoiceDate: T, dueDate: "2026-12-31", exchangeRate: 1, orderId: null, notes: null,
      currency: "SDG", auto: { date: T, dueDate: "2026-12-31", rate: null, extraBox: null }, lines: [{ itemId: U(4), unitId: U(5), qty: 1, unitCost: 5, discount: 0, taxId: null, batchNo: null, expiryDate: null, orderLineId: null, warehouseId: null }], extraCosts: [], payments: [] };
    expect(samePurchase(input({ supplierInvoiceDate: "2026-12-01" }), p)).toBe(true);
    expect(samePurchase(input({ supplierInvoiceDate: "2026-12-02" }), p)).toBe(false);
    expect(samePurchase(input({ supplierInvoiceDate: null }), p)).toBe(false);
    expect(samePurchase(input(), p)).toBe(true);
  });
});

it("the file of the list: the supplier's date in its own column, the due date as the page shows it", () => {
  const w = (ns: string) => loose(createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) as never);
  const r: PurchaseInvoiceRow = { id: "1", number: "PUR-1", status: "posted", supplierId: "s", supplierName: "المورد", supplierInvoiceNo: "0077", supplierInvoiceDate: "2026-12-01", invoiceDate: "2026-12-15", dueDate: "2026-12-31",
    currency: "SDG", total: 50, balanceDue: 50, createdAt: "2026-12-15T09:00:00Z", supplierTermsDays: 30 };
  const t = purchaseInvoicesTable([r, { ...r, status: "draft", number: null, supplierInvoiceDate: null, dueDate: null }], { invoices: w("purchases.invoices"), status: w("purchases.status"), exports: w("exports") }, T);
  expect(t.header.slice(0, 4)).toEqual(["الرقم", "التاريخ", "تاريخ فاتورة المورد", "الاستحقاق"]);
  const none = purchaseInvoicesTable([{ ...r, dueDate: null, knownDueDate: "2026-12-01", supplierTermsDays: null }], { invoices: w("purchases.invoices"), status: w("purchases.status"), exports: w("exports") }, T);
  expect(none.rows[0][3]).toBe("2026-12-01"); // no terms: due on the supplier's date, as the page and the aging
  expect(t.rows.map((x) => x.slice(0, 6))).toEqual([[{ text: "PUR-1" }, "2026-12-15", "2026-12-01", "2026-12-31", "المورد", { text: "0077" }], [{ text: "" }, "2026-12-15", "", "2027-01-14", "المورد", { text: "0077" }]]);
});

it("every refusal of the date has its words in both languages", () => {
  for (const m of [ar, en]) for (const code of ["invalid", "future", "too_old"] as const) expect(m.purchases.errors.supplier_invoice_date[code]).toBeTruthy();
});
