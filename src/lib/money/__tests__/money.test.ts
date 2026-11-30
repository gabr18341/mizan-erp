import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import Decimal from "decimal.js";
import { describe, expect, it } from "vitest";
import vectors from "../vectors.json";
import { formatMoney, parseAmountInput, roundMoney, roundToStep } from "../index";

type Vector = { in: string; scale?: number; step?: string; out: string };
const all = vectors as Vector[];

describe("shared vectors", () => {
  it("has 20 cases including the four named in the plan", () => {
    expect(all).toHaveLength(20);
    const has = (i: string, o: string) => all.some((v) => v.in === i && v.out === o);
    expect(has("2.005", "2.01")).toBe(true);
    expect(has("-2.005", "-2.01")).toBe(true);
    expect(has("13249.5", "13250")).toBe(true);
    expect(has("13224.99", "13200")).toBe(true);
  });

  for (const v of all) {
    const label = v.step === undefined ? `roundMoney(${v.in}, ${v.scale}) = ${v.out}` : `roundToStep(${v.in}, ${v.step}) = ${v.out}`;
    it(label, () => {
      const got = v.step === undefined ? roundMoney(v.in, v.scale) : roundToStep(v.in, v.step);
      expect(got).toBeInstanceOf(Decimal);
      expect(got.eq(new Decimal(v.out))).toBe(true);
    });
  }

  it("is embedded verbatim in the pgTAP test (the two suites cannot drift)", () => {
    const sql = readFileSync(
      fileURLToPath(new URL("../../../../supabase/tests/accounting/rates.test.sql", import.meta.url)),
      "utf8",
    );
    const m = /\$vec\$([\s\S]*?)\$vec\$/.exec(sql);
    expect(m, "rates.test.sql must embed the vectors between $vec$ markers").not.toBeNull();
    expect(JSON.parse(m![1])).toEqual(all);
  });
});

describe("roundMoney", () => {
  it("defaults to 2 decimals and accepts Decimal input", () => {
    expect(roundMoney(new Decimal("1.005")).toString()).toBe("1.01");
    expect(roundMoney("1.005").toFixed(2)).toBe("1.01");
  });
  it("is exact where binary floats are not (1.005, 1.255)", () => {
    expect(roundMoney("1.255").toFixed(2)).toBe("1.26");
    expect(roundMoney("8.345").toFixed(2)).toBe("8.35");
  });
  it("does not change the global Decimal configuration", () => {
    const before = Decimal.rounding;
    roundMoney("2.5", 0);
    roundToStep("7", "3");
    expect(Decimal.rounding).toBe(before);
  });
});

describe("roundToStep", () => {
  it("falls back to roundMoney for a missing or zero step", () => {
    expect(roundToStep("2.005", 0).toFixed(2)).toBe("2.01");
    expect(roundToStep("2.005", null).toFixed(2)).toBe("2.01");
    expect(roundToStep("2.005", undefined).toFixed(2)).toBe("2.01");
  });
  it("uses the absolute value of a negative step", () => {
    expect(roundToStep("13249.5", "-50").toString()).toBe("13250");
  });
});

describe("parseAmountInput", () => {
  it("Eastern Arabic digits with the Arabic thousands separator", () => {
    expect(parseAmountInput("٢٬٦٥٠")).toBe("2650");
  });
  it("Latin digits with commas", () => {
    expect(parseAmountInput("2,650.5")).toBe("2650.5");
    expect(parseAmountInput("1,234,567")).toBe("1234567");
  });
  it("Arabic decimal separator", () => {
    expect(parseAmountInput("٢٬٦٥٠٫٥٠")).toBe("2650.50");
    expect(parseAmountInput("٣٫١٤")).toBe("3.14");
  });
  it("surrounding spaces (incl. non-breaking) are ignored", () => {
    expect(parseAmountInput("  2650  ")).toBe("2650");
    expect(parseAmountInput(" 2650 ")).toBe("2650");
  });
  it("keeps a leading minus", () => {
    expect(parseAmountInput("-12.5")).toBe("-12.5");
  });
  it("rejects anything that is not a number", () => {
    for (const bad of ["abc", "", "   ", "12abc", "1.2.3", "٬", ".", "-", "1e5", "٢٦٥٠ ج.س", "--1", "1 000"]) {
      expect(parseAmountInput(bad), JSON.stringify(bad)).toBeNull();
    }
  });
  it("rejects misplaced thousands separators", () => {
    for (const bad of ["2,5", "1.2,5", "2.6,50", ",2650", "2650,", "1,23", "1,2345", "12,34,567", "٢٬٥"]) {
      expect(parseAmountInput(bad), bad).toBeNull();
    }
  });
  it("rejects a grouped number whose first group starts with 0 (\"0,500\" may be 0.5 with a decimal comma)", () => {
    for (const bad of ["0,500", "00,500", "-0,500", "٠٬٥٠٠", "0,500.25", "01,000"]) {
      expect(parseAmountInput(bad), bad).toBeNull();
    }
  });
  it("accepts valid 3-digit groups", () => {
    expect(parseAmountInput("12,345,678.9")).toBe("12345678.9");
    expect(parseAmountInput("-1,000")).toBe("-1000");
  });
  it("accepts a bare decimal point form", () => {
    expect(parseAmountInput(".5")).toBe(".5");
  });
});

describe("formatMoney", () => {
  it("merchant: SDG drops zero fractions", () => {
    expect(formatMoney("2650", "SDG", { audience: "merchant" })).toBe("2,650 ج.س");
    expect(formatMoney("2650.00", "SDG", { audience: "merchant" })).toBe("2,650 ج.س");
  });
  it("merchant: SDG keeps non-zero fractions with 2 decimals", () => {
    expect(formatMoney("2650.5", "SDG", { audience: "merchant" })).toBe("2,650.50 ج.س");
  });
  it("accountant: always 2 decimals", () => {
    expect(formatMoney("2650", "SDG", { audience: "accountant" })).toBe("2,650.00 ج.س");
  });
  it("USD always shows 2 decimals", () => {
    expect(formatMoney("12", "USD", { audience: "merchant" })).toBe("12.00 $");
    expect(formatMoney("1234.5", "USD", { audience: "accountant" })).toBe("1,234.50 $");
  });
  it("rounds half-up before formatting and handles negatives", () => {
    expect(formatMoney("2.005", "SDG", { audience: "accountant" })).toBe("2.01 ج.س");
    expect(formatMoney("-1234.5", "SDG", { audience: "merchant" })).toBe("-1,234.50 ج.س");
  });
  it("a value that rounds to zero is shown as 0 without a minus sign", () => {
    expect(formatMoney("-0.004", "SDG", { audience: "merchant" })).toBe("0 ج.س");
  });
});
