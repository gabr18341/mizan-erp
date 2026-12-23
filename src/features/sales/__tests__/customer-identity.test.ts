import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { PARTY_COLUMNS, partyImportWarnings, partyRows, partyTemplate } from "@/features/purchases/party-import-model";
import { customerErrorsOf } from "../components/customer-errors";
import {
  checkLegalText, customerChanges, defaultCustomerType, DUP_COUNT_MAX, duplicatesFromParam, duplicatesParam, duplicateWarnings, legalFieldsShown,
  parseDuplicatesParam, withoutDupParam,
} from "../customer-model";
import type { CustomerValues } from "../customer-model";
import { customerSchema } from "../schemas";
import { customerPayload, makeSalesService } from "../service";
import type { SalesRepo } from "../repository";

vi.mock("../repository", () => ({ salesRepo: {} }));

// M5 (migration 20270121000005): a customer's type and legal data on the customers screen, the quick add, the import.

function tr(ns: Record<string, unknown>): ErrorsTranslator {
  const get = (k: string) => k.split(".").reduce<unknown>((o, p) => (o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined), ns);
  const t = ((k: string) => {
    const s = get(k);
    if (typeof s !== "string") throw new Error(`missing ${k}`);
    return s;
  }) as ErrorsTranslator;
  t.has = (k: string) => typeof get(k) === "string";
  return t;
}
const C = "11111111-1111-4111-8111-111111111111";
const K = "22222222-2222-4222-8222-222222222222";
const O = "33333333-3333-4333-8333-333333333333";

describe("the type a new customer starts with (the server's private.customer_default_type)", () => {
  it("wholesale = company; supermarket, other or unknown = individual", () => {
    expect(defaultCustomerType("wholesale")).toBe("company");
    expect(defaultCustomerType("supermarket")).toBe("individual");
    expect(defaultCustomerType("other")).toBe("individual");
    expect(defaultCustomerType(null)).toBe("individual");
  });
});

describe("the legal fields the form shows", () => {
  it("a company: tax number, registration, contact; an individual: the national ID and the passport number (T009)", () => {
    expect(legalFieldsShown("company", {})).toEqual(["taxNumber", "commercialRegistration", "contactName"]);
    expect(legalFieldsShown("individual", {})).toEqual(["nationalId", "passportNo"]);
  });
  it("a field of the other type that holds a value is shown too (nothing stored is hidden)", () => {
    expect(legalFieldsShown("individual", { taxNumber: "300", contactName: " " })).toEqual(["taxNumber", "nationalId", "passportNo"]);
    expect(legalFieldsShown("company", { nationalId: "123" })).toEqual(["taxNumber", "commercialRegistration", "contactName", "nationalId"]);
    expect(legalFieldsShown("company", { passportNo: "P1" })).toEqual(["taxNumber", "commercialRegistration", "contactName", "passportNo"]);
  });
  it("a value the user typed stays shown when the type is switched (fix round 1, I3): the stored and the typed values both count", () => {
    // the full form: an individual's typed national ID, then «شركة»: still shown (and so sent) until it is cleared
    const stored = { taxNumber: null, commercialRegistration: null, contactName: null, nationalId: null };
    const typed = { taxNumber: "", commercialRegistration: "", contactName: "", nationalId: "1234567", email: "" };
    expect(legalFieldsShown("company", stored, typed)).toEqual(["taxNumber", "commercialRegistration", "contactName", "nationalId"]);
    expect(legalFieldsShown("company", stored, { ...typed, nationalId: " " })).toEqual(["taxNumber", "commercialRegistration", "contactName"]);
    // a company's typed tax number and contact, then «فرد»
    expect(legalFieldsShown("individual", stored, { ...typed, nationalId: "", taxNumber: "300", contactName: "أحمد" }))
      .toEqual(["taxNumber", "contactName", "nationalId", "passportNo"]);
    // a stored value stays shown even when the user has emptied the box (so the clear is sent)
    expect(legalFieldsShown("individual", { taxNumber: "300" }, { taxNumber: "" })).toEqual(["taxNumber", "nationalId", "passportNo"]);
  });
  it("the quick add: a tax number typed for a company stays shown after switching to individual; an empty one is hidden", () => {
    expect(legalFieldsShown("individual", { taxNumber: "300" }).includes("taxNumber")).toBe(true);
    expect(legalFieldsShown("individual", { taxNumber: "" }).includes("taxNumber")).toBe(false);
    expect(legalFieldsShown("company", { taxNumber: "" }).includes("taxNumber")).toBe(true);
  });
});

