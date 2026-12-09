import { describe, expect, it } from "vitest";
import {
  addLine, applyListPrices, boxesFor, computeTax, customerListId, discountCents, isZeroAmount, lineTotal, paymentAmounts, rebox, remaining,
  paymentPlan, saleFigures, saleTotal, spreadDiscount, unitPrice,
} from "../components/sale-model";
import type { SaleLine, SalePayment } from "../components/sale-model";
import type { CashBoxRef } from "@/types/sales";

const line = (qty: string, price: string | null, extra: Partial<SaleLine> = {}): SaleLine =>
  ({ key: "k", itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", qty, price, ...extra });
const pay = (method: SalePayment["method"], amount: string, auto = false): SalePayment =>
  ({ key: method, method, amount, auto, cashAccountId: "", reference: "", attachmentPath: null });

describe("sale arithmetic", () => {
  it("a line is qty x price rounded to the cent; a missing price gives no total", () => {
    expect(lineTotal(line("3", "33.335"))).toBe("100.01");
    expect(lineTotal(line("٢", "25"))).toBe("50.00");
    expect(lineTotal(line("2", null))).toBeNull();
    expect(saleTotal([line("2", "25"), line("1", "1000"), line("x", "5")])).toBe("1050.00");
  });

  it("rounds a line half-up like the server, exactly (no float drift)", () => {
    expect(lineTotal(line("0.5", "0.01"))).toBe("0.01"); // 0.005 -> 0.01
    expect(lineTotal(line("1.005", "1"))).toBe("1.01"); // a float would give 1.00
    expect(lineTotal(line("0.1", "0.2"))).toBe("0.02");
    expect(lineTotal(line("2.5", "1,000"))).toBe("2500.00");
    expect(lineTotal(line("123456.123456", "9999.9999"))).toBe("1234561222.21"); // 1234561234.56 - 12.3456123456
  });

  it("a payment with sub-cent decimals is compared exactly: 99.995 against 100.00 is not paid in full (E5-M1)", () => {
    expect(remaining([pay("cash", "99.995")], "100.00")).toBe("0.0050");
    expect(isZeroAmount(remaining([pay("cash", "99.995")], "100.00"))).toBe(false);
    expect(isZeroAmount(remaining([pay("cash", "100.0000")], "100.00"))).toBe(true);
    expect(paymentAmounts([pay("cash", "", true), pay("bank", "0.0050")], "100.00")).toEqual(["99.9950", "0.0050"]);
    expect(remaining([pay("cash", "", true), pay("bank", "0.0050")], "100.00")).toBe("0.00");
  });

  it("a payment typed in Arabic digits leaves as ASCII text, so it is not dropped by the sender's Number() > 0 filter (E5-M2)", () => {
    expect(paymentAmounts([pay("cash", "٥٠٠")], "500.00")).toEqual(["500"]);
    expect(Number(paymentAmounts([pay("cash", "٥٠٠")], "500.00")[0])).toBeGreaterThan(0);
    expect(isZeroAmount(remaining([pay("cash", "٥٠٠")], "500.00"))).toBe(true);
  });

  it("the auto payment takes what the others leave", () => {
    const total = "1000.00";
    expect(paymentAmounts([pay("cash", "", true)], total)).toEqual(["1000.00"]);
    expect(paymentAmounts([pay("cash", "", true), pay("bank", "300")], total)).toEqual(["700.00", "300"]);
    expect(paymentAmounts([pay("cash", "", true), pay("bank", "1200")], total)).toEqual(["0.00", "1200"]);
    expect(remaining([pay("cash", "600"), pay("credit", "300")], total)).toBe("100.00");
    expect(remaining([pay("cash", "", true)], total)).toBe("0.00");
    expect(remaining([pay("cash", "1200")], total)).toBe("-200.00");
    expect(isZeroAmount(remaining([pay("cash", "", true)], total))).toBe(true);
    expect(isZeroAmount("-0.01")).toBe(false);
  });

  it("each method uses its own boxes in the branch", () => {
    const boxes: CashBoxRef[] = [
      { id: "c", name: "الخزينة", kind: "cash", currency: "SDG", branchId: "b1" },
      { id: "k", name: "بنكك", kind: "bank", currency: "SDG", branchId: "b1" },
      { id: "u", name: "دولار", kind: "cash", currency: "USD", branchId: "b1" },
      { id: "x", name: "خزينة فرع آخر", kind: "cash", currency: "SDG", branchId: "b2" },
    ];
    expect(boxesFor("cash", boxes, "b1").map((b) => b.id)).toEqual(["c"]);
    expect(boxesFor("bank", boxes, "b1").map((b) => b.id)).toEqual(["k"]);
    expect(boxesFor("cash_usd", boxes, "b1").map((b) => b.id)).toEqual(["u"]);
    expect(boxesFor("credit", boxes, "b1")).toEqual([]);
  });

  it("a second scan of the same unit adds one more", () => {
    const one = addLine([], { itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", price: "25" }, "a");
    const two = addLine(one, { itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", price: "25" }, "b");
    expect(two).toHaveLength(1);
    expect(two[0].qty).toBe("2");
    expect(addLine([{ ...one[0], qty: "٢٫٥" }], { itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", price: "25" }, "x")[0].qty).toBe("3.5");
    expect(addLine(two, { itemId: "i", itemUnitId: "box", name: "سكر", unitName: "كرتونة", price: "300" }, "c")).toHaveLength(2);
  });
});

// E4-C1: the form's total is the server's total. Figures from supabase/tests/sales/invoices.test.sql (sinv_03) and invoices_controls (sinv_17).
describe("the form computes the server's total (tax, invoice discount)", () => {
  const T = { ex15: { rate: "15", inclusive: false, active: true }, in15: { rate: "15", inclusive: true, active: true }, off: { rate: "15", inclusive: false, active: false } };
  const L = (qty: string, price: string, taxId: string | null = null): SaleLine => line(qty, price, { taxId });

  it.each([
    { name: "no tax, no discount (sinv_02: 50 + 40.5)", lines: [L("2", "25"), L("1", "40.5")], discount: "", total: "90.50", tax: "0.00" },
    { name: "exclusive 15% of 30 = 4.50 (sinv_03)", lines: [L("3", "10", "ex15")], discount: "", total: "34.50", tax: "4.50" },
    { name: "inclusive 15%: 115 = net 100 + tax 15 (sinv_03)", lines: [L("1", "115", "in15")], discount: "", total: "115.00", tax: "15.00" },
    { name: "tax on what is left after the discount: 15% of (40 - 20) = 3 (sinv_03)", lines: [L("4", "10", "ex15")], discount: "20", total: "23.00", tax: "3.00" },
    { name: "invoice discount 1.00 over 10 and 20: total 29 (sinv_03)", lines: [L("1", "10"), L("1", "20")], discount: "1", total: "29.00", tax: "0.00" },
    { name: "a carton of 12 priced 480, two of them (sinv_03)", lines: [L("2", "480")], discount: "", total: "960.00", tax: "0.00" },
    { name: "the E4-C1 scenario: price 1,000 with 15% exclusive tax", lines: [L("1", "1000", "ex15")], discount: "", total: "1150.00", tax: "150.00" },
  ])("$name", ({ lines, discount, total, tax }) => {
    const f = saleFigures(lines, { discount, taxes: T });
    expect(f.total).toBe(total);
    expect(f.taxTotal).toBe(tax);
    expect(f.problems).toEqual({ line: {}, discount: null });
    expect(saleTotal(lines, { discount, taxes: T })).toBe(total);
  });

  it("spreads the invoice discount in cents by the largest remainder, ties to the earlier line (sinv_03)", () => {
    expect(spreadDiscount(BigInt(100), [BigInt(1000), BigInt(2000)])).toEqual([BigInt(33), BigInt(67)]);
    expect(spreadDiscount(BigInt(100), [BigInt(1000), BigInt(1000), BigInt(1000)])).toEqual([BigInt(34), BigInt(33), BigInt(33)]);
    expect(saleFigures([L("1", "10"), L("1", "20")], { discount: "1" }).lines.map((l) => l?.discount)).toEqual(["0.33", "0.67"]);
  });

  it("rounds the tax like private.compute_tax, half-up to the cent", () => {
    expect(computeTax(BigInt(10000), "15", true)).toEqual({ net: BigInt(8696), tax: BigInt(1304) }); // 100 / 1.15 = 86.956...
    expect(computeTax(BigInt(3333), "12.5", false)).toEqual({ net: BigInt(3333), tax: BigInt(417) }); // 4.16625 -> 4.17
    expect(computeTax(BigInt(1), "50", false)).toEqual({ net: BigInt(1), tax: BigInt(1) }); // 0.005 -> 0.01
  });

  it("names what it cannot compute instead of guessing (no price, no rate, a stopped or unknown tax, a bad discount)", () => {
    const f = saleFigures([line("1", null, { priceIssue: "noRate" }), L("1", "10", "off"), L("1", "10", "gone"), L("1", "10")], { taxes: T });
    expect(f.problems.line).toEqual({ 1: "noRate", 2: "taxInactive", 3: "taxUnknown" });
    expect(saleFigures([L("1", "10")], { discount: "11" }).problems.discount).toBe("exceeds");
    expect(saleFigures([L("1", "10")], { discount: "1.005" }).problems.discount).toBe("invalid");
    expect(discountCents("٥")).toBe(BigInt(500));
  });

  it("takes the lookup's price (the server's own conversion) and says why there is none", () => {
    expect(unitPrice({ amount: "26500", currency: "USD" })).toEqual({ price: "26500", priceIssue: null });
    expect(unitPrice({ amount: null, currency: "USD" })).toEqual({ price: null, priceIssue: "noRate" });
    expect(unitPrice(null)).toEqual({ price: null, priceIssue: "noPrice" });
  });

  it("prices a customer from his own active list, else the company's default list (S21)", () => {
    const lists = [{ id: "d", isDefault: true, isActive: true }, { id: "w", isDefault: false, isActive: true }, { id: "x", isDefault: false, isActive: false }];
    expect(customerListId("w", lists)).toBe("w");
    expect(customerListId("x", lists)).toBe("d");
    expect(customerListId(null, lists)).toBe("d");
  });

  it("takes the server's list price after a not_list_price refusal and counts the changes (sinv_17)", () => {
    const r = applyListPrices([L("1", "24"), L("1", "10")], [{ field: "unit_price", code: "not_list_price", line: 1, list_price: 25 }]);
    expect(r.changed).toBe(1);
    expect(r.lines.map((l) => l.price)).toEqual(["25", "10"]);
    expect(applyListPrices([L("1", "24")], [{ field: "unit_price", code: "not_list_price", line: 1, list_price: null }]).lines[0].priceIssue).toBe("noPrice");
  });

  it("moves each payment to a box of the new branch (E4-I7)", () => {
    const boxes: CashBoxRef[] = [
      { id: "c1", name: "1", kind: "cash", currency: "SDG", branchId: "b1" },
      { id: "c2", name: "2", kind: "cash", currency: "SDG", branchId: "b2" },
    ];
    expect(rebox([{ ...pay("cash", ""), cashAccountId: "c1" }], boxes, "b2")[0].cashAccountId).toBe("c2");
    expect(rebox([{ ...pay("credit", ""), cashAccountId: "" }], boxes, "b2")[0].cashAccountId).toBe("");
  });
});

// Review C-1: a «دولار نقداً» payment is DOLLARS, valued like the post (decision E: T = round(USD x rate, 2), change = round_to_step(T - R)).
// Figures from supabase/tests/sales/invoices_payments.test.sql (sinv_07) and invoices_controls.test.sql (sinv_21), plus the reviewer's 27,000.
describe("dollar tender on the back-office form (review C-1)", () => {
  const usd = (amount: string): SalePayment => ({ ...pay("cash_usd", amount), key: "usd" });
  const R2700 = { rate: "2700", step: null };
  const R2650 = { rate: "2650", step: null };

  it.each([
    { name: "27,000 paid with USD 10 at 2,700: covered, no change (review scenario C)", p: [usd("10")], total: "27000.00", u: R2700, left: "0.00", change: "0.00", amounts: ["10"], problem: null },
    { name: "the cash fills what the dollars leave: USD 9 at 2,700 + cash 2,700 (review scenario B corrected)", p: [pay("cash", "", true), usd("9")], total: "27000.00", u: R2700, left: "0.00", change: "0.00", amounts: ["2700.00", "9"], problem: null },
    { name: "USD 10 dwarfs nothing: dollars are never the pound remainder (review scenario A)", p: [pay("cash", "", true), usd("")], total: "27000.00", u: R2700, left: "0.00", change: "0.00", amounts: ["27000.00", ""], problem: null },
    { name: "25,000 with USD 10 at 2,650: change 1,500 (sinv_07)", p: [usd("10")], total: "25000.00", u: R2650, left: "0.00", change: "1500.00", amounts: ["10"], problem: null },
    { name: "25,030, step 100: change 1,470 -> 1,500 (sinv_07)", p: [usd("10")], total: "25030.00", u: { rate: "2650", step: "100" }, left: "0.00", change: "1500.00", amounts: ["10"], problem: null },
    { name: "25,030, step 1,000: change 1,470 -> 1,000 (sinv_07)", p: [usd("10")], total: "25030.00", u: { rate: "2650", step: "1000" }, left: "0.00", change: "1000.00", amounts: ["10"], problem: null },
    { name: "cash 10,000 + USD 6 for 25,000: change 900 (sinv_07)", p: [pay("cash", "10000"), usd("6")], total: "25000.00", u: R2650, left: "0.00", change: "900.00", amounts: ["10000", "6"], problem: null },
    { name: "USD 5 for 25,000: 13,250 short, 11,750 left (sinv_07 sum_mismatch)", p: [usd("5")], total: "25000.00", u: R2650, left: "11750.00", change: "0.00", amounts: ["5"], problem: null },
    { name: "credit 20,000 + USD 10: change beside credit (sinv_21)", p: [pay("credit", "20000"), usd("10")], total: "25000.00", u: R2650, left: "0.00", change: "21500.00", amounts: ["20000", "10"], problem: "changeWithCredit" },
    { name: "credit 19,700 + USD 2: exact, allowed (sinv_21)", p: [pay("credit", "19700"), usd("2")], total: "25000.00", u: R2650, left: "0.00", change: "0.00", amounts: ["19700", "2"], problem: null },
    { name: "cash 25,000 + USD 10: the dollars are not needed (sinv_21 overtender)", p: [pay("cash", "25000"), usd("10")], total: "25000.00", u: R2650, left: "0.00", change: "0.00", amounts: ["25000", "10"], problem: "notNeeded" },
    { name: "no rate: the dollar method cannot be valued", p: [usd("10")], total: "25000.00", u: null, left: "25000.00", change: "0.00", amounts: ["10"], problem: "noRate" },
    { name: "two dollar rows (sinv_07 duplicate_cash_usd)", p: [usd("5"), { ...usd("6"), key: "u2" }], total: "25000.00", u: R2650, left: "11750.00", change: "0.00", amounts: ["5", "6"], problem: "duplicateUsd" },
  ])("$name", ({ p, total, u, left, change, amounts, problem }) => {
    const plan = paymentPlan(p, total, u);
    expect(plan.left).toBe(left);
    expect(plan.change).toBe(change);
    expect(plan.amounts).toEqual(amounts);
    expect(plan.problem).toBe(problem);
  });

  it("a dollar payment is never the auto payment: the pound remainder is never sent as dollars", () => {
    const plan = paymentPlan([{ ...usd(""), auto: true }], "27000.00", R2700);
    expect(plan.amounts).toEqual([""]);
    expect(plan.left).toBe("27000.00");
  });

  it("the change reaching the whole tender is refused (overtender)", () => {
    // step 1,000: R = 100, T = 2,650 -> change 3,000 >= 2,650
    expect(paymentPlan([pay("cash", "24900"), usd("1")], "25000.00", { rate: "2650", step: "1000" }).problem).toBe("overtender");
  });
});
