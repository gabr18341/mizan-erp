import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import { customerErrorsOf } from "../components/customer-errors";
import { collectHref, customerHref, phoneFix } from "../components/customer-links";
import { boxesFor, creditRefusal, payPartHelps, payPartNow, unitPrice } from "../components/sale-model";
import type { SalePayment } from "../components/sale-model";
import { salesErrorsOf } from "../components/sales-errors";
import { checkCustomerPhone, customerChanges, parseCreditLimit, parseTermsDays } from "../customer-model";
import type { CustomerValues } from "../customer-model";
import { customerSchema } from "../schemas";
import { customerPayload, makeSalesService, salePayload } from "../service";
import type { SalesRepo } from "../repository";

vi.mock("../repository", () => ({ salesRepo: {} }));

// nav round N1: the customers screen, the links that lead to it, and the dollar customer's sale.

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
const tc = tr(ar.sales.customers.errors);
const te = tr(ar.errors);
const C = "11111111-1111-4111-8111-111111111111";
const K = "22222222-2222-4222-8222-222222222222";

describe("the customer's phone, as the WhatsApp link builder reads it", () => {
  it("stores a Sudanese mobile as +249… whatever way it was typed, and the WhatsApp buttons then work", () => {
    for (const typed of ["0912345678", "+249 91 234 5678", "00249912345678", "٠٩١٢٣٤٥٦٧٨", "091-234-5678"]) {
      const p = checkCustomerPhone(typed);
      expect(p).toEqual({ kind: "sudan", value: "+249912345678" });
      expect(phoneState(p.value)).toBe("ok");
      expect(whatsappLink(p.value, "x")).toBe("https://wa.me/249912345678?text=x");
    }
  });
  it("keeps an international number with its country code, and WhatsApp opens it (review I2: wa.me works for every country)", () => {
    expect(checkCustomerPhone("+971 50 123 4567")).toEqual({ kind: "other", value: "+971501234567" });
    expect(checkCustomerPhone("00966501234567")).toEqual({ kind: "other", value: "+966501234567" });
    expect(phoneState("+971501234567")).toBe("ok");
    expect(whatsappLink("+971501234567", "x")).toBe("https://wa.me/971501234567?text=x");
  });
  // review I2: every number the form accepts is one the WhatsApp buttons open — no «صحّح رقم الهاتف» loop
  it.each([
    ["+249 0912345678", "+249912345678", "sudan"],
    ["00249 0912345678", "+249912345678", "sudan"],
    ["+2490912345678", "+249912345678", "sudan"],
    ["0912345678", "+249912345678", "sudan"],
    ["0123456789", "+249123456789", "sudan"],
    ["912345678", "+249912345678", "sudan"],
    ["+44 20 7946 0958", "+442079460958", "other"],
    ["+1 (415) 555-0100", "+14155550100", "other"],
    ["٠٠٩٧١٥٠١٢٣٤٥٦٧", "+971501234567", "other"],
  ])("%s is saved as %s (%s) and WhatsApp opens it", (typed, stored, kind) => {
    const p = checkCustomerPhone(typed);
    expect(p).toEqual({ kind, value: stored });
    expect(phoneState(p.value)).toBe("ok");
    expect(whatsappLink(p.value, "x")).toBe(`https://wa.me/${stored.slice(1)}?text=x`);
    expect(p.value).toMatch(/^[+0-9][0-9 ()+-]{3,29}$/);
  });
  it.each(["+249 0583123456", "+2491234", "+12345", "971501234567", "0583123456", "+97150123456789012"])("%s is refused (not a number WhatsApp can open)", (typed) => {
    expect(checkCustomerPhone(typed)).toEqual({ kind: "invalid", value: null });
  });
  it("refuses a local number that is not a Sudanese mobile and anything that is not a number; empty is no phone", () => {
    expect(checkCustomerPhone("0583123456").kind).toBe("invalid");
    expect(checkCustomerPhone("abc").kind).toBe("invalid");
    expect(checkCustomerPhone("+12")).toEqual({ kind: "invalid", value: null });
    expect(checkCustomerPhone("  ")).toEqual({ kind: "empty", value: null });
  });
  it("every value the form stores passes the server's check constraint", () => {
    for (const typed of ["0912345678", "+971501234567", "00966501234567"]) {
      expect(checkCustomerPhone(typed).value).toMatch(/^[+0-9][0-9 ()+-]{3,29}$/);
    }
  });
  it("the action's schema normalises and refuses the same way (the server is never sent a phone the form refused)", () => {
    expect(customerSchema.parse({ companyId: C, name: "أ", phone: "0912345678" }).phone).toBe("+249912345678");
    expect(customerSchema.parse({ companyId: C, id: K, phone: null }).phone).toBeNull();
    expect(customerSchema.parse({ companyId: C, id: K }).phone).toBeUndefined();
    const bad = customerSchema.safeParse({ companyId: C, name: "أ", phone: "123" });
    expect(bad.success).toBe(false);
    expect(bad.error?.issues[0].path).toEqual(["phone"]);
  });
});

