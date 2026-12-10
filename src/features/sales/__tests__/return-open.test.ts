import { describe, expect, it } from "vitest";
import type { InvoiceDetail } from "@/types/sales";
import { defaultRefundMethod, openFigure } from "../components/open-amount";
import { asksBatches, refundTotal, returnLine, soldFromBatch } from "../components/return-model";

type Line = InvoiceDetail["lines"][number];
const line = (over: Partial<Line> = {}): Line => ({ id: "l1", lineNo: 1, itemName: "بنادول", qty: "3", factor: "1", unitPrice: "100", lineTotal: "345.00", batches: [], ...over });

describe("the open amount is the allocation-aware figure, never the frozen balance_due (E4-C2)", () => {
  it("shows the open amount, owed or not; a figure the reader cannot see is unknown", () => {
    expect(openFigure("60.00")).toEqual({ kind: "amount", value: "60.00", owed: true });
    expect(openFigure("0")).toEqual({ kind: "amount", value: "0", owed: false });
    expect(openFigure(null)).toEqual({ kind: "unknown" });
  });

  it("a credit invoice settled by a receipt refunds in cash; one still owed comes off the account; unknown = the user chooses", () => {
    expect(defaultRefundMethod("0.00")).toBe("cash"); // balance_due was 10,000, a receipt of 10,000 settled it
    expect(defaultRefundMethod("10000.00")).toBe("credit");
    expect(defaultRefundMethod(null)).toBe("");
  });
});

describe("the return form (M-2 batches, refund without decimal.js)", () => {
  const twoBatches = line({ batches: [
    { batchId: "b1", baseQty: "24", batchNo: "A1", expiry: "2027-03-01" },
    { batchId: "b2", baseQty: "12", batchNo: "A2", expiry: "2027-06-01" },
  ], factor: "12" });

  it("asks per batch only for a line sold from several batches; a batch's sold quantity is in the line's unit", () => {
    expect(asksBatches(twoBatches)).toBe(true);
    expect(asksBatches(line({ batches: [{ batchId: "b1", baseQty: "3", batchNo: "A1", expiry: null }] }))).toBe(false);
    expect(soldFromBatch("24", "12")).toBe("2");
    expect(soldFromBatch("6", "12")).toBe("0.5");
  });

  it("sends the batch split and its sum as the line's quantity", () => {
    expect(returnLine(twoBatches, { qty: "", batches: { b1: "١", b2: "0.5" } })).toEqual({ originalLineId: "l1", qty: "1.5", batches: [{ batchId: "b1", qty: "1" }, { batchId: "b2", qty: "0.5" }] });
    expect(returnLine(twoBatches, { qty: "", batches: {} })).toBeNull();
    expect(returnLine(line(), { qty: "2", batches: {} })).toEqual({ originalLineId: "l1", qty: "2" });
    expect(returnLine(line(), { qty: "0", batches: {} })).toBeNull();
  });

  it("refunds each line's total in proportion, to the cent", () => {
    expect(refundTotal([line()], [{ originalLineId: "l1", qty: "1" }])).toBe("115.00");
    expect(refundTotal([line({ lineTotal: "100.00" })], [{ originalLineId: "l1", qty: "1" }])).toBe("33.33");
  });
});

describe("the collect form (E4-I6, S29)", () => {
  it("offers a customer his own currency's boxes and pound boxes only", async () => {
    const { collectBoxes } = await import("../components/collect-model");
    const boxes = [
      { id: "s", name: "s", kind: "cash" as const, currency: "SDG" as const, branchId: "b" },
      { id: "u", name: "u", kind: "cash" as const, currency: "USD" as const, branchId: "b" },
    ];
    expect(collectBoxes(boxes, "SDG").map((b) => b.id)).toEqual(["s"]);
    expect(collectBoxes(boxes, "USD").map((b) => b.id)).toEqual(["s", "u"]);
  });

  it("reads the exact amount of an S29 refusal so the form can offer it", async () => {
    const { expectedAmount } = await import("../components/collect-model");
    const { fail, ok } = await import("@/lib/actions/result");
    expect(expectedAmount(fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "not_fully_allocated", expected: 299999.81, rule: "invoices_only" }] }))).toBe("299999.81");
    expect(expectedAmount(fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "invalid" }] }))).toBeNull();
    expect(expectedAmount(ok({}))).toBeNull();
  });
});
