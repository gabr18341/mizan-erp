import { describe, expect, it } from "vitest";
import { closePermissions, docFigures, editsAreEmpty, issueActions, issueCodes, missingPermissions, resolveError, retryPayload } from "../sync-issues";

const RESOLVE = "pos.sync.resolve";
const device = {
  client_uuid: "c1", number: "T1-15", customer_id: null, discount: "0",
  lines: [
    { item_id: "i1", item_unit_id: "u1", qty: "2", unit_price: "5000", discount: "0", tax_id: null, tax_amount: "0", line_total: "10000", weight_from_barcode: false },
    { item_id: "i2", item_unit_id: "u2", qty: "1", unit_price: "300", discount: "0", tax_id: null, tax_amount: "0", line_total: "300", weight_from_barcode: false },
  ],
  totals: { subtotal: "10300", discount_total: "0", tax_total: "0", total: "10300" },
  payments: [{ method: "cash", amount: "10300", currency: "SDG" }],
};

it("T009: a review of a price below the lowest closes with the discount's right, once with a discount's", () => {
  expect(closePermissions(["MIN_PRICE_DEVICE_APPROVED"])).toEqual(["pos.sync.resolve", "sales.discount.approve"]);
  expect(closePermissions(["DISCOUNT_UNAPPROVED", "MIN_PRICE_UNAPPROVED"])).toEqual(["pos.sync.resolve", "sales.discount.approve"]);
});

describe("the codes of an issue", () => {
  it("a rejected document has its one refusal; a review lists every warning code once", () => {
    expect(issueCodes("rejected", "TAX_UNEXPLAINED", { line: 1 })).toEqual(["TAX_UNEXPLAINED"]);
    expect(issueCodes("review", "DISCOUNT_UNAPPROVED", { warnings: [{ code: "DISCOUNT_UNAPPROVED" }, { code: "SHIFT_UNKNOWN" }, { code: "DISCOUNT_UNAPPROVED" }] }))
      .toEqual(["DISCOUNT_UNAPPROVED", "SHIFT_UNKNOWN"]);
    expect(issueCodes("review", "SHIFT_CLOSED", null)).toEqual(["SHIFT_CLOSED"]);
  });
});