describe("credit limit and payment terms as the RPC takes them", () => {
  it("limit: empty = none, 2 decimals for SDG, 4 for USD, Arabic digits accepted, never negative", () => {
    expect(parseCreditLimit("", "SDG")).toEqual({ ok: true, value: null });
    expect(parseCreditLimit("١٠٠٠٠٠", "SDG")).toEqual({ ok: true, value: "100000" });
    expect(parseCreditLimit("1,500.25", "SDG")).toEqual({ ok: true, value: "1500.25" });
    expect(parseCreditLimit("10.125", "SDG")).toEqual({ ok: false });
    expect(parseCreditLimit("10.125", "USD")).toEqual({ ok: true, value: "10.125" });
    expect(parseCreditLimit("-5", "SDG")).toEqual({ ok: false });
  });
  it("terms: whole days 0..3650", () => {
    expect(parseTermsDays("")).toEqual({ ok: true, value: null });
    expect(parseTermsDays("٣٠")).toEqual({ ok: true, value: 30 });
    expect(parseTermsDays("3651")).toEqual({ ok: false });
    expect(parseTermsDays("1.5")).toEqual({ ok: false });
  });
});

describe("an edit sends only what changed (customer_upsert changes the keys present; null clears)", () => {
  const before: CustomerValues = { name: "محمد", code: "C00001", phone: null, address: null, currency: "SDG", creditLimit: "1000000.0000",
    paymentTermsDays: 30, priceListId: null, branchIds: [], notes: null };
  it("adding the phone sends the phone alone (a limited member is not refused for unchanged credit fields)", () => {
    expect(customerChanges(before, { ...before, phone: "+249912345678" })).toEqual({ phone: "+249912345678" });
    expect(customerChanges(before, { ...before, creditLimit: "1000000" })).toEqual({});
  });
  it("clearing a field sends null; branches compare as a set", () => {
    expect(customerChanges(before, { ...before, creditLimit: null, paymentTermsDays: null })).toEqual({ creditLimit: null, paymentTermsDays: null });
    const b = { ...before, branchIds: ["b1", "b2"] };
    expect(customerChanges(b, { ...b, branchIds: ["b2", "b1"] })).toEqual({});
    expect(customerChanges(b, { ...b, branchIds: [] })).toEqual({ branchIds: [] });
  });
  it("a new customer sends every key with a value", () => {
    expect(customerChanges(null, { ...before, code: "", creditLimit: null })).toEqual({ name: "محمد", currency: "SDG", paymentTermsDays: 30 });
  });
  it("the RPC payload: snake_case keys, the limit as a JSON number, absent keys absent", () => {
    expect(customerPayload({ id: K, phone: "+249912345678", creditLimit: "1500.25", paymentTermsDays: null, branchIds: [] }))
      .toEqual({ id: K, phone: "+249912345678", credit_limit: 1500.25, payment_terms_days: null, branch_ids: [] });
    expect(customerPayload({ name: "x", currency: "USD", creditLimit: null, isActive: true })).toEqual({ name: "x", currency: "USD", credit_limit: null, is_active: true });
  });
  it("saveCustomer and deactivateCustomer call the two RPC wrappers once", async () => {
    const upsertCustomer = vi.fn().mockResolvedValue(ok({ id: K, code: "C00002", created: true }));
    const deactivateCustomer = vi.fn().mockResolvedValue(ok({ id: K, is_active: false }));
    const svc = makeSalesService({ upsertCustomer, deactivateCustomer } as unknown as SalesRepo);
    expect(await svc.saveCustomer(C, { name: "x", phone: null })).toEqual(ok({ id: K, code: "C00002", created: true }));
    expect(upsertCustomer).toHaveBeenCalledWith(C, { name: "x", phone: null });
    await svc.deactivateCustomer(C, K);
    expect(deactivateCustomer).toHaveBeenCalledWith(C, K);
  });
});

