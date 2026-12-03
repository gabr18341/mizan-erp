import { describe, expect, it } from "vitest";
import { isEan13, scaleLabelRejected } from "../ean13";

describe("ean13", () => {
  it("checks the check digit", () => {
    expect(isEan13("4006381333931")).toBe(true);
    expect(isEan13("4006381333932")).toBe(false);
    expect(isEan13("40063813339")).toBe(false);
  });
  it("a 13-digit 2x code with a wrong check digit is a rejected scale label; a good one or another prefix is not", () => {
    expect(scaleLabelRejected("2100123012504")).toBe(true);
    expect(scaleLabelRejected("2100123012503")).toBe(false);
    expect(scaleLabelRejected("6221234567891")).toBe(false);
    expect(scaleLabelRejected("abc")).toBe(false);
  });
});
