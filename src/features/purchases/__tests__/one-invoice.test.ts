import { beforeEach, describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { StoredPurchase } from "@/types/purchases";

type Payload = Record<string, unknown> & { id?: string; request_id: string; lines: { qty: number; unit_cost: number }[] };
type Row = { id: string; request: string; first: string; now: Payload; status: string; number: string | null; postRequest: string | null; by: string; last: string };
// the two RPCs as 20270121000002 writes them: the request id counts for a NEW draft only, request_hash is the first content's, a replay answers
// the invoice as it is now, the post keeps its own request id
const db = vi.hoisted(() => ({ rows: [] as Row[], me: "me", loseSave: false, losePost: false }));
const contentOf = (p: Payload) => JSON.stringify({ ...p, id: undefined, request_id: undefined, expected_updated_at: undefined });
const answer = (r: Row, replayed = false) => ok({ id: r.id, status: r.status, number: r.number, lines: r.now.lines, ...(replayed ? { replayed } : {}) } as unknown as Json);
const repo = vi.hoisted(() => ({ saveInvoiceDraft: vi.fn(), postInvoice: vi.fn(), recordedUnder: vi.fn(), storedInvoice: vi.fn(), currentUserId: vi.fn(), draftNow: vi.fn() }));
vi.mock("../repository", () => ({ purchasesRepo: repo }));
import { purchasesService, samePurchase } from "../service";

const lost = () => { throw new Error("no answer"); };
beforeEach(() => {
  Object.assign(db, { rows: [], me: "me", loseSave: false, losePost: false });
  repo.saveInvoiceDraft.mockImplementation(async (_c: string, p: Payload): Promise<ActionResult<Json>> => {
    let r = p.id ? db.rows.find((x) => x.id === p.id) : db.rows.find((x) => x.request === p.request_id);
    if (p.id) {
      if (r!.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: r!.status });
      const sees = (p as { expected_updated_at?: string }).expected_updated_at;
      if (sees && sees !== `v-${r!.last}` && r!.last !== db.me) return fail("VALIDATION_FAILED", { errors: [{ field: "expected_updated_at", code: "changed", updated_at: `v-${r!.last}` }] });
      Object.assign(r!, { now: p, last: db.me });
    } else if (r) {
      return r.first === contentOf(p) ? answer(r, true) : fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] });
    } else db.rows.push(r = { id: `d${db.rows.length + 1}`, request: p.request_id, first: contentOf(p), now: p, status: "draft", number: null, postRequest: null, by: "", last: db.me });
    if (db.loseSave) lost();
    return answer(r!);
  });
  repo.postInvoice.mockImplementation(async (_c: string, id: string, request: string): Promise<ActionResult<Json>> => {
    const r = db.rows.find((x) => x.id === id)!;
    if (r.postRequest === request) return answer(r, true);
    if (r.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: r.status });
    Object.assign(r, { status: "posted", number: `PI-${id}`, postRequest: request, by: db.me });
    if (db.losePost) lost();
    return answer(r);
  });
  repo.recordedUnder.mockImplementation(async (_t: string, _c: string, request: string) => { const r = db.rows.find((x) => x.request === request); return r ? { id: r.id, label: r.number, status: r.status } : null; });
  repo.draftNow.mockImplementation(async (_t: string, _c: string, id: string) => { const r = db.rows.find((x) => x.id === id)!; return { version: `v-${r.last}`, other: r.last !== db.me, number: r.number }; });
  repo.storedInvoice.mockImplementation(async (_c: string, id: string): Promise<StoredPurchase> => {
    const r = db.rows.find((x) => x.id === id)!;
    const p = r.now as unknown as { warehouse_id: string; supplier_id: string; notes?: string; lines: { item_id: string; unit_id: string; qty: number; unit_cost: number; order_line_id?: string }[]; payments: { method: string; amount: number; cash_account_id: string }[] };
    return { ...stored, status: r.status, number: r.number, mine: r.by === db.me, warehouseId: p.warehouse_id, supplierId: p.supplier_id, notes: p.notes ?? null,
      lines: p.lines.map((l) => ({ ...stored.lines[0], itemId: l.item_id, unitId: l.unit_id, qty: l.qty, unitCost: l.unit_cost, orderLineId: l.order_line_id ?? null })),
      payments: p.payments.map((x) => ({ method: x.method, amount: x.amount, cashAccountId: x.cash_account_id, reference: null })) };
  });
});

