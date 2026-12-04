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
