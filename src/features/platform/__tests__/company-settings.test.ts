import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import { companySettingsSchema } from "../schemas";
import {
  accountsPayload, footerPayload, NO_ACCOUNT, storedPrint, TEMPLATE_KINDS, receiptPayload, scalePayload, storedReceipt, storedScale, storedTemplates, templatePayload, templatePreview, templateProblem, testLabel,
} from "../components/company-settings-model";

// nav round N4 item 5: the company settings page (company_update_settings keys whatsapp_template, scale_barcode, receipt; migration 20270113000004).

describe("WhatsApp texts", () => {
  it("a document's text must carry {link} (review I1): invoice, return, receipt and reminder; the statement has no link", () => {
    for (const k of ["invoice", "sales_return", "customer_receipt", "reminder"] as const) {
      expect(templateProblem("شكراً لتعاملكم معنا", k)).toEqual({ code: "noLink" });
      expect(templateProblem("شكراً {customer_name}: {link}", k)).toBeNull();
    }
    expect(templateProblem("رصيدك {total} حتى {date}", "statement")).toBeNull();
  });
  it("a statement's text must carry {total} (N4a re-review N3): without it the customer gets a greeting and no balance", () => {
    expect(templateProblem("مرحباً {customer_name}", "statement")).toEqual({ code: "noTotal" });
    expect(templateProblem("مرحباً {customer_name}، رصيدك {total}", "statement")).toBeNull();
  });
  it("allows each kind's placeholders only (statement: {date}, no {link})", () => {
    expect(templateProblem("مرحباً {customer_name} {number} {total} {link}", "invoice")).toBeNull();
    expect(templateProblem("{date}", "invoice")).toEqual({ code: "placeholder", bad: "{date}" });
    expect(templateProblem("{customer_name} {total} {date}", "statement")).toBeNull();
    expect(templateProblem("{link}", "statement")).toEqual({ code: "placeholder", bad: "{link}" });
    expect(templateProblem("{date}", "statement")).toEqual({ code: "noTotal" });
  });
  it("refuses control and bidi characters and texts over 1000 characters; empty means the app's text", () => {
    expect(templateProblem("a‮b", "invoice")?.code).toBe("control");
    expect(templateProblem("a\u0007b", "invoice")?.code).toBe("control");
    expect(templateProblem("سطر\nسطر {link}", "invoice")).toBeNull();
    expect(templateProblem("x".repeat(1001), "invoice")?.code).toBe("tooLong");
    expect(templateProblem("   ", "invoice")).toBeNull();
  });
  it("sends only written texts, trimmed; none = null (back to the app's)", () => {
    expect(templatePayload({ invoice: "  hi  ", reminder: " " })).toEqual({ invoice: "hi" });
    expect(templatePayload({})).toBeNull();
    expect(storedTemplates({ invoice: "a", bogus: "b", statement: 3 })).toEqual({ invoice: "a" });
  });
  it("previews with sample values", () => {
    expect(templatePreview("{customer_name}: {total} {date}", { customer_name: "أحمد", total: "5", date: "d" })).toBe("أحمد: 5 d");
  });
  it("every kind has a name in the page", () => {
    for (const k of TEMPLATE_KINDS) expect((ar.settings.company.templates.kinds as Record<string, string>)[k]).toBeTruthy();
  });
});

