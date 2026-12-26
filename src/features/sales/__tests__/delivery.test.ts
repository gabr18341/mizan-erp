import { describe, expect, it, vi } from "vitest";
import { addLine } from "../components/sale-model";
import type { SaleLine } from "../components/sale-model";
import { quotePayload, salePayload, sameSale } from "../service";

vi.mock("../repository", () => ({ salesRepo: {} }));

const line = { itemId: "i", itemUnitId: "u", qty: "2", unitPrice: "25" };
const sale = { companyId: "c", requestId: "r", warehouseId: "w", lines: [line], payments: [{ method: "cash" as const, amount: "50" }] };
const posted = { warehouseId: "w", customerId: "x", currency: "SDG", discount: "0", total: "50", notes: null, lines: [{ ...line, warehouseId: null as string | null }], payments: [{ method: "cash", currency: "SDG", amount: "50", cashAccountId: "b", reference: null }] };

describe("a sale delivered later, from more than one warehouse (T012)", () => {
  it("an immediate sale from one warehouse sends what it sent before", () => {
    expect(salePayload(sale)).not.toHaveProperty("delivery_mode");
    expect(JSON.stringify(salePayload(sale)).match(/warehouse_id/g)).toHaveLength(1);
  });
  it("later, and a line's own warehouse; on a draft the choice is always said, since a key not sent keeps what is stored", () => {
    expect(salePayload({ ...sale, deliveryMode: "later", lines: [{ ...line, warehouseId: "w2" }] })).toMatchObject({ delivery_mode: "later", lines: [{ warehouse_id: "w2" }] });
    expect(salePayload({ ...sale, draftId: "d" })).toMatchObject({ delivery_mode: "immediate" });
  });
  it("a quote carries a line's warehouse", () => expect(quotePayload({ requestId: "r", branchId: "b", lines: [{ ...line, warehouseId: "w2" }] })).toMatchObject({ lines: [{ warehouse_id: "w2" }] }));
  it("another delivery, or a line from another warehouse, is another sale", () => {
    expect(sameSale(sale, posted)).toBe(true);
    expect(sameSale(sale, { ...posted, deliveryMode: "later" })).toBe(false);
    expect(sameSale({ ...sale, deliveryMode: "later" }, { ...posted, deliveryMode: "later" })).toBe(true);
    expect(sameSale(sale, { ...posted, lines: [{ ...line, warehouseId: "w2" }] })).toBe(false);
    expect(sameSale(sale, { ...posted, lines: [{ ...line, warehouseId: "w" }] })).toBe(true);
  });
  it("picking an item again adds to its line, but not to one sold from another warehouse", () => {
    const l = { itemId: "i", itemUnitId: "u", name: "n", unitName: "u", price: "1" };
    const one = addLine([], l, "a");
    expect(addLine(one, l, "b")).toHaveLength(1);
    const moved: SaleLine[] = [{ ...one[0], warehouseId: "w2" }];
    expect(addLine(moved, l, "b").map((x) => [x.warehouseId, x.qty])).toEqual([["w2", "1"], [undefined, "1"]]);
  });
});
