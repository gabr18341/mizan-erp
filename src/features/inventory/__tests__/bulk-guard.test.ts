import { describe, expect, it } from "vitest";
import { emptyGuard, isLocked, lock, release } from "../components/bulk-guard";

describe("the per-price-list guard of the bulk update (N-2)", () => {
  it("starts open for every list", () => {
    expect(isLocked(emptyGuard, "retail")).toBe(false);
  });
  it("locks only the list whose outcome is unknown", () => {
    const g = lock(emptyGuard, "retail");
    expect(isLocked(g, "retail")).toBe(true);
    expect(isLocked(g, "wholesale")).toBe(false);
  });
  it("stays locked however often it is asked (closing and reopening the dialog does not matter: the guard is not dialog state)", () => {
    const g = lock(lock(emptyGuard, "retail"), "retail");
    expect(isLocked(g, "retail")).toBe(true);
    expect(isLocked(g, "retail")).toBe(true);
  });
  it("is lifted only by release (the person's explicit confirmation that the prices were reviewed)", () => {
    const g = release(lock(emptyGuard, "retail"), "retail");
    expect(isLocked(g, "retail")).toBe(false);
  });
  it("does not mutate the previous guard", () => {
    const g0 = emptyGuard;
    lock(g0, "retail");
    expect(isLocked(g0, "retail")).toBe(false);
  });
});

import { guardOnClose } from "../components/bulk-guard";

describe("closing the bulk dialog while its request is in flight (R2-2)", () => {
  it("locks the list the moment the dialog closes while busy: the outcome is unknown until the answer arrives", () => {
    expect(isLocked(guardOnClose(emptyGuard, "retail", true), "retail")).toBe(true);
  });
  it("closing an idle dialog changes nothing", () => {
    expect(guardOnClose(emptyGuard, "retail", false)).toBe(emptyGuard);
  });
  it("locks only that list", () => {
    expect(isLocked(guardOnClose(emptyGuard, "retail", true), "wholesale")).toBe(false);
  });
});
