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

// Every create whose RPC takes no request id: with `earlier` (a press whose answer was lost) the record it made is looked for in its own
// table and named, and the RPC is not called; with none found, or on an edit, it is. Every RPC with one: a conflict names its document.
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
  ["company_members", "memberInvite", (r, m) => make.platform(r).inviteMember({ ...c, email: "n", role: "cashier", branchIds: [], ...m } as never)],
  ["customers", "upsertCustomer", (r, m) => make.sales(r).saveCustomer("c", { name: "n", ...m } as never)],
  ["suppliers", "upsertSupplier", (r, m) => { Object.assign(purchases, r); return purchasesService.saveSupplier("c", { name: "n", ...m } as never); }],
  ["employees", "employeeUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveEmployee("c", { fullName: "n", ...m } as never); }],
  ["departments", "departmentUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveDepartment("c", { nameAr: "n", ...m }); }],
  ["leave_types", "leaveTypeUpsert", (r, m) => { Object.assign(hr, r); return hrService.saveLeaveType("c", { nameAr: "n", ...m }); }],
  ["payroll_adjustments", "lineAdjust", (r, m) => { Object.assign(hr, r); return hrService.adjustLine("c", "l", { kind: "bonus", amount: "5", reason: "n", ...m }); }],
  ["employee_salary", "salarySet", (r, m) => { Object.assign(hr, r); return hrService.setSalary("c", "e", { effectiveFrom: "n", basic: "5", currency: "SDG", ...m }); }],
  ["employee_components", "componentSet", (r, m) => { Object.assign(hr, r); return hrService.setComponent("c", "e", { componentId: "k", effectiveFrom: "n", ...m }); }],
];

describe("a create whose RPC takes no request id is made once after a lost answer", () => {
  it.each(creates)("%s", async (table, rpc, call) => {
    const repo = (found: object | null): Repo => ({ madeSince: vi.fn(async () => found), [rpc]: vi.fn(async () => ok({ id: "new" })) });
    const was = { id: "x", label: "n", status: "made" };
    const r = repo(was);
    expect(await call(r, { earlier })).toMatchObject({ ok: false, detail: { recorded: was } });
    expect(r.madeSince.mock.calls[0].slice(0, 3)).toEqual([table, "c", earlier]);
    expect(r[rpc]).not.toHaveBeenCalled();
    const none = repo(null);
    expect(await call(none, { earlier })).toMatchObject({ ok: true });
    expect(none[rpc]).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(none[rpc].mock.calls)).not.toContain("agoMs");
    const first = repo(was);
    expect(await call(first, {})).toMatchObject({ ok: true });
    expect(first.madeSince).not.toHaveBeenCalled();
  });
  it("a salary, a component and an addition to a payslip are looked for on that employee's only", async () => {
    const r: Repo = { madeSince: vi.fn(async () => null), salarySet: vi.fn(async () => ok(null)), componentSet: vi.fn(async () => ok(null)), lineAdjust: vi.fn(async () => ok(null)) };
    for (const [, rpc, call] of creates.filter(([, x]) => ["salarySet", "componentSet", "lineAdjust"].includes(x))) { expect(rpc in r).toBe(true); await call(r, { earlier }); }
    expect(r.madeSince.mock.calls.map((x) => x[3])).toEqual([{ line_id: "l" }, { employee_id: "e" }, { employee_id: "e", component_id: "k" }]);
  });
  it("a barcode made by a press with a lost answer is given back, not a second one", async () => {
    const r: Repo = { madeSince: vi.fn(async () => ({ id: "b", label: "2000001", status: "made" })), barcodeGenerate: vi.fn() };
    expect(await make.inventory(r).generateBarcode({ ...c, itemUnitId: "u", earlier })).toEqual(ok("2000001"));
    expect(r.barcodeGenerate).not.toHaveBeenCalled();
    // C1: of this unit alone, whatever the form says it asked for before
    await make.inventory(r).generateBarcode({ ...c, itemUnitId: "carton", earlier: { names: ["piece"], agoMs: 1 } });
    expect(r.madeSince.mock.lastCall![2]).toMatchObject({ names: ["carton"] });
  });
  it("pressed again unchanged: that record is the success; an addition to a payslip is named and he decides; a value kept by date or code is saved again", async () => {
    const was = { id: "x", label: "n", status: "made" };
    const answers = async (rpc: string) => {
      const r: Repo = { madeSince: vi.fn(async () => was), customer: vi.fn(async () => ({ id: "x", code: "C7" })), supplier: vi.fn(async () => ({ id: "x", code: "S7" })), memberInviteReissue: vi.fn(async () => ok({ member_id: "x", invite_token: "t2" })), [rpc]: vi.fn(async () => ok({ id: "new" })) };
      return [await creates.find((x) => x[1] === rpc)![2](r, { earlier: { ...earlier, name: "n", same: true } }), r[rpc].mock.calls.length];
    };
    for (const [, rpc] of creates) {
      const [res, calls] = await answers(rpc);
      if (rpc === "lineAdjust") expect(res, rpc).toMatchObject({ ok: false, detail: { recorded: { status: "made" } } });
      else if (rpc === "salarySet" || rpc === "componentSet") expect(res, rpc).toEqual(ok({ id: "new" }));
      else if (rpc === "memberInvite") expect(res, rpc).toEqual(ok({ member_id: "x", invite_token: "t2" }));
      else expect(res, rpc).toMatchObject({ ok: true, data: { id: "x", replayed: true, ...(rpc === "upsertCustomer" ? { code: "C7" } : rpc === "upsertSupplier" ? { code: "S7" } : {}) } });
      expect(calls, rpc).toBe(rpc === "salarySet" || rpc === "componentSet" ? 1 : 0);
    }
  });
  it("a second payroll run after a lost answer and another month: the first is named; the same month and branch is that run", async () => {
    const was = { id: "run", label: "PR-1", status: "made" };
    Object.assign(hr, { madeSince: vi.fn(async () => was), runCreate: vi.fn() });
    expect(await hrService.createRun("c", "2026-11", null, { names: ["2026-12"], agoMs: 1 })).toMatchObject({ ok: false, detail: { recorded: was } });
    expect(hr.madeSince.mock.calls[0].slice(0, 4)).toEqual(["payroll_runs", "c", { names: ["2026-12-01"], agoMs: 1 }, { kind: "regular" }]);
    expect(await hrService.createRun("c", "2026-12", null, { names: ["2026-12"], agoMs: 1, same: true })).toMatchObject({ ok: true, data: { id: "run" } });
    expect(hr.runCreate).not.toHaveBeenCalled();
  });
  it("a plan and a payment method, in the admin's own list", async () => {
    const adminOverview = vi.fn(async () => ok({ plans: [{ code: "n" }], methods: [{ id: "m", nameAr: "n" }] }));
    const planUpsert = vi.fn(async () => ok(null)), methodUpsert = vi.fn(async () => ok(null));
    const svc = makeBillingService({ adminOverview, planUpsert, methodUpsert } as never);
    expect(await svc.planUpsert({ code: "n2", earlier } as never)).toMatchObject({ ok: false, detail: { recorded: { label: "n" } } });
    expect(await svc.methodUpsert({ nameAr: "n2", earlier } as never)).toMatchObject({ ok: false, detail: { recorded: { id: "m" } } });
    expect([planUpsert, methodUpsert].every((f) => f.mock.calls.length === 0)).toBe(true);
    await svc.planUpsert({ code: "n2" } as never);
    expect(planUpsert).toHaveBeenCalledTimes(1);
    // one the admin's list held before the lost press is not the one it made
    await svc.methodUpsert({ nameAr: "n", earlier: { ...earlier, known: ["m"] } } as never);
    expect(methodUpsert).toHaveBeenCalledTimes(1);
  });
});