describe("every refusal of customer_upsert / customer_deactivate is said in words (no raw code)", () => {
  it("maps the RPC's codes to the customer's sentences", () => {
    expect(customerErrorsOf(tc, te, fail("DUPLICATE", { field: "code" }))).toEqual({ form: null, fields: { code: ar.sales.customers.errors.duplicateCode } });
    expect(customerErrorsOf(tc, te, fail("IN_USE", { field: "credit_limit", reason: "cash_customer" })).form).toBe(ar.sales.customers.errors.cashCustomer);
    expect(customerErrorsOf(tc, te, fail("IN_USE", { reason: "cash_customer" })).form).toBe(ar.sales.customers.errors.cashCustomer);
    expect(customerErrorsOf(tc, te, fail("IN_USE", { field: "currency", reason: "has_entries" })).fields.currency).toBe(ar.sales.customers.errors.currencyHasEntries);
    expect(customerErrorsOf(tc, te, fail("BRANCH_OUT_OF_SCOPE")).form).toBe(ar.sales.customers.errors.branchScope);
    expect(customerErrorsOf(tc, te, fail("NOT_FOUND")).form).toBe(ar.sales.customers.errors.notFound);
    expect(customerErrorsOf(tc, te, fail("INSUFFICIENT_PERMISSION")).form).toBe(ar.errors.INSUFFICIENT_PERMISSION);
  });
  it("field errors go on their field (camelCase), or to the banner when the screen does not show that field", () => {
    const res = fail("VALIDATION_FAILED", { errors: [{ field: "phone", code: "invalid" }, { field: "credit_limit", code: "invalid" }] });
    expect(customerErrorsOf(tc, te, res).fields).toEqual({ phone: ar.sales.customers.errors.field.phone, creditLimit: ar.sales.customers.errors.field.creditLimit });
    const quick = customerErrorsOf(tc, te, res, ["name", "phone", "currency"]);
    expect(quick.fields).toEqual({ phone: ar.sales.customers.errors.field.phone });
    expect(quick.form).toBe(ar.sales.customers.errors.field.creditLimit);
  });
});

