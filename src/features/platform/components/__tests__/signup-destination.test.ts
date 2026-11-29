import { describe, expect, it } from "vitest";
import { signupDestination } from "../signup-destination";

describe("signupDestination", () => {
  it("a session (confirmation off) goes straight to onboarding, or to the safe next", () => {
    expect(signupDestination(true, "/")).toBe("/onboarding");
    expect(signupDestination(true, "/invite/abc")).toBe("/invite/abc");
  });

  it("no session (confirmation on) goes to /check-email, with nothing personal in the URL", () => {
    expect(signupDestination(false, "/")).toBe("/check-email");
    expect(signupDestination(false, "/invite/abc")).toBe("/check-email");
  });
});