describe("a legal text as the server takes it", () => {
  it("trims spaces and no-break spaces; blank = none; Latin digits in the number fields", () => {
    expect(checkLegalText("taxNumber", "  ٣٠٠-١٢٣\u00a0")).toEqual({ ok: true, value: "300-123" });
    expect(checkLegalText("nationalId", "۱۲۳")).toEqual({ ok: true, value: "123" });
    expect(checkLegalText("contactName", " أحمد ٣ ")).toEqual({ ok: true, value: "أحمد ٣" });
    expect(checkLegalText("commercialRegistration", "   ")).toEqual({ ok: true, value: null });
    expect(checkLegalText("email", undefined)).toEqual({ ok: true, value: null });
  });
  it("refuses what the columns' checks refuse: too long (in characters), control, separator and bidi characters, a bad e-mail", () => {
    expect(checkLegalText("taxNumber", "1".repeat(40)).ok).toBe(true);
    expect(checkLegalText("taxNumber", "1".repeat(41)).ok).toBe(false);
    expect(checkLegalText("commercialRegistration", "2".repeat(61)).ok).toBe(false);
    expect(checkLegalText("contactName", "ا".repeat(200)).ok).toBe(true);
    expect(checkLegalText("contactName", "a\tb").ok).toBe(false);
    expect(checkLegalText("nationalId", "12\u202e34").ok).toBe(false);
    expect(checkLegalText("contactName", "a\u2028b").ok).toBe(false);
    expect(checkLegalText("email", "a@b").ok).toBe(false);
    expect(checkLegalText("email", "a b@example.com").ok).toBe(false);
    expect(checkLegalText("email", " info@example.com ")).toEqual({ ok: true, value: "info@example.com" });
  });
});

