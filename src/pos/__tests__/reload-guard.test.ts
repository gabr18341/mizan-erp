import { describe, expect, it } from "vitest";
import { AFTER_SALE_MS, markAutoReload, mayAutoReload, RELOAD_EVERY_MS } from "../reload-guard";

function store() {
  const m = new Map<string, string>();
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v) };
}

describe("the till's reload for a new build (round 1, m5)", () => {
  it("waits after a sale (the change due stays on screen) and never reloads in a loop", () => {
    const s = store();
    expect(mayAutoReload(s, 1_000_000, null)).toBe(true);
    expect(mayAutoReload(s, 1_000_000, 1_000_000 - 5_000)).toBe(false);
    expect(mayAutoReload(s, 1_000_000, 1_000_000 - AFTER_SALE_MS)).toBe(true);
    markAutoReload(s, 1_000_000);
    expect(mayAutoReload(s, 1_000_000 + 60_000, null)).toBe(false); // the reload came back on the same stale build
    expect(mayAutoReload(s, 1_000_000 + RELOAD_EVERY_MS, null)).toBe(true);
  });
});
