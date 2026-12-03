// Barcode encoding for printed labels (T003 Task 9a): EAN-13 and Code 128 (sets B and C) as arrays of modules (1 = bar, 0 = space).
// Pure and dependency-free; the label sheet draws the modules as SVG rectangles.

const L = ["0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011"];
const R = L.map((s) => s.replace(/[01]/g, (c) => (c === "0" ? "1" : "0")));
const G = R.map((s) => [...s].reverse().join(""));
const PARITY = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"];

/** True for 13 Latin digits whose last digit is the EAN-13 check digit of the first twelve. */
export function isValidEan13(code: string): boolean {
  if (!/^\d{13}$/.test(code)) return false;
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(code[i]) * (i % 2 === 0 ? 1 : 3);
  return (10 - (sum % 10)) % 10 === Number(code[12]);
}

/** The 95 modules of an EAN-13 (guards, six left digits by the parity of the first digit, six right digits). Throws on an invalid code. */
export function ean13Modules(code: string): number[] {
  if (!isValidEan13(code)) throw new Error("not a valid EAN-13");
  const d = [...code].map(Number);
  const left = PARITY[d[0]].split("").map((p, i) => (p === "L" ? L : G)[d[i + 1]]).join("");
  const right = d.slice(7).map((x) => R[x]).join("");
  return [...`101${left}01010${right}101`].map(Number);
}

// Code 128 bar/space widths per symbol value (0..106); the stop symbol has 7 elements.
const C128 = (
  "212222 222122 222221 121223 121322 131222 122213 122312 132212 221213 221312 231212 112232 122132 122231 113222 123122 123221 223211 221132 " +
  "221231 213212 223112 312131 311222 321122 321221 312212 322112 322211 212123 212321 232121 111323 131123 131321 112313 132113 132311 211313 " +
  "231113 231311 112133 112331 132131 113123 113321 133121 313121 211331 231131 213113 213311 213131 311123 311321 331121 312113 312311 332111 " +
  "314111 221411 431111 111224 111422 121124 121421 141122 141221 112214 112412 122114 122411 142112 142211 241211 221114 413111 241112 134111 " +
  "111242 121142 121241 114212 124112 124211 411212 421112 421211 212141 214121 412121 111143 111341 131141 114113 114311 411113 411311 113141 " +
  "114131 311141 411131 211412 211214 211232 2331112"
).split(" ");
const START_B = 104;
const START_C = 105;
const CODE_C = 99; // from set B to set C
const CODE_B = 100; // from set C to set B
const STOP = 106;

const isDigit = (ch: string) => ch >= "0" && ch <= "9";

/**
 * Symbol values of a Code 128 message, start to stop. Runs of digits use set C (two digits per symbol), the rest set B (ASCII 32..126):
 *  - a message of an even number of digits is all set C (start C);
 *  - a run of at least 4 digits at the start or the end, or at least 6 in the middle, is set C; an odd run puts its first digit in B
 *    so the rest is even; switching is by CODE C (99) and CODE B (100);
 *  - the check is (start + sum(value x position)) mod 103 over every symbol after the start, switches included.
 * Throws on empty text or a character outside printable ASCII.
 */
export function code128Values(text: string): number[] {
  if (text.length === 0) throw new Error("empty Code 128 text");
  const chars = [...text];
  for (const ch of chars) {
    const c = ch.charCodeAt(0);
    if (ch.length !== 1 || c < 32 || c > 126) throw new Error("character outside Code 128 set B");
  }
  const values: number[] = [];
  const allDigits = chars.every(isDigit);
  let set: "B" | "C";
  let i = 0;
  if (allDigits && chars.length % 2 === 0) {
    values.push(START_C);
    set = "C";
  } else {
    values.push(START_B);
    set = "B";
  }
  while (i < chars.length) {
    if (isDigit(chars[i])) {
      let j = i;
      while (j < chars.length && isDigit(chars[j])) j++;
      const run = j - i;
      const edge = i === 0 || j === chars.length;
      if (set === "C") {
        for (; i + 1 < j; i += 2) values.push(Number(chars[i] + chars[i + 1]));
        // set C only starts for an even all-digit message, so nothing odd is left here
        continue;
      }
      if (run >= (edge ? 4 : 6)) {
        if (run % 2 === 1) { values.push(chars[i].charCodeAt(0) - 32); i++; }
        values.push(CODE_C);
        set = "C";
        for (; i + 1 < j; i += 2) values.push(Number(chars[i] + chars[i + 1]));
        if (j < chars.length) { values.push(CODE_B); set = "B"; }
        i = j;
        continue;
      }
      for (; i < j; i++) values.push(chars[i].charCodeAt(0) - 32);
      continue;
    }
    values.push(chars[i].charCodeAt(0) - 32);
    i++;
  }
  let sum = values[0];
  for (let k = 1; k < values.length; k++) sum += values[k] * k;
  return [...values, sum % 103, STOP];
}

export function code128Modules(text: string): number[] {
  const out: number[] = [];
  for (const v of code128Values(text)) {
    let bar = 1;
    for (const w of C128[v]) {
      for (let i = 0; i < Number(w); i++) out.push(bar);
      bar = bar === 1 ? 0 : 1;
    }
  }
  return out;
}

export type Symbology = "ean13" | "code128";

/** A valid EAN-13 prints as EAN-13; any other printable-ASCII text as Code 128; anything else cannot be drawn (null). */
export function chooseSymbology(value: string): Symbology | null {
  if (isValidEan13(value)) return "ean13";
  return /^[\x20-\x7E]+$/.test(value) ? "code128" : null;
}

/** What a label encodes: the unit's first barcode, else the item code. */
export function labelBarcodeValue(u: { barcodes: string[]; code: string }): string {
  return u.barcodes[0] ?? u.code;
}

export function barcodeModules(value: string): { symbology: Symbology; modules: number[] } | null {
  const symbology = chooseSymbology(value);
  if (symbology === null) return null;
  return { symbology, modules: symbology === "ean13" ? ean13Modules(value) : code128Modules(value) };
}

/** Empty modules each side of the symbol (the quiet zone): at least 10 modules, as the symbologies require. */
export const QUIET_ZONE_MODULES = 10;
/** Printable width lost to the label's own padding (2 mm each side, see .mz-label in app.css). */
export const LABEL_PADDING_MM = 4;
/** Narrowest module (mm) that ordinary scanners and 203 dpi printers read reliably. */
export const MIN_MODULE_MM = 0.25;

/** Width of one module (mm) when the symbol and its quiet zones fill the label's printable width. */
export function moduleWidthMm(layout: { label: { w: number } }, modules: number): number {
  return (layout.label.w - LABEL_PADDING_MM) / (modules + 2 * QUIET_ZONE_MODULES);
}

/** Why a label's barcode cannot be printed as asked: characters Code 128 cannot hold, or modules too narrow to scan on this label size. */
export function labelBarcodeProblem(value: string, layout: { label: { w: number } }): "unencodable" | "tooDense" | null {
  const enc = barcodeModules(value);
  if (!enc) return "unencodable";
  return moduleWidthMm(layout, enc.modules.length) < MIN_MODULE_MM ? "tooDense" : null;
}