describe("the links that lead to the customer and back (principles 1 and 2)", () => {
  const back = `/${C}/sales/invoices/i1`;
  it("a missing phone opens the customer's phone field and returns to the invoice", () => {
    const fix = phoneFix(C, { id: K, isCash: false }, true, back);
    expect(fix.kind).toBe("edit");
    const url = new URL(fix.kind === "edit" ? fix.href : "", "http://h");
    expect(url.pathname).toBe(`/${C}/sales/customers/${K}`);
    expect(url.searchParams.get("focus")).toBe("phone");
    expect(url.searchParams.get("return")).toBe(back);
  });
  it("T009: when the number refused is his WhatsApp number, that field is opened, not the phone; who may not edit is told which it is", () => {
    const fix = phoneFix(C, { id: K, isCash: false, phoneIs: "whatsapp" }, true, back);
    expect(fix).toMatchObject({ kind: "edit", field: "whatsapp" });
    const url = new URL(fix.kind === "edit" ? fix.href : "", "http://h");
    expect([url.searchParams.get("focus"), url.searchParams.get("return")]).toEqual(["whatsapp", back]);
    expect(phoneFix(C, { id: K, isCash: false, phoneIs: "whatsapp" }, false, back)).toEqual({ kind: "none", field: "whatsapp" });
  });
  it("the cash customer gets no link (a phone is saved for a named customer only); a member who may not edit is told who can", () => {
    expect(phoneFix(C, { id: K, isCash: true }, true, back)).toEqual({ kind: "cash" });
    expect(phoneFix(C, { id: K, isCash: false }, false, back)).toEqual({ kind: "none" });
  });
  it("a credit refusal links to collect (customer chosen) and to the credit limit, both back to the same draft", () => {
    const draft = `/${C}/sales/new?draft=d1`;
    const col = new URL(collectHref(C, K, draft), "http://h");
    expect(col.pathname).toBe(`/${C}/sales/collect`);
    expect(col.searchParams.get("customer")).toBe(K);
    expect(col.searchParams.get("return")).toBe(draft);
    const lim = new URL(customerHref(C, K, { back: draft, focus: "creditLimit" }), "http://h");
    expect(lim.searchParams.get("focus")).toBe("creditLimit");
    expect(lim.searchParams.get("return")).toBe(draft);
  });
});

describe("a dollar customer's sale (A11): priced and paid as the server does it", () => {
  const usd = { currency: "USD" as const, rate: "2650" };
  it("a dollar item keeps its dollar price; a pound item is round(price / rate, 2); no rate = noRate", () => {
    expect(unitPrice({ amount: "13250", native: "5", currency: "USD" }, usd)).toEqual({ price: "5", priceIssue: null });
    expect(unitPrice({ amount: "5000", native: "5000", currency: "SDG" }, usd)).toEqual({ price: "1.89", priceIssue: null });
    expect(unitPrice({ amount: "5000", native: "5000", currency: "SDG" }, { currency: "USD", rate: null })).toEqual({ price: null, priceIssue: "noRate" });
    expect(unitPrice(null, usd)).toEqual({ price: null, priceIssue: "noPrice" });
    // a pound invoice is unchanged: the lookup's pound amount
    expect(unitPrice({ amount: "13250", native: "5", currency: "USD" })).toEqual({ price: "13250", priceIssue: null });
  });
  it("cash and bank use the dollar boxes; dollars handed over stay a pound-invoice method", () => {
    const boxes = [
      { id: "s", name: "s", kind: "cash" as const, currency: "SDG" as const, branchId: "b" },
      { id: "u", name: "u", kind: "cash" as const, currency: "USD" as const, branchId: "b" },
      { id: "ub", name: "ub", kind: "bank" as const, currency: "USD" as const, branchId: "b" },
    ];
    expect(boxesFor("cash", boxes, "b", "USD").map((x) => x.id)).toEqual(["u"]);
    expect(boxesFor("bank", boxes, "b", "USD").map((x) => x.id)).toEqual(["ub"]);
    expect(boxesFor("cash", boxes, "b").map((x) => x.id)).toEqual(["s"]);
    expect(boxesFor("cash_usd", boxes, "b").map((x) => x.id)).toEqual(["u"]);
  });
  it("the invoice and every payment carry the invoice's currency (the server checks currency/mismatch)", () => {
    const p = salePayload({ companyId: C, requestId: "r", warehouseId: "w", customerId: K, currency: "USD",
      lines: [{ itemId: "i", itemUnitId: "u", qty: "1", unitPrice: "5" }],
      payments: [{ method: "cash", amount: "3" }, { method: "credit", amount: "2" }] }) as { currency: string; payments: { currency: string }[] };
    expect(p.currency).toBe("USD");
    expect(p.payments.map((x) => x.currency)).toEqual(["USD", "USD"]);
    const sdg = salePayload({ companyId: C, requestId: "r", warehouseId: "w", lines: [], payments: [{ method: "cash_usd", amount: "1" }, { method: "cash", amount: "1" }] }) as { currency?: string; payments: { currency: string }[] };
    expect(sdg.currency).toBeUndefined();
    expect(sdg.payments.map((x) => x.currency)).toEqual(["USD", "SDG"]);
  });
});

