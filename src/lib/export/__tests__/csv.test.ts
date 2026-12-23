import { describe, expect, it } from "vitest";
import { csvFileName, csvResponse, csvText } from "../csv";

const BOM = "\uFEFF";

describe("csvText: the one Excel-friendly CSV builder", () => {
  it("starts with a UTF-8 BOM, ends every line with CRLF and writes the header first", () => {
    const csv = csvText(["الصنف", "الكمية"], [["قلم", 3], ["دفتر", 4.5]]);
    expect(csv.startsWith(BOM)).toBe(true);
    expect(csv).toBe(`${BOM}الصنف,الكمية\r\nقلم,3\r\nدفتر,4.5\r\n`);
  });

  it("neutralises a formula that starts after spaces, and keeps a negative number a number", () => {
    const csv = csvText(["x"], [[" =SUM(A1)"], ["  +cmd"], ["\u00a0@sum"], [" -cmd"], ["-5"], ["-1250.75"], [-3], ["a =b"]]);
    expect(csv).toContain("\r\n' =SUM(A1)\r\n");
    expect(csv).toContain("\r\n'  +cmd\r\n");
    expect(csv).toContain("\r\n'\u00a0@sum\r\n");
    expect(csv).toContain("\r\n' -cmd\r\n");
    expect(csv).toContain("\r\n-5\r\n-1250.75\r\n-3\r\n");
    expect(csv).toContain("\r\na =b\r\n");
  });

  it("neutralises a cell a merchant typed that Excel would run as a formula (= + - @ tab CR)", () => {
    const csv = csvText(["x"], [["=SUM(A1)"], ["+cmd"], ["-cmd"], ["@sum"], ["\t=1"], ["\r=1"], ["=HYPERLINK(\"u\")"]]);
    expect(csv).toContain("\r\n'=SUM(A1)\r\n");
    expect(csv).toContain("\r\n'+cmd\r\n");
    expect(csv).toContain("\r\n'-cmd\r\n");
    expect(csv).toContain("\r\n'@sum\r\n");
    expect(csv).toContain("\r\n'\t=1\r\n");
    expect(csv).toContain("\r\n\"'\r=1\"\r\n");
    expect(csv).toContain("\r\n\"'=HYPERLINK(\"\"u\"\")\"\r\n");
    // the header is guarded too
    expect(csvText(["=1+1"], [])).toBe(`${BOM}'=1+1\r\n`);
  });

  it("keeps a negative amount a number: as a number and as a plain numeric string", () => {
    const csv = csvText(["a"], [[-12.5], ["-12.5"], [-3], ["-0.25"]]);
    expect(csv).toBe(`${BOM}a\r\n-12.5\r\n-12.5\r\n-3\r\n-0.25\r\n`);
  });

  it("text-typed digits keep their leading zero (Review Focus 1)", () => {
    const csv = csvText(["phone", "code", "tax"], [[{ text: "0912345678" }, { text: "00123" }, { text: "1234567890123456" }]]);
    expect(csv).toContain('="0912345678",="00123",="1234567890123456"\r\n');
    // spaces, + and - are allowed inside the digits (a phone as typed)
    expect(csvText(["p"], [[{ text: "+249 91-234" }]])).toContain('="+249 91-234"\r\n');
  });

  it("a {text} that is not digits is never a formula: it falls back to the safe text rule", () => {
    expect(csvText(["x"], [[{ text: "=1+1" }]])).toContain("\r\n'=1+1\r\n");
    expect(csvText(["x"], [[{ text: '0912"=1' }]])).toContain('\r\n"0912""=1"\r\n');
    expect(csvText(["x"], [[{ text: "" }]])).toBe(`${BOM}x\r\n\r\n`);
  });

  it("quotes a comma, a quote and a line break as RFC 4180 says", () => {
    const csv = csvText(["x", "y"], [['a,b', 'say "hi"'], ["two\nlines", "plain"]]);
    expect(csv).toContain('"a,b","say ""hi"""\r\n');
    expect(csv).toContain('"two\nlines",plain\r\n');
  });

  it("numbers are plain: no separators, a dot, no exponent; null and non-finite are empty", () => {
    const csv = csvText(["n"], [[1234567.891], [0.0000001], [1e21], [null], [Number.NaN], [Number.POSITIVE_INFINITY], [0]]);
    const lines = csv.split("\r\n");
    expect(lines.slice(1, 8)).toEqual(["1234567.891", "0.0000001", "1000000000000000000000", "", "", "", "0"]);
    for (const l of lines) expect(l).not.toMatch(/[٠-٩۰-۹,٬٫]|e[+-]?\d/i);
  });

  it("a text that is a plain number stays a number; a text with Arabic-Indic digits stays text", () => {
    expect(csvText(["n"], [["12.50"]])).toContain("\r\n12.50\r\n");
    expect(csvText(["n"], [["١٢"]])).toContain("\r\n١٢\r\n");
  });
});

describe("csvFileName", () => {
  it("is ASCII: <base>-<yyyy-mm-dd>.csv", () => {
    expect(csvFileName("sales-ar-aging", "2026-12-20")).toBe("sales-ar-aging-2026-12-20.csv");
    expect(csvFileName("مبيعات x", "2026/12/20")).toBe("x-20261220.csv");
    expect(csvFileName("عملاء", "2026-12-20")).toBe("export-2026-12-20.csv");
    expect(/^[\x20-\x7e]+$/.test(csvFileName("عملاء", "2026-12-20"))).toBe(true);
  });
});

describe("csvResponse", () => {
  it("is a private, uncached attachment of UTF-8 text/csv", async () => {
    const res = csvResponse(csvText(["a"], [["1"]]), "x-2026-12-20.csv");
    expect(res.headers.get("Content-Type")).toBe("text/csv; charset=utf-8");
    expect(res.headers.get("Cache-Control")).toBe("private, no-store");
    expect(res.headers.get("Content-Disposition")).toBe('attachment; filename="x-2026-12-20.csv"');
    expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
    const bytes = new Uint8Array(await res.arrayBuffer());
    expect([...bytes.slice(0, 3)]).toEqual([0xef, 0xbb, 0xbf]);
  });
  it("never lets a quote or a line break into the file name header", () => {
    const res = csvResponse("x", 'a"b\r\nc.csv');
    expect(res.headers.get("Content-Disposition")).toBe('attachment; filename="abc.csv"');
  });
});
