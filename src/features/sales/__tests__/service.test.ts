import { describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { SalesRepo } from "../repository";
import { makeSalesService } from "../service";

vi.mock("../repository", () => ({ salesRepo: {} }));

const input = {
  companyId: "c", requestId: "r", warehouseId: "w",
  lines: [{ itemId: "i", itemUnitId: "u", qty: "2", unitPrice: "25" }],
  payments: [{ method: "cash" as const, amount: "50" }],
};

/** `input` as its posted invoice holds it. */
const onInvoice = { warehouseId: "w", customerId: "cash", currency: "SDG", discount: "0", total: "50.00", notes: null,
  lines: [{ itemId: "i", itemUnitId: "u", qty: "2.000000", unitPrice: "25.0000" }], payments: [{ method: "cash", currency: "SDG", amount: "50.00", cashAccountId: "box", reference: null }] };

function repo(over: Partial<SalesRepo>): SalesRepo {
  return { draftNow: async () => null, ...over } as SalesRepo;
}

describe("confirmSale: one press or two make one invoice", () => {
  it("saves the draft then posts it", async () => {
    const postInvoice = vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })), postInvoice }));
    expect(await svc.confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1" }));
    expect(postInvoice).toHaveBeenCalledTimes(1);
  });

  it("a replay by request id that finds the invoice posted is the same success only for the same content posted by this user; never a second post", async () => {
    const postInvoice = vi.fn();
    const answer = (posted: object, postedBy = "me") => makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1", status: "posted" })), postInvoice,
      invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-1", postedBy }), currentUserId: vi.fn().mockResolvedValue("me"), postedSale: vi.fn().mockResolvedValue({ ...onInvoice, ...posted }) }));
    expect(await answer({}).confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1", replayed: true }));
    // T007c round 6: the draft was changed before it was posted (10 sent first and again now, the invoice holds 5): not this sale
    const ten = { ...input, lines: [{ ...input.lines[0], qty: "10" }], payments: [{ method: "cash" as const, amount: "250" }] };
    const five = { total: "125.00", lines: [{ ...onInvoice.lines[0], qty: "5.000000" }], payments: [{ ...onInvoice.payments[0], amount: "125.00" }] };
    expect(await answer(five).confirmSale(ten)).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id: "d", number: "INV-1" }));
    // a manager posted it, whatever it holds: never this user's success
    for (const [p, same] of [[{}, true], [five, false]] as const) expect(await answer(p, "manager").confirmSale(input)).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "other", id: "d", number: "INV-1", same }));
    expect(postInvoice).not.toHaveBeenCalled();
  });

  // the seller's first press left draft d with its answer lost; a member changed it to another customer and item with the same total
  it("a replay that finds the invoice still a draft saves THIS screen onto it before posting: never another customer's or other items' sale", async () => {
    const his = { id: "d", number: null, status: "draft", replayed: true, total: 50, customer_id: "other", lines: [{ line_no: 1, item_id: "x", item_unit_id: "u", qty: 1, unit_price: 50, list_price: 50, tax_id: null }] };
    const mine = { ...his, replayed: undefined, customer_id: "c1", lines: [{ line_no: 1, item_id: "i", item_unit_id: "u", qty: 2, unit_price: 25, list_price: 25, tax_id: null }] };
    const saveInvoiceDraft = vi.fn().mockResolvedValueOnce(ok(his)).mockResolvedValueOnce(ok(mine));
    const postInvoice = vi.fn().mockResolvedValue(ok({ ...mine, number: "INV-1" }));
    const sale = { ...input, customerId: "c1", expectedTotal: "50" };
    expect(await makeSalesService(repo({ saveInvoiceDraft, postInvoice })).confirmSale(sale)).toEqual(ok({ id: "d", number: "INV-1" }));
    expect(saveInvoiceDraft.mock.calls[1][1]).toMatchObject({ id: "d", customer_id: "c1", lines: [{ item_id: "i", qty: 2 }], payments: [{ method: "cash", amount: 50 }] });
    expect(saveInvoiceDraft.mock.invocationCallOrder[1]).toBeLessThan(postInvoice.mock.invocationCallOrder[0]);
    // posted by him before this save: named, not posted; another refusal keeps the draft for the form
    const refusedBy = async (second: unknown) => { const post = vi.fn(); const r = await makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValueOnce(ok(his)).mockResolvedValueOnce(second), postInvoice: post,
      invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-9", postedBy: "him" }), currentUserId: vi.fn().mockResolvedValue("me"), postedSale: vi.fn().mockResolvedValue(null) })).confirmSale(sale); expect(post).not.toHaveBeenCalled(); return r; };
    expect(await refusedBy(fail("DOCUMENT_NOT_DRAFT", { status: "posted" }))).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "other", id: "d", number: "INV-9", same: false }));
    expect(await refusedBy(fail("VALIDATION_FAILED", { errors: [] }))).toEqual(fail("VALIDATION_FAILED", { errors: [], draftId: "d" }));
    // changed between this save and this post, the same total: said, not taken for this sale
    const between = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok(mine)), postInvoice: vi.fn().mockResolvedValue(ok({ ...mine, customer_id: "other", number: "INV-1" })) }));
    expect(await between.confirmSale(sale)).toMatchObject({ ok: false, detail: { by: "changed" } });
  });

  it("a colleague changed the draft a lost press left (the transport cost he added): named once and kept; the next press, with its id, is saved and posted", async () => {
    const draft = { id: "d", number: null, status: "draft", total: 100 };
    const saveInvoiceDraft = vi.fn(async (_c: string, p: { id?: string }) => ok(p.id ? draft : { ...draft, replayed: true })), postInvoice = vi.fn(async () => ok({ id: "d", number: "INV-1" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft, postInvoice, draftNow: vi.fn(async () => ({ version: "v2", other: true, number: null })) } as never));
    expect(await svc.confirmSale(input)).toEqual(fail("DUPLICATE", { field: "draft", draftId: "d", version: "v2", recorded: { id: "d", label: null, status: "colleague" } }));
    expect(saveInvoiceDraft).toHaveBeenCalledTimes(1);
    expect(postInvoice).not.toHaveBeenCalled();
    await svc.confirmSale({ ...input, draftId: "d", version: "v2" });
    expect(saveInvoiceDraft.mock.lastCall![1]).toMatchObject({ id: "d", expected_updated_at: "v2" });
    expect(postInvoice).toHaveBeenCalledTimes(1);
  });
  it("a colleague's change the server finds under the lock (expected_updated_at) is named with its version, on a draft of this form or one a lost press left; nothing is posted", async () => {
    const changed = fail("VALIDATION_FAILED", { errors: [{ field: "expected_updated_at", code: "changed", updated_at: "v3" }] });
    const colleague = fail("DUPLICATE", { field: "draft", draftId: "d", version: "v3", recorded: { id: "d", label: null, status: "colleague" } });
    const postInvoice = vi.fn();
    expect(await makeSalesService(repo({ saveInvoiceDraft: vi.fn(async () => changed), postInvoice } as never)).confirmSale({ ...input, draftId: "d", version: "v1" })).toEqual(colleague);
    const saveInvoiceDraft = vi.fn(async (_c: string, p: { id?: string }) => (p.id ? changed : ok({ id: "d", number: null, status: "draft", replayed: true })));
    expect(await makeSalesService(repo({ saveInvoiceDraft, postInvoice, draftNow: vi.fn(async () => ({ version: "v2", other: false, number: null })) } as never)).confirmSale(input)).toEqual(colleague);
    expect(saveInvoiceDraft.mock.lastCall![1]).toMatchObject({ id: "d", expected_updated_at: "v2" });
    expect(postInvoice).not.toHaveBeenCalled();
  });
  it("a refusal that keeps the draft gives the version its save made; a new draft is sent none", async () => {
    const saveInvoiceDraft = vi.fn(async () => ok({ id: "d", number: null, status: "draft", updated_at: "v1" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft, postInvoice: vi.fn(async () => fail("INSUFFICIENT_STOCK", {})) } as never));
    expect(await svc.confirmSale(input)).toEqual(fail("INSUFFICIENT_STOCK", { draftId: "d", version: "v1" }));
    expect(JSON.stringify(saveInvoiceDraft.mock.calls)).not.toContain("expected_updated_at");
  });

  it("losing the race to the other press (DOCUMENT_NOT_DRAFT posted) is a success too", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })),
      postInvoice: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })),
      invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-1", postedBy: "me" }),
      currentUserId: vi.fn().mockResolvedValue("me"), postedSale: vi.fn().mockResolvedValue(onInvoice),
    }));
    expect(await svc.confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1", replayed: true }));
  });

  it("any other failure keeps the draft id for the form", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })),
      postInvoice: vi.fn().mockResolvedValue(fail("INSUFFICIENT_STOCK", { item: "i" })),
    }));
    expect(await svc.confirmSale(input)).toEqual(fail("INSUFFICIENT_STOCK", { item: "i", draftId: "d" }));
  });
});

