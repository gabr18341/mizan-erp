import { describe, expect, it } from "vitest";
import { signupDestination } from "../signup-destination";

describe("signupDestination", () => {
  it("a session (confirmation off) goes straight to onboarding, or to the safe next", () => {
    expect(signupDestination(true, "a@b.co", "/")).toBe("/onboarding");
    expect(signupDestination(true, "a@b.co", "/invite/abc")).toBe("/invite/abc");
  });

  it("no session (confirmation on) goes to /check-email with the address", () => {
    expect(signupDestination(false, "a@b.co", "/")).toBe("/check-email?email=a%40b.co");
  });

  it("keeps a non-default next so the resend link lands in the same place", () => {
    expect(signupDestination(false, "a+x@b.co", "/invite/abc")).toBe("/check-email?email=a%2Bx%40b.co&next=%2Finvite%2Fabc");
  });
});
