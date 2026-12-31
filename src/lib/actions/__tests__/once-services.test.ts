import { describe, expect, it, vi } from "vitest";
import { ok } from "../result";

vi.mock("@/features/billing/mailer", () => ({ sendRequestEmail: vi.fn() }));
const hr = vi.hoisted(() => new Proxy({} as Record<string, ReturnType<typeof vi.fn>>, { get: (t, k: string) => (t[k] ??= vi.fn()) }));
const purchases = vi.hoisted(() => new Proxy({} as Record<string, ReturnType<typeof vi.fn>>, { get: (t, k: string) => (t[k] ??= vi.fn()) }));
vi.mock("@/features/hr/repository", () => ({ hrRepo: hr }));
vi.mock("@/features/purchases/repository", () => ({ purchasesRepo: purchases }));
vi.mock("@/features/sales/repository", () => ({ salesRepo: {} }));
vi.mock("@/features/accounting/repository", () => ({ accountingRepo: {} }));
vi.mock("@/features/platform/repository", () => ({ platformRepo: {} }));
vi.mock("@/features/billing/repository", () => ({ billingRepo: {} }));
vi.mock("@/features/inventory/repository", () => ({ inventoryRepo: {}, stockRepo: {}, reportRepo: {}, settingsRepo: {} }));

import { makeAccountingService } from "@/features/accounting/service";
import { makeBillingService } from "@/features/billing/service";
import { hrService } from "@/features/hr/service";
import * as inventory from "@/features/inventory/service";
import { makePlatformService } from "@/features/platform/service";
import { purchasesService } from "@/features/purchases/service";
import { makeSalesService } from "@/features/sales/service";

// Every create that is no document sends its request id to the RPC; a conflict names the record the id made, read from its own table; the same press
// again is a success. The two without one (an invite, a payroll run) are looked for by name. Every document: a conflict names it.
const earlier = { names: ["n"], agoMs: 1 };
type Repo = Record<string, ReturnType<typeof vi.fn>>;
const make = { inventory: (r: Repo) => inventory.makeInventoryService(r as never), stock: (r: Repo) => inventory.makeStockService(r as never, r as never), accounting: (r: Repo) => makeAccountingService(r as never),
  platform: (r: Repo) => makePlatformService(r as never), sales: (r: Repo) => makeSalesService(r as never) };
