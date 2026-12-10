import { describe, expect, it } from "vitest";
import { dropSale, keepSale, parseSale, STASH_MS, stashKey } from "../components/sale-stash";

// nav N1 re-review N6 / nav N3: the sale form's typed lines survive a trip to fix a prerequisite elsewhere
function store() {
  const m = new Map<string, string>();
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k), m };
}
const sale = {
  warehouseId: "w1", customerId: "c1", draftId: null, discount: "5", notes: "",
  lines: [{ itemId: "i1", itemUnitId: "u1", name: "سكر", unitName: "كيلو", qty: "2", price: "1500.00", priceIssue: null }],
  payments: [{ method: "cash" as const, amount: "", auto: true, cashAccountId: "b1", reference: "", attachmentPath: null }],
};

describe("the sale kept while the user fixes a prerequisite", () => {
  it("is kept per company and given back while recent", () => {
    const s = store();
    keepSale(s, "co", sale, 1000);
    const back = parseSale(s.getItem(stashKey("co")), 1000 + 60_000);
    expect(back).toMatchObject({ warehouseId: "w1", customerId: "c1", discount: "5", draftId: null });
    expect(back?.lines[0]).toMatchObject({ itemId: "i1", qty: "2" });
    expect(s.getItem(stashKey("other"))).toBeNull();
  });
  it("an empty form keeps nothing (and clears what was kept); dropSale clears it", () => {
    const s = store();
    keepSale(s, "co", sale, 1000);
    keepSale(s, "co", { ...sale, lines: [], notes: " " }, 2000);
    expect(s.getItem(stashKey("co"))).toBeNull();
    keepSale(s, "co", sale, 1000);
    dropSale(s, "co");
    expect(s.getItem(stashKey("co"))).toBeNull();
  });
  it("an old or malformed one is not offered", () => {
    const s = store();
    keepSale(s, "co", sale, 1000);
    expect(parseSale(s.getItem(stashKey("co")), 1000 + STASH_MS + 1)).toBeNull();
    expect(parseSale("{", 0)).toBeNull();
    expect(parseSale(JSON.stringify({ ...sale, at: 0, lines: [{ itemId: 1 }] }), 0)).toBeNull();
    expect(parseSale(null, 0)).toBeNull();
  });
});
