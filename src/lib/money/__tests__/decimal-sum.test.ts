import { describe, expect, it } from "vitest";
import { sumDecimal } from "../decimal-sum";

describe("sumDecimal: exact decimal text sums without floats or decimal.js", () => {
  it.each([
    [["0.1", "0.2"], "0.3"],
    [["1", "2", "3"], "6"],
    [["12", "", "1.5"], "13.5"], // a blank cell counts as nothing
    [["0.000001", "0.000002"], "0.000003"],
    [["1000000.5", "2000000.25"], "3000000.75"],
    [["-1.5", "0.5"], "-1"],
    [["1.10", "2.20"], "3.3"],
    [[], "0"],
    [["0", "0.0"], "0"],
  ] as const)("%j -> %s", (values, sum) => {
    expect(sumDecimal([...values])).toBe(sum);
  });
  it("returns null when a value is not a number or has more decimals than the scale (never a guess)", () => {
    expect(sumDecimal(["1", "abc"])).toBeNull();
    expect(sumDecimal(["1.1234567"])).toBeNull();
    expect(sumDecimal(["1,5"])).toBeNull();
  });
  it("accepts a different scale", () => {
    expect(sumDecimal(["1.25", "1.25"], 3)).toBe("2.5");
    expect(sumDecimal(["1.2345"], 3)).toBeNull();
  });
  it("is exact where the float sum is not", () => {
    expect(0.1 + 0.2).not.toBe(0.3);
    expect(sumDecimal(["0.1", "0.2"])).toBe("0.3");
  });
});

describe("exact rounding and display without decimal.js (the sale form)", async () => {
  const { formatMoney } = await import("../index");
  const { formatMoneyText, mulUnits, parseUnits, unitsToFixed } = await import("../decimal-text");
  const vectors = (await import("../vectors.json")).default as { in: string; scale: number; out: string }[];

  it("rounds like roundMoney on the shared vectors", () => {
    for (const v of vectors.filter((x) => x.scale === 2)) {
      expect(unitsToFixed(parseUnits(v.in, 2)!, 2), v.in).toBe(v.out);
    }
  });

  it("formats exactly like formatMoney for both audiences and currencies", () => {
    const inputs = ["0", "-0", "0.004", "-0.005", "2650", "2650.00", "2650.5", "1180.555", "-1234567.891", "1e-7", "1.5e3", "999999.995", ...vectors.map((v) => v.in)];
    for (const v of inputs) {
      for (const currency of ["SDG", "USD"] as const) {
        for (const audience of ["merchant", "accountant"] as const) {
          expect(formatMoneyText(v, currency, { audience }), `${v} ${currency} ${audience}`).toBe(formatMoney(v, currency, { audience }));
        }
      }
    }
  });

  it("multiplies exactly and rounds half-up away from zero", () => {
    expect(unitsToFixed(mulUnits("3", "33.335")!, 2)).toBe("100.01");
    expect(unitsToFixed(mulUnits("-0.5", "0.01")!, 2)).toBe("-0.01");
    expect(mulUnits("x", "1")).toBeNull();
    expect(parseUnits("1e999999999", 2)).toBeNull(); // E5-M9: BigInt would throw RangeError
    expect(parseUnits("", 2)).toBeNull();
    expect(parseUnits(".5", 2)).toBe(BigInt(50));
  });
});
