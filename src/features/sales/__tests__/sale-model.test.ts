import { describe, expect, it } from "vitest";
import { addLine, boxesFor, isZeroAmount, lineTotal, paymentAmounts, remaining, saleTotal } from "../components/sale-model";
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
