import { describe, expect, it } from "vitest";
import { EMPTY_IDENTITY, identityChanges, identityCode, identityExpired, identityForm, identityProblems, identitySetResult, latestBirthDay, normalised } from "../identity-model";
import type { IdentityForm } from "../identity-model";

const ctx = { today: "2026-12-19", hiredOn: "2020-01-01" };
const stored: IdentityForm = {
  idType: "national_id", idNumber: "123-456 789", idExpiry: "2031-05-01", nationality: "سوداني", dateOfBirth: "1990-02-03", gender: "male",
  socialInsuranceNo: "SI/77",
};

describe("identity form values (M4)", () => {
  it("shows nothing stored as an empty form, and a stored row as its values", () => {
    expect(identityForm(null)).toEqual(EMPTY_IDENTITY);
    expect(identityForm({ idType: "passport", idNumber: "P1", idExpiry: null, nationality: null, dateOfBirth: "1990-01-01", gender: null, socialInsuranceNo: null }))
      .toEqual({ ...EMPTY_IDENTITY, idType: "passport", idNumber: "P1", dateOfBirth: "1990-01-01" });
  });
  it("writes a number as the server stores it (private.identity_code): ASCII digits, upper case, single blanks, trimmed", () => {
    expect(identityCode(" ١٢٣-٤٥٦  ٧٨٩ ")).toBe("123-456 789");
    expect(identityCode("p۰۱۲\u200f")).toBe("P012");
    expect(identityCode("si/٧٧")).toBe("SI/77");
    expect(identityCode("")).toBe("");
    expect(normalised({ ...EMPTY_IDENTITY, nationality: "  سوداني ", idNumber: "a b" })).toMatchObject({ nationality: "سوداني", idNumber: "A B" });
  });
});

describe("identity rules (private.employee_identity_errors)", () => {
  it("accepts a full identity and an empty one", () => {
    expect(identityProblems(stored, ctx)).toEqual([]);
    expect(identityProblems(EMPTY_IDENTITY, ctx)).toEqual([]);
  });
  it("a number needs its type, a type or an expiry needs a number", () => {
    expect(identityProblems({ ...EMPTY_IDENTITY, idNumber: "A123" }, ctx)).toEqual([{ field: "id_type", code: "required" }]);
    expect(identityProblems({ ...EMPTY_IDENTITY, idType: "passport" }, ctx)).toEqual([{ field: "id_number", code: "required" }]);
    expect(identityProblems({ ...EMPTY_IDENTITY, idExpiry: "2030-01-01" }, ctx)).toEqual([{ field: "id_number", code: "required" }]);
  });
  it("refuses a number of the wrong shape and length", () => {
    expect(identityProblems({ ...stored, idNumber: "AB" }, ctx)).toEqual([{ field: "id_number", code: "invalid" }]);
    expect(identityProblems({ ...stored, idNumber: "12#34" }, ctx)).toEqual([{ field: "id_number", code: "invalid" }]);
    expect(identityProblems({ ...stored, idNumber: "-123" }, ctx)).toEqual([{ field: "id_number", code: "invalid" }]);
    expect(identityProblems({ ...stored, idNumber: "1".repeat(41) }, ctx)).toEqual([{ field: "id_number", code: "invalid" }]);
    expect(identityProblems({ ...stored, idNumber: "1".repeat(40) }, ctx)).toEqual([]);
    expect(identityProblems({ ...stored, socialInsuranceNo: "SI#1" }, ctx)).toEqual([{ field: "social_insurance_no", code: "invalid" }]);
    expect(identityProblems({ ...stored, socialInsuranceNo: "1".repeat(31) }, ctx)).toEqual([{ field: "social_insurance_no", code: "invalid" }]);
  });
  it("judges the dates as the server does: born before today and before the hire, the document after the birth", () => {
    expect(identityProblems({ ...stored, dateOfBirth: "2026-12-19" }, ctx)).toEqual([{ field: "date_of_birth", code: "future" }]);
    expect(identityProblems({ ...stored, dateOfBirth: "2020-06-01" }, ctx)).toEqual([{ field: "date_of_birth", code: "after_hire" }]);
    expect(identityProblems({ ...stored, dateOfBirth: "1899-12-31" }, ctx)).toEqual([{ field: "date_of_birth", code: "invalid" }]);
    expect(identityProblems({ ...stored, idExpiry: "1990-02-03" }, ctx)).toEqual([{ field: "id_expiry", code: "before_birth" }]);
    expect(identityProblems({ ...stored, idExpiry: "2200-01-01" }, ctx)).toEqual([{ field: "id_expiry", code: "invalid" }]);
    // an expired document is no problem (the server stores it and warns)
    expect(identityProblems({ ...stored, idExpiry: "2021-01-01" }, ctx)).toEqual([]);
    expect(identityExpired({ ...stored, idExpiry: "2021-01-01" }, ctx.today)).toBe(true);
    expect(identityExpired(stored, ctx.today)).toBe(false);
    expect(identityExpired(EMPTY_IDENTITY, ctx.today)).toBe(false);
  });
  it("refuses a nationality with a control character or longer than 60", () => {
    expect(identityProblems({ ...stored, nationality: "س\tد" }, ctx)).toEqual([{ field: "nationality", code: "invalid" }]);
    expect(identityProblems({ ...stored, nationality: "س".repeat(61) }, ctx)).toEqual([{ field: "nationality", code: "invalid" }]);
  });
});

