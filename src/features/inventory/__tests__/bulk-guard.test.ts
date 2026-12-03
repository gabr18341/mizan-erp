import { describe, expect, it } from "vitest";
import { emptyGuard, isLocked, lock, mergeGuards, readStoredGuard, release, storeGuard } from "../components/bulk-guard";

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

// m3-6: the lock outlives the component (browser Back, a client navigation, a reload) for the tab's session.
describe("bulk guard kept in the tab's session storage, per company (m3-6)", () => {
  const store = () => { const m = new Map<string, string>(); return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k), m }; };
  it("a stored lock is read back for the same company only", () => {
    const s = store();
    storeGuard(s, "c1", lock(emptyGuard, "list-a"));
    expect(isLocked(readStoredGuard(s, "c1"), "list-a")).toBe(true);
    expect(isLocked(readStoredGuard(s, "c2"), "list-a")).toBe(false);
  });
  it("releasing removes it from storage", () => {
    const s = store();
    storeGuard(s, "c1", lock(emptyGuard, "list-a"));
    storeGuard(s, "c1", release(lock(emptyGuard, "list-a"), "list-a"));
    expect(readStoredGuard(s, "c1")).toEqual({});
  });
  it("storage that throws or holds junk counts as no lock (and never throws)", () => {
    const broken = { getItem: () => { throw new Error("blocked"); }, setItem: () => { throw new Error("blocked"); }, removeItem: () => {} };
    expect(readStoredGuard(broken, "c1")).toEqual({});
    expect(() => storeGuard(broken, "c1", lock(emptyGuard, "x"))).not.toThrow();
    const junk = store(); junk.setItem("mizan.bulkGuard.c1", "{not json");
    expect(readStoredGuard(junk, "c1")).toEqual({});
    junk.setItem("mizan.bulkGuard.c1", JSON.stringify({ a: true, b: "yes", c: 1 }));
    expect(readStoredGuard(junk, "c1")).toEqual({ a: true });
  });
  it("mergeGuards keeps every lock of both", () => {
    expect(mergeGuards(lock(emptyGuard, "a"), lock(emptyGuard, "b"))).toEqual({ a: true, b: true });
  });
});
