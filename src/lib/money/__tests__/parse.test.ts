import { describe, expect, it } from "vitest";
import { parseAmountInput as viaIndex } from "..";
import { parseAmountInput } from "../parse";

describe("parseAmountInput lives in a decimal-free module", () => {
  it("is the same function the money index exports", () => expect(viaIndex).toBe(parseAmountInput));
  it("keeps its rules", () => {
    expect(parseAmountInput("٢٬٦٥٠")).toBe("2650");
    expect(parseAmountInput("1,500.25")).toBe("1500.25");
    expect(parseAmountInput("2,5")).toBeNull();
    expect(parseAmountInput("0,500")).toBeNull();
    expect(parseAmountInput("abc")).toBeNull();
  });
});
