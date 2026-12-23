import { describe, expect, it } from "vitest";
import { loadTotals } from "../load-totals";

describe("loadTotals", () => {
  it("adds exactly, where floats would not", () => {
    expect(loadTotals([{ baseQty: "3", weightKg: "0.1" }, { baseQty: 1, weightKg: 0.2 }]).weight).toEqual({ total: "0.5", partial: false });
    expect(loadTotals([{ baseQty: "12345678.123456", weightKg: "9999.999999" }]).weight?.total).toBe("123456781222.214322");
  });
  it("says when a line has no value, and is null when none has", () => {
    expect(loadTotals([{ baseQty: 2, volumeM3: 1 }, { baseQty: 5, volumeM3: null }])).toEqual({ weight: null, volume: { total: "2", partial: true } });
    expect(loadTotals([])).toEqual({ weight: null, volume: null });
  });
});