const line = { itemId: "i", unitId: "u", qty: "10", unitCost: "5", batchNo: undefined, note: undefined };
const invoice: Invoice = { requestId: "r", warehouseId: "w", supplierId: "s", supplierInvoiceNo: undefined, notes: undefined, lines: [line], extraCosts: [], payments: [{ method: "cash" as const, amount: "50", cashAccountId: "box", reference: undefined }] };
const stored: StoredPurchase = { status: "posted", number: "PI-1", mine: true, warehouseId: "w", supplierId: "s", supplierInvoiceNo: null, invoiceDate: "2026-12-22", dueDate: null, exchangeRate: 1, orderId: null, notes: null,
  currency: "SDG", auto: { date: "2026-12-22", dueDate: null, rate: null, extraBox: "main" },
  lines: [{ itemId: "i", unitId: "u", qty: 10, unitCost: 5, discount: 0, taxId: null, batchNo: null, expiryDate: null, orderLineId: null, warehouseId: null }], extraCosts: [], payments: [{ method: "cash", amount: 50, cashAccountId: "box", reference: null }] };
type Invoice = Parameters<typeof purchasesService.confirmInvoice>[1];
const post = (i: Invoice = invoice, postId = "p") => purchasesService.confirmInvoice("c", i, postId);
const edits: Record<string, Invoice> = {
  price: { ...invoice, lines: [{ ...line, unitCost: "6" }] }, quantity: { ...invoice, lines: [{ ...line, qty: "12" }] }, note: { ...invoice, notes: "x" }, supplier: { ...invoice, supplierId: "s2" },
  warehouse: { ...invoice, warehouseId: "w2" }, payment: { ...invoice, payments: [] },
};
const posted = () => db.rows.filter((r) => r.status === "posted");

