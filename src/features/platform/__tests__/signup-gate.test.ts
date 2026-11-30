import { describe, expect, it } from "vitest";
import { bookingUrl } from "../signup-gate";

describe("bookingUrl", () => {
  it("builds a wa.me link with digits only and an encoded message", () => {
    expect(bookingUrl("مرحباً", "+966 56-595 0609")).toBe(
      `https://wa.me/966565950609?text=${encodeURIComponent("مرحباً")}`,
    );
  });
});