type Call = (r: Repo, more: object) => Promise<unknown>;
const c = { companyId: "c" };
const creates: [table: string, rpc: string, call: Call][] = [
  ["items", "itemUpsert", (r, m) => make.inventory(r).saveItem({ ...c, code: "n", nameAr: "n", units: [], ...m } as never)],
  ["units", "unitUpsert", (r, m) => make.inventory(r).saveUnit({ ...c, nameAr: "n", ...m } as never)],
  ["item_categories", "itemCategoryUpsert", (r, m) => make.inventory(r).saveCategory({ ...c, nameAr: "n", ...m } as never)],
  ["price_lists", "priceListUpsert", (r, m) => make.inventory(r).savePriceList({ ...c, nameAr: "n", ...m } as never)],
  ["stock_voucher_reasons", "voucherReasonUpsert", (r, m) => make.stock(r).saveVoucherReason({ ...c, direction: "issue", nameAr: "n", ...m } as never)],
  ["accounts", "accountUpsert", (r, m) => make.accounting(r).createAccount({ ...c, code: "n", ...m } as never)],
  ["cash_accounts", "cashAccountUpsert", (r, m) => make.accounting(r).upsertCashAccount({ ...c, name: "n", kind: "cash", ...m } as never)],
  ["taxes", "taxUpsert", (r, m) => make.accounting(r).upsertTax({ ...c, nameAr: "n", rate: "0", ...m } as never)],
  ["branches", "branchUpsert", (r, m) => make.platform(r).upsertBranch({ ...c, code: "n", nameAr: "n", ...m } as never)],
  ["warehouses", "warehouseUpsert", (r, m) => make.platform(r).upsertWarehouse({ ...c, code: "n", ...m } as never)],
  ["customers", "upsertCustomer", (r, m) => make.sales(r).saveCustomer("c", { name: "n", ...m } as never)],
  ["suppliers", "upsertSupplier", (r, m) => { Object.assign(purchases, r); return purchasesService.saveSupplier("c", { name: "n", ...m } as never); }],
  ["employees", "employeeUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveEmployee("c", { fullName: "n", ...m } as never); }],
  ["departments", "departmentUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveDepartment("c", { nameAr: "n", ...m }); }],
  ["leave_types", "leaveTypeUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveLeaveType("c", { nameAr: "n", ...m }); }],
  ["payroll_adjustments", "lineAdjust", (r, m) => { Object.assign(hr, r); return hrService.adjustLine("c", "l", { kind: "bonus", amount: "5", reason: "n", ...m }); }],
  ["employee_salary", "salarySet", (r, m) => { Object.assign(hr, r); return hrService.setSalary("c", "e", { effectiveFrom: "n", basic: "5", currency: "SDG", ...m }); }],
  ["employee_components", "componentSet", (r, m) => { Object.assign(hr, r); return hrService.setComponent("c", "e", { componentId: "k", effectiveFrom: "n", ...m }); }],
];

const Q = "11111111-1111-4111-8111-111111111111";
const kept = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "request_id", code: "conflict" }], kept: { id: "x" } } };
describe("a create sends its request id, and is made once after a lost answer", () => {
  it.each(creates)("%s", async (table, rpc, call) => {
    const was = { id: "x", label: "n", status: "made" };
    const repo = (answer: object): Repo => ({ recordedAs: vi.fn(async () => was), customer: vi.fn(async () => null), supplier: vi.fn(async () => null), [rpc]: vi.fn(async () => answer) });
    const first = repo(ok({ id: "new" }));
    expect(await call(first, { requestId: Q })).toMatchObject({ ok: true });
    expect(first[rpc].mock.calls[0].at(-1)).toMatchObject({ request_id: Q });
    // the same press again: the server's first answer, a success, and nothing else is asked
    const again = repo(ok({ id: "x", replayed: true }));
    expect(await call(again, { requestId: Q })).toMatchObject({ ok: true, data: { id: "x", replayed: true } });
    expect(again.recordedAs).not.toHaveBeenCalled();
    // changed since: the record the id made is named, from its own table
    const changed = repo(kept);
    expect(await call(changed, { requestId: Q })).toMatchObject({ ok: false, detail: { recorded: { id: "x", label: "n" } } });
    expect(changed.recordedAs).toHaveBeenCalledWith(table, "c", "x");
    expect(changed[rpc]).toHaveBeenCalledTimes(1);
    // no id given (an edit): none is sent
    const plain = repo(ok({ id: "x" }));
    await call(plain, {});
    expect(JSON.stringify(plain[rpc].mock.calls)).not.toContain("request_id");
  });
  it("a barcode: the id goes with the unit", async () => {
    const r: Repo = { barcodeGenerate: vi.fn(async () => ok("2000001")) };
    expect(await make.inventory(r).generateBarcode({ ...c, itemUnitId: "u", requestId: Q })).toEqual(ok("2000001"));
    expect(r.barcodeGenerate).toHaveBeenCalledWith("c", "u", Q);
  });
  it("an invite after a lost answer: another address or role is named by the one made; found by name, never answered as this one", async () => {
    const was = { id: "x", label: "n", status: "made", of: "accountant" };
    const r: Repo = { madeSince: vi.fn(async () => was), memberInvite: vi.fn(async () => ok({ id: "new" })) };
    const invite = (email: string, more: object = {}) => make.platform(r).inviteMember({ ...c, email, role: "cashier", branchIds: [], ...more } as never);
    expect(await invite("N", { earlier })).toMatchObject({ ok: false, detail: { recorded: { id: "x", status: "taken" } } });
    expect(await invite("m", { earlier })).toMatchObject({ ok: false, detail: { recorded: { id: "x", status: "found" } } });
    expect(r.madeSince.mock.calls[0]).toEqual(["company_members", "c", earlier]);
    expect(r.memberInvite).not.toHaveBeenCalled();
    expect(await invite("n")).toMatchObject({ ok: true });
  });
  it("a second payroll run after a lost answer and another month: the first is named, and so is the same month again", async () => {
    const was = { id: "run", label: "PR-1", status: "made", about: "2026-12-01", of: null };
    Object.assign(hr, { madeSince: vi.fn(async () => was), runCreate: vi.fn() });
    expect(await hrService.createRun("c", "2026-11", null, { names: ["2026-12"], agoMs: 1 })).toMatchObject({ ok: false, detail: { recorded: { ...was, status: "found" } } });
    expect(hr.madeSince.mock.calls[0].slice(0, 4)).toEqual(["payroll_runs", "c", { names: ["2026-12-01"], agoMs: 1 }, { kind: "regular" }]);
    expect(await hrService.createRun("c", "2026-12", null, { names: ["2026-12"], agoMs: 1, same: true })).toMatchObject({ ok: false, detail: { recorded: { id: "run", status: "taken" } } });
    expect(hr.runCreate).not.toHaveBeenCalled();
  });
  it("a plan and a payment method: named by what the conflict itself carries (their tables are read through the RPC alone)", async () => {
    const conflict = (k: object) => vi.fn(async (_p: object) => ({ ...kept, detail: { ...kept.detail, kept: k } }));
    const planUpsert = conflict({ code: "n", name: "x" }), methodUpsert = conflict({ id: "m", name_ar: "n" });
    const svc = makeBillingService({ planUpsert, methodUpsert } as never);
    expect(await svc.planUpsert({ code: "n2", requestId: Q } as never)).toMatchObject({ ok: false, detail: { recorded: { label: "n", status: "made" } } });
    expect(await svc.planUpsert({ code: "n", requestId: Q } as never)).toMatchObject({ ok: false, detail: { recorded: { label: "n", status: "replaces" } } });
    expect(await svc.methodUpsert({ nameAr: "n2", requestId: Q } as never)).toMatchObject({ ok: false, detail: { recorded: { id: "m", label: "n" } } });
    for (const f of [planUpsert, methodUpsert]) expect(f.mock.calls[0][0]).toMatchObject({ request_id: Q });
    // an edit is keyed by its id
    await svc.methodUpsert({ id: "m", nameAr: "n", requestId: Q } as never);
    expect(methodUpsert.mock.lastCall![0]).not.toHaveProperty("request_id");
  });
});

