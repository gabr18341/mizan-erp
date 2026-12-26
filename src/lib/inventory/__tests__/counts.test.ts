import { describe, expect, it } from "vitest";
import { correctCountPath, correctionAsked, countReviewFromRpc, lateCountsFromRpc, tillWarnings } from "../counts";

const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

describe("what the database says of a count (T014)", () => {
  it("the tills to check: who, since when, and the sales waiting; any other warning is not a till's", () => {
    expect(tillWarnings([
      { code: "TILL_NOT_SYNCED", detail: { terminals: [{ code: "MAIN1", name: "أ", last_sync_at: "2026-12-26T10:00:00Z" }, { code: "MAIN2", name: "ب", last_sync_at: null }] } },
      { code: "TILL_SALES_WAITING", detail: { count: 2, numbers: ["MAIN1-000001", 7] } }, { code: "ZERO_COST" }, null,
    ])).toEqual([
      { code: "TILL_NOT_SYNCED", tills: [{ code: "MAIN1", name: "أ", lastSyncAt: "2026-12-26T10:00:00Z" }, { code: "MAIN2", name: "ب", lastSyncAt: null }] },
      { code: "TILL_SALES_WAITING", count: 2, numbers: ["MAIN1-000001"] },
    ]);
    expect(tillWarnings(undefined)).toEqual([]);
  });
  it("nothing readable is an empty review, never a figure", () => {
    expect(countReviewFromRpc(null)).toEqual({ lines: [], warnings: [] });
    expect(lateCountsFromRpc({ counts: "x" })).toEqual([]);
  });
  it("«correct the count» carries the warehouse and the items, a hundred at most, and the page reads back only what is an id", () => {
    const path = correctCountPath({ warehouseId: id(1), items: Array.from({ length: 130 }, (_, i) => ({ itemId: id(i + 10) })) });
    const sp = Object.fromEntries(new URL(`http://x/${path}`).searchParams);
    expect(correctionAsked(sp)).toEqual({ warehouseId: id(1), itemIds: Array.from({ length: 100 }, (_, i) => id(i + 10)) });
    expect(correctionAsked({ warehouse: id(1), items: `${id(2)},x,${id(2)}` })).toEqual({ warehouseId: id(1), itemIds: [id(2)] });
    for (const bad of [{}, { warehouse: id(1) }, { warehouse: "x", items: id(2) }, { warehouse: id(1), items: "x" }, { warehouse: [id(1)], items: id(2) }]) expect(correctionAsked(bad)).toBeNull();
  });
});
