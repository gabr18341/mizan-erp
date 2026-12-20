import { describe, expect, it } from "vitest";
import {
  BANK_CHANGE_DAYS, EMPTY_SUPPLIER_EXTRA, SUPPLIER_BANK_FIELDS, SUPPLIER_ID_FIELDS, bankChangeNotice, bankChangeRecent, cleanSupplierValue, ibanValid, memberName,
  storedSupplierExtra, supplierDuplicates, supplierExtraPayload, supplierExtraProblems, supplierFieldProblem, zonedDay,
} from "../supplier-identity-model";

// M6 (migration 20270121000006): the form's rules are the server's (private.supplier_identity_value); pgTAP purchases_supplier_identity
// checks the server, these the browser side.
describe("cleanSupplierValue (the stored form)", () => {
  it("trims blanks and invisible marks at both ends; blank is null (clears)", () => {
    expect(cleanSupplierValue("tax_number", "  300-123 ")).toBe("300-123");
    expect(cleanSupplierValue("contact_name", "\u00a0\u200fعثمان علي\ufeff")).toBe("عثمان علي");
    expect(cleanSupplierValue("email", "   ")).toBeNull();
    expect(cleanSupplierValue("bank_name", null)).toBeNull();
  });
  it("the tax number and the registration: Arabic-Indic and Persian digits as ASCII, everything else as typed (wave-2 fix: as a customer's)", () => {
    expect(cleanSupplierValue("tax_number", "٣٠٠")).toBe("300");
    expect(cleanSupplierValue("tax_number", " ۳۰۰-۱۲۳ ")).toBe("300-123");
    expect(cleanSupplierValue("commercial_registration", "س.ت ٧٧/٢٠٢٤")).toBe("س.ت 77/2024");
    expect(cleanSupplierValue("contact_name", "علي ٣")).toBe("علي ٣"); // a name keeps its digits
  });
  it("an account number: ASCII digits, single blanks", () => {
    expect(cleanSupplierValue("bank_account_no", " ٠١٢٣   ٤٥٦٧ ")).toBe("0123 4567");
    expect(cleanSupplierValue("bank_account_no", "۱۲۳")).toBe("123");
  });
  it("an IBAN: compact, upper case, ASCII digits", () => {
    expect(cleanSupplierValue("iban", "sd21 2901-0501 2340 ٠١")).toBe("SD2129010501234001");
  });
});

describe("ibanValid (ISO 13616, as private.iban_valid)", () => {
  it.each(["GB82WEST12345698765432", "SA0380000000608010167519", "AE070331234567890123456", "SD2129010501234001", "EG380019000500000000263180002"])(
    "%s passes", (iban) => expect(ibanValid(iban)).toBe(true));
  it("a changed digit, swapped check digits or the wrong shape fail", () => {
    expect(ibanValid("GB82WEST12345698765433")).toBe(false);
    expect(ibanValid("GB28WEST12345698765432")).toBe(false);
    expect(ibanValid("gb82WEST12345698765432")).toBe(false);
    expect(ibanValid("SD21290105")).toBe(false);
  });
});