describe("a credit refusal offers only what can help (review I1)", () => {
  it("collect only when the customer owes or is overdue; 'alone' when this sale by itself is above the limit", () => {
    expect(creditRefusal({ limit: 100000, balance: 0, overdue: false })).toEqual({ collect: false, alone: true, room: "100000.00" });
    expect(creditRefusal({ limit: 100000, balance: -500, overdue: false })).toEqual({ collect: false, alone: true, room: "100000.00" });
    expect(creditRefusal({ limit: 100000, balance: 80000, overdue: false })).toEqual({ collect: true, alone: false, room: "20000.00" });
    expect(creditRefusal({ limit: 100000, balance: 120000, overdue: false })).toEqual({ collect: true, alone: false, room: "0.00" });
    expect(creditRefusal({ limit: null, balance: 5000, overdue: true })).toEqual({ collect: true, alone: false, room: null });
    expect(creditRefusal({ limit: 100, balance: 0, overdue: true }).collect).toBe(true);
    expect(creditRefusal({ limit: "10.555", balance: "0" }).room).toBe("10.55");
  });
  it("the banner says 'this invoice alone' with the room, never 'collect first', when he owes nothing", () => {
    const ts = tr(ar.sales.errors);
    const alone = salesErrorsOf(ts, te, fail("CREDIT_LIMIT_EXCEEDED", { limit: 100000, balance: 0, new_amount: 150000, overdue: false })).form ?? "";
    expect(alone).toContain("هذه الفاتورة وحدها");
    expect(alone).toContain("100,000");
    expect(alone).not.toContain("حصّل منه");
    const owes = salesErrorsOf(ts, te, fail("CREDIT_LIMIT_EXCEEDED", { limit: 100000, balance: 80000, new_amount: 50000, overdue: false })).form ?? "";
    expect(owes).toContain("حصّل منه");
  });
  it("«ادفع الباقي الآن» cuts the credit to the room and lets a cash payment take the rest", () => {
    const pay = (method: SalePayment["method"], amount: string, auto = false): SalePayment => ({ key: method, method, amount, auto, cashAccountId: "", reference: "", attachmentPath: null });
    const cash = () => pay("cash", "", true);
    expect(payPartNow([pay("credit", "", true)], "100000.00", cash).map((p) => [p.method, p.amount, p.auto]))
      .toEqual([["credit", "100000.00", false], ["cash", "", true]]);
    // an automatic cash payment already there takes the rest; no second one
    expect(payPartNow([pay("cash", "", true), pay("credit", "150000")], "40000.00", cash).map((p) => [p.method, p.amount]))
      .toEqual([["cash", ""], ["credit", "40000.00"]]);
    // nothing left on the limit: the credit payment goes
    expect(payPartNow([pay("credit", "", true)], "0.00", cash).map((p) => p.method)).toEqual(["cash"]);
  });
});

describe("«ادفع الباقي الآن» (nav N1 re-review N3)", () => {
  it("is offered when the sale alone is over, or when he owes but room remains; never when overdue or no room", () => {
    expect(payPartHelps(creditRefusal({ limit: 1000, balance: 0 }), false)).toBe(true);
    expect(payPartHelps(creditRefusal({ limit: 1000, balance: 400 }), false)).toBe(true); // 600 still fits
    expect(payPartHelps(creditRefusal({ limit: 1000, balance: 1000 }), false)).toBe(false);
    expect(payPartHelps(creditRefusal({ limit: 1000, balance: 400, overdue: true }), true)).toBe(false);
    expect(payPartHelps(creditRefusal({ limit: null, balance: 400 }), false)).toBe(false);
  });
});
