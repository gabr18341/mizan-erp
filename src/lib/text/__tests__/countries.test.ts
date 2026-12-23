import { describe, expect, it } from "vitest";
import { countryCode, countryName, countryOptions } from "../countries";

describe("the countries of the suppliers (T009)", () => {
  it("every option is a code once with a name in the language, Sudan first", () => {
    for (const lang of ["ar", "en"]) {
      const list = countryOptions(lang);
      expect(list[0]).toEqual({ value: "SD", label: lang === "ar" ? "السودان" : "Sudan" });
      expect(new Set(list.map((o) => o.value)).size).toBe(list.length);
      expect(list.every((o) => /^[A-Z]{2}$/.test(o.value) && o.label !== o.value)).toBe(true);
      expect(list.length).toBeGreaterThan(240);
    }
  });
  it("a file may write the code or the name, in either language, with or without hamza; a name not known is left as written", () => {
    for (const text of ["CN", "cn", "الصين", "China", " china "]) expect(countryCode(text)).toBe("CN");
    expect(countryCode("الامارات العربيه المتحده")).toBe("AE");
    expect(countryCode("بلاد بعيدة")).toBe("بلاد بعيدة");
  });
  it("every name reads back as its own code", () => {
    for (const lang of ["ar", "en"]) for (const o of countryOptions(lang)) expect(countryCode(countryName(o.value, lang)), o.label).toBe(o.value);
  });
});