describe("a refused sale leaves ONE draft, and approvals post that draft (E4-I4, E4-I1)", () => {
  it("the next press saves the refused draft again (its id in the payload), not a new one", async () => {
    const saveInvoiceDraft = vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft, postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" })) }));
    await svc.confirmSale({ ...input, draftId: "d", discount: "10" });
    expect(saveInvoiceDraft.mock.calls[0][1]).toMatchObject({ id: "d", discount: "10" });
    expect(saveInvoiceDraft.mock.calls[0][1]).not.toHaveProperty("tax_id");
    expect(saveInvoiceDraft.mock.calls[0][1]).not.toHaveProperty("price_list_id");
  });

  it("a refused draft that an earlier press posted meanwhile is that success", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })),
      invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-7", postedBy: "me" }),
      currentUserId: vi.fn().mockResolvedValue("me"), postedSale: vi.fn().mockResolvedValue(onInvoice),
    }));
    expect(await svc.confirmSale({ ...input, draftId: "d" })).toEqual(ok({ id: "d", number: "INV-7", replayed: true }));
  });

  // T007c round 5: the answer of the post was lost, then the form changed: a green success on the old invoice let the new goods leave with none
  it("the draft this user posted is his success only when it holds what the form sends; anything else is «changed», with the invoice's number", async () => {
    const said = { ...input, draftId: "d", customerId: "C1", discount: "5", expectedTotal: "45", notes: "x",
      payments: [{ method: "bank" as const, amount: "45", cashAccountId: "box", reference: "TX1" }] };
    const was = { warehouseId: "w", customerId: "c1", currency: "SDG", discount: "5.00", total: "45.00", notes: "x", lines: onInvoice.lines,
      payments: [{ method: "bank", currency: "SDG", amount: "45.00", cashAccountId: "box", reference: "TX1" }] };
    const answer = async (sale: Parameters<ReturnType<typeof makeSalesService>["confirmSale"]>[0], posted: typeof was | null = was) => {
      const postInvoice = vi.fn();
      const r = await makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })), postInvoice,
        invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-7", postedBy: "me" }), currentUserId: vi.fn().mockResolvedValue("me"), postedSale: vi.fn().mockResolvedValue(posted) })).confirmSale(sale);
      expect(postInvoice).not.toHaveBeenCalled();
      return r;
    };
    const line = said.lines[0], pay = said.payments[0];
    expect(await answer(said)).toEqual(ok({ id: "d", number: "INV-7", replayed: true }));
    // the receipt image does not outlive a reload: its absence is no other sale
    expect((await answer({ ...said, payments: [{ ...pay, attachmentPath: "c/a.jpg" }] })).ok).toBe(true);
    const changed = fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id: "d", number: "INV-7" });
    for (const [what, sale] of Object.entries({
      item: { ...said, lines: [{ ...line, itemId: "other" }] }, unit: { ...said, lines: [{ ...line, itemUnitId: "box" }] }, qty: { ...said, lines: [{ ...line, qty: "3" }] },
      price: { ...said, lines: [{ ...line, unitPrice: "24" }] }, more: { ...said, lines: [line, line] }, total: { ...said, expectedTotal: "46" }, discount: { ...said, discount: undefined },
      customer: { ...said, customerId: "c2" }, warehouse: { ...said, warehouseId: "w2" }, currency: { ...said, currency: "USD" as const }, notes: { ...said, notes: undefined },
      method: { ...said, payments: [{ ...pay, method: "cash" as const }] }, amount: { ...said, payments: [{ ...pay, amount: "44" }] }, box: { ...said, payments: [{ ...pay, cashAccountId: "b2" }] },
      reference: { ...said, payments: [{ ...pay, reference: "TX2" }] }, split: { ...said, payments: [pay, pay] },
    })) expect(await answer(sale), what).toEqual(changed);
    expect(await answer(said, null)).toEqual(changed); // not readable: never a success
  });

  // R1-I-1: two members on one draft
  it("a draft ANOTHER user posted is never this user's success: it is named, with its id and number", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })),
      invoiceState: vi.fn().mockResolvedValue({ status: "posted", number: "INV-7", postedBy: "manager" }),
      currentUserId: vi.fn().mockResolvedValue("seller"), postedSale: vi.fn().mockRejectedValue(new Error("read failed")),
      postInvoice: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })),
    }));
    expect(await svc.confirmSale({ ...input, draftId: "d" })).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "other", id: "d", number: "INV-7" }));
    // an approved post sends no content: nothing is said of it
    expect(await svc.postSaleDraft("c", "d", {})).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "other", id: "d", number: "INV-7" }));
  });

  it("a draft cancelled elsewhere drops its id (the next press saves a new draft)", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" })),
      invoiceState: vi.fn().mockResolvedValue({ status: "cancelled", number: null, postedBy: null }),
      currentUserId: vi.fn().mockResolvedValue("seller"),
    }));
    const r = await svc.confirmSale({ ...input, draftId: "d" });
    expect(r).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "cancelled", by: "other" }));
    expect(r.ok ? null : r.detail).not.toHaveProperty("draftId");
  });

  it("another user's save between this save and this post: the post is reported as changed, not as this user's sale", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft", total: 50, lines: [{ line_no: 1, qty: 2, unit_price: 25, list_price: 25, tax_id: null }] })),
      postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-3", total: 75, lines: [{ line_no: 1, qty: 3, unit_price: 25 }] })),
    }));
    expect(await svc.confirmSale({ ...input, expectedTotal: "50" })).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id: "d", number: "INV-3" }));
  });

  it("another user changed only a payment (bank instead of cash) before this post: reported as changed (W4 m-1)", async () => {
    const saved = ok({ id: "d", number: null, status: "draft", total: 50, lines: [{ line_no: 1, qty: 2, unit_price: 25, list_price: 25, tax_id: null }] });
    const lines = [{ line_no: 1, qty: 2, unit_price: 25 }];
    for (const payments of [
      [{ line_no: 1, method: "bank", amount: 50, currency: "SDG" }],
      [{ line_no: 1, method: "cash", amount: 40, currency: "SDG" }],
      [{ line_no: 1, method: "cash", amount: 50, currency: "USD" }],
      [{ line_no: 1, method: "cash", amount: 25, currency: "SDG" }, { line_no: 2, method: "bank", amount: 25, currency: "SDG" }],
    ]) {
      const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(saved), postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-4", total: 50, lines, payments })) }));
      expect(await svc.confirmSale({ ...input, expectedTotal: "50" })).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id: "d", number: "INV-4" }));
    }
  });

  it("the same payments (numbers as text or JSON) are the user's own sale", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft", total: 50, lines: [{ line_no: 1, qty: 2, unit_price: 25, list_price: 25, tax_id: null }] })),
      postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-5", total: 50, lines: [{ line_no: 1, qty: 2, unit_price: 25 }], payments: [{ line_no: 1, method: "cash", amount: "50.00", currency: "SDG" }] })),
    }));
    expect(await svc.confirmSale({ ...input, expectedTotal: "50" })).toEqual(ok({ id: "d", number: "INV-5" }));
  });

  it("the post after an approval checks the dollar rate again (R1-m-1)", async () => {
    const postInvoice = vi.fn();
    const svc = makeSalesService(repo({ postInvoice, usdRate: vi.fn().mockResolvedValue("2700") }));
    expect(await svc.postSaleDraft("c", "d", { credit_token: "tok-123456789" }, "2650"))
      .toEqual(fail("VALIDATION_FAILED", { errors: [{ field: "exchange_rate", code: "changed", rate: 2700 }], draftId: "d" }));
    expect(postInvoice).not.toHaveBeenCalled();
  });

  it("a save refused on the stored draft keeps its id for the form", async () => {
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(fail("VALIDATION_FAILED", { errors: [] })) }));
    expect(await svc.confirmSale({ ...input, draftId: "d" })).toEqual(fail("VALIDATION_FAILED", { errors: [], draftId: "d" }));
  });

  it("an approval refusal keeps the draft id and the context; the approved post sends the tokens on the same draft", async () => {
    const context = { type: "sales_invoice", id: "d", reason: "discount:20.0000:40.00:1" };
    const postInvoice = vi.fn()
      .mockResolvedValueOnce(fail("APPROVAL_REQUIRED", { reason: "discount", context }))
      .mockResolvedValueOnce(ok({ id: "d", number: "INV-2" }, [{ code: "NEGATIVE_STOCK" }]));
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })), postInvoice }));
    expect(await svc.confirmSale(input)).toEqual(fail("APPROVAL_REQUIRED", { reason: "discount", context, draftId: "d" }));
    const done = await svc.postSaleDraft("c", "d", { discount_token: "tok-123456789" });
    expect(postInvoice.mock.calls[1]).toEqual(["c", "d", { discount_token: "tok-123456789" }, undefined]);
    expect(done).toEqual(ok({ id: "d", number: "INV-2" }, [{ code: "NEGATIVE_STOCK" }]));
  });

  it("the save's warnings (CUSTOMER_LIST_INACTIVE) reach the form with the post's", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" }, [{ code: "CUSTOMER_LIST_INACTIVE" }])),
      postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" }, [{ code: "NEGATIVE_STOCK" }])),
    }));
    const r = await svc.confirmSale(input);
    expect(r.ok && r.warnings.map((w) => w.code)).toEqual(["NEGATIVE_STOCK", "CUSTOMER_LIST_INACTIVE"]);
  });

  it("asks approval_request_v2 for the permission the context's reason names, never the browser's choice", async () => {
    const approvalRequest = vi.fn().mockResolvedValue(ok({ ok: true, approval_token: "t" }));
    const svc = makeSalesService(repo({ approvalRequest }));
    await svc.requestApproval("c", "m", "1234", { type: "sales_invoice", id: "d", reason: "credit:150000:150000.00:9" });
    await svc.requestApproval("c", "m", "1234", { type: "sales_invoice", id: "d", reason: "discount:20.0000:40.00:9" });
    expect(approvalRequest.mock.calls.map((c) => c[3])).toEqual(["sales.credit.override", "sales.discount.approve"]);
    approvalRequest.mockResolvedValueOnce(ok({ ok: false, code: "INVALID_APPROVER" }));
    expect((await svc.requestApproval("c", "m", "0", { type: "sales_invoice", id: "d", reason: "credit:1:1.00:9" })).ok).toBe(false);
  });
});

