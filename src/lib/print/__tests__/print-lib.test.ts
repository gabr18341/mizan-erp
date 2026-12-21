import { describe, expect, it } from "vitest";
import { amountInWords } from "../amount-words";
import { hasIdentityLines, printCompany } from "../company";

describe("amountInWords (Arabic)", () => {
  it.each([
    ["0", "فقط صفر جنيه سوداني لا غير"],
    ["1", "فقط واحد جنيه سوداني لا غير"],
    ["12", "فقط اثنا عشر جنيه سوداني لا غير"],
    ["21", "فقط واحد وعشرون جنيه سوداني لا غير"],
    ["100", "فقط مائة جنيه سوداني لا غير"],
    ["205", "فقط مئتان وخمسة جنيه سوداني لا غير"],
    ["1000", "فقط ألف جنيه سوداني لا غير"],
    ["2000", "فقط ألفان جنيه سوداني لا غير"],
    ["3000", "فقط ثلاثة آلاف جنيه سوداني لا غير"],
    ["11000", "فقط أحد عشر ألف جنيه سوداني لا غير"],
    ["500000", "فقط خمسمائة ألف جنيه سوداني لا غير"],
    ["1900950", "فقط مليون وتسعمائة ألف وتسعمائة وخمسون جنيه سوداني لا غير"],
    ["3000000", "فقط ثلاثة ملايين جنيه سوداني لا غير"],
    ["19400.50", "فقط تسعة عشر ألف وأربعمائة جنيه سوداني وخمسون قرش لا غير"],
  ])("%s", (v, words) => {
    expect(amountInWords(v, "SDG", "ar")).toBe(words);
  });
  it("names the dollar and the cent", () => {
    expect(amountInWords("250.05", "USD", "ar")).toBe("فقط مئتان وخمسون دولار أمريكي وخمسة سنت لا غير");
  });
  it("writes a negative amount by its size, and refuses what is not an amount or is too large", () => {
    expect(amountInWords("-5", "SDG", "ar")).toBe("فقط خمسة جنيه سوداني لا غير");
    expect(amountInWords("abc", "SDG", "ar")).toBeNull();
    expect(amountInWords("1000000000000", "SDG", "ar")).toBeNull();
  });
});

describe("amountInWords (English)", () => {
  it.each([
    ["1", "SDG", "One Sudanese pound only"],
    ["1900950", "SDG", "One million nine hundred thousand nine hundred fifty Sudanese pounds only"],
    ["42.01", "USD", "Forty-two US dollars and one cent only"],
    ["0.75", "USD", "Zero US dollars and seventy-five cents only"],
  ] as const)("%s %s", (v, cur, words) => {
    expect(amountInWords(v, cur, "en")).toBe(words);
  });
});

describe("printCompany", () => {
  it("is the name alone for a company with nothing else set (an older server)", () => {
    const c = printCompany({ name: "بقالة النيل" }, { en: false });
    expect(c).toEqual({ title: "بقالة النيل", nameEn: null, taxNumber: null, commercialRegistration: null, contact: null, branch: null });
    expect(hasIdentityLines(c)).toBe(false);
  });
  it("prints the legal name, the English name, the numbers, the contact and the branch", () => {
    const c = printCompany({
      name: "النيل", legal_name: " شركة النيل للتجارة ", name_en: "Nile Trading", tax_number: "300123", commercial_registration: "1010",
      address: "شارع الجمهورية", city: "الخرطوم", country: null, phone: "0912", email: " ",
    }, { en: false, branch: { name_ar: "فرع السوق", name_en: "Souq branch", address: null, phone: "0913" } });
    expect(c).toEqual({ title: "شركة النيل للتجارة", nameEn: "Nile Trading", taxNumber: "300123", commercialRegistration: "1010",
      contact: "شارع الجمهورية، الخرطوم · 0912", branch: "فرع السوق · 0913" });
    expect(printCompany({ name: "x", city: "Khartoum", country: "Sudan" }, { en: true, branch: { name_ar: "فرع", name_en: "Branch" } }))
      .toMatchObject({ contact: "Khartoum, Sudan", branch: "Branch" });
  });
  it("drops an English name equal to the title", () => {
    expect(printCompany({ name: "Nile", name_en: "Nile" }, { en: true }).nameEn).toBeNull();
  });
});
