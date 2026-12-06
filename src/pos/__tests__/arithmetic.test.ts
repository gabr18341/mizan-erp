import { describe, expect, it } from "vitest";
import { ArithmeticError, computeInvoice, spreadHeaderDiscount } from "../arithmetic";
import Decimal from "decimal.js";

// The same figures private.sales_doc_lines gives (TOTAL_MISMATCH otherwise).
describe("computeInvoice", () => {
  it("exclusive and inclusive taxes", () => {
    const r = computeInvoice([
      { qty: "2", unitPrice: "100", discount: "0", taxRate: "15", taxInclusive: false },
      { qty: "1", unitPrice: "1150", discount: "0", taxRate: "15", taxInclusive: true },
    ]);
    expect(r.rows.map((x) => [x.net, x.tax, x.lineTotal])).toEqual([["200.00", "30.00", "230.00"], ["1000.00", "150.00", "1150.00"]]);
    expect(r).toMatchObject({ subtotal: "1350.00", taxTotal: "180.00", total: "1380.00" });
  });

  it("rounds qty x price half up and spreads the invoice discount by the largest remainder", () => {
    expect(computeInvoice([{ qty: "0.333", unitPrice: "10.005", discount: "0", taxRate: null, taxInclusive: false }]).rows[0].gross).toBe("3.33");
    // 1.00 over three equal bases: 0.34 to the first line (ties go to the earlier line)
    expect(spreadHeaderDiscount([new Decimal(10), new Decimal(10), new Decimal(10)], new Decimal(1)).map((d) => d.toFixed(2))).toEqual(["0.34", "0.33", "0.33"]);
    const r = computeInvoice([
      { qty: "1", unitPrice: "100", discount: "10", taxRate: null, taxInclusive: false },
      { qty: "1", unitPrice: "50", discount: "0", taxRate: null, taxInclusive: false },
    ], "10");
    // 10.00 over 90 and 50: 6.428… and 3.571… -> 6.43 and 3.57 (the larger remainder, .857, takes the last cent)
    expect(r.rows.map((x) => x.headerDiscount)).toEqual(["6.43", "3.57"]);
    expect(r).toMatchObject({ discountTotal: "20.00", total: "130.00" });
  });

  it("a discount above the amount is refused", () => {
    expect(() => computeInvoice([{ qty: "1", unitPrice: "10", discount: "11", taxRate: null, taxInclusive: false }])).toThrow(ArithmeticError);
    expect(() => computeInvoice([{ qty: "1", unitPrice: "10", discount: "0", taxRate: null, taxInclusive: false }], "10.01")).toThrow(ArithmeticError);
  });
});