describe("postReturn refunds the server's total", () => {
  it("retries once with the total the server computed", async () => {
    const postReturn = vi.fn()
      .mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [{ field: "payments", code: "sum_mismatch", total: 24.99, paid: 25 }] }))
      .mockResolvedValueOnce(ok({ id: "r" }));
    const svc = makeSalesService(repo({ postReturn }));
    expect(await svc.postReturn("c", { request_id: "x", payments: [{ method: "cash", amount: 25 }] })).toEqual(ok({ id: "r" }));
    expect(postReturn.mock.calls[1][1]).toEqual({ request_id: "x", payments: [{ method: "cash", amount: 24.99 }] });
  });

  it("a repeat after a lost answer, recorded at the server's total: that return, not a refusal over cents; other lines are refused with its number", async () => {
    const conflict = fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] });
    const make = (second: unknown) => { const postReturn = vi.fn().mockResolvedValueOnce(conflict).mockResolvedValueOnce(second);
      return { postReturn, svc: makeSalesService(repo({ postReturn, recordedUnder: vi.fn().mockResolvedValue({ id: "ret", label: "SR-3", status: "posted" }), returnDoc: vi.fn().mockResolvedValue({ total: "24.99" }) })) }; };
    const sent = { request_id: "x", payments: [{ method: "cash", amount: 25 }] };
    const same = make(ok({ id: "ret", replayed: true }));
    expect(await same.svc.postReturn("c", sent)).toEqual(ok({ id: "ret", replayed: true }));
    expect(same.postReturn.mock.calls[1][1]).toEqual({ request_id: "x", payments: [{ method: "cash", amount: 24.99 }] });
    expect(await make(conflict).svc.postReturn("c", sent)).toMatchObject({ ok: false, detail: { recorded: { id: "ret", label: "SR-3" } } });
  });

  it("does not retry other validation errors", async () => {
    const postReturn = vi.fn().mockResolvedValue(fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "exceeds" }] }));
    const svc = makeSalesService(repo({ postReturn }));
    expect((await svc.postReturn("c", { payments: [{ method: "cash", amount: 25 }] })).ok).toBe(false);
    expect(postReturn).toHaveBeenCalledTimes(1);
  });
});

