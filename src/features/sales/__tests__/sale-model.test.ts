import Decimal from "decimal.js";
import { describe, expect, it } from "vitest";
import { addLine, boxesFor, lineTotal, paymentAmounts, remaining, saleTotal } from "../components/sale-model";
import type { SaleLine, SalePayment } from "../components/sale-model";
import type { CashBoxRef } from "@/types/sales";

const line = (qty: string, price: string | null, extra: Partial<SaleLine> = {}): SaleLine =>
  ({ key: "k", itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", qty, price, ...extra });
const pay = (method: SalePayment["method"], amount: string, auto = false): SalePayment =>
  ({ key: method, method, amount, auto, cashAccountId: "", reference: "", attachmentPath: null });

describe("sale arithmetic", () => {
  it("a line is qty x price rounded to the cent; a missing price gives no total", () => {
    expect(lineTotal(line("3", "33.335"))?.toFixed(2)).toBe("100.01");
    expect(lineTotal(line("٢", "25"))?.toFixed(2)).toBe("50.00");
    expect(lineTotal(line("2", null))).toBeNull();
    expect(saleTotal([line("2", "25"), line("1", "1000"), line("x", "5")]).toFixed(2)).toBe("1050.00");
  });

  it("the auto payment takes what the others leave", () => {
    const total = new Decimal(1000);
    expect(paymentAmounts([pay("cash", "", true)], total)).toEqual(["1000.00"]);
    expect(paymentAmounts([pay("cash", "", true), pay("bank", "300")], total)).toEqual(["700.00", "300"]);
    expect(paymentAmounts([pay("cash", "", true), pay("bank", "1200")], total)).toEqual(["0.00", "1200"]);
    expect(remaining([pay("cash", "600"), pay("credit", "300")], total).toFixed(2)).toBe("100.00");
    expect(remaining([pay("cash", "", true)], total).toFixed(2)).toBe("0.00");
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
    expect(addLine(two, { itemId: "i", itemUnitId: "box", name: "سكر", unitName: "كرتونة", price: "300" }, "c")).toHaveLength(2);
  });
});
