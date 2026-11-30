import { describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import { makeAccountingService, toRpcFilters } from "../service";
import type { AccountingRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const A1 = "33333333-3333-4333-8333-333333333333";
const A2 = "44444444-4444-4444-8444-444444444444";
const D = "55555555-5555-4555-8555-555555555555";

function fakeRepo(over: Record<string, unknown> = {}) {
  return {
    exchangeRateSet: vi.fn(async () => ok({ id: D })),
    journalSaveDraft: vi.fn(async () => ok({ id: D, status: "draft" })),
    journalPost: vi.fn(async () => ok({ id: D, number: "JV-MAIN-000001", status: "posted" })),
    voucherSaveDraft: vi.fn(async () => ok({ id: D, status: "draft" })),
    voucherPost: vi.fn(async () => ok({ id: D, number: "EXP-MAIN-000001" })),
    accountUpsert: vi.fn(async () => ok({ id: D })),
    latestRate: vi.fn(async () => ({ rate: "2650.00000000", effectiveAt: "2026-11-29T08:00:00Z" })),
    reportTrialBalance: vi.fn(async () => ok({ rows: [] })),
    ...over,
  } as unknown as AccountingRepo & Record<string, ReturnType<typeof vi.fn>>;
}

describe("accountingService", () => {
  it("sends the parsed rate as a number", async () => {
    const repo = fakeRepo();
    await makeAccountingService(repo).setExchangeRate({ companyId: C, currency: "USD", rate: "2650" });
    expect(repo.exchangeRateSet).toHaveBeenCalledWith(C, "USD", 2650);
  });

  it("marks a rate older than 24 hours as stale", async () => {
    const svc = makeAccountingService(fakeRepo());
    expect((await svc.currentRate(C, Date.parse("2026-11-30T07:59:00Z")))?.stale).toBe(false);
    expect((await svc.currentRate(C, Date.parse("2026-11-30T08:01:00Z")))?.stale).toBe(true);
    expect(await makeAccountingService(fakeRepo({ latestRate: vi.fn(async () => null) })).currentRate(C)).toBeNull();
  });

  it("postJournal saves the draft with snake_case lines, then posts it", async () => {
    const repo = fakeRepo();
    const res = await makeAccountingService(repo).postJournal({
      companyId: C, branchId: B, entryDate: "2026-11-30", description: "قيد",
      lines: [{ accountId: A1, debit: "100.5" }, { accountId: A2, credit: "100.5", memo: "m" }],
    });
    expect(repo.journalSaveDraft).toHaveBeenCalledWith(C, {
      branch_id: B, entry_date: "2026-11-30", description: "قيد",
      lines: [{ account_id: A1, debit: 100.5 }, { account_id: A2, credit: 100.5, memo: "m" }],
    });
    expect(repo.journalPost).toHaveBeenCalledWith(C, D);
    expect(res.ok).toBe(true);
  });

  it("a failed post keeps the draft id so the form retries the same draft", async () => {
    const repo = fakeRepo({ journalPost: vi.fn(async () => fail("UNBALANCED_ENTRY", { difference: 5 })) });
    const res = await makeAccountingService(repo).postJournal({ companyId: C, branchId: B, entryDate: "2026-11-30", lines: [] });
    expect(res).toEqual({ ok: false, code: "UNBALANCED_ENTRY", detail: { difference: 5, draftId: D } });
  });

  it("a failed save does not post", async () => {
    const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => fail("VALIDATION_FAILED", { errors: [] })) });
    await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "500" });
    expect(repo.voucherPost).not.toHaveBeenCalled();
  });

  it("postExpense builds an expense voucher with the category account", async () => {
    const repo = fakeRepo();
    await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "12500" });
    expect(repo.voucherSaveDraft).toHaveBeenCalledWith(C, {
      type: "expense", cash_account_id: A1, category_account_id: A2, amount: 12500, notes: null,
    });
  });

  it("postVoucher sends to_cash_account_id for a transfer and counter_account_id otherwise", async () => {
    const repo = fakeRepo();
    const svc = makeAccountingService(repo);
    await svc.postVoucher({ companyId: C, type: "transfer", cashAccountId: A1, toCashAccountId: A2, amount: "10" });
    expect(vi.mocked(repo.voucherSaveDraft).mock.calls[0][1]).toMatchObject({ type: "transfer", to_cash_account_id: A2 });
    await svc.postVoucher({ companyId: C, type: "receipt", cashAccountId: A1, counterAccountId: A2, amount: "10" });
    expect(vi.mocked(repo.voucherSaveDraft).mock.calls[1][1]).toMatchObject({ type: "receipt", counter_account_id: A2 });
    expect(vi.mocked(repo.voucherSaveDraft).mock.calls[1][1]).not.toHaveProperty("to_cash_account_id");
  });

  it("createAccount maps the dialog fields to account_upsert", async () => {
    const repo = fakeRepo();
    await makeAccountingService(repo).createAccount({
      companyId: C, parentId: A1, code: "5223", nameAr: "اتصالات", isGroup: false, normalBalance: "debit", type: "expense",
    });
    expect(repo.accountUpsert).toHaveBeenCalledWith(C, {
      parent_id: A1, code: "5223", name_ar: "اتصالات", name_en: null, type: "expense", is_group: false, normal_balance: "debit",
    });
  });

  it("report filters become the RPC's p_filters keys", async () => {
    expect(toRpcFilters({ from: "2026-01-01", asOf: "2026-02-01", branchIds: [B], byBranch: true, accountId: A1 })).toEqual({
      from: "2026-01-01", as_of: "2026-02-01", branch_ids: [B], by_branch: true, account_id: A1,
    });
    const repo = fakeRepo();
    await makeAccountingService(repo).report("trial-balance", C, { byBranch: true });
    expect(repo.reportTrialBalance).toHaveBeenCalledWith(C, { by_branch: true });
  });
});

describe("report export", () => {
  it("shapes a trial balance into rows and writes CSV with a BOM, CRLF and quoted text", async () => {
    const { reportTable, toCsv } = await import("../service");
    const table = reportTable("trial-balance", {
      rows: [{ code: "1111", name_ar: "الخزينة, الرئيسية", name_en: "Main", opening: 0, debit: 134500, credit: 5500, closing_debit: 129000, closing_credit: 0 }],
    }, "ar");
    expect(table.columns).toEqual(["code", "account", "opening", "debit", "credit", "closingDebit", "closingCredit"]);
    const csv = toCsv(["الكود", "الحساب", "أ", "م", "د", "رم", "رد"], table.rows);
    expect(csv.startsWith("﻿")).toBe(true);
    expect(csv).toContain('1111,"الخزينة, الرئيسية",0,134500,5500,129000,0\r\n');
    expect(toCsv(["x"], [["=SUM(A1)"]])).toContain("'=SUM(A1)");
  });

  it("uses the English name in English", async () => {
    const { reportTable } = await import("../service");
    expect(reportTable("fx", { rows: [{ code: "4211", name_ar: "أرباح", name_en: "Gains", debit: 0, credit: 10, amount: 10 }] }, "en").rows[0][1]).toBe("Gains");
  });
});