describe("the change set and the payload (customer_upsert: a key not sent stays)", () => {
  const before: CustomerValues = { name: "محمد", code: "C00001", phone: null, address: null, currency: "SDG", creditLimit: null,
    paymentTermsDays: null, priceListId: null, branchIds: [], notes: null, customerType: "company", taxNumber: "300", commercialRegistration: null,
    contactName: null, email: null };
  it("sends only the legal fields that changed; a field the form does not carry is never sent", () => {
    expect(customerChanges(before, { ...before, taxNumber: "301", email: "a@example.com" })).toEqual({ taxNumber: "301", email: "a@example.com" });
    expect(customerChanges(before, { ...before, taxNumber: null, customerType: "individual" })).toEqual({ customerType: "individual", taxNumber: null });
    expect(customerChanges(before, { ...before, nationalId: undefined })).toEqual({});
    expect(customerChanges({ ...before, nationalId: "9" }, { ...before })).toEqual({}); // not carried after: not sent (not cleared)
  });
  // fix round 1 (I1): the form fills its boxes with the stored values and cleans them as the server does (Latin digits) before comparing
  const formAfter = (b: CustomerValues, edit: Partial<CustomerValues>): CustomerValues => {
    const clean = (f: "taxNumber" | "commercialRegistration" | "nationalId") => {
      const c = checkLegalText(f, b[f] ?? "");
      return c.ok ? c.value : null;
    };
    return { ...b, taxNumber: clean("taxNumber"), commercialRegistration: clean("commercialRegistration"), nationalId: clean("nationalId"), ...edit };
  };
  it("a stored number with Arabic-Indic digits the user did not touch is never sent: editing only the phone sends only the phone", () => {
    const stored = { ...before, taxNumber: "٣٠٠١٢٣", commercialRegistration: "س ت ۴۵", nationalId: "١٢ ٣" };
    expect(formAfter(stored, {}).taxNumber).toBe("300123");
    expect(customerChanges(stored, formAfter(stored, { phone: "+249912345678" }))).toEqual({ phone: "+249912345678" });
    expect(customerChanges(stored, formAfter(stored, {}))).toEqual({});
  });
  it("... the same with Latin digits", () => {
    const stored = { ...before, taxNumber: "300123", commercialRegistration: "CR 45", nationalId: "12 3" };
    expect(customerChanges(stored, formAfter(stored, { phone: "+249912345678" }))).toEqual({ phone: "+249912345678" });
  });
  it("... but a real change of a number is sent, and clearing it sends null", () => {
    const stored = { ...before, taxNumber: "٣٠٠١٢٣" };
    expect(customerChanges(stored, formAfter(stored, { taxNumber: "300124" }))).toEqual({ taxNumber: "300124" });
    expect(customerChanges(stored, formAfter(stored, { taxNumber: null }))).toEqual({ taxNumber: null });
    // the contact name is not a number: compared as it is
    expect(customerChanges({ ...before, contactName: "مكتب ٣" }, { ...before, contactName: "مكتب 3" })).toEqual({ contactName: "مكتب 3" });
  });
  it("a new customer sends its type and every legal field with a value", () => {
    expect(customerChanges(null, { ...before, code: "", taxNumber: "300", nationalId: "", email: null }))
      .toEqual({ name: "محمد", currency: "SDG", customerType: "company", taxNumber: "300" });
  });
  it("the payload has the RPC's snake_case keys; null clears", () => {
    expect(customerPayload({ id: K, customerType: "company", taxNumber: "300", commercialRegistration: null, nationalId: "9", contactName: "أ", email: null }))
      .toEqual({ id: K, customer_type: "company", tax_number: "300", commercial_registration: null, national_id: "9", contact_name: "أ", email: null });
    expect(customerPayload({ name: "x" })).toEqual({ name: "x" });
  });
  it("the action's schema cleans as the form does and refuses what the server would", () => {
    const r = customerSchema.safeParse({ companyId: C, name: "x", customerType: "company", taxNumber: " ٣٠٠ ", email: "", nationalId: null });
    expect(r.success && r.data).toMatchObject({ customerType: "company", taxNumber: "300", email: null, nationalId: null });
    expect(customerSchema.safeParse({ companyId: C, name: "x", taxNumber: "1".repeat(41) }).success).toBe(false);
    expect(customerSchema.safeParse({ companyId: C, name: "x", email: "nope" }).success).toBe(false);
    expect(customerSchema.safeParse({ companyId: C, name: "x", customerType: "shop" }).success).toBe(false);
    const absent = customerSchema.safeParse({ companyId: C, name: "x" });
    expect(absent.success && ["customerType", "taxNumber", "nationalId", "email"].some((k) => k in absent.data && (absent.data as Record<string, unknown>)[k] !== undefined)).toBe(false);
  });
  it("saveCustomer passes the server's duplicate warnings through", async () => {
    const warning = { code: "TAX_NUMBER_IN_USE", detail: { code: "TAX_NUMBER_IN_USE", field: "tax_number", party_id: O, party_code: "C00007", party_name: "النيل", count: 2 } };
    const upsertCustomer = vi.fn().mockResolvedValue(ok({ id: K, code: "C00008", created: true, customer_type: "company" }, [warning]));
    const svc = makeSalesService({ upsertCustomer } as unknown as SalesRepo);
    const res = await svc.saveCustomer(C, { name: "x", taxNumber: "300" });
    expect(upsertCustomer).toHaveBeenCalledWith(C, { name: "x", tax_number: "300" });
    expect(res.ok && duplicateWarnings(res.warnings)).toEqual([{ field: "tax_number", customerId: O, customerCode: "C00007", customerName: "النيل", count: 2 }]);
  });
});

