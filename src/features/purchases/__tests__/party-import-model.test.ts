import { describe, expect, it } from "vitest";
import { PARTY_COLUMNS, applyRowErrors, keyOfPartyHeader, partyRowWarnings, partyRows, partyTemplate } from "../party-import-model";

describe("the suppliers / customers import: columns (carry 2)", () => {
  it("reads Arabic, English and key headers, spaces and case ignored", () => {
    expect(keyOfPartyHeader("suppliers", "الاسم")).toBe("name");
    expect(keyOfPartyHeader("suppliers", " Payment  terms (days) ")).toBe("payment_terms_days");
    expect(keyOfPartyHeader("customers", "credit_limit")).toBe("credit_limit");
    expect(keyOfPartyHeader("customers", "فرع الرصيد")).toBeNull(); // a supplier column, not a customer one
  });
  it("only the keys the RPCs take", () => {
    // M6 (deliberate): the seven optional legal, contact and bank columns of import_suppliers_validate (20270121000006 H)
    expect(PARTY_COLUMNS.suppliers.map((c) => c[0])).toEqual(["name", "phone", "address", "currency", "payment_terms_days", "notes", "opening_balance", "branch",
      "tax_number", "commercial_registration", "contact_name", "email", "bank_name", "bank_account_no", "iban"]);
    expect(PARTY_COLUMNS.customers.map((c) => c[0])).toEqual(["name", "phone", "currency", "credit_limit", "payment_terms_days", "branches", "opening_balance"]);
  });
});

describe("rows", () => {
  it("maps cells to keys, skips blank rows and records the file line", () => {
    const r = partyRows("suppliers", [[], ["الاسم", "الهاتف", "الرصيد الافتتاحي"], ["أ", "0912345678", 1500], ["", "", ""], ["ب", "", ""]]);
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([{ name: "أ", phone: "0912345678", opening_balance: "1500" }, { name: "ب" }]);
    expect(r.lines).toEqual([3, 5]);
  });
  it("says what is wrong with the header", () => {
    expect(partyRows("customers", [["Phone", "Phone", "Colour"]]).problems).toEqual([
      { code: "duplicate_column", column: "phone" }, { code: "unknown_column", column: "Colour" }, { code: "missing_column", column: "name" },
    ]);
    expect(partyRows("customers", []).problems).toEqual([{ code: "empty_file" }]);
  });
  it("refuses a file above the RPC's row limit", () => {
    const table = [["name"], ...Array.from({ length: 1001 }, (_, i) => [`c${i}`])];
    expect(partyRows("customers", table).problems).toEqual([{ code: "too_many_rows", max: 1000 }]);
  });
  it("the template reads back clean", () => {
    for (const kind of ["suppliers", "customers"] as const) {
      const csv = partyTemplate(kind, "ar").replace(/^\uFEFF/, "");
      const table = csv.trim().split("\r\n").map((l) => l.split(","));
      const r = partyRows(kind, table);
      expect(r.problems).toEqual([]);
      expect(r.rows.length).toBe(2);
    }
  });
});

describe("the row errors of an apply (fix round 1, M-6)", () => {
  it("rows found again at apply, a row's own refusal, or none", () => {
    expect(applyRowErrors({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ row: 3, field: "name", code: "duplicate" }] } }))
      .toEqual([{ row: 3, field: "name", code: "duplicate" }]);
    expect(applyRowErrors({ ok: false, code: "VALIDATION_FAILED", detail: { row: 7, errors: [{ field: "opening_balance", code: "no_exchange_rate" }] } }))
      .toEqual([{ row: 7, field: "opening_balance", code: "no_exchange_rate" }]);
    expect(applyRowErrors({ ok: false, code: "PERIOD_CLOSED", detail: { row: 2 } })).toEqual([{ row: 2, field: "name", code: "period_closed" }]);
    expect(applyRowErrors({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "rows", code: "too_many_rows", max: 1000 }] } })).toEqual([]);
    expect(applyRowErrors({ ok: true })).toEqual([]);
  });
});

describe("the suppliers import's new columns and warnings (M6)", () => {
  it("reads the new headers in both languages; an old file maps as before", () => {
    expect(keyOfPartyHeader("suppliers", "الرقم الضريبي")).toBe("tax_number");
    expect(keyOfPartyHeader("suppliers", "IBAN")).toBe("iban");
    expect(keyOfPartyHeader("suppliers", "رقم الحساب")).toBe("bank_account_no");
    expect(keyOfPartyHeader("customers", "الآيبان")).toBeNull();
    expect(partyRows("suppliers", [["الاسم", "الهاتف"], ["أ", "0912345678"]]).rows).toEqual([{ name: "أ", phone: "0912345678" }]);
  });
  it("the template carries the new columns with sample values that read back", () => {
    const csv = partyTemplate("suppliers", "en").replace(/^\uFEFF/, "");
    const r = partyRows("suppliers", csv.trim().split("\r\n").map((l) => l.split(",")));
    expect(r.rows[0]).toMatchObject({ tax_number: "300123456", contact_name: "عثمان علي", bank_name: "بنك الخرطوم", bank_account_no: "1234567" });
    expect(r.rows[1].iban).toBe("AE070331234567890123456");
  });
  it("groups the duplicate-number warnings by row and ignores the rest", () => {
    const m = partyRowWarnings([
      { code: "TAX_NUMBER_IN_USE", row: 1, field: "tax_number", supplier_id: "s", supplier_code: "S00001", supplier_name: "النيل" },
      { code: "COMMERCIAL_REGISTRATION_IN_USE", row: 3, field: "commercial_registration", first_row: 2 },
      { code: "TAX_NUMBER_IN_USE", row: 1, field: "tax_number", first_row: 0, supplier_name: "x" },
      { code: "id_expired", row: 4 },
      null,
    ]);
    expect(m.get(1)).toEqual([{ row: 1, field: "tax_number", supplierName: "النيل", supplierCode: "S00001" }, { row: 1, field: "tax_number", firstRow: 0 }]);
    expect(m.get(3)).toEqual([{ row: 3, field: "commercial_registration", firstRow: 2 }]);
    expect(m.has(4)).toBe(false);
    expect(partyRowWarnings(undefined).size).toBe(0);
  });
});
