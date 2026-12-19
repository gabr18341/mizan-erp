import { describe, expect, it } from "vitest";
import { hasIdentityLines, sharedCompanyLines } from "../components/shared-company";

// Mizan missing fields M3 (migration 20270121000003): the company's legal identity on the public share page (public_document_view `company`).

const FULL = {
  name: "بقالة الأمل", legal_name: "شركة الأمل للتجارة", name_en: "Al Amal Trading", tax_number: "300123456700003", commercial_registration: "CR-998",
  address: "شارع المك نمر", city: "الخرطوم", country: "السودان", phone: "+249 155 000 111", email: "info@amal.example",
};

describe("the seller's lines on a shared document", () => {
  it("an older server ({name} only) or empty fields: the name alone, nothing under it — the page as before", () => {
    for (const company of [{ name: "بقالة الأمل" }, { name: "بقالة الأمل", legal_name: null, tax_number: " ", name_en: null, phone: "" }]) {
      const l = sharedCompanyLines(company, { en: false, both: false });
      expect(l).toEqual({ title: "بقالة الأمل", nameEn: null, taxNumber: null, commercialRegistration: null, contact: null });
      expect(hasIdentityLines(l)).toBe(false);
      expect(sharedCompanyLines(company, { en: true, both: false }).title).toBe("بقالة الأمل");
    }
  });
  it("an Arabic page: the legal name, the tax number, the commercial registration, and the address, phone and email on one line", () => {
    const l = sharedCompanyLines(FULL, { en: false, both: false });
    expect(l).toEqual({
      title: "شركة الأمل للتجارة", nameEn: null, taxNumber: "300123456700003", commercialRegistration: "CR-998",
      contact: "شارع المك نمر، الخرطوم، السودان · +249 155 000 111 · info@amal.example",
    });
    expect(hasIdentityLines(l)).toBe(true);
  });
  it("an English page uses the English name when set; a two-language page keeps the legal name and adds the English one under it", () => {
    expect(sharedCompanyLines(FULL, { en: true, both: false })).toMatchObject({ title: "Al Amal Trading", nameEn: null, contact: "شارع المك نمر, الخرطوم, السودان · +249 155 000 111 · info@amal.example" });
    expect(sharedCompanyLines({ ...FULL, name_en: null }, { en: true, both: false }).title).toBe("شركة الأمل للتجارة");
    expect(sharedCompanyLines(FULL, { en: false, both: true })).toMatchObject({ title: "شركة الأمل للتجارة", nameEn: "Al Amal Trading" });
  });
  it("a tax number alone is enough to show the block; only what is set is shown", () => {
    const l = sharedCompanyLines({ name: "x", tax_number: "300" }, { en: false, both: false });
    expect(l).toEqual({ title: "x", nameEn: null, taxNumber: "300", commercialRegistration: null, contact: null });
    expect(hasIdentityLines(l)).toBe(true);
    expect(sharedCompanyLines({ name: "x", phone: "0912" }, { en: false, both: false }).contact).toBe("0912");
  });
});
