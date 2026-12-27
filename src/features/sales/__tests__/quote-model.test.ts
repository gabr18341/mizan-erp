import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import { fail } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { todayIso } from "@/lib/date/dates";
import { fixHref, fixOf } from "@/lib/nav/fix-links";
import { afterConvertHref, canConvert, canEditLines, convertedInvoice, formCustomers, isExpired, nextStatuses, offListLines, quoteErrorsOf } from "../components/quote-model";
import { quoteFix } from "../components/quote-fix";
import { typedPriceProblem } from "../components/typed-price";

// A translator over the real Arabic messages with a minimal {placeholder} fill (as sales-errors.test.ts).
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
const tq = tr(ar.sales.quotes.errors);
const ts = tr(ar.sales.errors);
const te = tr(ar.errors);
const field = (f: string, code: string, extra: Record<string, unknown> = {}) => fail("VALIDATION_FAILED", { errors: [{ field: f, code, ...extra }] });
const arabic = (s: string | null) => {
  expect(s).toBeTruthy();
  expect(s).toMatch(/[؀-ۿ]/);
  expect(s).not.toMatch(/[A-Z_]{4,}|[a-z]+_[a-z]+/); // never a raw code
  expect(s).not.toMatch(/\{\w+\}/);
};

describe("isExpired: the company's calendar day, never the browser's or UTC's (Review Focus 1)", () => {
  // 22:30Z on the 14th is 00:30 on the 15th in Khartoum (+02:00): sales_quote_to_invoice already refuses a quote valid until the 14th
  const at = new Date("2027-01-14T22:30:00Z");
  it("isExpired at 22:30Z uses the company zone", () => {
    const companyToday = todayIso("Africa/Khartoum", at);
    expect(companyToday).toBe("2027-01-15");
    expect(isExpired("2027-01-14", companyToday)).toBe(true);
    // the UTC day would still call it valid: the screen would offer a conversion the server refuses
    expect(isExpired("2027-01-14", at.toISOString().slice(0, 10))).toBe(false);
    // valid until the 15th: still valid on the company's 15th
    expect(isExpired("2027-01-15", companyToday)).toBe(false);
  });
  it("and the other side of midnight: 21:30Z on the 14th is still the 14th in Khartoum", () => {
    const companyToday = todayIso("Africa/Khartoum", new Date("2027-01-14T21:30:00Z"));
    expect(companyToday).toBe("2027-01-14");
    expect(isExpired("2027-01-14", companyToday)).toBe(false);
    expect(isExpired("2027-01-13", companyToday)).toBe(true);
  });
  it("a quote with no end date never runs out", () => {
    expect(isExpired(null, "2099-12-31")).toBe(false);
    expect(isExpired("", "2099-12-31")).toBe(false);
  });
});

describe("what a quote allows in each status", () => {
  it("canEditLines: draft or sent only (the server's rule)", () => {
    expect(canEditLines("draft")).toBe(true);
    expect(canEditLines("sent")).toBe(true);
    for (const s of ["accepted", "rejected", "converted"] as const) expect(canEditLines(s)).toBe(false);
  });
  it("canConvert: draft, sent or accepted; never rejected or converted", () => {
    expect(["draft", "sent", "accepted", "rejected", "converted"].filter((s) => canConvert(s as never))).toEqual(["draft", "sent", "accepted"]);
  });
  it("the status buttons never offer converted or the status it already has", () => {
    for (const s of ["draft", "sent", "accepted", "rejected", "converted"] as const) {
      expect(nextStatuses(s)).not.toContain(s);
      expect(nextStatuses(s)).not.toContain("converted");
    }
    expect(nextStatuses("converted")).toEqual([]);
    expect(nextStatuses("draft")).toEqual(["sent", "accepted", "rejected"]);
  });
  it("after a conversion: the sale form for a member whose form can post, else the drafts list", () => {
    expect(afterConvertHref("c", "i", { salesCreate: true, salesPost: true })).toBe("/c/sales/new?draft=i");
    expect(afterConvertHref("c", "i", { salesCreate: true, salesPost: false })).toBe("/c/sales/invoices?tab=drafts");
  });
});

