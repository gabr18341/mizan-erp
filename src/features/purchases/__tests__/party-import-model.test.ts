import { describe, expect, it } from "vitest";
import { PARTY_COLUMNS, applyRowErrors, keyOfPartyHeader, partyImportWarnings, partyRowWarnings, partyRows, partyTemplate, shownWarningRows } from "../party-import-model";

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
    // M5 (20270121000005): the customer's type and legal data, optional columns after the earlier ones
    expect(PARTY_COLUMNS.customers.map((c) => c[0])).toEqual(["name", "phone", "currency", "credit_limit", "payment_terms_days", "branches", "opening_balance",
      "customer_type", "tax_number", "commercial_registration", "national_id", "contact_name", "email"]);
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

describe("one warning shape for the screen (wave-2 merge of M5 and M6)", () => {
  const customers = [
    { code: "duplicate_identity", row: 4, field: "tax_number", other_row: 2 },
    { code: "duplicate_identity", row: 3, field: "commercial_registration", customer_id: "c", customer_code: "C00001", customer_name: "أ", count: 1 },
    { code: "duplicate_identity", row: 3, field: "tax_number", customer_id: "c", customer_code: "C00001", customer_name: "أ", count: 1 },
  ];
  const suppliers = [
    { code: "COMMERCIAL_REGISTRATION_IN_USE", row: 5, field: "commercial_registration", first_row: 1 },
    { code: "TAX_NUMBER_IN_USE", row: 2, field: "tax_number", supplier_id: "s", supplier_code: "S00001", supplier_name: "النيل" },
  ];
  it("reads the customers' duplicate_identity shape, by row and in row order", () => {
    const m = partyImportWarnings("customers", customers);
    expect([...m.keys()]).toEqual([3, 4]);
    expect(m.get(3)).toEqual([{ row: 3, field: "commercial_registration", holder: { name: "أ", code: "C00001" } }, { row: 3, field: "tax_number", holder: { name: "أ", code: "C00001" } }]);
    expect(m.get(4)).toEqual([{ row: 4, field: "tax_number", earlierRow: 2 }]);
  });
  it("reads the suppliers' *_IN_USE shape, by row and in row order", () => {
    const m = partyImportWarnings("suppliers", suppliers);
    expect([...m.keys()]).toEqual([2, 5]);
    expect(m.get(2)).toEqual([{ row: 2, field: "tax_number", holder: { name: "النيل", code: "S00001" } }]);
    expect(m.get(5)).toEqual([{ row: 5, field: "commercial_registration", earlierRow: 1 }]);
  });
  it("a number held by more customers the importer can see keeps how many others (the server's count)", () => {
    const m = partyImportWarnings("customers", [
      { code: "duplicate_identity", row: 2, field: "tax_number", customer_id: "c", customer_code: "C00001", customer_name: "أ", count: 3 },
      { code: "duplicate_identity", row: 3, field: "tax_number", customer_id: "c", customer_code: "C00001", customer_name: "أ", count: "x" },
    ]);
    expect(m.get(2)).toEqual([{ row: 2, field: "tax_number", holder: { name: "أ", code: "C00001", others: 2 } }]);
    expect(m.get(3)).toEqual([{ row: 3, field: "tax_number", holder: { name: "أ", code: "C00001" } }]);
  });
  it("the rows counted are those whose warnings are shown: a row with an error shows its errors only", () => {
    const m = partyImportWarnings("customers", customers);
    expect(shownWarningRows(m, new Set<number>())).toBe(2);
    expect(shownWarningRows(m, new Set([3]))).toBe(1);
    expect(shownWarningRows(m, new Set([3, 4, 9]))).toBe(0);
  });
  it("each kind reads only its own shape; nothing else is a warning", () => {
    expect(partyImportWarnings("suppliers", customers).size).toBe(0);
    expect(partyImportWarnings("customers", suppliers).size).toBe(0);
    expect(partyImportWarnings("customers", null).size).toBe(0);
    expect(partyImportWarnings("suppliers", { warnings: [] }).size).toBe(0);
  });
});
