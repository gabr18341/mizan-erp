import { describe, expect, it } from "vitest";
import { identitySchema } from "../schemas";

// T7-A6: employee_identity.social_insurance_no is 1..30 characters in the database.
const base = { companyId: "11111111-1111-4111-8111-111111111111", employeeId: "22222222-2222-4222-8222-222222222222" };

describe("identitySchema social insurance number length", () => {
  it("accepts 30 characters", () => {
    expect(identitySchema.safeParse({ ...base, socialInsuranceNo: "1".repeat(30) }).success).toBe(true);
  });
  it("rejects 31 characters", () => {
    expect(identitySchema.safeParse({ ...base, socialInsuranceNo: "1".repeat(31) }).success).toBe(false);
  });
});