const conflict = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "request_id", code: "conflict" }] } };
const documents: [table: string, rpc: string, call: (r: Repo) => Promise<unknown>][] = [
  ["vouchers", "postReceipt", (r) => make.sales(r).postReceipt("c", { request_id: "r" })],
  ["sales_returns", "postReturn", (r) => make.sales(r).postReturn("c", { request_id: "r" })],
  ["sales_quotes", "saveQuote", (r) => make.sales(r).saveQuote("c", { requestId: "r", lines: [] } as never)],
  ["customer_openings", "openingSet", (r) => make.sales(r).setOpening("c", { requestId: "r", customerId: "k", lines: [] })],
  ["vouchers", "postPayment", (r) => { Object.assign(purchases, r); return purchasesService.postPayment("c", { requestId: "r", amount: "5" } as never); }],
  ["purchase_claims", "postClaim", (r) => { Object.assign(purchases, r); return purchasesService.postClaim("c", { requestId: "r", invoiceId: "i", outcome: "open", lines: [] } as never); }],
  ["purchase_claim_settlements", "settleClaim", (r) => { Object.assign(purchases, r); return purchasesService.settleClaim("c", { requestId: "r", claimId: "k", outcome: "accepted", amount: "5" } as never); }],
  ["purchase_returns", "postReturn", (r) => { Object.assign(purchases, r); return purchasesService.postReturn("c", "r", { kind: "goods", lines: [] } as never); }],
  ["purchase_orders", "saveOrder", (r) => { Object.assign(purchases, r); return purchasesService.saveOrder("c", { requestId: "r" } as never); }],
  ["supplier_openings", "openingSet", (r) => { Object.assign(purchases, r); return purchasesService.setOpening("c", { requestId: "r", supplierId: "s", lines: [] }); }],
  ["import_jobs", "importCustomersApply", (r) => { Object.assign(purchases, r); return purchasesService.importApply("c", "customers", [], "r"); }],
  ["employee_advances", "advanceCreate", (r) => { Object.assign(hr, r); return hrService.createAdvance("c", { requestId: "r", amount: "5" } as never); }],
  ["import_jobs", "importApply", (r) => { Object.assign(hr, r); return hrService.importApply("c", [], "r"); }],
  ["import_jobs", "importItemsApply", (r) => make.inventory(r).applyImport({ ...c, rows: [], requestId: "r" } as never)],
  ["stock_openings", "openingStockApply", (r) => make.stock(r).applyOpening({ ...c, rows: [], requestId: "r" } as never)],
  ["stock_transfers", "transferSaveDraft", (r) => make.stock(r).saveTransfer({ ...c, lines: [], requestId: "r" } as never)],
  ["stock_adjustments", "adjustmentSaveDraft", (r) => make.stock(r).saveAdjustment({ ...c, lines: [], requestId: "r" } as never)],
  ["stock_vouchers", "voucherSaveDraft", (r) => make.stock(r).saveVoucher({ ...c, lines: [], direction: "issue", requestId: "r" } as never)],
  ["stock_counts", "countStart", (r) => make.stock(r).startCount({ ...c, warehouseId: "w", requestId: "r" } as never)],
];
describe("a document changed after a lost answer is refused with the one recorded under its request id", () => {
  it.each(documents)("%s (%s)", async (table, rpc, call) => {
    const was = { id: "x", label: "N-7", status: "posted" };
    const r: Repo = { recordedUnder: vi.fn(async () => was), [rpc]: vi.fn(async () => conflict) };
    expect(await call(r)).toMatchObject({ ok: false, detail: { errors: conflict.detail.errors, recorded: was } });
    expect(r.recordedUnder).toHaveBeenCalledWith(table, "c", "r");
    // C4: the same content sent again, the document undone or cancelled since: named, never the success of this press
    for (const status of ["cancelled", "undone", "reversed", "rejected"]) {
      const ended = { ...was, status };
      expect(await call({ recordedUnder: vi.fn(async () => ended), returnDoc: vi.fn(async () => null), [rpc]: vi.fn(async () => ok({ id: "x", number: "N-7", replayed: true })) }), status).toMatchObject({ ok: false, detail: { recorded: ended } });
    }
  });
  it("the subscription request, which the RPC gives back whatever is sent: its own content only", async () => {
    const i = { ...c, requestId: "r", planCode: "dukkan", period: "month" as const, extraBranches: 0, extraUsers: 0, paymentMethodId: "m", transactionNo: "TX", transferDate: "2026-12-22", amount: 50, receiptPath: "c/a.jpg" };
    const was = { id: "x", number: "SR-1", planCode: "dukkan", period: "month", extraBranches: 0, extraUsers: 0, paymentMethodId: "m", transactionNo: "TX", transferDate: "2026-12-22", amount: 50, receiptPath: "c/a.jpg" };
    const svc = makeBillingService({ submit: vi.fn(async () => ok({ id: "x", number: "SR-1", replayed: true })), submitted: vi.fn(async () => was) } as never);
    expect(await svc.submit(i)).toMatchObject({ ok: true });
    for (const change of [{ planCode: "sharika" }, { period: "year" as const }, { extraUsers: 2 }, { transactionNo: "TX2" }, { amount: 60 }])
      expect(await svc.submit({ ...i, ...change })).toMatchObject({ ok: false, detail: { recorded: { label: "SR-1", status: "requested" } } });
    const refusedOne = makeBillingService({ submit: vi.fn(async () => ok({ id: "x", number: "SR-1", replayed: true })), submitted: vi.fn(async () => ({ ...was, status: "rejected" })) } as never);
    expect(await refusedOne.submit(i)).toMatchObject({ ok: false, detail: { recorded: { label: "SR-1", status: "rejected" } } });
  });
});
