import { describe, expect, it } from "vitest";
import {
  IMPORT_MAX_ROWS, buildTemplateCsv, decodeCsv, fileLineOfRow, parseCsv, tableToRows,
} from "../components/import-parser";

const HEAD_AR = ["الرمز", "الاسم", "الوحدة الأساسية", "الوحدات", "الباركودات", "سعر القطاعي", "موزون"];

describe("tableToRows", () => {
  it("maps Arabic and English headers to the RPC keys and records the sheet line of each row", () => {
    const r = tableToRows([HEAD_AR, ["A1", "سكر", "حبة", "كرتونة:24", "111;222", "1500", ""], [], ["A2", "ملح", "حبة", "", "", "", ""]]);
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([
      { code: "A1", name_ar: "سكر", base_unit: "حبة", units: "كرتونة:24", barcodes: "111;222", price_retail: "1500" },
      { code: "A2", name_ar: "ملح", base_unit: "حبة" },
    ]);
    expect(r.lines).toEqual([2, 4]);
    const en = tableToRows([["Code", "Name", "Base unit"], ["X", "Rice", "kg"]]);
    expect(en.rows[0]).toEqual({ code: "X", name_ar: "Rice", base_unit: "kg" });
  });

  it("keeps cell text as typed: Arabic digits and a decimal comma are for the server to judge", () => {
    const r = tableToRows([["code", "name_ar", "base_unit", "price_retail", "min_stock"], ["A", "س", "حبة", "٣٢٥٠", "3,25"]]);
    expect(r.rows[0]).toMatchObject({ price_retail: "٣٢٥٠", min_stock: "3,25" });
  });

  it("turns numbers and booleans from a workbook into text and drops blanks", () => {
    const r = tableToRows([["code", "name_ar", "base_unit", "min_stock", "is_weighed", "tax"], ["A", " س ", "حبة", 24, true, "   "]]);
    expect(r.rows[0]).toEqual({ code: "A", name_ar: "س", base_unit: "حبة", min_stock: "24", is_weighed: "true" });
  });

  it("reports a missing required column, an unknown column and a duplicate column", () => {
    expect(tableToRows([["code", "name_ar"], ["A", "س"]]).problems).toContainEqual({ code: "missing_column", column: "base_unit" });
    expect(tableToRows([["code", "name_ar", "base_unit", "color"], ["A", "س", "حبة", "x"]]).problems).toContainEqual({ code: "unknown_column", column: "color" });
    expect(tableToRows([["code", "name_ar", "base_unit", "الرمز"], ["A", "س", "حبة", "B"]]).problems).toContainEqual({ code: "duplicate_column", column: "code" });
  });

  it("an empty file is a problem; more than 2000 rows is a problem that names the cap", () => {
    expect(tableToRows([]).problems).toEqual([{ code: "empty_file" }]);
    const big = [["code", "name_ar", "base_unit"], ...Array.from({ length: IMPORT_MAX_ROWS + 1 }, (_, i) => [`C${i}`, "س", "حبة"])];
    expect(tableToRows(big).problems).toContainEqual({ code: "too_many_rows", max: 2000 });
    expect(tableToRows(big.slice(0, IMPORT_MAX_ROWS + 1)).problems).toEqual([]);
  });

  it("maps a server row number back to its line in the file", () => {
    const r = tableToRows([["code", "name_ar", "base_unit"], ["A", "س", "حبة"], [], [], ["B", "ص", "حبة"]]);
    expect(fileLineOfRow(r.lines, 2)).toBe(5);
    expect(fileLineOfRow(r.lines, 99)).toBe(99);
  });
});

describe("parseCsv", () => {
  it("handles quotes, commas, newlines in a cell, escaped quotes, CRLF and a BOM", () => {
    const text = "﻿a,b,c\r\n1,\"x,y\",\"line1\nline2\"\r\n\"he said \"\"hi\"\"\",,3\r\n";
    expect(parseCsv(text)).toEqual([["a", "b", "c"], ["1", "x,y", "line1\nline2"], ['he said "hi"', "", "3"]]);
  });
  it("detects a semicolon or tab delimiter from the header line", () => {
    expect(parseCsv("a;b;c\n1;2,5;3")).toEqual([["a", "b", "c"], ["1", "2,5", "3"]]);
    expect(parseCsv("a\tb\n1\t2")).toEqual([["a", "b"], ["1", "2"]]);
  });
});

describe("decodeCsv", () => {
  it("reads UTF-8 and falls back to windows-1256 (Arabic Excel's plain CSV)", () => {
    expect(decodeCsv(new TextEncoder().encode("حبة"))).toBe("حبة");
    expect(decodeCsv(new Uint8Array([0xcd, 0xc8, 0xc9]))).toBe("حبة");
  });
});

describe("template", () => {
  it("is a CSV the parser reads back without problems, with a carton example", () => {
    const csv = buildTemplateCsv("ar");
    expect(csv.startsWith("﻿")).toBe(true);
    const r = tableToRows(parseCsv(csv));
    expect(r.problems).toEqual([]);
    expect(r.rows.length).toBeGreaterThanOrEqual(2);
    expect(r.rows.some((x) => x.units?.includes(":24"))).toBe(true);
  });
});

describe("readImportFile", () => {
  it("reads an .xlsx workbook (numbers and booleans become text) and a CSV file through the same path", async () => {
    const { readFile } = await import("node:fs/promises");
    const buf = await readFile(new URL("./fixtures/items.xlsx", import.meta.url));
    const { readImportFile } = await import("../components/import-parser");
    const bytes = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength) as ArrayBuffer;
    const r = tableToRows(await readImportFile({ name: "items.xlsx", arrayBuffer: async () => bytes }));
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([
      { code: "X1", name_ar: "أرز", base_unit: "حبة", units: "كرتونة:12", price_retail: "1500", is_weighed: "true" },
      { code: "X2", name_ar: "عدس", base_unit: "حبة", price_retail: "٣٢٥", is_weighed: "false" },
    ]);
    expect(r.lines).toEqual([2, 4]);
    const csv = new TextEncoder().encode("code,name_ar,base_unit\nA,س,حبة\n");
    const c = tableToRows(await readImportFile({ name: "a.csv", arrayBuffer: async () => csv.buffer as ArrayBuffer }));
    expect(c.rows).toEqual([{ code: "A", name_ar: "س", base_unit: "حبة" }]);
  });
});
