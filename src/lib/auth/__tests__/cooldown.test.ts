import { describe, expect, it } from "vitest";
import { cooldownRemaining, RESEND_COOLDOWN_SECONDS, resendStorageKey } from "../cooldown";

describe("resend cooldown", () => {
  it("is 60 seconds right after a send, counts down, and ends at 0", () => {
    const t0 = 1_000_000;
    expect(RESEND_COOLDOWN_SECONDS).toBe(60);
    expect(cooldownRemaining(t0, t0)).toBe(60);
    expect(cooldownRemaining(t0, t0 + 1)).toBe(60); // rounds up: never shows 0 while still waiting
    expect(cooldownRemaining(t0, t0 + 1_000)).toBe(59);
    expect(cooldownRemaining(t0, t0 + 30_500)).toBe(30);
    expect(cooldownRemaining(t0, t0 + 59_999)).toBe(1);
    expect(cooldownRemaining(t0, t0 + 60_000)).toBe(0);
    expect(cooldownRemaining(t0, t0 + 600_000)).toBe(0);
  });

  it("allows a resend when nothing was sent, or the stored value is garbage", () => {
    expect(cooldownRemaining(null, 5)).toBe(0);
    expect(cooldownRemaining(Number.NaN, 5)).toBe(0);
  });

  it("a clock that moved backwards never waits longer than the total", () => {
    expect(cooldownRemaining(10_000_000, 1)).toBe(60);
  });

  it("keys by lower-cased trimmed email", () => {
    expect(resendStorageKey(" A@Example.COM ")).toBe(resendStorageKey("a@example.com"));
  });
});