describe("who may close a review (sync_issue_resolve round 2, R-3)", () => {
  it("needs pos.sync.resolve and the approval right of each code", () => {
    expect(closePermissions(["SHIFT_UNKNOWN"])).toEqual([RESOLVE]);
    expect(closePermissions(["DISCOUNT_DEVICE_APPROVED", "CREDIT_UNAPPROVED", "PRICE_OVERRIDE_UNAPPROVED"]))
      .toEqual([RESOLVE, "sales.discount.approve", "sales.credit.override", "pos.price.override"]);
    expect(missingPermissions(closePermissions(["DISCOUNT_UNAPPROVED"]), [RESOLVE])).toEqual(["sales.discount.approve"]);
  });

  it("a device sale below zero stock (NEGATIVE_STOCK_SOLD, nav N3) also needs inventory.adjust; with a discount, both", () => {
    expect(closePermissions(["NEGATIVE_STOCK_SOLD"])).toEqual([RESOLVE, "inventory.adjust"]);
    // T014: a sale made before a posted count is closed without a new count only by who may post counts
    expect(closePermissions(["SALE_BEFORE_COUNT", "STOCK_DATE_MOVED"])).toEqual([RESOLVE, "inventory.count.post"]);
    expect(closePermissions(["DISCOUNT_UNAPPROVED", "NEGATIVE_STOCK_SOLD"])).toEqual([RESOLVE, "sales.discount.approve", "inventory.adjust"]);
    const review = { kind: "review" as const, status: "open" as const, docType: "invoice" as const, errorCode: "NEGATIVE_STOCK_SOLD", codes: ["NEGATIVE_STOCK_SOLD"] };
    // the accountant (pos.sync.resolve only) is shown what is missing; the branch manager accepts
    expect(issueActions(review, [RESOLVE])).toMatchObject({ close: false, missing: ["inventory.adjust"] });
    expect(issueActions(review, [RESOLVE, "inventory.adjust"])).toMatchObject({ close: true, missing: [] });
  });

  it("a discount review: the branch manager closes it, the accountant (pos.sync.resolve only) is shown what is missing", () => {
    const review = { kind: "review" as const, status: "open" as const, docType: "invoice" as const, errorCode: "DISCOUNT_UNAPPROVED", codes: ["DISCOUNT_UNAPPROVED"] };
    // a review is accepted, never discarded (round 1, I-1: sync_issue_resolve 'accept')
    expect(issueActions(review, [RESOLVE, "sales.discount.approve"])).toMatchObject({ close: true, retry: false, discard: false, missing: [] });
    expect(issueActions(review, [RESOLVE])).toMatchObject({ close: false, missing: ["sales.discount.approve"] });
  });

  it("nothing for a closed issue or without pos.sync.resolve", () => {
    const rejected = { kind: "rejected" as const, status: "open" as const, docType: "invoice" as const, errorCode: "INSUFFICIENT_STOCK", codes: ["INSUFFICIENT_STOCK"] };
    expect(issueActions({ ...rejected, status: "resolved" }, [RESOLVE])).toMatchObject({ retry: false, discard: false, close: false });
    expect(issueActions(rejected, ["sales.discount.approve"])).toMatchObject({ retry: false, discard: false });
  });

  it("a rejected invoice may be retried with edits and discarded with a reason; a conflict only discarded; a shift retried as it is", () => {
    const rejected = { kind: "rejected" as const, status: "open" as const, docType: "invoice" as const, errorCode: "INSUFFICIENT_STOCK", codes: ["INSUFFICIENT_STOCK"] };
    expect(issueActions(rejected, [RESOLVE])).toEqual({ retry: true, edit: true, discard: true, close: false, missing: [], reasonRequired: true });
    expect(issueActions({ ...rejected, errorCode: "CLIENT_UUID_CONFLICT" }, [RESOLVE])).toMatchObject({ retry: false, edit: false, discard: true });
    // O41 (nav N6 contract): a document under another member's name is never retried (action/not_retryable); discard needs a reason
    expect(issueActions({ ...rejected, errorCode: "CASHIER_NOT_UPLOADER" }, [RESOLVE])).toMatchObject({ retry: false, edit: false, discard: true, reasonRequired: true });
    // round 1 m6: every discard asks for a reason on the board (a shift or a drawer movement moves the drawer too)
    expect(issueActions({ ...rejected, docType: "shift" }, [RESOLVE])).toMatchObject({ retry: true, edit: false, discard: true, reasonRequired: true });
    expect(issueActions({ ...rejected, docType: "cash_movement" }, [RESOLVE])).toMatchObject({ discard: true, reasonRequired: true });
  });
});

describe("the corrected invoice of a retry (only the server's whitelist changes)", () => {
  it("no edit = no payload (the server retries what it stored)", () => {
    expect(retryPayload(device, {})).toBeNull();
    expect(editsAreEmpty(device, { lines: { 0: { itemId: "i1", itemUnitId: "u1", batchId: null } } })).toBe(true);
  });

  it("changes the item, unit and batch of one line, the customer and the number; prices, payments and totals stay the device's", () => {
    const out = retryPayload(device, { customerId: "k1", number: "T1-16", lines: { 1: { itemId: "i9", itemUnitId: "u9", batchId: "b9" } } })!;
    expect(out.customer_id).toBe("k1");
    expect(out.number).toBe("T1-16");
    const lines = out.lines as Record<string, unknown>[];
    expect(lines[0]).toEqual(device.lines[0]);
    expect(lines[1]).toEqual({ ...device.lines[1], item_id: "i9", item_unit_id: "u9", batch_id: "b9" });
    const strip = (p: Record<string, unknown>) => Object.fromEntries(Object.entries(p).filter(([k]) => !["customer_id", "number", "lines"].includes(k)));
    expect(strip(out)).toEqual(strip(device));
    // the device payload itself is never changed
    expect(device.lines[1].item_id).toBe("i2");
  });

  it("an automatic batch removes a batch key the line had", () => {
    const withBatch = { ...device, lines: [{ ...device.lines[0], batch_id: "b1" }] };
    const out = retryPayload(withBatch, { lines: { 0: { itemId: "i1", itemUnitId: "u1", batchId: null } } })!;
    expect((out.lines as Record<string, unknown>[])[0]).not.toHaveProperty("batch_id");
  });
});

