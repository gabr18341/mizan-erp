import { describe, expect, it } from "vitest";
import { amountInWords } from "../amount-words";
import { printCompany, sellerSnapshot } from "../company";

describe("amountInWords (Arabic)", () => {
  it.each([
    ["0", "صفر جنيه سوداني"],
    ["1", "جنيه سوداني واحد"],
    ["2", "جنيهان سودانيان"],
    ["3", "ثلاثة جنيهات سودانية"],
    ["10", "عشرة جنيهات سودانية"],
    ["11", "أحد عشر جنيهاً سودانياً"],
    ["12", "اثنا عشر جنيهاً سودانياً"],
    ["21", "واحد وعشرون جنيهاً سودانياً"],
    ["99", "تسعة وتسعون جنيهاً سودانياً"],
    ["100", "مائة جنيه سوداني"],
    ["200", "مائتا جنيه سوداني"],
    // one and two never stand before the noun they count
    ["101", "مائة جنيه سوداني وجنيه واحد"],
    ["102", "مائة جنيه سوداني وجنيهان"],
    ["202", "مائتا جنيه سوداني وجنيهان"],
    ["1001", "ألف جنيه سوداني وجنيه واحد"],
    ["1002.02", "ألف جنيه سوداني وجنيهان وقرشان"],
    ["1101", "ألف ومائة جنيه سوداني وجنيه واحد"],
    ["100001", "مائة ألف جنيه سوداني وجنيه واحد"],
    ["101000", "مائة ألف وألف جنيه سوداني"],
    ["102000", "مائة ألف وألفا جنيه سوداني"],
    ["202500", "مائتا ألف وألفان وخمسمائة جنيه سوداني"],
    ["101101", "مائة ألف وألف ومائة جنيه سوداني وجنيه واحد"],
    ["102000000", "مائة مليون ومليونا جنيه سوداني"],
    ["205", "مائتان وخمسة جنيهات سودانية"],
    ["1000", "ألف جنيه سوداني"],
    ["2000", "ألفا جنيه سوداني"],
    ["2500", "ألفان وخمسمائة جنيه سوداني"],
    ["3000", "ثلاثة آلاف جنيه سوداني"],
    ["11000", "أحد عشر ألف جنيه سوداني"],
    ["11500", "أحد عشر ألفاً وخمسمائة جنيه سوداني"],
    ["200000", "مائتا ألف جنيه سوداني"],
    ["500000", "خمسمائة ألف جنيه سوداني"],
    ["1900950", "مليون وتسعمائة ألف وتسعمائة وخمسون جنيهاً سودانياً"],
    ["2000000", "مليونا جنيه سوداني"],
    ["3000000", "ثلاثة ملايين جنيه سوداني"],
    ["1000000000000", "تريليون جنيه سوداني"],
    ["19400.50", "تسعة عشر ألفاً وأربعمائة جنيه سوداني وخمسون قرشاً"],
    ["0.5", "خمسون قرشاً"],
    ["1.01", "جنيه سوداني واحد وقرش واحد"],
    ["7.02", "سبعة جنيهات سودانية وقرشان"],
    ["7.05", "سبعة جنيهات سودانية وخمسة قروش"],
  ])("%s", (v, words) => {
    expect(amountInWords(v, "SDG", "ar")).toBe(`فقط ${words} لا غير`);
  });
  it("names the dollar and the cent", () => {
    expect(amountInWords("301", "USD", "ar")).toBe("فقط ثلاثمائة دولار أمريكي ودولار واحد لا غير");
    expect(amountInWords("250.05", "USD", "ar")).toBe("فقط مائتان وخمسون دولاراً أمريكياً وخمسة سنتات لا غير");
  });
  it("says a negative amount is negative, and refuses what is not an amount or is too large", () => {
    expect(amountInWords("-5", "SDG", "ar")).toBe("فقط سالب خمسة جنيهات سودانية لا غير");
    expect(amountInWords("-5", "SDG", "en")).toBe("Minus five Sudanese pounds only");
    expect(amountInWords("abc", "SDG", "ar")).toBeNull();
    expect(amountInWords("1000000000000000", "SDG", "ar")).toBeNull();
  });
});

describe("amountInWords (English)", () => {
  it.each([
    ["0", "SDG", "Zero Sudanese pounds only"],
    ["1", "SDG", "One Sudanese pound only"],
    ["1900950", "SDG", "One million nine hundred thousand nine hundred fifty Sudanese pounds only"],
    ["42.01", "USD", "Forty-two US dollars and one cent only"],
    ["0.75", "USD", "Seventy-five cents only"],
  ] as const)("%s %s", (v, cur, words) => {
    expect(amountInWords(v, cur, "en")).toBe(words);
  });
});

describe("printCompany", () => {
  it("is the name alone for a company with nothing else set (an older server)", () => {
    const c = printCompany({ name: "بقالة النيل" }, { en: false });
    expect(c).toEqual({ title: "بقالة النيل", nameEn: null, taxNumber: null, commercialRegistration: null, contact: [], branch: [] });
  });
  it("prints the legal name, the English name, the numbers, the contact and the branch", () => {
    const c = printCompany({
      name: "النيل", legal_name: " شركة النيل للتجارة ", name_en: "Nile Trading", tax_number: "300123", commercial_registration: "1010",
      address: "شارع الجمهورية", city: "الخرطوم", country: null, phone: "0912", email: " ",
    }, { en: false, branch: { name_ar: "فرع السوق", name_en: "Souq branch", address: null, phone: "0913" } });
    expect(c).toEqual({ title: "شركة النيل للتجارة", nameEn: "Nile Trading", taxNumber: "300123", commercialRegistration: "1010",
      contact: ["شارع الجمهورية، الخرطوم", "\u20660912\u2069"], branch: ["فرع السوق", "\u20660913\u2069"] });
    expect(printCompany({ name: "x", city: "Khartoum", country: "Sudan" }, { en: true, branch: { name_ar: "فرع", name_en: "Branch" } }))
      .toMatchObject({ contact: ["Khartoum, Sudan"], branch: ["Branch"] });
  });
  it("drops an English name equal to the title", () => {
    expect(printCompany({ name: "Nile", name_en: "Nile" }, { en: true }).nameEn).toBeNull();
  });
});

describe("sellerSnapshot", () => {
  it("is the seller the document keeps, and null for a document without one (the company as it is now is printed)", () => {
    const kept = { v: 1, name: "النيل", tax_number: null };
    expect(sellerSnapshot(kept)).toBe(kept);
    expect(printCompany(sellerSnapshot(kept)!, { en: false })).toMatchObject({ title: "النيل", taxNumber: null });
    for (const none of [null, undefined, "x", [], {}, { name: " " }]) expect(sellerSnapshot(none)).toBeNull();
  });
});
