import { describe, expect, it } from "vitest";
import { leaveByDocument, leaveTwoStep, needsChallenge, normalizeCode, staleFactors, twoStepHref, twoStepMode } from "../two-step";

// T005 Task 13b: the proxy's gate and the /two-step page's choice (pure).
const page = { method: "GET", pathname: "/c1/sales/new", isPublic: false };

describe("needsChallenge (the proxy gate)", () => {
  it("an aal1 session of an account with a verified authenticator answers the code first", () => {
    expect(needsChallenge({ ...page, aal: "aal1", nextLevel: "aal2" })).toBe(true);
    expect(needsChallenge({ ...page, aal: undefined, nextLevel: "aal2" })).toBe(true);
  });
  it("aal2, or an account without an authenticator, passes", () => {
    expect(needsChallenge({ ...page, aal: "aal2", nextLevel: "aal2" })).toBe(false);
    expect(needsChallenge({ ...page, aal: "aal1", nextLevel: "aal1" })).toBe(false);
    expect(needsChallenge({ ...page, aal: "aal1", nextLevel: null })).toBe(false);
  });
  it("never a Route Handler (the till's sync), a Server Action POST, a public page or /two-step itself", () => {
    const g = { aal: "aal1", nextLevel: "aal2" };
    expect(needsChallenge({ ...page, ...g, pathname: "/api/pos/delta" })).toBe(false);
    expect(needsChallenge({ ...page, ...g, pathname: "/api" })).toBe(false);
    expect(needsChallenge({ ...page, ...g, method: "POST" })).toBe(false);
    expect(needsChallenge({ ...page, ...g, isPublic: true, pathname: "/login" })).toBe(false);
    expect(needsChallenge({ ...page, ...g, pathname: "/two-step" })).toBe(false);
    expect(needsChallenge({ ...page, ...g, method: "HEAD" })).toBe(true);
    expect(needsChallenge({ ...page, ...g, pathname: "/c1/pos/t1" })).toBe(true); // the till page, online: the code at sign-in
  });
});

describe("twoStepHref", () => {
  it("carries the page asked for, and nothing for / or itself", () => {
    expect(twoStepHref("/admin")).toBe("/two-step?next=%2Fadmin");
    expect(twoStepHref("/c1/sales?x=1")).toBe("/two-step?next=%2Fc1%2Fsales%3Fx%3D1");
    expect(twoStepHref("/")).toBe("/two-step");
    expect(twoStepHref("/two-step")).toBe("/two-step");
  });
});

describe("twoStepMode and staleFactors", () => {
  const f = (id: string, status: string, factor_type = "totp") => ({ id, status, factor_type });
  it("a verified TOTP factor => its challenge; none => the setup", () => {
    expect(twoStepMode([f("a", "unverified"), f("b", "verified")])).toEqual({ mode: "challenge", factorId: "b" });
    expect(twoStepMode([f("a", "unverified"), f("p", "verified", "phone")])).toEqual({ mode: "enroll" });
    expect(twoStepMode([])).toEqual({ mode: "enroll" });
  });
  it("only unverified TOTP factors are cleared before a new setup", () => {
    expect(staleFactors([f("a", "unverified"), f("b", "verified"), f("p", "unverified", "phone")])).toEqual(["a"]);
  });
});

describe("normalizeCode", () => {
  it("six digits, Arabic-Indic and Persian digits and spaces accepted", () => {
    expect(normalizeCode("123 456")).toBe("123456");
    expect(normalizeCode("١٢٣٤٥٦")).toBe("123456");
    expect(normalizeCode("۱۲۳۴۵۶")).toBe("123456");
  });
  it("anything else is refused before the network", () => {
    expect(normalizeCode("12345")).toBeNull();
    expect(normalizeCode("1234567")).toBeNull();
    expect(normalizeCode("12a456")).toBeNull();
  });
});

describe("leaveTwoStep (after the code)", () => {
  // final fix wave: a full document load, never the client router (its cache keeps the proxy's redirect of `next` to /two-step)
  it("replaces /two-step with `next` through location.replace", () => {
    const calls: string[] = [];
    leaveTwoStep("/admin", { replace: (u) => calls.push(u) });
    leaveTwoStep("/c1?x=1", { replace: (u) => calls.push(u) });
    expect(calls).toEqual(["/admin", "/c1?x=1"]);
  });
  it("anything but a same-origin path goes to /", () => {
    const calls: string[] = [];
    leaveTwoStep("//evil.example", { replace: (u) => calls.push(u) });
    leaveTwoStep("https://evil.example/", { replace: (u) => calls.push(u) });
    expect(calls).toEqual(["/", "/"]);
  });
});

describe("leaveByDocument (sign-out, after the code)", () => {
  it("replaces the page with the path by a document load; anything but a same-origin path goes to /", () => {
    const calls: string[] = [];
    const loc = { replace: (u: string) => { calls.push(u); } };
    leaveByDocument("/login", loc);
    leaveByDocument("//evil.example/login", loc);
    expect(calls).toEqual(["/login", "/"]);
  });
});