describe("duplicate warnings (never a refusal)", () => {
  it("reads only well-formed TAX_NUMBER_IN_USE / COMMERCIAL_REGISTRATION_IN_USE warnings (the suppliers' codes and holder keys)", () => {
    expect(duplicateWarnings([
      { code: "COMMERCIAL_REGISTRATION_IN_USE", detail: { field: "commercial_registration", party_id: O, party_code: "A1", party_name: "أ" } },
      { code: "TAX_NUMBER_IN_USE", detail: { field: "commercial_registration", party_id: O, party_code: "A1", party_name: "أ" } },
      { code: "credit_limit", detail: {} },
      { code: "TAX_NUMBER_IN_USE", detail: { field: "tax_number" } },
      // the pre-release shape (before the final fix round) is not read
      { code: "duplicate_identity", detail: { field: "tax_number", customer_id: O, customer_code: "A1", customer_name: "أ" } },
      { code: "TAX_NUMBER_IN_USE", detail: { field: "tax_number", customer_id: O, customer_code: "A1", customer_name: "أ" } },
    ])).toEqual([{ field: "commercial_registration", customerId: O, customerCode: "A1", customerName: "أ", count: 1 }]);
    expect(duplicateWarnings(undefined)).toEqual([]);
  });
  it("travel to a new customer's page as ids and counts only, and come back well-formed", () => {
    const p = duplicatesParam([{ field: "tax_number", customerId: O, customerCode: "A1", customerName: "أ", count: 3 },
      { field: "commercial_registration", customerId: K, customerCode: "A2", customerName: "ب", count: 1 }]);
    expect(p).toBe(`tax_number:${O}:3,commercial_registration:${K}:1`);
    expect(parseDuplicatesParam(p)).toEqual([{ field: "tax_number", customerId: O, count: 3 }, { field: "commercial_registration", customerId: K, count: 1 }]);
    expect(parseDuplicatesParam(`tax_number:${O},commercial_registration:${K},x:y`)).toEqual([
      { field: "tax_number", customerId: O, count: 1 }, { field: "commercial_registration", customerId: K, count: 1 }]);
    expect(parseDuplicatesParam(`national_id:${O}`)).toEqual([]);
    expect(parseDuplicatesParam("tax_number:not-a-uuid")).toEqual([]);
    expect(parseDuplicatesParam(["x"])).toEqual([]);
  });
  it("the count is a bounded whole number (fix round 1, I2): anything else reads as 1; an entry with more parts is dropped", () => {
    for (const bad of ["0", "-2", "2.5", "1e3", "abc", "٣", "", "0002", String(DUP_COUNT_MAX + 1), "9999999"]) {
      expect(parseDuplicatesParam(`tax_number:${O}:${bad}`)).toEqual([{ field: "tax_number", customerId: O, count: 1 }]);
    }
    expect(parseDuplicatesParam(`tax_number:${O}:${DUP_COUNT_MAX}`)).toEqual([{ field: "tax_number", customerId: O, count: DUP_COUNT_MAX }]);
    expect(parseDuplicatesParam(`tax_number:${O}:2:9`)).toEqual([]);
    expect(duplicatesParam([{ field: "tax_number", customerId: O, customerCode: "A1", customerName: "أ", count: 10 ** 9 }])).toBe(`tax_number:${O}:${DUP_COUNT_MAX}`);
  });
  it("the new customer's page names the customers the reader can see, with the count the save answered («and N others» kept)", () => {
    const refs = [{ id: O, code: "A1", name: "أ" }, { id: K, code: "A2", name: "ب" }];
    expect(duplicatesFromParam(parseDuplicatesParam(`tax_number:${O}:4,commercial_registration:${C}:2`), refs, K))
      .toEqual([{ field: "tax_number", customerId: O, customerCode: "A1", customerName: "أ", count: 4 }]);
    expect(duplicatesFromParam([{ field: "tax_number", customerId: K, count: 2 }], refs, K)).toEqual([]); // never the customer himself
  });
});

