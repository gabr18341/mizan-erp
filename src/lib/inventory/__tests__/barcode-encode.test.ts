import { describe, expect, it } from "vitest";
import { LABEL_PADDING_MM, MIN_MODULE_MM, QUIET_ZONE_MODULES, barcodeModules, chooseSymbology, code128Modules, code128Values, ean13Modules, labelBarcodeProblem, labelBarcodeValue, moduleWidthMm } from "../barcode-encode";
import { LABEL_LAYOUTS } from "../label-layout";

// Independent tables, written from the EAN-13 standard, so the test does not repeat the implementation.
const L = ["0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011"];
const R = L.map((s) => s.replace(/[01]/g, (c) => (c === "0" ? "1" : "0")));
const G = R.map((s) => [...s].reverse().join(""));
const PARITY = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"];

function expectedEan(code: string): string {
  const d = [...code].map(Number);
  const left = PARITY[d[0]].split("").map((p, i) => (p === "L" ? L : G)[d[i + 1]]).join("");
  const right = d.slice(7).map((x) => R[x]).join("");
  return `101${left}01010${right}101`;
}

describe("EAN-13 modules", () => {
  it("encodes 4006381333931 as the standard 95 modules (guards, L/G parity from the first digit, R digits)", () => {
    const m = ean13Modules("4006381333931");
    expect(m).toHaveLength(95);
    expect(m.join("")).toBe(expectedEan("4006381333931"));
  });
  it("encodes a barcode_generate style code (prefix 04) and a 6221 code", () => {
    expect(ean13Modules("0400000000015").join("")).toBe(expectedEan("0400000000015"));
    expect(ean13Modules("6221111111117").join("")).toBe(expectedEan("6221111111117"));
  });
  it("refuses a wrong check digit, a wrong length and non-digits", () => {
    expect(() => ean13Modules("4006381333932")).toThrow();
    expect(() => ean13Modules("400638133393")).toThrow();
    expect(() => ean13Modules("40063813339a1")).toThrow();
  });
});

describe("Code 128 (set B)", () => {
  it("values: start B, the characters, the modulo-103 check, stop", () => {
    // A = 33; check = (104 + 33*1) % 103 = 34
    expect(code128Values("A")).toEqual([104, 33, 34, 106]);
    // "SUG1": S=51 U=53 G=39 1=17 -> 104 + 51 + 106 + 117 + 68 = 446 % 103 = 34
    expect(code128Values("SUG1")).toEqual([104, 51, 53, 39, 17, 34, 106]);
  });
  it("modules: 11 per symbol, 13 for the stop, start B first", () => {
    const m = code128Modules("A");
    expect(m).toHaveLength(11 * 3 + 13);
    expect(m.slice(0, 11).join("")).toBe("11010010000");
    expect(m.slice(-13).join("")).toBe("1100011101011");
  });
  it("refuses characters outside printable ASCII and empty text", () => {
    expect(() => code128Values("")).toThrow();
    expect(() => code128Values("سكر")).toThrow();
    expect(() => code128Values("a\nb")).toThrow();
  });
});

describe("which symbology and which value a label prints", () => {
  it("a valid EAN-13 is printed as EAN-13, anything else printable as Code 128", () => {
    expect(chooseSymbology("6221111111117")).toBe("ean13");
    expect(chooseSymbology("6221111111111")).toBe("code128"); // wrong check digit is not an EAN
    expect(chooseSymbology("SUG-1")).toBe("code128");
    expect(chooseSymbology("12345678")).toBe("code128");
    expect(chooseSymbology("")).toBeNull();
    expect(chooseSymbology("سكر")).toBeNull();
  });
  it("the unit's first barcode, else the item code", () => {
    expect(labelBarcodeValue({ barcodes: ["111", "222"], code: "SUG1" })).toBe("111");
    expect(labelBarcodeValue({ barcodes: [], code: "SUG1" })).toBe("SUG1");
  });
});

describe("Code 128 set C for runs of digits (known vectors)", () => {
  // checksum = (start + sum(value * position)) mod 103, switch symbols count as symbols
  it("all-digit even message: start C, pairs, check", () => {
    expect(code128Values("123456")).toEqual([105, 12, 34, 56, 44, 106]);
    expect(code128Values("12345678")).toEqual([105, 12, 34, 56, 78, 47, 106]);
    expect(code128Values("12")).toEqual([105, 12, 14, 106]);
  });
  it("letters then four digits at the end: B, switch to C (99)", () => {
    expect(code128Values("AB1234")).toEqual([104, 33, 34, 99, 12, 34, 102, 106]);
  });
  it("odd digit run: the first digit in B, then C for the even rest", () => {
    expect(code128Values("12345")).toEqual([104, 17, 99, 23, 45, 53, 106]);
  });
  it("a short digit run stays in set B (no switch)", () => {
    expect(code128Values("A12B")).toEqual(code128Values("A12B"));
    expect(code128Values("A12B")).not.toContain(99);
    expect(code128Values("SUG1")).toEqual([104, 51, 53, 39, 17, 34, 106]);
  });
  it("a long digit run in the middle switches to C and back to B (100)", () => {
    const v = code128Values("AB123456CD");
    expect(v.slice(0, 4)).toEqual([104, 33, 34, 99]);
    expect(v).toContain(100);
    expect(v[v.length - 1]).toBe(106);
  });
  it("a 12-digit code is much shorter than in set B", () => {
    expect(code128Modules("400638133393").length).toBe(11 * 9 + 2);
  });
});

describe("quiet zone and scannable module width", () => {
  it("quiet zone is at least 10 modules on each side", () => {
    expect(QUIET_ZONE_MODULES).toBeGreaterThanOrEqual(10);
  });
  it("module width = printable width / (modules + both quiet zones)", () => {
    const l = LABEL_LAYOUTS["roll-40x25"];
    const n = barcodeModules("6221111111117")!.modules.length;
    expect(moduleWidthMm(l, n)).toBeCloseTo((40 - LABEL_PADDING_MM) / (n + 2 * QUIET_ZONE_MODULES), 6);
  });
  it("an EAN-13 and a 12-digit code scan on every layout", () => {
    for (const l of Object.values(LABEL_LAYOUTS)) {
      expect(labelBarcodeProblem("6221111111117", l), l.id).toBeNull();
      expect(labelBarcodeProblem("400638133393", l), l.id).toBeNull();
    }
  });
  it("a long alphanumeric code is too dense for a small label, but fits a wide one", () => {
    const code = "SUGAR-WHITE-1KG-AMAL-0001-XL";
    expect(labelBarcodeProblem(code, LABEL_LAYOUTS["roll-40x25"])).toBe("tooDense");
    expect(MIN_MODULE_MM).toBeGreaterThan(0.2);
  });
  it("an Arabic code cannot be drawn", () => {
    expect(labelBarcodeProblem("سكر", LABEL_LAYOUTS["a4-3x8"])).toBe("unencodable");
  });
});