const conflict = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "request_id", code: "conflict" }] } };
const documents: [table: string, rpc: string, call: (r: Repo) => Promise<unknown>][] = [
  ["vouchers", "postReceipt", (r) => make.sales(r).postReceipt("c", { request_id: "r" })],
  ["sales_returns", "postReturn", (r) => make.sales(r).postReturn("c", { request_id: "r" })],
  ["sales_quotes", "saveQuote", (r) => make.sales(r).saveQuote("c", { requestId: "r", lines: [] } as never)],
  ["customer_openings", "openingSet", (r) => make.sales(r).setOpening("c", { requestId: "r", customerId: "k", lines: [] })],
  ["vouchers", "postPayment", (r) => { Object.assign(purchases, r); return purchasesService.postPayment("c", { requestId: "r", amount: "5" } as never); }],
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
      expect(await svc.submit({ ...i, ...change })).toMatchObject({ ok: false, detail: { recorded: { label: "SR-1", status: "sent" } } });
    const refusedOne = makeBillingService({ submit: vi.fn(async () => ok({ id: "x", number: "SR-1", replayed: true })), submitted: vi.fn(async () => ({ ...was, status: "rejected" })) } as never);
    expect(await refusedOne.submit(i)).toMatchObject({ ok: false, detail: { recorded: { label: "SR-1", status: "rejected" } } });
  });
});