describe("the cash customer's refusals and the words in both languages", () => {
  const tc = tr(ar.sales.customers.errors);
  const te = tr(ar.errors);
  it("IN_USE on the type or a legal identifier of the cash customer is said as such", () => {
    for (const field of ["customer_type", "tax_number", "commercial_registration", "national_id"]) {
      expect(customerErrorsOf(tc, te, fail("IN_USE", { field, reason: "cash_customer" })).form).toBe(ar.sales.customers.errors.cashIdentity);
    }
    expect(customerErrorsOf(tc, te, fail("IN_USE", { field: "currency", reason: "cash_customer" })).form).toBe(ar.sales.customers.errors.cashCustomer);
  });
  it("a field refusal goes on its field", () => {
    const r = customerErrorsOf(tc, te, fail("VALIDATION_FAILED", { errors: [{ field: "tax_number", code: "invalid" }, { field: "email", code: "invalid" }] }),
      ["name", "taxNumber", "email"]);
    expect(r.fields).toEqual({ taxNumber: ar.sales.customers.errors.field.taxNumber, email: ar.sales.customers.errors.field.email });
  });
  it("every new key exists in Arabic and English", () => {
    for (const lang of [ar, en]) {
      const cu = lang.sales.customers as Record<string, unknown> & { errors: { field: Record<string, string> }; dup: Record<string, string>; quick: Record<string, string> };
      for (const k of ["legal", "legalHint", "type", "typeIndividual", "typeCompany", "taxNumber", "commercialRegistration", "contactName", "nationalId",
        "nationalIdHint", "email", "typeColumn"]) expect(typeof cu[k]).toBe("string");
      for (const k of ["customerType", "taxNumber", "commercialRegistration", "nationalId", "contactName", "email"]) expect(typeof cu.errors.field[k]).toBe("string");
      for (const k of ["intro", "taxNumber", "commercialRegistration", "others"]) expect(typeof cu.dup[k]).toBe("string");
      for (const k of ["taxHint", "continue"]) expect(typeof cu.quick[k]).toBe("string");
      expect(typeof (lang.sales.customers.errors as Record<string, unknown>).cashIdentity).toBe("string");
      // wave-2 merge with M6: one warning rendering for both kinds (the row's own cell); the customer's texts are warnHeld.customers
      // and the shared warnEarlier, under the shared count sentence `warnings`
      const im = lang.purchases.import as Record<string, unknown> & { warnHeld: Record<string, string> };
      expect(typeof im.warnings).toBe("string");
      expect(typeof im.warnHeld.customers).toBe("string");
      expect(typeof im.warnEarlier).toBe("string");
    }
  });
});

describe("the customers import file (import_customers_validate F)", () => {
  it("reads the new columns by their Arabic, English or key headers; an old file keeps working", () => {
    const r = partyRows("customers", [["الاسم", "نوع العميل", "Tax number", "commercial_registration", "الرقم الوطني", "مسؤول التواصل", "Email"],
      ["أ", "شركة", "300", "CR 1", "", "عثمان", "a@example.com"]]);
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([{ name: "أ", customer_type: "شركة", tax_number: "300", commercial_registration: "CR 1", contact_name: "عثمان", email: "a@example.com" }]);
    expect(partyRows("customers", [["الاسم", "الهاتف"], ["ب", "0912345678"]]).rows).toEqual([{ name: "ب", phone: "0912345678" }]);
  });
  it("the template carries the new columns in both languages and reads back clean", () => {
    for (const lang of ["ar", "en"] as const) {
      const table = partyTemplate("customers", lang).replace(/^\uFEFF/, "").trim().split("\r\n").map((l) => l.split(","));
      expect(table[0]).toHaveLength(PARTY_COLUMNS.customers.length);
      const r = partyRows("customers", table);
      expect(r.problems).toEqual([]);
      expect(r.rows[1]).toMatchObject({ customer_type: "شركة", tax_number: "300123456", commercial_registration: "12345" });
    }
  });
  it("the duplicate warnings of the answer, in row order; anything else ignored", () => {
    const m = partyImportWarnings([
      { code: "TAX_NUMBER_IN_USE", row: 4, field: "tax_number", first_row: 2 },
      { code: "COMMERCIAL_REGISTRATION_IN_USE", row: 3, field: "commercial_registration", party_id: O, party_code: "A1", party_name: "أ", count: 1 },
      { code: "ID_EXPIRED", row: 1 },
      { code: "NATIONAL_ID_IN_USE", row: 5, field: "national_id", first_row: 1 },
    ]);
    expect([...m.values()].flat()).toEqual([{ row: 3, field: "commercial_registration", holder: { name: "أ", code: "A1" } }, { row: 4, field: "tax_number", earlierRow: 2 }]);
    expect(partyImportWarnings(null).size).toBe(0);
  });
});

describe("withoutDupParam (wave-2 fix: the duplicate notice is said once)", () => {
  it("drops dup and keeps the other parameters in their order", () => {
    expect(withoutDupParam("/c/sales/customers/x", "?saved=1&dup=tax_number%3Aa%3A2&return=%2Fc%2Fsales%2Fnew")).toBe("/c/sales/customers/x?saved=1&return=%2Fc%2Fsales%2Fnew");
    expect(withoutDupParam("/c/sales/customers/x", "dup=tax_number:a:1")).toBe("/c/sales/customers/x");
  });
  it("no dup: nothing to replace", () => {
    expect(withoutDupParam("/c/sales/customers/x", "?saved=1")).toBeNull();
    expect(withoutDupParam("/c/sales/customers/x", "")).toBeNull();
  });
});