describe("nothing is posted at a price, a total or a dollar rate the user did not see (review C-1, I-1, I-3)", () => {
  const draft = (over: object = {}) => ok({ id: "d", number: null, status: "draft", total: 50, lines: [{ line_no: 1, unit_price: 25, list_price: 25, tax_id: null }], ...over });

  it("a list price other than the sent price stops the post, for an override holder too, as unit_price/not_list_price", async () => {
    const postInvoice = vi.fn();
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(draft({ lines: [{ line_no: 1, unit_price: 25, list_price: "27.0000", tax_id: null }] })), postInvoice }));
    expect(await svc.confirmSale({ ...input, expectedTotal: "50.00" })).toEqual(fail("VALIDATION_FAILED", {
      errors: [{ field: "unit_price", code: "not_list_price", line: 1, list_price: 27 }], draftId: "d" }));
    expect(postInvoice).not.toHaveBeenCalled();
  });

  it("a saved total other than the form's stops the post with the server total and the lines' taxes", async () => {
    const postInvoice = vi.fn();
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(draft({ total: "57.50", lines: [{ line_no: 1, unit_price: 25, list_price: 25, tax_id: "t" }] })), postInvoice }));
    expect(await svc.confirmSale({ ...input, expectedTotal: "50.00" })).toEqual(fail("VALIDATION_FAILED", {
      errors: [{ field: "total", code: "changed", total: 57.5 }], lines: [{ line: 1, tax_id: "t" }], draftId: "d" }));
    expect(postInvoice).not.toHaveBeenCalled();
  });

  it("equal figures post", async () => {
    const postInvoice = vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(draft({ total: "50.00" })), postInvoice }));
    expect((await svc.confirmSale({ ...input, expectedTotal: "50" })).ok).toBe(true);
  });

  it("a dollar payment valued at another rate than the one in force is not saved", async () => {
    const saveInvoiceDraft = vi.fn();
    const usd = { ...input, payments: [{ method: "cash_usd" as const, amount: "10" }], usdRate: "2650" };
    const svc = makeSalesService(repo({ saveInvoiceDraft, usdRate: vi.fn().mockResolvedValue("2700.00000000") }));
    expect(await svc.confirmSale(usd)).toEqual(fail("VALIDATION_FAILED", { errors: [{ field: "exchange_rate", code: "changed", rate: 2700 }] }));
    const none = makeSalesService(repo({ saveInvoiceDraft, usdRate: vi.fn().mockResolvedValue(null) }));
    expect(await none.confirmSale(usd)).toEqual(fail("VALIDATION_FAILED", { errors: [{ field: "exchange_rate", code: "missing" }] }));
    expect(saveInvoiceDraft).not.toHaveBeenCalled();
    const same = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(draft()), usdRate: vi.fn().mockResolvedValue("2650.00000000"),
      postInvoice: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" })) }));
    expect((await same.confirmSale(usd)).ok).toBe(true);
  });
});

