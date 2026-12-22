import { describe, expect, it } from "vitest";
import { dropPosted, dropSale, dropSales, keepSale, parseSale, STASH_MS, stashKey } from "../components/sale-stash";

// nav N1 re-review N6 / nav N3: the sale form's typed lines survive a trip to fix a prerequisite elsewhere; review N3 I-1: only for the
// member (and branch) who typed them
function store() {
  const m = new Map<string, string>();
  return {
    getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k),
    key: (i: number) => [...m.keys()][i] ?? null, get length() { return m.size; }, m,
  };
}
const A = { userId: "user-a", branch: "b1" };
const B = { userId: "user-b", branch: "b1" };
const sale = {
  saleId: "s1", requestId: null,
  warehouseId: "w1", customerId: "c1", draftId: null, discount: "5", notes: "",
  lines: [{ itemId: "i1", itemUnitId: "u1", name: "سكر", unitName: "كيلو", qty: "2", price: "1500.00", priceIssue: null }],
  payments: [{ method: "bank" as const, amount: "3000", auto: false, cashAccountId: "b1", reference: "TX1", attachmentPath: "co/user-a/receipt.jpg" }],
};

describe("the sale kept while the user fixes a prerequisite", () => {
  it("is kept per company, member and branch, and given back to that member while recent", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    expect(stashKey("co", A)).toContain("user-a");
    const back = parseSale(s.getItem(stashKey("co", A)), 1000 + 60_000, "user-a");
    expect(back).toMatchObject({ warehouseId: "w1", customerId: "c1", discount: "5", draftId: null, userId: "user-a" });
    expect(back?.lines[0]).toMatchObject({ itemId: "i1", qty: "2" });
    expect(s.getItem(stashKey("other", A))).toBeNull();
    expect(s.getItem(stashKey("co", { ...A, branch: "b2" }))).toBeNull();
  });
  it("is never offered to another member, even under his own key (a shared shop computer)", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    expect(s.getItem(stashKey("co", B))).toBeNull();
    // a copy of A's sale read as B's is refused
    expect(parseSale(s.getItem(stashKey("co", A)), 1000, "user-b")).toBeNull();
  });
  it("never keeps the uploaded receipt image of the payment", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    expect(s.getItem(stashKey("co", A))).not.toContain("receipt.jpg");
    expect(parseSale(s.getItem(stashKey("co", A)), 1000, "user-a")?.payments[0].attachmentPath).toBeNull();
  });
  it("the request id its sends used comes back with it; a copy without a sale id (the version before) gets a sale id and no request id", () => {
    const s = store();
    keepSale(s, "co", A, { ...sale, requestId: "r1" }, 1000);
    expect(parseSale(s.getItem(stashKey("co", A)), 1000, "user-a")).toMatchObject({ saleId: "s1", requestId: "r1" });
    expect(parseSale(JSON.stringify({ ...sale, saleId: undefined, requestId: undefined, userId: "user-a", at: 1000 }), 1000, "user-a")).toMatchObject({ saleId: expect.stringMatching(/^[0-9a-f-]{36}$/), requestId: null, maybe: false });
  });
  it("a posted sale drops its own copies under every branch, no other sale's; an emptied form drops only its own", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    keepSale(s, "co", { ...A, branch: "all" }, sale, 1000);
    keepSale(s, "co", { ...A, branch: "b2" }, { ...sale, saleId: "s2" }, 1000);
    dropPosted(s, "co", "user-a", "s1", "inv");
    expect([...s.m.keys()]).toEqual([stashKey("co", { ...A, branch: "b2" })]);
    keepSale(s, "co", { ...A, branch: "b2" }, { ...sale, saleId: "s3", lines: [] }, 2000);
    dropSale(s, "co", { ...A, branch: "b2" }, "s3");
    expect(s.m.size).toBe(1);
  });
  it("sign-out forgets every kept sale; opening another company forgets the others'", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    keepSale(s, "co2", A, sale, 1000);
    s.setItem("unrelated", "x");
    dropSales(s, "co");
    expect(s.getItem(stashKey("co", A))).not.toBeNull();
    expect(s.getItem(stashKey("co2", A))).toBeNull();
    dropSales(s);
    expect(s.getItem(stashKey("co", A))).toBeNull();
    expect(s.getItem("unrelated")).toBe("x");
  });
  it("an empty form keeps nothing (and clears what was kept); dropSale clears it", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    keepSale(s, "co", A, { ...sale, lines: [], notes: " " }, 2000);
    expect(s.getItem(stashKey("co", A))).toBeNull();
    keepSale(s, "co", A, sale, 1000);
    dropSale(s, "co", A);
    expect(s.getItem(stashKey("co", A))).toBeNull();
  });
  it("an old or malformed one is not offered", () => {
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    expect(parseSale(s.getItem(stashKey("co", A)), 1000 + STASH_MS + 1, "user-a")).toBeNull();
    expect(parseSale("{", 0, "user-a")).toBeNull();
    expect(parseSale(JSON.stringify({ ...sale, userId: "user-a", at: 0, lines: [{ itemId: 1 }] }), 0, "user-a")).toBeNull();
    expect(parseSale(null, 0, "user-a")).toBeNull();
  });
});

describe("signing out from the sale form (nav N3 re-review N-1, N4b part C)", () => {
  it("the form's unmount after the sign-out's clear keeps nothing; a form opened later keeps again", async () => {
    const { thawStash } = await import("../components/sale-stash-drop");
    const s = store();
    keepSale(s, "co", A, sale, 1000);
    dropSales(s); // the sign-out
    expect(s.m.size).toBe(0);
    keepSale(s, "co", A, sale, 2000); // the sale form's cleanup runs after the clear
    expect(s.m.size).toBe(0);
    // another company opened (not a sign-out) does not stop keeping
    thawStash(); // the next sale form mounts (the next sign-in)
    keepSale(s, "co", B, sale, 3000);
    dropSales(s, "co");
    keepSale(s, "co", B, sale, 4000);
    expect(s.getItem(stashKey("co", B))).not.toBeNull();
  });
});