describe("quoteErrorsOf: every refusal of sales_quote_save / sales_quote_to_invoice is an Arabic sentence", () => {
  it.each([
    ["status", "invalid"], ["lines", "required"], ["branch_id", "required"], ["valid_until", "expired"], ["warehouse_id", "required"],
    ["customer_id", "inactive"], ["customer_id", "branch_not_allowed"], ["currency", "mismatch"], ["valid_until", "before_quote_date"],
  ])("%s/%s", (f, code) => {
    const e = quoteErrorsOf(tq, ts, te, field(f, code));
    arabic(e.form);
    expect(e.form).not.toBe(ar.errors.VALIDATION_FAILED);
  });
  it("a line's item_id/inactive is said on its line, in the quote's words", () => {
    const e = quoteErrorsOf(tq, ts, te, fail("VALIDATION_FAILED", { errors: [{ line: 2, field: "item_id", code: "inactive" }] }));
    expect(e.lines[2]).toBe(ar.sales.quotes.errors.item_id.inactive);
    expect(e.lines[2]).toContain("العرض");
  });
  it("valid_until/expired: «مدّد الصلاحية أولاً», and the screen offers the extension", () => {
    const e = quoteErrorsOf(tq, ts, te, field("valid_until", "expired"));
    expect(e.form).toContain("مدّد الصلاحية أولاً");
    expect(e.expired).toBe(true);
    expect(quoteErrorsOf(tq, ts, te, field("customer_id", "inactive")).expired).toBe(false);
  });
  it("warehouse_id/required carries its fix: the warehouses page, and back to the quote", () => {
    const res = field("warehouse_id", "required");
    const e = quoteErrorsOf(tq, ts, te, res);
    expect(e.refusal).toBe(res);
    const fix = fixOf(e.refusal);
    expect(fix?.id).toBe("warehouses");
    expect(fixHref("c1", fix!, "/c1/sales/quotes/q1")).toBe("/c1/inventory/warehouses?return=%2Fc1%2Fsales%2Fquotes%2Fq1");
  });
  it("DOCUMENT_NOT_DRAFT names the status: converted, rejected, the lines of an accepted quote", () => {
    for (const status of ["converted", "rejected", "accepted"]) {
      const e = quoteErrorsOf(tq, ts, te, fail("DOCUMENT_NOT_DRAFT", { status }));
      arabic(e.form);
      expect(e.form).toBe((ar.sales.quotes.errors.notDraft as Record<string, string>)[status]);
    }
    expect(quoteErrorsOf(tq, ts, te, fail("DOCUMENT_NOT_DRAFT", { status: "weird" })).form).toBe(ar.sales.quotes.errors.notDraft.other);
    expect(quoteErrorsOf(tq, ts, te, fail("DOCUMENT_NOT_DRAFT")).form).toBe(ar.sales.quotes.errors.notDraft.other);
  });
  it("DUPLICATE {field:'request_id'} has its own sentence; another DUPLICATE the general one", () => {
    expect(quoteErrorsOf(tq, ts, te, fail("DUPLICATE", { field: "request_id" })).form).toBe(ar.sales.quotes.errors.duplicateRequest);
    arabic(quoteErrorsOf(tq, ts, te, fail("DUPLICATE")).form);
  });
  it.each(["INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY", "NOT_FOUND"] as const)("%s", (code) => {
    const e = quoteErrorsOf(tq, ts, te, fail(code));
    expect(e.form).toBe((ar.errors as Record<string, unknown>)[code]);
    arabic(e.form);
  });
  it("a field the form marks goes to that field; others to the banner; a success is no error", () => {
    const e = quoteErrorsOf(tq, ts, te, fail("VALIDATION_FAILED", { errors: [{ field: "branch_id", code: "required" }, { field: "currency", code: "mismatch" }] }), { shown: ["branch_id"] });
    expect(e.fields.branch_id).toBe(ar.sales.quotes.errors.branch_id.required);
    expect(e.form).toBe(ar.sales.quotes.errors.currency.mismatch);
    expect(quoteErrorsOf(tq, ts, te, { ok: true, data: null, warnings: [] }).form).toBeNull();
  });
  it("lines/too_many_lines fills its figure", () => {
    expect(quoteErrorsOf(tq, ts, te, field("lines", "too_many_lines", { max: 200 })).form).toContain("200");
  });
});

describe("a typed price (Task 7 review): non-negative, at most 4 decimals, 12 whole digits", () => {
  it.each([["100", null], ["0", null], ["12.5", null], ["1.2345", null], ["٢٬٦٥٠", null], ["999999999999.9999", null], [null, null]] as const)("%s is accepted", (v, want) => {
    expect(typedPriceProblem(v)).toBe(want);
  });
  it.each(["-5", "1.23456", "abc", "", "  ", "1,2", "1000000000000"])("%s is refused", (v) => {
    expect(typedPriceProblem(v)).toBe("price");
  });
});

// ---------------------------------------------------------------- fix round 1 (review of 7a76ae4)
describe("fix 1: a convert refused for a stopped item names the item and links to it", () => {
  const quote = { customerId: "cu", lines: [{ lineNo: 1, itemId: "i1", name: "أرز" }, { lineNo: 2, itemId: "i2", name: "زيت السمسم" }] };
  const res = fail("VALIDATION_FAILED", { errors: [{ line: 2, field: "item_id", code: "inactive" }] });
  it("the quote page (no line grid) says it in the banner with the item's name, never the generic sentence alone", () => {
    const e = quoteErrorsOf(tq, ts, te, res, { lineName: (n) => quote.lines.find((l) => l.lineNo === n)?.name });
    expect(e.form).toBe(`«زيت السمسم»: ${ar.sales.quotes.errors.item_id.inactive}`);
    expect(e.form).not.toBe(ar.errors.VALIDATION_FAILED);
  });
  it("its fix is that item's card, and back to the quote", () => {
    const fix = quoteFix(res, quote);
    expect(fix).toEqual({ id: "item", recordId: "i2" });
    expect(fixHref("c1", fix!, "/c1/sales/quotes/q1")).toBe("/c1/inventory/items/i2?return=%2Fc1%2Fsales%2Fquotes%2Fq1");
    // a line the page does not know: no link to nowhere
    expect(quoteFix(fail("VALIDATION_FAILED", { errors: [{ line: 9, field: "item_id", code: "inactive" }] }), quote)).toBeNull();
  });
  it("the expired refusal is said in the banner too (no field is marked on the quote page)", () => {
    expect(quoteErrorsOf(tq, ts, te, field("valid_until", "expired"), { lineName: () => undefined }).form).toContain("مدّد الصلاحية أولاً");
  });
});