describe("the payload of employee_identity_set (a key not sent stays)", () => {
  it("sends nothing when nothing changed, even when typed differently", () => {
    expect(identityChanges(stored, stored)).toEqual({});
    expect(identityChanges(stored, { ...stored, idNumber: " ١٢٣-٤٥٦ ٧٨٩", nationality: "سوداني " })).toEqual({});
  });
  it("sends only the changed keys, in the stored form, and null for a cleared one", () => {
    expect(identityChanges(stored, { ...stored, nationality: "مصري", gender: "", socialInsuranceNo: "" }))
      .toEqual({ nationality: "مصري", gender: null, socialInsuranceNo: null });
    expect(identityChanges(EMPTY_IDENTITY, { ...EMPTY_IDENTITY, idType: "passport", idNumber: "p ٠١٢" })).toEqual({ idType: "passport", idNumber: "P 012" });
  });
});

describe("the date-of-birth field's latest day (the rules' 'future': today or later)", () => {
  it("is the day before the company's day, across months, years and a leap day", () => {
    expect(latestBirthDay("2026-12-19")).toBe("2026-12-18");
    expect(latestBirthDay("2026-03-01")).toBe("2026-02-28");
    expect(latestBirthDay("2024-03-01")).toBe("2024-02-29");
    expect(latestBirthDay("2027-01-01")).toBe("2026-12-31");
  });
  it("is the latest day the rules accept", () => {
    const last = latestBirthDay(ctx.today) ?? "";
    expect(identityProblems({ ...EMPTY_IDENTITY, dateOfBirth: last }, { ...ctx, hiredOn: "" })).toEqual([]);
    expect(identityProblems({ ...EMPTY_IDENTITY, dateOfBirth: ctx.today }, { ...ctx, hiredOn: "" })).toEqual([{ field: "date_of_birth", code: "future" }]);
  });
  it("gives no limit for a day it cannot read", () => {
    expect(latestBirthDay("")).toBeUndefined();
    expect(latestBirthDay("19/12/2026")).toBeUndefined();
  });
});

describe("identitySetResult (20270121000004 H)", () => {
  it("turns the unraised collision answer into DUPLICATE {field}", () => {
    expect(identitySetResult({ ok: true, data: { ok: false, code: "DUPLICATE", field: "id_number", employee_id: "e" }, warnings: [] }))
      .toEqual({ ok: false, code: "DUPLICATE", detail: { field: "id_number" } });
  });
  it("passes a saved identity and a raised error through", () => {
    const saved = { ok: true as const, data: { employee_id: "e", changed: true }, warnings: [] };
    expect(identitySetResult(saved)).toBe(saved);
    const raised = { ok: false as const, code: "DUPLICATE" as const, detail: { field: "social_insurance_no" } };
    expect(identitySetResult(raised)).toBe(raised);
  });
});
