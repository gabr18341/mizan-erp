import { describe, expect, it } from "vitest";
import { chooseSymbology, code128Modules, code128Values, ean13Modules, labelBarcodeValue } from "../barcode-encode";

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
    expect(ean13Modules("0400000000014").join("")).toBe(expectedEan("0400000000014"));
    expect(ean13Modules("6221111111114").join("")).toBe(expectedEan("6221111111114"));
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
    expect(chooseSymbology("6221111111114")).toBe("ean13");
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
