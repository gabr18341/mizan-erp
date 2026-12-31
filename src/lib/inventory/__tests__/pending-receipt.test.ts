import { describe, expect, it } from "vitest";
import type { ReceiptNoteInput } from "@/types/receipt";
import { dropPending, findPending, keepPending } from "../pending-receipt";

const id = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const [C, REQ, INV, W, W2, ME, OTHER, LINE, PC] = [1, 2, 3, 4, 5, 6, 7, 8, 9].map(id);
const body = (x: Partial<ReceiptNoteInput> = {}): ReceiptNoteInput => ({ companyId: C, requestId: REQ, invoiceId: INV, warehouseId: W, by: ME, noteDate: "2027-01-02", deliveredBy: "", notes: "", lines: [{ invoiceLineId: LINE, unitId: PC, qty: "4" }], ...x });
const box = (): Storage => { const m = new Map<string, string>(); return { get length() { return m.size; }, key: (i: number) => [...m.keys()][i] ?? null, getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k), clear: () => m.clear() }; };
const at = (x: object = {}) => ({ companyId: C, invoiceId: INV, warehouseId: W as string | null, userId: ME, ...x });

describe("a request whose answer was lost, kept for the tab", () => {
  it("comes back whole for the same purchase, warehouse and person, until it is dropped", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    expect(findPending(s, at())).toEqual({ mine: { body: body(), lost: true }, others: false });
    // a page opened without naming a warehouse finds it too
    expect(findPending(s, at({ warehouseId: null })).mine?.body.requestId).toBe(REQ);
    dropPending(s, body());
    expect([findPending(s, at()), s.length]).toEqual([{ mine: null, others: false }, 0]);
  });
  it("not for another warehouse, purchase or company", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    for (const x of [{ warehouseId: W2 }, { invoiceId: W2 }, { companyId: W2 }]) expect(findPending(s, at(x))).toEqual({ mine: null, others: false });
  });
  it("another person is told that there is one and never given it; it waits for its own. One that surely recorded nothing is not told", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    expect(findPending(s, at({ userId: OTHER }))).toEqual({ mine: null, others: true });
    expect(findPending(s, at()).mine?.lost).toBe(true);
    keepPending(s, { body: body(), lost: false });
    expect(findPending(s, at({ userId: OTHER }))).toEqual({ mine: null, others: false });
  });
  it("what cannot be read, or is not what its key says, is thrown away", () => {
    const s = box();
    keepPending(s, { body: body(), lost: true });
    const key = s.key(0)!, good = JSON.parse(s.getItem(key)!);
    for (const bad of ["{", "null", "[]", '"x"', JSON.stringify({ lost: true }), JSON.stringify({ ...good, lost: "yes" }), ...[{ by: OTHER }, { warehouseId: W2 }, { requestId: "x" }, { lines: [] }, { lines: [null] }, { lines: [{ invoiceLineId: LINE, unitId: PC, qty: 4 }] }, { lines: [{ invoiceLineId: LINE, unitId: PC, qty: "4", batchNo: {} }] }, { notes: 3 }].map((x) => JSON.stringify({ ...good, body: { ...good.body, ...x } }))]) {
      s.setItem(key, bad);
      expect([bad, findPending(s, at()), s.length]).toEqual([bad, { mine: null, others: false }, 0]);
    }
    s.setItem("another", "{");
    findPending(s, at());
    expect(s.getItem("another")).toBe("{");
  });
  it("no storage, a full one or a forbidden one: the form goes on without", () => {
    const no = () => { throw new Error("denied"); };
    const broken = { get length(): number { return no(); }, key: no, getItem: no, setItem: no, removeItem: no, clear: no } as unknown as Storage;
    for (const s of [null, broken]) {
      expect(() => { keepPending(s, { body: body(), lost: true }); dropPending(s, body()); }).not.toThrow();
      expect(findPending(s, at())).toEqual({ mine: null, others: false });
    }
  });
});