describe("scale labels", () => {
  const f = storedScale(null);
  it("defaults to the readers' format and keeps an omitted decimals omitted", () => {
    expect(f).toEqual({ prefixes: "20 21 22 23 24 25 26 27 28 29", itemCodeLength: "5", valueKind: "weight", decimals: "" });
    expect(scalePayload(f)).toEqual({ ok: true, value: { prefixes: ["20", "21", "22", "23", "24", "25", "26", "27", "28", "29"], item_code_length: 5, value_kind: "weight" } });
  });
  it("refuses what the server refuses (I-2: the default decimals bound the item code)", () => {
    expect(scalePayload({ ...f, itemCodeLength: "8" })).toEqual({ ok: false, field: "itemCodeLength" });
    expect(scalePayload({ ...f, itemCodeLength: "9", valueKind: "price" })).toEqual({ ok: false, field: "itemCodeLength" });
    expect(scalePayload({ ...f, itemCodeLength: "6", decimals: "5" })).toEqual({ ok: false, field: "decimals" });
    expect(scalePayload({ ...f, prefixes: "20 20" })).toEqual({ ok: false, field: "prefixes" });
    expect(scalePayload({ ...f, prefixes: "2" })).toEqual({ ok: false, field: "prefixes" });
    expect(scalePayload({ ...f, prefixes: "٢٠، 21", decimals: "2" })).toEqual({ ok: true, value: { prefixes: ["20", "21"], item_code_length: 5, value_kind: "weight", decimals: 2 } });
  });
  it("tests a label with the till's own reader", () => {
    // 20 | 00123 | 01500 | check: 1.500 kg of item 123
    const code = "200012301500";
    let sum = 0;
    for (let i = 0; i < 12; i++) sum += Number(code[i]) * (i % 2 === 0 ? 1 : 3);
    const full = code + String((10 - (sum % 10)) % 10);
    expect(testLabel(full, f)).toEqual({ scaleCode: "123", kind: "weight", value: "1.500" });
    expect(testLabel("1234567890123", f)).toBe("notScale");
    expect(testLabel(full, { ...f, itemCodeLength: "0" })).toBe("format");
  });
});

describe("receipt", () => {
  it("always sends the width, the footer when written", () => {
    expect(receiptPayload(storedReceipt(null))).toEqual({ ok: true, value: { width: 80 } });
    expect(receiptPayload({ width: "58", footer: " شكراً " })).toEqual({ ok: true, value: { width: 58, footer: "شكراً" } });
    expect(receiptPayload({ width: "80", footer: "x".repeat(301) })).toEqual({ ok: false, code: "tooLong" });
    expect(storedReceipt({ width: 58, footer: "f" })).toEqual({ width: "58", footer: "f" });
  });
  it("the action takes one section at a time", () => {
    const companyId = crypto.randomUUID();
    expect(companySettingsSchema.safeParse({ companyId, settings: { receipt: { width: 58 } } }).success).toBe(true);
    expect(companySettingsSchema.safeParse({ companyId, settings: { whatsapp_template: null } }).success).toBe(true);
    expect(companySettingsSchema.safeParse({ companyId, settings: { receipt: { width: 58 }, scale_barcode: {} } }).success).toBe(false);
    expect(companySettingsSchema.safeParse({ companyId, settings: { display: {} } }).success).toBe(false);
  });
});

describe("what the company prints under its invoices (T009)", () => {
  it("the footer: trimmed, blank = none, its lines kept; too long or a hidden direction mark is said", () => {
    expect(footerPayload("  سطر أول\nسطر ثانٍ ")).toEqual({ ok: true, value: "سطر أول\nسطر ثانٍ" });
    expect(footerPayload(" \n ")).toEqual({ ok: true, value: null });
    expect(footerPayload("ا".repeat(1000)).ok).toBe(true);
    expect(footerPayload("ا".repeat(1001))).toEqual({ ok: false, code: "tooLong" });
    expect(footerPayload("أ\u202eب")).toEqual({ ok: false, code: "control" });
  });
  it("the accounts: each value under its own key, a blank one is no account, none = null, no empty IBAN", () => {
    const a = { bank: " بنك النيل ", holder: "الشركة", number: "00123", iban: "" };
    expect(accountsPayload([a, NO_ACCOUNT])).toEqual([{ bank_name: "بنك النيل", account_name: "الشركة", account_no: "00123" }]);
    expect(accountsPayload([NO_ACCOUNT])).toBeNull();
    expect(storedPrint("ت", [{ bank_name: "ب", account_name: "ح", account_no: "1", iban: "SD1" }])).toEqual({ footer: "ت", accounts: [{ bank: "ب", holder: "ح", number: "1", iban: "SD1" }] });
    expect(storedPrint(null, "x")).toEqual({ footer: "", accounts: [] });
  });
});