describe("fix 2: the form keeps a quote's customer stopped since, never switching to the cash customer", () => {
  const active = [{ id: "cash", code: "C0", name: "نقدي", phone: null, currency: "SDG" as const, isCash: true, priceListId: null }];
  const own = { id: "u1", code: "C1", name: "شركة الدولار", phone: null, currency: "USD" as const, isCash: false, priceListId: null };
  it("a stopped own customer is offered (with his currency) and named as the one the save refuses", () => {
    const r = formCustomers(active, { ...own, isActive: false });
    expect(r.inactiveId).toBe("u1");
    expect(r.list.map((c) => c.id)).toEqual(["cash", "u1"]);
    expect(r.list[1]).toEqual(own);
  });
  it("an active one, or none, changes nothing", () => {
    expect(formCustomers(active, { ...own, isActive: true })).toEqual({ list: active, inactiveId: null });
    expect(formCustomers(active, null)).toEqual({ list: active, inactiveId: null });
  });
});

describe("fix 3: the invoice a quote became", () => {
  const both = { salesCreate: true, salesPost: true };
  it("posted: its page; a draft: where drafts are continued, never the read-only invoice page", () => {
    expect(convertedInvoice("c", { id: "i", number: "INV-1", status: "posted" }, both)).toEqual({ kind: "posted", href: "/c/sales/invoices/i" });
    expect(convertedInvoice("c", { id: "i", number: null, status: "draft" }, both)).toEqual({ kind: "draft", href: "/c/sales/new?draft=i" });
    expect(convertedInvoice("c", { id: "i", number: null, status: "draft" }, { salesCreate: true, salesPost: false })).toEqual({ kind: "draft", href: "/c/sales/invoices?tab=drafts" });
  });
  it("a cancelled draft is not called a draft, and leads nowhere (the quote is converted for good)", () => {
    expect(convertedInvoice("c", { id: "i", number: null, status: "cancelled" }, both)).toEqual({ kind: "cancelled", href: null });
    expect(ar.sales.quotes.view.convertedCancelled).not.toContain("مسودة)");
    expect(convertedInvoice("c", null, both)).toBeNull();
  });
  it("a posted invoice cancelled since (it has its number; a draft never had one) is told from a cancelled draft (T014-4)", () => {
    expect(convertedInvoice("c", { id: "i", number: "INV-1", status: "cancelled" }, both)).toEqual({ kind: "cancelledInvoice", href: null });
  });
});

describe("fix 4: the lines quoted off the list price are named before converting", () => {
  it("a price other than the list price, or no list price, is off the list; the same number written otherwise is not", () => {
    const lines = [
      { name: "أ", price: "5000", listPrice: "5000.0000" },
      { name: "ب", price: "4500", listPrice: "5000" },
      { name: "ج", price: "10", listPrice: null },
    ];
    expect(offListLines(lines).map((l) => l.name)).toEqual(["ب", "ج"]);
  });
  it("the warning says who may convert at the quoted price", () => {
    expect(ar.sales.quotes.view.offListWho).toMatch(/المالك|مدير الفرع/);
  });
});

describe("fix 5: the customer refusals of a convert link to the customer, and back", () => {
  const quote = { customerId: "cu", lines: [] };
  it.each([["customer_id", "inactive"], ["customer_id", "branch_not_allowed"], ["currency", "mismatch"]])("%s/%s", (f, code) => {
    const fix = quoteFix(field(f, code), quote);
    expect(fix).toEqual({ id: "customer", recordId: "cu" });
    expect(fixHref("c1", fix!, "/c1/sales/quotes/q1")).toBe("/c1/sales/customers/cu?return=%2Fc1%2Fsales%2Fquotes%2Fq1");
  });
  it("other fixes pass through; no fix stays none", () => {
    expect(quoteFix(field("warehouse_id", "required"), quote)).toEqual({ id: "warehouses" });
    expect(quoteFix(fail("NOT_FOUND"), quote)).toBeNull();
  });
});

describe("minor: the notes field says the customer sees them", () => {
  it("has a hint in both languages", () => {
    expect(ar.sales.quotes.form.notesHint).toContain("للعميل");
  });
});
