import { describe, expect, it } from "vitest";
import { supplierSchema } from "../schemas";

// T7-A6: the client limits equal the database's (supplier_bank: bank_account_no 1..40, iban ^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$ = at most 34).
const base = { companyId: "11111111-1111-4111-8111-111111111111" };

describe("supplierSchema bank field lengths", () => {
  it("accepts the longest account number and IBAN the database accepts", () => {
    expect(supplierSchema.safeParse({ ...base, bankAccountNo: "1".repeat(40), iban: "A".repeat(34) }).success).toBe(true);
  });
  it("rejects an account number of 41 characters", () => {
    expect(supplierSchema.safeParse({ ...base, bankAccountNo: "1".repeat(41) }).success).toBe(false);
  });
  it("rejects an IBAN of 35 characters", () => {
    expect(supplierSchema.safeParse({ ...base, iban: "A".repeat(35) }).success).toBe(false);
  });
});