describe("a purchase invoice after a lost answer: one invoice with what was pressed last, or a refusal that names the one recorded", () => {
  it("the save's answer was lost, then any edit: ONE invoice, posted once, with the edited content", async () => {
    for (const [what, edited] of Object.entries(edits)) {
      Object.assign(db, { rows: [], loseSave: true });
      await expect(post()).rejects.toThrow();
      db.loseSave = false;
      expect(await post(edited), what).toMatchObject({ ok: true, data: { draftId: "d1" } });
      expect(db.rows, what).toHaveLength(1);
      expect(contentOf(db.rows[0].now), what).toBe(contentOf(repo.saveInvoiceDraft.mock.lastCall![1]));
    }
  });
  it("the post's answer was lost, then any edit: refused with the number, nothing recorded; the next press (new ids) is an invoice of its own", async () => {
    for (const [what, edited] of Object.entries(edits)) {
      Object.assign(db, { rows: [], losePost: true });
      await expect(post()).rejects.toThrow();
      db.losePost = false;
      const named = fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", recorded: { id: "d1", label: "PI-d1", status: "posted" } });
      expect(await post(edited), what).toEqual(named);
      expect(await post({ ...edited, id: "d1" }), what).toEqual(named); // by its draft id (?draft=, or a refused press before)
      expect(posted(), what).toHaveLength(1);
      await post({ ...edited, requestId: "r2" }, "p2");
      expect(posted(), what).toHaveLength(2);
    }
  });
  it("the post's answer was lost, pressed again unchanged: that invoice, said as recorded before, by its request id or its draft id, whatever the post's id", async () => {
    db.losePost = true;
    await expect(post()).rejects.toThrow();
    db.losePost = false;
    for (const again of [() => post(), () => post(invoice, "p2"), () => post({ ...invoice, id: "d1" })]) expect(await again()).toMatchObject({ ok: true, data: { draftId: "d1", post: { number: "PI-d1", replayed: true } } });
    expect(db.rows).toHaveLength(1);
  });
  it("an order's lines are received once", async () => {
    const of = (qty: string): Invoice => ({ ...invoice, orderId: undefined, lines: [{ ...line, qty, orderLineId: "ol" }] });
    db.losePost = true;
    await expect(post(of("10"))).rejects.toThrow();
    db.losePost = false;
    expect((await post(of("8"))).ok).toBe(false);
    expect(posted().flatMap((r) => r.now.lines.map((l) => l.qty))).toEqual([10]);
  });
  it("«احفظ كمسودة» after a lost answer and an edit is the same draft; posted later from its page, the form that comes back is told so", async () => {
    db.loseSave = true;
    await expect(purchasesService.saveInvoiceDraft("c", invoice)).rejects.toThrow();
    db.loseSave = false;
    expect(await purchasesService.saveInvoiceDraft("c", edits.price)).toMatchObject({ ok: true, data: { id: "d1", status: "draft" } });
    await purchasesService.postInvoice("c", "d1", "from its page");
    expect(await post(edits.price)).toMatchObject({ ok: true, data: { post: { replayed: true } } });
    expect(await post(edits.quantity)).toMatchObject({ ok: false, detail: { recorded: { label: "PI-d1" } } });
    expect(await purchasesService.saveInvoiceDraft("c", edits.price)).toMatchObject({ ok: true, data: { status: "posted" } });
    expect(db.rows).toHaveLength(1);
  });
  it("a colleague changed the draft: named once, his change kept; the next press puts this page in its place. Posted by another: never this user's success", async () => {
    db.loseSave = true;
    await expect(post()).rejects.toThrow();
    db.loseSave = false;
    Object.assign(db.rows[0], { now: { ...db.rows[0].now, supplier_id: "his" }, last: "him" });
    expect(await post()).toEqual(fail("DUPLICATE", { field: "draft", draftId: "d1", version: "v-him", recorded: { id: "d1", label: null, status: "colleague" } }));
    expect(db.rows[0]).toMatchObject({ status: "draft", now: { supplier_id: "his" } });
    // another colleague changed it between the refusal and the next press: refused again, with his version
    Object.assign(db.rows[0], { now: { ...db.rows[0].now, supplier_id: "hers" }, last: "her" });
    expect(await post({ ...invoice, id: "d1", version: "v-him" })).toMatchObject({ ok: false, detail: { version: "v-her", recorded: { status: "colleague" } } });
    expect(db.rows[0]).toMatchObject({ status: "draft", now: { supplier_id: "hers" } });
    expect((await post({ ...invoice, id: "d1", version: "v-her" })).ok).toBe(true);
    expect(db.rows).toHaveLength(1);
    expect(db.rows[0]).toMatchObject({ status: "posted", now: { supplier_id: "s" } });
    // the other member's screen: the same content is this very invoice, on every press; other content is named, and the next press is his own
    db.me = "me2";
    for (let n = 0; n < 3; n++) expect(await post({ ...invoice, id: "d1" }, `p${n}`)).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "same", draftId: "d1", recorded: { id: "d1", label: "PI-d1", status: "posted" } }));
    expect(await post({ ...edits.price, id: "d1" })).toMatchObject({ ok: false, detail: { by: "other", recorded: { label: "PI-d1" } } });
    expect(db.rows).toHaveLength(1);
  });
  it("T013: so is another member's change of a line's warehouse alone", async () => {
    const real = repo.postInvoice.getMockImplementation()!;
    repo.postInvoice.mockImplementationOnce(async (...a: [string, string, string]) => { db.rows[0].now = { ...db.rows[0].now, lines: [{ ...db.rows[0].now.lines[0], warehouse_id: "w2" } as Payload["lines"][0]] }; return real(...a); });
    expect(await post()).toMatchObject({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { by: "changed" } });
  });
  it("another member's save between this save and this post is said, not taken for this invoice", async () => {
    const real = repo.postInvoice.getMockImplementation()!;
    repo.postInvoice.mockImplementationOnce(async (...a: [string, string, string]) => { db.rows[0].now = { ...db.rows[0].now, lines: [{ ...db.rows[0].now.lines[0], qty: 99 }] }; return real(...a); });
    expect(await post()).toMatchObject({ ok: false, detail: { by: "changed", recorded: { id: "d1", label: "PI-d1" } } });
  });
});

