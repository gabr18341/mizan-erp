import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import { fail } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { salesErrorsOf, salesFieldMessage, salesWarningMessage } from "../components/sales-errors";

// A translator over the real Arabic messages with a minimal {placeholder} fill (enough for these sentences: no plural forms).
function tr(ns: Record<string, unknown>): ErrorsTranslator {
  const get = (k: string) => k.split(".").reduce<unknown>((o, p) => (o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined), ns);
  const t = ((k: string, v: Record<string, string | number> = {}) => {
    const s = get(k);
    if (typeof s !== "string") throw new Error(`missing ${k}`);
    return s.replace(/\{(\w+)\}/g, (_, n: string) => (n in v ? String(v[n]) : `{${n}}`));
  }) as ErrorsTranslator;
  t.has = (k: string) => typeof get(k) === "string";
  return t;
}
const ts = tr(ar.sales.errors);
const te = tr(ar.errors);

// Every (field, code) pair E4-I2 listed as falling to the generic sentence, plus the receipt codes of wave 1.
const PAIRS: [string, string][] = [
  ["payments", "sum_mismatch"], ["payments", "change_with_credit"], ["payments", "refund_exceeds_paid"], ["payments", "overtender"],
  ["payments", "method_not_allowed"], ["payments", "currency_mismatch"], ["payments", "credit_cash_customer"], ["payments", "duplicate_credit"],
  ["payments", "duplicate_cash_usd"], ["payments", "cash_account_required"], ["payments", "cash_account_kind"], ["payments", "cash_account_branch"],
  ["payments", "cash_account_currency"], ["payments", "change_box_missing"], ["unit_price", "not_list_price"], ["price_list_id", "not_customer_list"],
  ["tax_id", "not_item_tax"], ["tax_id", "item_tax_inactive"], ["customer_id", "branch_not_allowed"], ["customer_id", "cash_customer"],
  ["discount", "exceeds"], ["total", "not_positive"], ["invoice_date", "future"], ["receipt_date", "future"], ["return_date", "future"],
  ["return_date", "before_invoice"], ["return_date", "before_reversal"], ["invoice_id", "not_posted"], ["qty", "exceeds_returnable"], ["batches", "exceeds_returnable"],
  ["batches", "not_original"], ["batches", "sum_mismatch"], ["batch_id", "not_original"],
  ["amount", "not_fully_allocated"], ["currency", "usd_required_for_opening_balance"], ["allocations", "before_invoice"], ["allocations", "currency_mismatch"],
];

describe("sales errors: every server code has its own sentence (E4-I2)", () => {
  it.each(PAIRS)("%s/%s", (field, code) => {
    const text = salesFieldMessage(ts, te, { field, code, list_price: 25, total: 1150, paid: 1000, max: 10, sold: 3, returned: 1, returnable: 2, expected: 299999.81, invoice_date: "2027-01-10", reverse_date: "2027-01-12" });
    expect(text).not.toBe(ar.errors.field.invalid);
    expect(text).not.toMatch(/[a-z]+_[a-z]+/); // no raw code
    expect(text).not.toMatch(/\{\w+\}/); // every figure filled
  });

  it("fills the figures, formatted (money of the document, quantities)", () => {
    expect(salesFieldMessage(ts, te, { field: "payments", code: "sum_mismatch", total: 1150, paid: 1000 })).toBe("مجموع الدفعات (1,000 ج.س) لا يساوي الإجمالي (1,150 ج.س) — عدّل المبالغ");
    expect(salesFieldMessage(ts, te, { field: "amount", code: "not_fully_allocated", expected: 299999.81, rule: "invoices_only" })).toContain("299,999.81 ج.س");
    expect(salesFieldMessage(ts, te, { field: "unit_price", code: "not_list_price", list_price: null })).toBe(ar.sales.errors.unit_price.no_list_price);
  });

  it("puts payment errors on their payment, line errors on their line, and unshown fields in the banner", () => {
    const r = fail("VALIDATION_FAILED", { errors: [
      { field: "payments", line: 2, code: "cash_account_branch" }, { field: "unit_price", line: 1, code: "not_list_price", list_price: 25 },
      { field: "customer_id", code: "branch_not_allowed" }, { field: "discount", code: "exceeds" },
    ] });
    const e = salesErrorsOf(ts, te, r, { shown: ["discount"] });
    expect(e.payments[2]).toBe(ar.sales.errors.payments.cash_account_branch);
    expect(e.lines[1]).toContain("25 ج.س");
    expect(e.fields.discount).toBe(ar.sales.errors.discount.exceeds);
    expect(e.form).toBe(ar.sales.errors.customer_id.branch_not_allowed);
  });

  it("says the figures of a credit and a stock refusal", () => {
    expect(salesErrorsOf(ts, te, fail("CREDIT_LIMIT_EXCEEDED", { limit: 5000, balance: 4000, new_amount: 2000, overdue: false })).form)
      .toBe("تجاوز العميل حد الدين: الحد 5,000 ج.س، وعليه الآن 4,000 ج.س، وهذه الفاتورة تضيف 2,000 ج.س — حصّل منه أولاً أو اطلب موافقة");
    expect(salesErrorsOf(ts, te, fail("INSUFFICIENT_STOCK", { item_id: "i", available: 2, requested: 5 }), { itemName: () => "سكر" }).form)
      .toBe("رصيد «سكر» لا يكفي: المتاح 2 والمطلوب 5 — قلّل الكمية");
    expect(salesErrorsOf(ts, te, fail("INSUFFICIENT_PERMISSION")).form).toBe(ar.errors.INSUFFICIENT_PERMISSION);
  });

  it("says a success warning by its code, never the raw code", () => {
    expect(salesWarningMessage(ts, "NEGATIVE_STOCK")).toBe(ar.sales.errors.warning.NEGATIVE_STOCK);
    expect(salesWarningMessage(ts, "STOCK_EXPIRED")).toMatch(/منتهي الصلاحية.*لا يمكن التسليم منه/);
    expect(salesWarningMessage(ts, "SOMETHING_NEW")).toBe(ar.sales.errors.warning.other);
  });
});

describe("DRAFT_NOT_OWN (S7)", () => {
  it("says who can continue, never the raw code", () => {
    const e = salesErrorsOf(ts, te, fail("DRAFT_NOT_OWN"));
    expect(e.form).toBe("هذه المسودة أنشأها مستخدم آخر — يكملها هو أو مدير الفرع");
    expect(e.form).not.toContain("DRAFT_NOT_OWN");
  });
});
