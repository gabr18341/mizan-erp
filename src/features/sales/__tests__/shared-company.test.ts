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
  it("an Arabic page: the legal name, the English name under it, the tax number, the commercial registration, and the address, phone and email on one line", () => {
    const l = sharedCompanyLines(FULL, { en: false, both: false });
    expect(l).toEqual({
      title: "شركة الأمل للتجارة", nameEn: "Al Amal Trading", taxNumber: "300123456700003", commercialRegistration: "CR-998",
      contact: "شارع المك نمر، الخرطوم، السودان · +249 155 000 111 · info@amal.example",
    });
    expect(hasIdentityLines(l)).toBe(true);
  });
  it("every language keeps the registered legal name as the title and adds the English name under it when set (as the A4 print)", () => {
    // an English-only page: the legal name is still the title (a tax invoice names its registered seller); the English name is the extra line
    expect(sharedCompanyLines(FULL, { en: true, both: false })).toEqual({
      title: "شركة الأمل للتجارة", nameEn: "Al Amal Trading", taxNumber: "300123456700003", commercialRegistration: "CR-998",
      contact: "شارع المك نمر, الخرطوم, السودان · +249 155 000 111 · info@amal.example",
    });
    expect(sharedCompanyLines(FULL, { en: false, both: true })).toMatchObject({ title: "شركة الأمل للتجارة", nameEn: "Al Amal Trading" });
    expect(sharedCompanyLines(FULL, { en: true, both: true })).toMatchObject({ title: "شركة الأمل للتجارة", nameEn: "Al Amal Trading" });
    // no legal name: the company name is the title on every language, the English name under it
    for (const opts of [{ en: false, both: false }, { en: true, both: false }, { en: true, both: true }]) {
      expect(sharedCompanyLines({ ...FULL, legal_name: null }, opts)).toMatchObject({ title: "بقالة الأمل", nameEn: "Al Amal Trading" });
    }
    // no English name: no extra line, on any page
    expect(sharedCompanyLines({ ...FULL, name_en: null }, { en: true, both: false })).toMatchObject({ title: "شركة الأمل للتجارة", nameEn: null });
    expect(sharedCompanyLines({ ...FULL, name_en: "  " }, { en: false, both: true }).nameEn).toBeNull();
    // the English name equal to the title is not printed twice
    expect(sharedCompanyLines({ name: "Amal", name_en: "Amal" }, { en: true, both: false })).toMatchObject({ title: "Amal", nameEn: null });
    // an English name alone is enough to show the block
    expect(hasIdentityLines(sharedCompanyLines({ name: "x", name_en: "Amal" }, { en: false, both: false }))).toBe(true);
  });
  it("a tax number alone is enough to show the block; only what is set is shown", () => {
    const l = sharedCompanyLines({ name: "x", tax_number: "300" }, { en: false, both: false });
    expect(l).toEqual({ title: "x", nameEn: null, taxNumber: "300", commercialRegistration: null, contact: null });
    expect(hasIdentityLines(l)).toBe(true);
    expect(sharedCompanyLines({ name: "x", phone: "0912" }, { en: false, both: false }).contact).toBe("0912");
  });
});
