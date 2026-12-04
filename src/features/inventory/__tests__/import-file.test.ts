import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { MAX_IMPORT_BYTES, checkImportFile } from "../components/import-file";

const f = (name: string, size: number) => ({ name, size });

describe("checkImportFile: refused before a byte is read", () => {
  it("the bound is 5 MB", () => expect(MAX_IMPORT_BYTES).toBe(5 * 1024 * 1024));
  it("accepts xlsx and csv up to the bound, any letter case", () => {
    expect(checkImportFile(f("items.xlsx", 1000))).toBeNull();
    expect(checkImportFile(f("ITEMS.CSV", MAX_IMPORT_BYTES))).toBeNull();
  });
  it("refuses a file above the bound", () => {
    expect(checkImportFile(f("items.xlsx", MAX_IMPORT_BYTES + 1))).toEqual({ code: "too_large", max: 5 });
  });
  it("refuses other types, the old .xls included, and a file without an extension", () => {
    for (const n of ["items.xls", "items.pdf", "items.png", "items", "items.xlsx.exe", "items.txt"]) {
      expect(checkImportFile(f(n, 10))).toEqual({ code: "wrong_type" });
    }
  });
  it("refuses an empty file", () => {
    expect(checkImportFile(f("items.csv", 0))).toEqual({ code: "empty" });
  });
  it("has a sentence in both languages for each refusal", () => {
    for (const m of [ar, en]) {
      const p = (m.inventory.import as { problem: Record<string, string> }).problem;
      expect(p.tooLarge).toContain("{max}");
      expect(typeof p.wrongType).toBe("string");
      expect(typeof p.empty).toBe("string");
    }
  });
});