describe("the figures of a row", () => {
  it("reads each document kind's number, amount and cashier", () => {
    expect(docFigures("invoice", { ...device, cashier_member_id: "m1", shift_client_uuid: "s1" })).toEqual({ number: "T1-15", amount: "10300", cashierMemberId: "m1", shiftClientUuid: "s1" });
    expect(docFigures("shift", { client_uuid: "s1", cashier_member_id: "m1", opening_cash: 500 })).toEqual({ number: null, amount: "500", cashierMemberId: "m1", shiftClientUuid: "s1" });
    expect(docFigures("cash_movement", { amount: "40", shift_client_uuid: "s1" })).toMatchObject({ amount: "40", cashierMemberId: null, shiftClientUuid: "s1" });
    expect(docFigures("shift_close", { counted_cash: "900", shift_client_uuid: "s1" })).toMatchObject({ amount: "900", shiftClientUuid: "s1" });
    expect(docFigures("invoice", null)).toEqual({ number: null, amount: null, cashierMemberId: null, shiftClientUuid: null });
  });
});

describe("the errors of sync_issue_resolve", () => {
  it("keeps the catalog's codes with their detail", () => {
    expect(resolveError({ message: "VALIDATION_FAILED", code: "P0001", details: '{"errors":[{"field":"reason","code":"required"}]}' }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "reason", code: "required" }] } });
    expect(resolveError({ message: "INSUFFICIENT_PERMISSION", code: "P0001" })).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(resolveError({ message: "BRANCH_OUT_OF_SCOPE", code: "P0001" })).toMatchObject({ code: "BRANCH_OUT_OF_SCOPE" });
    expect(resolveError({ message: "NOT_FOUND", code: "P0001" })).toMatchObject({ code: "NOT_FOUND" });
    expect(resolveError({ message: "INSUFFICIENT_STOCK", code: "P0001", details: '{"item_id":"i1"}' })).toMatchObject({ code: "INSUFFICIENT_STOCK" });
  });

  it("a retry's POS refusal outside the catalog becomes the document's code (never UNKNOWN)", () => {
    expect(resolveError({ message: "TAX_UNEXPLAINED", code: "P0001", details: '{"line":1}' }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { doc_code: "TAX_UNEXPLAINED", doc_detail: { line: 1 } } });
    for (const c of ["CASHIER_NOT_ALLOWED", "TOTAL_MISMATCH", "CLIENT_UUID_CONFLICT"]) {
      expect(resolveError({ message: c, code: "P0001" })).toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { doc_code: c } });
    }
    expect(resolveError({ message: 'duplicate key value violates unique constraint "sales_invoices_number_uq"', code: "23505" }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { doc_code: "DUPLICATE_NUMBER" } });
    expect(resolveError({ message: "boom", code: "XX000" })).toEqual({ ok: false, code: "UNKNOWN" });
    // round 1 m7: only a raised error (P0001) is a document's refusal
    expect(resolveError({ message: "TAX_UNEXPLAINED", code: "42883" })).toEqual({ ok: false, code: "UNKNOWN" });
    expect(resolveError({ message: "SOME_TEXT" })).toEqual({ ok: false, code: "UNKNOWN" });
  });
});