describe("samePurchase", () => {
  it("every field the form decides counts, and what it left to the server is compared with what the server fills", () => {
    expect(samePurchase(invoice, stored)).toBe(true);
    const full: Invoice = { ...invoice, supplierInvoiceNo: "77", invoiceDate: "2026-12-20", dueDate: "2027-01-20", exchangeRate: "2600", orderId: "o", notes: "n", extraCosts: [{ amount: "5", paidBy: "cash", cashAccountId: "box", description: "نقل" }],
      lines: [{ ...line, discountPercent: "12.5", taxId: "t", batchNo: "B1", expiryDate: "2027-05-01", orderLineId: "ol" }], payments: [{ method: "bank", amount: "50", cashAccountId: "bank", reference: "TX" }] };
    const was: StoredPurchase = { ...stored, supplierInvoiceNo: "77", invoiceDate: "2026-12-20", dueDate: "2027-01-20", exchangeRate: 2600, orderId: "o", notes: "n", currency: "USD",
      auto: { date: "2026-12-22", dueDate: "2027-01-19", rate: 2650, extraBox: "main" }, extraCosts: [{ amount: 5, paidBy: "cash", cashAccountId: "box", description: "نقل" }],
      lines: [{ ...stored.lines[0], discount: 0.125, taxId: "t", batchNo: "B1", expiryDate: "2027-05-01", orderLineId: "ol" }], payments: [{ method: "bank", amount: 50, cashAccountId: "bank", reference: "TX" }] };
    expect(samePurchase(full, was)).toBe(true);
    const l = full.lines[0], x = full.extraCosts[0], p = full.payments[0];
    for (const [what, i] of Object.entries<Invoice>({
      number: { ...full, supplierInvoiceNo: undefined }, date: { ...full, invoiceDate: undefined }, due: { ...full, dueDate: null }, rate: { ...full, exchangeRate: undefined }, order: { ...full, orderId: undefined },
      notes: { ...full, notes: undefined }, discount: { ...full, lines: [{ ...l, discountPercent: undefined }] }, tax: { ...full, lines: [{ ...l, taxId: undefined }] }, batch: { ...full, lines: [{ ...l, batchNo: "B2" }] },
      expiry: { ...full, lines: [{ ...l, expiryDate: undefined }] }, orderLine: { ...full, lines: [{ ...l, orderLineId: undefined }] }, item: { ...full, lines: [{ ...l, itemId: "j" }] }, unit: { ...full, lines: [{ ...l, unitId: "v" }] },
      more: { ...full, lines: [l, l] }, extra: { ...full, extraCosts: [] }, extraAmount: { ...full, extraCosts: [{ ...x, amount: "6" }] }, extraBy: { ...full, extraCosts: [{ ...x, paidBy: "supplier" }] }, extraBox: { ...full, extraCosts: [{ ...x, cashAccountId: "b2" }] },
      amount: { ...full, payments: [{ ...p, amount: "49" }] }, box: { ...full, payments: [{ ...p, cashAccountId: "b2" }] }, reference: { ...full, payments: [{ ...p, reference: undefined }] }, credit: { ...full, payments: [] },
    })) expect(samePurchase(i, was), what).toBe(false);
  });
  it("T013: each line's warehouse counts; a line without one is of the invoice's, however either side says it", () => {
    const own = (warehouseId?: string): Invoice => ({ ...invoice, lines: [{ ...line, warehouseId }] }), was = (warehouseId: string | null): StoredPurchase => ({ ...stored, lines: [{ ...stored.lines[0], warehouseId }] });
    expect([samePurchase(own(), was("w")), samePurchase(own(), was(null)), samePurchase(own("w"), was(null)), samePurchase(own("w2"), was("w2"))]).toEqual([true, true, true, true]);
    expect([samePurchase(own(), was("w2")), samePurchase(own("w2"), was("w")), samePurchase(own("w2"), was("w3"))]).toEqual([false, false, false]);
  });
  it("an extra cost with no box named is the branch's own box, as the save takes it: cash that left another box is not this invoice", () => {
    const i: Invoice = { ...invoice, extraCosts: [{ amount: "5", paidBy: "cash", description: undefined, cashAccountId: undefined }] };
    const from = (cashAccountId: string | null): StoredPurchase => ({ ...stored, extraCosts: [{ amount: 5, paidBy: "cash", cashAccountId, description: null }] });
    expect(samePurchase(i, from("main"))).toBe(true);
    expect(samePurchase(i, from("other"))).toBe(false);
  });
});
