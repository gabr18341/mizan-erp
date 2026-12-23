import { describe, expect, it } from "vitest";
import { sampleShared } from "../../print-sample";
import { samplePurchaseInvoice, samplePurchaseReturn, sampleSupplierPayment } from "../office-sample";
import type { SharedInvoice, SharedPayslip, SharedReceipt, SharedStatement } from "@/types/share";

// The preview is what the owner is shown: a sample whose figures do not add up reads as a wrong paper.
const cents = (v: number) => Math.round(v * 100);
const sum = (xs: number[]) => xs.reduce((s, x) => s + cents(x), 0);
type Doc = { subtotal: number; discount_total: number; tax_total: number; total: number };

describe("the samples of /design/print add up", () => {
  it.each(["invoice", "invoice-usd", "quote", "return"])("%s: lines, tax and total", (key) => {
    const s = sampleShared[key] as SharedInvoice;
    const d = s.document as Doc;
    expect(sum(s.lines.map((l) => l.line_total)), "the lines").toBe(cents(d.total));
    expect(cents(d.subtotal) - cents(d.discount_total) + cents(d.tax_total), "subtotal - discount + tax").toBe(cents(d.total));
    expect(sum(s.lines.map((l) => l.tax_amount))).toBe(cents(d.tax_total));
    expect(sum(s.lines.map((l) => l.discount))).toBe(cents(d.discount_total));
  });
  it("what is paid and left, a receipt, a payslip, a statement", () => {
    for (const key of ["invoice", "invoice-usd"]) {
      const d = (sampleShared[key] as SharedInvoice).document;
      expect(cents(d.paid_amount) + cents(d.balance_due), key).toBe(cents(d.total));
    }
    const r = sampleShared.receipt as SharedReceipt;
    expect(sum([...r.allocations, ...(r.debit_allocations ?? [])].map((a) => a.amount)) + cents(r.on_account ?? 0)).toBe(cents(r.document.amount));
    const p = (sampleShared.payslip as SharedPayslip).document;
    expect(p.basic + p.overtime + p.allowances + p.adjustments - p.absence - p.late - p.deductions - p.advances).toBe(p.net);
    const st = (sampleShared.statement as SharedStatement).document;
    expect(st.opening_balance + st.debit_total - st.credit_total).toBe(st.closing_balance);
  });
  it("the office samples", () => {
    const i = samplePurchaseInvoice;
    expect(sum(i.lines.map((l) => l.lineTotal))).toBe(cents(i.total));
    expect(sum(i.lines.map((l) => l.taxAmount))).toBe(cents(i.taxTotal));
    expect(i.subtotal - i.discountTotal + i.taxTotal).toBe(i.total);
    expect(i.total - i.paidAmount + i.supplierExtraAmount).toBe(i.balanceDue);
    // what the preview prints as still owed: after the sample return and the sample payment
    expect(i.balanceDue - samplePurchaseReturn.total - sampleSupplierPayment.amount).toBe(989350);
    expect(sum(sampleSupplierPayment.allocations.map((a) => a.amount))).toBe(cents(sampleSupplierPayment.amount));
  });
});