describe("«ألغِ الرابط» (nav N4b item 9)", () => {
  it("says how many live links share_link_revoke cancelled, and passes a refusal through", async () => {
    const revokeShareLinks = vi.fn().mockResolvedValue(ok({ revoked: 2 }));
    const svc = makeSalesService(repo({ revokeShareLinks }));
    expect(await svc.revokeShareLinks("c", "sales_return", "d")).toEqual(ok({ revoked: 2 }));
    expect(revokeShareLinks).toHaveBeenCalledWith("c", "sales_return", "d");
    const none = makeSalesService(repo({ revokeShareLinks: vi.fn().mockResolvedValue(ok({ revoked: 0 })) }));
    expect(await none.revokeShareLinks("c", "sales_invoice", "d")).toEqual(ok({ revoked: 0 }));
    const refused = makeSalesService(repo({ revokeShareLinks: vi.fn().mockResolvedValue(fail("NOT_FOUND")) }));
    expect(await refused.revokeShareLinks("c", "customer_receipt", "d")).toMatchObject({ ok: false, code: "NOT_FOUND" });
  });
});

describe("reminder: the debt reminder links to the customer's statement (T7-C)", () => {
  it("asks share_link_create for the customer_statement of the customer, once, and keeps the oldest open invoice's number", async () => {
    const shareLink = vi.fn().mockResolvedValue(ok("tok-1"));
    const oldestOpenInvoice = vi.fn().mockResolvedValue({ id: "inv", number: "INV-000007" });
    const svc = makeSalesService(repo({ shareLink, oldestOpenInvoice }));
    expect(await svc.reminder("c", "cust")).toEqual(ok({ token: "tok-1", number: "INV-000007" }));
    expect(shareLink).toHaveBeenCalledTimes(1);
    expect(shareLink).toHaveBeenCalledWith("c", "customer_statement", "cust");
  });

  it("a customer with no open invoice still gets his statement link, with no number", async () => {
    const shareLink = vi.fn().mockResolvedValue(ok("tok-2"));
    const svc = makeSalesService(repo({ shareLink, oldestOpenInvoice: vi.fn().mockResolvedValue(null) }));
    expect(await svc.reminder("c", "cust")).toEqual(ok({ token: "tok-2", number: null }));
  });

  it("the link limit does not stop the reminder: it goes as text, flagged so the button says why", async () => {
    const svc = makeSalesService(repo({
      shareLink: vi.fn().mockResolvedValue(fail("RATE_LIMITED", { retry_after: 90 })),
      oldestOpenInvoice: vi.fn().mockResolvedValue({ id: "i", number: "INV-1" }),
    }));
    expect(await svc.reminder("c", "cust")).toEqual(ok({ token: null, number: "INV-1", linkLimited: true }));
  });

  it("a database not yet at the statement migration (VALIDATION_FAILED) sends the text with no link, no flag", async () => {
    const svc = makeSalesService(repo({ shareLink: vi.fn().mockResolvedValue(fail("VALIDATION_FAILED")), oldestOpenInvoice: vi.fn().mockResolvedValue(null) }));
    expect(await svc.reminder("c", "cust")).toEqual(ok({ token: null, number: null }));
  });

  it("a real permission failure still shows", async () => {
    const svc = makeSalesService(repo({ shareLink: vi.fn().mockResolvedValue(fail("INSUFFICIENT_PERMISSION")), oldestOpenInvoice: vi.fn().mockResolvedValue(null) }));
    expect(await svc.reminder("c", "cust")).toEqual(fail("INSUFFICIENT_PERMISSION"));
  });

  it("a member who does not cover every branch gets no link call at all, only the number", async () => {
    const shareLink = vi.fn();
    const svc = makeSalesService(repo({ shareLink, oldestOpenInvoice: vi.fn().mockResolvedValue({ id: "i", number: "INV-1" }) }));
    expect(await svc.reminder("c", "cust", false)).toEqual(ok({ token: null, number: "INV-1" }));
    expect(shareLink).not.toHaveBeenCalled();
  });

  it("a bare NOT_FOUND (a stale shell) falls back to the no-link reminder, not an error", async () => {
    const svc = makeSalesService(repo({ shareLink: vi.fn().mockResolvedValue(fail("NOT_FOUND")), oldestOpenInvoice: vi.fn().mockResolvedValue(null) }));
    expect(await svc.reminder("c", "cust")).toEqual(ok({ token: null, number: null }));
  });
});