describe("supplierFieldProblem (the server's codes)", () => {
  it("blank is fine (none)", () => {
    for (const f of [...SUPPLIER_ID_FIELDS, ...SUPPLIER_BANK_FIELDS]) expect(supplierFieldProblem(f, "  ")).toBeNull();
  });
  it("lengths: tax 40, registration 60, contact 200, bank name 100, account 40", () => {
    expect(supplierFieldProblem("tax_number", "1".repeat(40))).toBeNull();
    expect(supplierFieldProblem("tax_number", "1".repeat(41))).toBe("invalid");
    expect(supplierFieldProblem("commercial_registration", "1".repeat(61))).toBe("invalid");
    expect(supplierFieldProblem("contact_name", "م".repeat(200))).toBeNull();
    expect(supplierFieldProblem("contact_name", "م".repeat(201))).toBe("invalid");
    expect(supplierFieldProblem("bank_name", "ب".repeat(101))).toBe("invalid");
    expect(supplierFieldProblem("bank_account_no", "1".repeat(41))).toBe("invalid");
  });
  it("a line break, tab or bidi override inside is refused", () => {
    expect(supplierFieldProblem("commercial_registration", "12\n34")).toBe("invalid");
    expect(supplierFieldProblem("bank_name", "بنك\tالخرطوم")).toBe("invalid");
    expect(supplierFieldProblem("contact_name", "علي\u202eمحمد")).toBe("invalid");
    expect(supplierFieldProblem("tax_number", "12\u2028")).toBeNull(); // at the end it is trimmed, as the server trims it
  });
  it("e-mail: one @, a dot in the domain, no blank", () => {
    expect(supplierFieldProblem("email", "sales@example.com")).toBeNull();
    expect(supplierFieldProblem("email", "a@b")).toBe("invalid");
    expect(supplierFieldProblem("email", "a b@example.com")).toBe("invalid");
    expect(supplierFieldProblem("email", "no-at.sd")).toBe("invalid");
  });
  it("account number: digits, letters, blanks, . / - and a leading +; local formats are never refused for not being an IBAN", () => {
    for (const ok of ["1234567", "0123 4567", "+249912345678", "BK-77/12.5", "٠١٢٣"]) expect(supplierFieldProblem("bank_account_no", ok)).toBeNull();
    for (const bad of ["12#3", "حساب 12", "-123", "123-", "+"]) expect(supplierFieldProblem("bank_account_no", bad)).toBe("invalid");
  });
  it("IBAN: the wrong shape is invalid, wrong check digits are checksum", () => {
    expect(supplierFieldProblem("iban", "sd21 2901 0501 2340 01")).toBeNull();
    expect(supplierFieldProblem("iban", "SD21 2901")).toBe("invalid");
    expect(supplierFieldProblem("iban", "1234567")).toBe("invalid");
    expect(supplierFieldProblem("iban", "SD2129010501234002")).toBe("checksum");
  });
  it("supplierExtraProblems checks only the fields the form shows", () => {
    const form = { ...EMPTY_SUPPLIER_EXTRA, email: "x", iban: "SD2129010501234002" };
    expect(supplierExtraProblems(form, SUPPLIER_ID_FIELDS)).toEqual({ email: "invalid" });
    expect(supplierExtraProblems(form, [...SUPPLIER_ID_FIELDS, ...SUPPLIER_BANK_FIELDS])).toEqual({ email: "invalid", iban: "checksum" });
  });
});

describe("supplierExtraPayload (only what changed)", () => {
  const stored = storedSupplierExtra({ taxNumber: "300", commercialRegistration: null, contactName: "سامي", email: null },
    { bankName: "بنك الخرطوم", bankAccountNo: "1234567", iban: null });
  const all = [...SUPPLIER_ID_FIELDS, ...SUPPLIER_BANK_FIELDS];
  it("nothing changed: nothing sent (a save of the name is warned of no duplicate and re-sends no bank value)", () => {
    expect(supplierExtraPayload({ ...stored, tax_number: " 300 ", bank_account_no: "١٢٣٤٥٦٧" }, stored, all)).toEqual({});
  });
  it("an untouched number is never re-sent, whatever digits it is shown or typed with (wave-2 fix: compared normalised)", () => {
    expect(supplierExtraPayload({ ...stored, tax_number: "٣٠٠" }, stored, all)).toEqual({});
    expect(supplierExtraPayload({ ...stored, tax_number: "۳۰۰" }, stored, all)).toEqual({});
    // a stored value with Arabic-Indic digits (the check refuses one now; the comparison does not rely on it) is not re-sent either
    const old = storedSupplierExtra({ taxNumber: "٣٠٠", commercialRegistration: "CR ٧٧", contactName: null, email: null }, null);
    expect(supplierExtraPayload(old, old, SUPPLIER_ID_FIELDS)).toEqual({});
    // a real change is sent with ASCII digits
    expect(supplierExtraPayload({ ...stored, tax_number: "٣٠١" }, stored, all)).toEqual({ tax_number: "301" });
  });
  it("a changed value is sent cleaned; a blanked one is null", () => {
    expect(supplierExtraPayload({ ...stored, iban: "gb82 west 1234 5698 7654 32", contact_name: "" }, stored, all))
      .toEqual({ iban: "GB82WEST12345698765432", contact_name: null });
  });
  it("a new supplier sends every filled field", () => {
    expect(supplierExtraPayload({ ...EMPTY_SUPPLIER_EXTRA, tax_number: "9", bank_name: "بنك" }, EMPTY_SUPPLIER_EXTRA, all)).toEqual({ tax_number: "9", bank_name: "بنك" });
  });
  it("a member who may not read the bank data sends none of its keys", () => {
    expect(supplierExtraPayload({ ...stored, bank_name: "", email: "a@example.com" }, stored, SUPPLIER_ID_FIELDS)).toEqual({ email: "a@example.com" });
  });
});

