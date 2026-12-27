import { beforeEach, describe, expect, it, vi } from "vitest";

// His yes to a box that goes below zero, from each action to the database: through the action's schema, the service and the repository, all of them
// real. Dropped anywhere on the way, the database asks again and the question comes back for ever.
const db = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } }) }));

import * as accounting from "@/features/accounting/actions";
import * as hr from "@/features/hr/actions";
import * as purchases from "@/features/purchases/actions";
import * as sales from "@/features/sales/actions";

const U = "11111111-1111-4111-8111-111111111111", DRAFT = "22222222-2222-4222-8222-222222222222", BOX = "33333333-3333-4333-8333-333333333333";
const companyId = U, requestId = U, cashAccountId = BOX;
const cashConfirm = [{ cashAccountId: BOX, balanceAfter: -30.5 }];
const line = { itemId: U, unitId: U, qty: "1", unitCost: "10" };
type Action = (input: never) => Promise<unknown>;
const refund = { companyId, requestId, invoiceId: U, lines: [{ originalLineId: U, qty: "1" }], refund: { method: "cash", cashAccountId, amount: "10", currency: "SDG" } };
const paths: [string, string, Action, object][] = [
  ["an expense", "voucher_post", accounting.postExpenseAction, { companyId, requestId, cashAccountId, categoryAccountId: U, amount: "5" }],
  ["a payment voucher", "voucher_post", accounting.postVoucherAction, { companyId, requestId, type: "payment", cashAccountId, counterAccountId: U, amount: "5" }],
  ["a transfer", "voucher_post", accounting.postVoucherAction, { companyId, requestId, type: "transfer", cashAccountId, toCashAccountId: U, amount: "5" }],
  ["a voucher cancelled", "voucher_cancel", accounting.cancelVoucherAction, { companyId, voucherId: U, reason: "x" }],
  ["a journal entry", "journal_post", accounting.postJournalAction, { companyId, requestId, branchId: U, entryDate: "2026-12-01", lines: [{ accountId: U, debit: "5" }, { accountId: BOX, credit: "5" }] }],
  ["a journal entry reversed", "journal_reverse", accounting.reverseJournalAction, { companyId, entryId: U, reason: "x" }],
  ["an advance", "advance_create", hr.createAdvanceAction, { companyId, requestId, employeeId: U, amount: "5", installments: 1, startMonth: "2026-12", cashAccountId }],
  ["a payroll paid", "payroll_run_pay", hr.payRunAction, { companyId, runId: U, cashAccountId, employeeIds: null }],
  ["a supplier paid", "supplier_payment_post", purchases.postSupplierPaymentAction, { companyId, requestId, supplierId: U, cashAccountId, amount: "5" }],
  ["a purchase saved and posted", "purchase_invoice_post", purchases.confirmPurchaseAction, { companyId, postRequestId: U, invoice: { requestId, warehouseId: U, supplierId: U, lines: [line] } }],
  ["a purchase draft posted", "purchase_invoice_post", purchases.postPurchaseAction, { companyId, invoiceId: U, requestId }],
  ["a sale", "sales_invoice_post", sales.confirmSaleAction, { companyId, requestId, warehouseId: U, lines: [{ itemId: U, itemUnitId: U, qty: "1", unitPrice: "10" }], payments: [{ method: "cash_usd", amount: "1" }] }],
  ["a sale after the manager's PIN", "sales_invoice_post", sales.postSaleDraftAction, { companyId, invoiceId: U, approval: { credit_token: "0123456789" } }],
  ["a posted sale cancelled", "sales_invoice_cancel", sales.cancelInvoiceAction, { companyId, invoiceId: U, reason: "x" }],
  ["a sales return", "sales_return_post", sales.postReturnAction, refund],
];

/** What cash_checked_post was given. */
const posted = () => db.rpc.mock.calls.filter(([name]) => name === "cash_checked_post").map(([, a]) => a as { p_action: string; p_args: Record<string, unknown>; p_options: unknown });
const YES = { confirm_negative_cash: true, accounts: [{ cash_account_id: BOX, balance_after: -30.5 }] };
beforeEach(() => db.rpc.mockReset().mockImplementation(async (name: string) => ({ data: name === "cash_checked_post" ? { id: U, number: "N-1", total: 10 } : { id: DRAFT, status: "draft", total: 10 }, error: null })));

describe.each(paths)("%s", (_, action, act, input) => {
  it("carries his yes, with the figure he was shown, to the post", async () => {
    expect(await act({ ...input, cashConfirm } as never)).toMatchObject({ ok: true });
    expect(posted()).toEqual([expect.objectContaining({ p_action: action, p_options: YES })]);
  });
  it("without one the database asks", async () => {
    await act(input as never);
    expect(posted()).toEqual([expect.objectContaining({ p_action: action, p_options: {} })]);
  });
});

it("a return sent again at the server's own total carries it too", async () => {
  db.rpc.mockResolvedValueOnce({ data: null, status: 400, error: { message: "VALIDATION_FAILED", code: "P0001", details: JSON.stringify({ errors: [{ field: "payments", code: "sum_mismatch", total: 10.01 }] }) } });
  await sales.postReturnAction({ ...refund, cashConfirm } as never);
  expect(posted().map((p) => p.p_options)).toEqual([YES, YES]);
});

it("a manager's approval goes with it", async () => {
  await sales.postSaleDraftAction({ companyId, invoiceId: U, approval: { credit_token: "0123456789" }, cashConfirm });
  expect(posted()[0].p_args).toMatchObject({ approval: { credit_token: "0123456789" } });
});

it("a supplier paid above the debt: his yes to the surplus travels in the payment, beside his yes to the box", async () => {
  await purchases.postSupplierPaymentAction({ companyId, requestId, supplierId: U, cashAccountId, amount: "9000", confirmSurplus: "8000.00", cashConfirm } as never);
  expect(posted()).toEqual([expect.objectContaining({ p_args: { payment: expect.objectContaining({ amount: 9000, confirm_surplus: 8000 }) }, p_options: YES })]);
});
