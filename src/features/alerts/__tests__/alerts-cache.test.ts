import { describe, expect, it } from "vitest";
import { ALERTS_TTL_MS, alertsCacheKey, readAlertsCache, settleAlerts, writeAlertsCache } from "../alerts-cache";
import type { AlertCounts } from "../alerts-model";

/** An in-memory Storage. */
function store(): Storage {
  const m = new Map<string, string>();
  return {
    get length() { return m.size; },
    clear: () => m.clear(),
    getItem: (k) => (m.has(k) ? m.get(k)! : null),
    key: (i) => [...m.keys()][i] ?? null,
    removeItem: (k) => void m.delete(k),
    setItem: (k, v) => void m.set(k, String(v)),
  };
}

const counts: AlertCounts = { asOf: "2026-12-20T10:00:00Z", lowStock: 2, arOverdue: 1 };
const T0 = 1_000_000;

describe("alerts cache (Review Focus 5)", () => {
  it("the key holds the company, the user and the branch", () => {
    const k = alertsCacheKey("c1", "u1", "b1");
    expect(k).not.toBe(alertsCacheKey("c1", "u2", "b1"));
    expect(k).not.toBe(alertsCacheKey("c1", "u1", "b2"));
    expect(k).not.toBe(alertsCacheKey("c2", "u1", "b1"));
    expect(alertsCacheKey("c1", "u1", null)).not.toBe(k);
  });

  it("another user or another branch on the same device never reads these counts", () => {
    const s = store();
    writeAlertsCache(alertsCacheKey("c1", "u1", "b1"), counts, T0, s);
    expect(readAlertsCache(alertsCacheKey("c1", "u1", "b1"), T0 + 1, s)).toEqual(counts);
    expect(readAlertsCache(alertsCacheKey("c1", "u2", "b1"), T0 + 1, s)).toBeNull();
    expect(readAlertsCache(alertsCacheKey("c1", "u1", "b2"), T0 + 1, s)).toBeNull();
    expect(readAlertsCache(alertsCacheKey("c1", "u1", null), T0 + 1, s)).toBeNull();
  });

  it("expires after 10 minutes", () => {
    const s = store();
    const k = alertsCacheKey("c1", "u1", null);
    writeAlertsCache(k, counts, T0, s);
    expect(ALERTS_TTL_MS).toBe(600_000);
    expect(readAlertsCache(k, T0 + 599_999, s)).toEqual(counts);
    expect(readAlertsCache(k, T0 + 600_000, s)).toBeNull();
    // a clock set back is not "fresh for ever"
    expect(readAlertsCache(k, T0 - 1, s)).toBeNull();
  });

  it("a failed call writes nothing and shows nothing, never the old counts", () => {
    const s = store();
    const k = alertsCacheKey("c1", "u1", null);
    writeAlertsCache(k, counts, T0, s);
    // past the 10 minutes the bell reads again, and the read fails
    expect(settleAlerts(k, { ok: false, code: "UNKNOWN" }, T0 + 700_000, s)).toBeNull();
    expect(readAlertsCache(k, T0 + 700_000, s)).toBeNull();
    expect(s.getItem(k)).toBeNull();
  });

  it("a successful call is kept and shown", () => {
    const s = store();
    const k = alertsCacheKey("c1", "u1", "b1");
    expect(settleAlerts(k, { ok: true, data: counts, warnings: [] }, T0, s)).toEqual(counts);
    expect(readAlertsCache(k, T0 + 10, s)).toEqual(counts);
  });

  it("a damaged entry or a storage that throws is no cache", () => {
    const s = store();
    const k = alertsCacheKey("c1", "u1", null);
    s.setItem(k, "{not json");
    expect(readAlertsCache(k, T0, s)).toBeNull();
    s.setItem(k, JSON.stringify({ at: T0, counts: { lowStock: 1 } }));
    expect(readAlertsCache(k, T0, s)).toBeNull();
    const broken = { ...store(), getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("full"); } } as Storage;
    expect(readAlertsCache(k, T0, broken)).toBeNull();
    expect(() => writeAlertsCache(k, counts, T0, broken)).not.toThrow();
    expect(readAlertsCache(k, T0, null)).toBeNull();
  });
});
