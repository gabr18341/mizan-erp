import { describe, expect, it } from "vitest";
import type { DeliveryLine } from "@/types/delivery";
import { availableOf } from "../available";
import { deliverHref, deliveredOf, deliveryLine, fefo, firstEntry, inLineUnit, undeliveredQuery } from "../deliveries";

const line = (over: Partial<DeliveryLine> = {}): DeliveryLine => ({ invoiceLineId: "l1", lineNo: 1, itemId: "i1", code: "SUG", nameAr: "سكر", nameEn: null, unitAr: "كرتونة", unitEn: null, factor: "24",
  sold: "20", delivered: "12", cancelled: "0", remaining: "8", trackBatches: false, onHand: "264", batches: [], ...over });
const batches = [{ batchId: "a", batchNo: "A", expiryDate: "2027-01-01", onHand: "30" }, { batchId: "b", batchNo: "B", expiryDate: "2027-06-01", onHand: "24" }];

describe("the delivery form", () => {
  it("starts at what is left, from the batches that expire first", () => {
    expect(firstEntry(line())).toEqual({ qty: "8", batches: {} });
    expect(firstEntry(line({ trackBatches: true, batches, factor: "1", remaining: "40" })).batches).toEqual({ a: "30", b: "10" });
  });
  it("takes from a batch no more than it holds in the line's unit, rounded down", () => {
    expect(inLineUnit("10", "3")).toBe("3.333333");
    expect(inLineUnit("264", "24")).toBe("11");
    expect(fefo({ batches, factor: "1" }, "100")).toEqual({ a: "30", b: "24" }); // what no batch covers is the server's to refuse
  });
  it("sends what is typed, and says what cannot be sent", () => {
    expect(deliveryLine(line(), { qty: "٥", batches: {} })).toEqual({ invoiceLineId: "l1", qty: "5" });
    expect(deliveryLine(line(), { qty: "", batches: {} })).toBeNull();
    expect(deliveryLine(line(), { qty: "0", batches: {} })).toBeNull();
    expect(deliveryLine(line(), { qty: "8.000001", batches: {} })).toBe("over");
    for (const bad of ["-1", "x", "1.1234567"]) expect(deliveryLine(line(), { qty: bad, batches: {} })).toBe("invalid");
  });
  it("a line of batches is the sum of what is typed for each; an untouched one is left out", () => {
    const l = line({ trackBatches: true, batches, factor: "1", remaining: "40" });
    expect(deliveryLine(l, { qty: "", batches: { a: "0.1", b: "0.2" } })).toEqual({ invoiceLineId: "l1", qty: "0.3", batches: [{ batchId: "a", qty: "0.1" }, { batchId: "b", qty: "0.2" }] });
    expect(deliveryLine(l, { qty: "", batches: { a: "5", b: "" } })).toMatchObject({ batches: [{ batchId: "a", qty: "5" }] });
    expect(deliveryLine(l, { qty: "", batches: { a: "30", b: "11" } })).toBe("over");
  });
});

describe("the figures", () => {
  it("available is the balance less the reserved, below zero too", () => {
    expect(availableOf("264", "192")).toBe("72");
    expect(availableOf("3", undefined)).toBe("3");
    expect(availableOf("0", "1.5")).toBe("-1.5");
  });
  it("«12 من 20»", () => expect(deliveredOf({ sold: "20.000000", delivered: "12.500000" })).toEqual({ sold: "20", delivered: "12.5" }));
});

describe("«مبيعات لم تُسلَّم»: the address", () => {
  const W = "aaaaaaaa-0000-4000-8000-0000000000f1";
  it("reads its filters", () => expect(undeliveredQuery({ warehouse: W.toUpperCase(), item: " SUG ", days: "30" })).toMatchObject({ query: { warehouseId: W, itemCode: "SUG", minDays: 30 }, errors: {}, filtered: true }));
  it("a value that is not one is named and never sent", () => {
    const { query, errors } = undeliveredQuery({ warehouse: "x", customer: "1", days: "soon", after: "%%" });
    expect(Object.keys(errors).sort()).toEqual(["after", "customer", "days", "warehouse"]);
    expect(Object.values(query).filter(Boolean)).toEqual([]);
  });
  it("leads to the delivery of one warehouse", () => expect(deliverHref("c", "i", "w")).toBe("/c/inventory/deliveries/new?invoice=i&warehouse=w"));
});
