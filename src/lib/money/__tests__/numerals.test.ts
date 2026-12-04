import { describe, expect, it } from "vitest";
import { parseAmountInput } from "../parse";
import { normalizeQuantity, parseQuantity, quantityProblem } from "../numerals";

// Ruling R41a (amends R41): in quantity and number inputs an ASCII comma (and the Arabic comma U+060C) is REFUSED with the field
// error; U+066C (Arabic thousands separator) is accepted ONLY in strict 3-digit groups (١٬٥٠٠ -> 1500), the same rule as the accounting
// parser, and otherwise refused («٢٬٥»); U+066B and "." are the decimal point; more than one decimal point, exponents and any other
// stray character are refused, never guessed; Arabic-Indic and Persian digits are accepted; surrounding spaces, NBSP and RLM/LRM
// are trimmed.

describe("normalizeQuantity: what the field keeps while the person types (digits made Latin, nothing dropped)", () => {
  it.each([
    ["3", "3"],
    ["٣٫٥", "3.5"],
    ["۱۲", "12"],
    ["١٬٥٠٠", "1٬500"], // the separator stays until the number is read, so «٢٬٥» can be refused
    ["1.2.3", "1.2.3"], // kept: the field shows the error instead of reshaping the number
    ["1e3", "1e3"],
    ["٢،٥", "2,5"],
    ["", ""],
  ])("%j -> %j", (input, out) => {
    expect(normalizeQuantity(input)).toBe(out);
  });
});

describe("parseQuantity: accepted", () => {
  it.each([
    ["3", "3"],
    ["0", "0"],
    ["٣٫٥", "3.5"],
    ["۱۲٫۵", "12.5"],
    ["1.5", "1.5"],
    ["١٬٥٠٠", "1500"],
    ["1٬500", "1500"],
    ["12٬345٬678", "12345678"],
    ["١٬٥٠٠٫٢٥", "1500.25"],
    ["1٬500.5", "1500.5"],
    ["٫5", "0.5"],
    [".5", "0.5"],
    ["5.", "5"],
    [" 12 ", "12"],
    [" 12 ", "12"], // NBSP
    ["‏١٢‏", "12"], // RLM around Arabic digits
    ["‎12", "12"], // LRM
    ["", ""],
    ["   ", ""],
  ])("%j -> %j", (input, value) => {
    expect(parseQuantity(input)).toEqual({ ok: true, value });
  });
});

describe("parseQuantity: refused with the field error, never guessed", () => {
  it.each([
    ["1,500", "comma"],
    ["1,5", "comma"],
    ["٢،٥", "comma"],
    ["١٬٥٠٠,٥", "comma"],
    ["٢٬٥", "grouping"],
    ["1٬5000", "grouping"],
    ["٬500", "grouping"],
    ["1٬500٬", "grouping"],
    ["0٬500", "grouping"], // a 0 first group is someone's decimal, as in parseAmountInput
    ["1.5٬000", "grouping"],
    ["1.5.2", "format"],
    ["1..5", "format"],
    ["1e3", "format"],
    ["1E3", "format"],
    ["0x10", "format"],
    ["１２", "format"], // full-width digits
    ["-3", "format"], // a quantity has no sign
    ["+3", "format"],
    ["1 500", "format"], // an inner space is not a separator
    ["1 500", "format"],
    ["12a", "format"],
    ["abc", "format"],
    [".", "format"],
    ["٫", "format"],
  ])("%j -> %s", (input, problem) => {
    expect(parseQuantity(input)).toEqual({ ok: false, problem });
  });
});

describe("parseQuantity: decimals of the unit, and signed numbers (printer offsets)", () => {
  it.each([
    ["2.5", 0, { ok: false, problem: "decimals" }],
    ["2", 0, { ok: true, value: "2" }],
    ["2.", 0, { ok: true, value: "2" }],
    ["2.555", 3, { ok: true, value: "2.555" }],
    ["2.5555", 3, { ok: false, problem: "decimals" }],
    ["0.1", 1, { ok: true, value: "0.1" }],
    ["٠٫٢٥", 1, { ok: false, problem: "decimals" }],
  ] as const)("%j with %i decimals", (input, decimals, out) => {
    expect(parseQuantity(input, { decimals })).toEqual(out);
  });
  it.each([
    ["-3", { ok: true, value: "-3" }],
    ["−3.5", { ok: true, value: "-3.5" }], // U+2212
    ["-٣٫٥", { ok: true, value: "-3.5" }],
    ["--3", { ok: false, problem: "format" }],
    ["3-", { ok: false, problem: "format" }],
    ["-", { ok: false, problem: "format" }],
    ["-1,5", { ok: false, problem: "comma" }],
  ] as const)("signed %j", (input, out) => {
    expect(parseQuantity(input, { signed: true })).toEqual(out);
  });
});

describe("quantityProblem is parseQuantity's problem", () => {
  it.each([
    ["1,500", undefined, "comma"],
    ["٢٬٥", undefined, "grouping"],
    ["1.5.2", undefined, "format"],
    ["١٬٥٠٠", undefined, null],
    ["", undefined, null],
    ["2.5", 0, "decimals"],
  ] as const)("%j (%s decimals) -> %s", (input, decimals, problem) => {
    expect(quantityProblem(input, decimals)).toBe(problem);
  });
});

describe("the same U+066C rule as the accounting parser (parseAmountInput is untouched)", () => {
  it.each(["١٬٥٠٠", "12٬345٬678", "٢٬٥", "1٬5000", "0٬500", "٬500"])("%j", (input) => {
    const amount = parseAmountInput(input);
    const qty = parseQuantity(input);
    expect(qty.ok ? qty.value : null).toBe(amount);
  });
});
