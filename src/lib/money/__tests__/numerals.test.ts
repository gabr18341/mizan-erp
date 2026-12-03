import { describe, expect, it } from "vitest";
import { normalizeQuantity, quantityProblem } from "../numerals";

// Ruling R41: an ASCII comma in a number is REFUSED (the server refuses a decimal comma; thousands vs decimal is never guessed).
// U+066C (Arabic thousands separator) is stripped; U+066B (Arabic decimal separator) and "." are the decimal point.
describe("normalizeQuantity", () => {
  it.each([
    ["3", "3"],
    ["٣٫٥", "3.5"], // Arabic-Indic digits, Arabic decimal separator
    ["۱۲", "12"], // Persian digits
    ["١٬٥٠٠", "1500"], // Arabic thousands separator is stripped
    ["1.5", "1.5"],
    ["1.2.3", "1.23"], // only the first dot is a decimal point
    ["abc7", "7"],
    ["", ""],
    [" 12 ", "12"],
  ])("%j -> %j", (input, out) => {
    expect(normalizeQuantity(input)).toBe(out);
  });
  it("keeps an ASCII comma (and the Arabic comma) as a comma so the problem can be reported; it never becomes a point", () => {
    expect(normalizeQuantity("1,500")).toBe("1,500");
    expect(normalizeQuantity("1,5")).toBe("1,5");
    expect(normalizeQuantity("٢،٥")).toBe("2,5");
  });
});

describe("quantityProblem", () => {
  it.each([
    ["1,500", undefined, "comma"],
    ["1,5", undefined, "comma"],
    ["٢،٥", undefined, "comma"],
    ["1500", undefined, null],
    ["1.5", undefined, null],
    ["٣٫٥", undefined, null],
    ["", undefined, null],
    ["2.5", 0, "decimals"],
    ["2", 0, null],
    ["2.", 0, null],
    ["2.555", 3, null],
    ["2.5555", 3, "decimals"],
    ["0.1", 1, null],
    ["٠٫٢٥", 1, "decimals"],
  ] as const)("%j with %s decimals -> %s", (input, decimals, problem) => {
    expect(quantityProblem(input, decimals)).toBe(problem);
  });
});