describe("supplierDuplicates", () => {
  it("reads the server's duplicate warnings and ignores the rest", () => {
    expect(supplierDuplicates([
      { code: "TAX_NUMBER_IN_USE", detail: { code: "TAX_NUMBER_IN_USE", field: "tax_number", party_id: "s1", party_code: "S00001", party_name: "النيل", count: 1 } },
      { code: "NEGATIVE_STOCK", detail: {} },
      { code: "COMMERCIAL_REGISTRATION_IN_USE", detail: { party_id: "s2", party_code: "S00002", party_name: "الخليج" } },
      { code: "TAX_NUMBER_IN_USE", detail: {} },
      // the pre-release holder keys (before the final fix round: one shape with the customers') are not read
      { code: "TAX_NUMBER_IN_USE", detail: { supplier_id: "s3", supplier_code: "S00003", supplier_name: "س" } },
    ])).toEqual([
      { field: "tax_number", supplierId: "s1", supplierCode: "S00001", supplierName: "النيل" },
      { field: "commercial_registration", supplierId: "s2", supplierCode: "S00002", supplierName: "الخليج" },
    ]);
    expect(supplierDuplicates(undefined)).toEqual([]);
  });
});

describe("bankChangeRecent / bankChangeNotice (the payment screen's warning)", () => {
  const now = new Date("2026-12-19T12:00:00Z");
  it("warns for 30 days", () => {
    expect(BANK_CHANGE_DAYS).toBe(30);
    expect(bankChangeRecent("2026-12-19T11:00:00Z", now)).toBe(true);
    expect(bankChangeRecent("2026-11-19T12:00:01Z", now)).toBe(true);
    expect(bankChangeRecent("2026-11-19T12:00:00Z", now)).toBe(false);
    expect(bankChangeRecent("2026-01-01T00:00:00Z", now)).toBe(false);
  });
  it("a stamp after now (a skewed clock) counts; none or garbage does not", () => {
    expect(bankChangeRecent("2026-12-20T00:00:00Z", now)).toBe(true);
    expect(bankChangeRecent(null, now)).toBe(false);
    expect(bankChangeRecent("not a date", now)).toBe(false);
  });
  it("the notice names the day and the member, or nothing", () => {
    expect(bankChangeNotice({ changedAt: "2026-12-10T08:00:00Z", changedByName: "acc@example.com" }, now)).toEqual({ at: "2026-12-10T08:00:00Z", by: "acc@example.com", kind: "changed" });
    expect(bankChangeNotice({ changedAt: "2026-10-10T08:00:00Z", changedByName: "acc@example.com" }, now)).toBeNull();
    expect(bankChangeNotice(null, now)).toBeNull();
  });
  const roleLabel = (r: string) => ({ owner: "المالك", accountant: "محاسب" })[r] ?? r;
  it("the owner, who has no e-mail, is named by their role (the house rule: email ?? role label)", () => {
    const owner = { changedAt: "2026-12-10T08:00:00Z", changedByName: null, changedByRole: "owner", firstEntry: false };
    expect(bankChangeNotice(owner, now, { roleLabel })).toEqual({ at: "2026-12-10T08:00:00Z", by: "المالك", kind: "changed" });
    expect(bankChangeNotice({ ...owner, changedByName: "acc@example.com", changedByRole: "accountant" }, now, { roleLabel })?.by).toBe("acc@example.com");
    // a member who is no longer known (no row): not named
    expect(bankChangeNotice({ ...owner, changedByRole: null }, now, { roleLabel })?.by).toBeNull();
  });
  it("a first entry is told from a change; an unknown one is a change (the safer reading)", () => {
    const at = "2026-12-10T08:00:00Z";
    expect(bankChangeNotice({ changedAt: at, changedByName: "a@example.org", firstEntry: true }, now)?.kind).toBe("entered");
    expect(bankChangeNotice({ changedAt: at, changedByName: "a@example.org", firstEntry: false }, now)?.kind).toBe("changed");
    expect(bankChangeNotice({ changedAt: at, changedByName: "a@example.org" }, now)?.kind).toBe("changed");
    // an old first entry is no notice at all
    expect(bankChangeNotice({ changedAt: "2026-10-10T08:00:00Z", changedByName: "a@example.org", firstEntry: true }, now)).toBeNull();
  });
});

describe("memberName", () => {
  const roleLabel = (r: string) => (r === "owner" ? "Owner" : r);
  it("the e-mail, else the role's label, else nobody", () => {
    expect(memberName("acc@example.com", "accountant", roleLabel)).toBe("acc@example.com");
    expect(memberName(null, "owner", roleLabel)).toBe("Owner");
    expect(memberName("", "owner", roleLabel)).toBe("Owner");
    expect(memberName(null, null, roleLabel)).toBeNull();
  });
});

describe("zonedDay", () => {
  it("is the company's day, not UTC's", () => {
    expect(zonedDay("2026-12-18T23:30:00Z", "Africa/Khartoum")).toBe("2026-12-19");
    expect(zonedDay("2026-12-18T21:30:00Z", "Africa/Khartoum")).toBe("2026-12-18");
    expect(zonedDay("2026-12-18T23:30:00Z", "Not/AZone")).toBe("2026-12-18");
    expect(zonedDay("garbage", "Africa/Khartoum")).toBe("");
  });
});
