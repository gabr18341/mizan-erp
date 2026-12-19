import { describe, expect, it } from "vitest";
import { PARTY_COLUMNS, applyRowErrors, keyOfPartyHeader, partyRows, partyTemplate } from "../party-import-model";

describe("the suppliers / customers import: columns (carry 2)", () => {
  it("reads Arabic, English and key headers, spaces and case ignored", () => {
    expect(keyOfPartyHeader("suppliers", "الاسم")).toBe("name");
    expect(keyOfPartyHeader("suppliers", " Payment  terms (days) ")).toBe("payment_terms_days");
    expect(keyOfPartyHeader("customers", "credit_limit")).toBe("credit_limit");
    expect(keyOfPartyHeader("customers", "فرع الرصيد")).toBeNull(); // a supplier column, not a customer one
  });
  it("only the keys the RPCs take", () => {
    expect(PARTY_COLUMNS.suppliers.map((c) => c[0])).toEqual(["name", "phone", "address", "currency", "payment_terms_days", "notes", "opening_balance", "branch"]);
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
