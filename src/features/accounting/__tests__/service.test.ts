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
    draftNow: vi.fn(async () => null),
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
  it("openingToolsRestricted is true only for the cost_restricted refusal of the empty validate (Task CC)", async () => {
    const refused = fakeRepo({ openingBalancesValidate: vi.fn(async () => fail("INSUFFICIENT_PERMISSION", { code: "cost_restricted" })) });
    expect(await makeAccountingService(refused).openingToolsRestricted(C)).toBe(true);
    expect(refused.openingBalancesValidate).toHaveBeenCalledWith(C, []);
    const plain = fakeRepo({ openingBalancesValidate: vi.fn(async () => fail("VALIDATION_FAILED", { errors: [{ field: "rows", code: "invalid" }] })) });
    expect(await makeAccountingService(plain).openingToolsRestricted(C)).toBe(false);
    const other = fakeRepo({ openingBalancesValidate: vi.fn(async () => fail("INSUFFICIENT_PERMISSION", { permission: "accounting.opening" })) });
    expect(await makeAccountingService(other).openingToolsRestricted(C)).toBe(false);
  });

  it("upsertTax sends kind only when the form gives one (T006 M1: absent = unchanged)", async () => {
    const repo = fakeRepo({ taxUpsert: vi.fn(async () => ok({ id: D })) });
    const svc = makeAccountingService(repo);
    const base = { companyId: C, nameAr: "معفاة", rate: "0", isInclusive: false, accountOut: null, accountIn: null };
    await svc.upsertTax({ ...base, kind: "exempt" });
    expect(repo.taxUpsert).toHaveBeenLastCalledWith(C, { name_ar: "معفاة", rate: 0, is_inclusive: false, account_out: null, account_in: null, kind: "exempt" });
    await svc.upsertTax({ ...base, id: D });
    expect(repo.taxUpsert).toHaveBeenLastCalledWith(C, { id: D, name_ar: "معفاة", rate: 0, is_inclusive: false, account_out: null, account_in: null });
  });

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
    expect(repo.journalPost).toHaveBeenCalledWith(C, D, undefined);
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

  it("the name of who was paid or who paid (T009) goes with a receipt, a payment and an expense, never with a transfer", async () => {
    const repo = fakeRepo(), svc = makeAccountingService(repo), sent = () => vi.mocked(repo.voucherSaveDraft).mock.lastCall![1];
    await svc.postVoucher({ companyId: C, type: "payment", cashAccountId: A1, counterAccountId: A2, amount: "5", counterpartyName: "بدر الدين" });
    expect(sent()).toMatchObject({ type: "payment", counterparty_name: "بدر الدين" });
    await svc.postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", counterpartyName: "سائق" });
    expect(sent()).toMatchObject({ type: "expense", counterparty_name: "سائق" });
    await svc.postVoucher({ companyId: C, type: "transfer", cashAccountId: A1, toCashAccountId: A2, amount: "5", counterpartyName: "بدر الدين" });
    expect(sent()).not.toHaveProperty("counterparty_name");
  });

  describe("request id (idempotent save and post)", () => {
    const R = "66666666-6666-4666-8666-666666666666";
    const stored = (over: object = {}) => ({ status: "posted", number: "EXP-MAIN-000001", mine: true, type: "expense", voucherDate: "2026-12-22", cashAccountId: A1, toCashAccountId: null, counterAccountId: A2,
      amount: 5, reference: null, notes: null, ...over });
    const expense = { companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R };
    const conflict = { errors: [{ field: "request_id", code: "conflict" }] };
    const named = (by: string, status = "posted") => fail("DOCUMENT_NOT_DRAFT", { status, by, recorded: { id: D, label: "EXP-MAIN-000001", status } });

    it("passes requestId to the draft payload as request_id (expense and voucher), and omits it when absent", async () => {
      const repo = fakeRepo();
      const svc = makeAccountingService(repo);
      await svc.postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R });
      expect(vi.mocked(repo.voucherSaveDraft).mock.calls[0][1]).toMatchObject({ type: "expense", request_id: R });
      await svc.postVoucher({ companyId: C, type: "receipt", cashAccountId: A1, counterAccountId: A2, amount: "5", requestId: R });
      expect(vi.mocked(repo.voucherSaveDraft).mock.calls[1][1]).toMatchObject({ type: "receipt", request_id: R });
      await svc.postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5" });
      expect(vi.mocked(repo.voucherSaveDraft).mock.calls[2][1]).not.toHaveProperty("request_id");
    });

    it("a replayed save that is already posted skips the post and returns the stored number", async () => {
      const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => ok({ id: D, status: "posted", replayed: true })), storedVoucher: vi.fn(async () => stored()) });
      const res = await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R });
      expect(repo.voucherPost).not.toHaveBeenCalled();
      expect(repo.storedVoucher).toHaveBeenCalledWith(C, D);
      expect(res).toEqual(ok({ id: D, number: "EXP-MAIN-000001", status: "posted", replayed: true }));
    });

    it("a replayed save that is still a draft continues to post", async () => {
      const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => ok({ id: D, status: "draft", replayed: true })) });
      const res = await makeAccountingService(repo).postVoucher({ companyId: C, type: "receipt", cashAccountId: A1, counterAccountId: A2, amount: "5", requestId: R });
      expect(repo.voucherPost).toHaveBeenCalledWith(C, D, undefined);
      expect(res).toEqual(ok({ id: D, number: "EXP-MAIN-000001" }));
    });

    it("a replayed post result is a normal success", async () => {
      const repo = fakeRepo({ voucherPost: vi.fn(async () => ok({ id: D, number: "EXP-MAIN-000001", status: "posted", replayed: true })) });
      const res = await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R });
      expect(res.ok).toBe(true);
    });

    it("a replayed save of a cancelled voucher is refused", async () => {
      const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => ok({ id: D, status: "cancelled", replayed: true })), storedVoucher: vi.fn(async () => stored({ status: "cancelled" })) });
      const res = await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R });
      expect(res).toEqual(named("changed", "cancelled"));
      expect(repo.voucherPost).not.toHaveBeenCalled();
    });

    // the lost answer, then an edit: the id is the same, the content is not
    it("changed after a lost answer: the draft the first press left takes what is on the screen and is posted, ONE voucher", async () => {
      const voucherSaveDraft = vi.fn().mockResolvedValueOnce(fail("VALIDATION_FAILED", conflict)).mockResolvedValueOnce(ok({ id: D, status: "draft" }));
      const repo = fakeRepo({ voucherSaveDraft, recordedUnder: vi.fn(async () => ({ id: D, label: null, status: "draft" })) });
      expect((await makeAccountingService(repo).postExpense({ ...expense, amount: "7" })).ok).toBe(true);
      expect(repo.recordedUnder).toHaveBeenCalledWith("vouchers", C, R);
      expect(voucherSaveDraft.mock.calls[1][1]).toMatchObject({ id: D, amount: 7 });
      expect(repo.voucherPost).toHaveBeenCalledTimes(1);
    });
    it("changed after a lost answer, posted already: refused with its number, nothing posted; so is another user's, and a changed note or reference", async () => {
      const taken = () => vi.fn().mockResolvedValueOnce(fail("VALIDATION_FAILED", conflict)).mockResolvedValueOnce(fail("DOCUMENT_NOT_DRAFT", { status: "posted" }));
      const repo = (voucherSaveDraft: unknown, was: object = {}) => fakeRepo({ voucherSaveDraft, recordedUnder: vi.fn(async () => ({ id: D, label: null, status: "posted" })), storedVoucher: vi.fn(async () => stored(was)) });
      const a = repo(taken());
      expect(await makeAccountingService(a).postExpense({ ...expense, amount: "7" })).toEqual(named("changed"));
      expect(a.voucherPost).not.toHaveBeenCalled();
      const replay = () => vi.fn(async () => ok({ id: D, status: "posted", replayed: true }));
      const his = fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "same", draftId: D, recorded: { id: D, label: "EXP-MAIN-000001", status: "posted" } });
      expect(await makeAccountingService(repo(replay(), { mine: false })).postExpense(expense)).toEqual(his);
      expect(await makeAccountingService(repo(replay(), { mine: false, type: "receipt" })).postVoucher({ companyId: C, type: "receipt", cashAccountId: A1, counterAccountId: A2, amount: "5", requestId: R })).toEqual(his);
      expect(await makeAccountingService(repo(replay(), { mine: false })).postExpense({ ...expense, notes: "وقود" })).toEqual(named("other"));
      // the RPC answers these as the same request: it does not compare them
      expect(await makeAccountingService(repo(replay())).postExpense({ ...expense, notes: "وقود" })).toEqual(named("changed"));
      const receipt = { companyId: C, type: "receipt" as const, cashAccountId: A1, counterAccountId: A2, amount: "5", reference: "TX2", requestId: R };
      expect(await makeAccountingService(repo(replay(), { type: "receipt", reference: "TX1" })).postVoucher(receipt)).toEqual(named("changed"));
      // Bm5: each box and the date
      const same = { ...receipt, reference: undefined, voucherDate: "2026-12-22" };
      const send = (over: object, was: object = {}) => makeAccountingService(repo(replay(), { type: "receipt", ...was })).postVoucher({ ...same, ...over } as never);
      expect(await send({})).toMatchObject({ ok: true });
      expect(await send({ cashAccountId: A2 })).toEqual(named("changed"));
      expect(await send({ voucherDate: "2026-12-21" })).toEqual(named("changed"));
      expect(await send({ counterAccountId: A1 })).toEqual(named("changed"));
      const transfer = { type: "transfer", counterAccountId: undefined, toCashAccountId: A2 };
      expect(await send(transfer, { type: "transfer", counterAccountId: null, toCashAccountId: A2 })).toMatchObject({ ok: true });
      expect(await send(transfer, { type: "transfer", counterAccountId: null, toCashAccountId: D })).toEqual(named("changed"));
    });
    it("a draft the form holds that an earlier press posted: his success with the same content, else named", async () => {
      const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => fail("DOCUMENT_NOT_DRAFT", { status: "posted" })), storedVoucher: vi.fn(async () => stored()) });
      expect(await makeAccountingService(repo).postExpense({ ...expense, id: D })).toMatchObject({ ok: true, data: { number: "EXP-MAIN-000001", replayed: true } });
      expect(await makeAccountingService(repo).postExpense({ ...expense, id: D, amount: "7" })).toEqual(named("changed"));
    });

    it("B1: posted, and hidden from the member who posted it (a cost account): said as recorded with no number, for the entry and the voucher", async () => {
      const hidden = fail("DOCUMENT_NOT_DRAFT", { status: "posted", recorded: { id: D, label: null, status: "hidden" } });
      const replay = vi.fn(async () => ok({ id: D, status: "posted", replayed: true }));
      const svc = makeAccountingService(fakeRepo({ voucherSaveDraft: replay, journalSaveDraft: replay, storedVoucher: vi.fn(async () => null), storedJournal: vi.fn(async () => null) }));
      expect(await svc.postExpense(expense)).toEqual(hidden);
      expect(await svc.postJournal({ companyId: C, branchId: A1, entryDate: "2026-12-22", requestId: R, lines: [{ accountId: A1, debit: "1" }, { accountId: A2, credit: "1" }] })).toEqual(hidden);
    });

    it("a request_id conflict whose document cannot be read is passed through for the form", async () => {
      const detail = conflict;
      const repo = fakeRepo({ voucherSaveDraft: vi.fn(async () => fail("VALIDATION_FAILED", detail)), recordedUnder: vi.fn(async () => null) });
      const res = await makeAccountingService(repo).postExpense({ companyId: C, cashAccountId: A1, categoryAccountId: A2, amount: "5", requestId: R });
      expect(res).toEqual({ ok: false, code: "VALIDATION_FAILED", detail });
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

  it("exports the aggregated payroll / advances line of the general ledger without a number (T005 8b)", async () => {
    const { reportTable } = await import("../service");
    const table = reportTable("general-ledger", {
      rows: [{ entry_id: null, number: null, entry_date: "2026-12-17", line_no: 1, description: "رواتب وسلف", memo: null, debit: 20000, credit: 520000,
               balance: -500000, aggregated: true }],
    }, "ar");
    expect(table.rows[0][0]).toBe("2026-12-17");
    expect(table.rows[0][1]).toBe("");
    expect(table.rows[0][2]).toBe("رواتب وسلف");
    // in English the route passes the translated label (accounting.reports.payrollAggregated)
    const en = reportTable("general-ledger", { rows: [{ entry_id: null, number: null, entry_date: "2026-12-17", line_no: 1, description: "رواتب وسلف",
      memo: null, debit: 0, credit: 5, balance: -5, aggregated: true }] }, "en", { payrollAggregated: "Payroll and advances" });
    expect(en.rows[0][2]).toBe("Payroll and advances");
    expect(en.rows[0][1]).toBe("");
  });

  it("uses the English name in English", async () => {
    const { reportTable } = await import("../service");
    expect(reportTable("fx", { rows: [{ code: "4211", name_ar: "أرباح", name_en: "Gains", debit: 0, credit: 10, amount: 10 }] }, "en").rows[0][1]).toBe("Gains");
  });
});

describe("fix round 1", () => {
  it("the merchant's latest activity asks for posted and cancelled expenses only (never drafts)", async () => {
    const listVouchers = vi.fn(async () => []);
    await makeAccountingService(fakeRepo({ listVouchers })).recentExpenses(C);
    expect(listVouchers).toHaveBeenCalledWith(C, { limit: 10, types: ["expense"], statuses: ["posted", "cancelled"] });
  });

  const page = (n: number, from: number, next: unknown) => ok({
    from: "2026-01-01", to: "2026-11-30", limit: 2, account: { id: A1, code: "1111" }, opening_balance: from * 10,
    closing_balance: (from + n) * 10, totals: { opening: 0, debit: 999, credit: 0, closing: 999 },
    rows: Array.from({ length: n }, (_, i) => ({ number: `JV-${from + i + 1}`, debit: 10, credit: 0, balance: (from + i + 1) * 10 })),
    next,
  });
  const cursor = (k: number) => ({ entry_date: "2026-02-01", number: `JV-${k}`, line_no: 1 });

  it("ledgerAll follows `next` through every page (500 per call) and keeps the whole-range totals", async () => {
    const reportGeneralLedger = vi.fn()
      .mockResolvedValueOnce(page(2, 0, cursor(2)))
      .mockResolvedValueOnce(page(2, 2, cursor(4)))
      .mockResolvedValueOnce(page(1, 4, null));
    const res = await makeAccountingService(fakeRepo({ reportGeneralLedger })).ledgerAll(C, { accountId: A1, from: "2026-01-01" });
    expect(reportGeneralLedger).toHaveBeenCalledTimes(3);
    expect(reportGeneralLedger.mock.calls[0][1]).toEqual({ from: "2026-01-01", account_id: A1, limit: 500 });
    expect(reportGeneralLedger.mock.calls[1][1]).toEqual({ from: "2026-01-01", account_id: A1, limit: 500, after: cursor(2) });
    expect(reportGeneralLedger.mock.calls[2][1]).toMatchObject({ after: cursor(4) });
    if (!res.ok) throw new Error("expected ok");
    expect(res.data.truncated).toBe(false);
    expect(res.data.report.rows.map((r) => r.number)).toEqual(["JV-1", "JV-2", "JV-3", "JV-4", "JV-5"]);
    expect(res.data.report).toMatchObject({ next: null, opening_balance: 0, closing_balance: 50, totals: { debit: 999 } });
  });

  it("ledgerAll stops at the cap and says the export is truncated; the route adds the notice row", async () => {
    const reportGeneralLedger = vi.fn()
      .mockResolvedValueOnce(page(2, 0, cursor(2)))
      .mockResolvedValueOnce(page(2, 2, cursor(4)))
      .mockResolvedValueOnce(page(2, 4, null));
    const res = await makeAccountingService(fakeRepo({ reportGeneralLedger })).ledgerAll(C, { accountId: A1 }, { pageSize: 2, cap: 4 });
    expect(reportGeneralLedger).toHaveBeenCalledTimes(2);
    if (!res.ok) throw new Error("expected ok");
    expect(res.data.truncated).toBe(true);
    expect(res.data.report.rows).toHaveLength(4);
    // exactly at the cap with nothing left is not truncated
    const exact = vi.fn().mockResolvedValueOnce(page(2, 0, cursor(2))).mockResolvedValueOnce(page(2, 2, null));
    const r2 = await makeAccountingService(fakeRepo({ reportGeneralLedger: exact })).ledgerAll(C, { accountId: A1 }, { pageSize: 2, cap: 4 });
    expect(r2.ok && r2.data.truncated).toBe(false);
  });

  it("ledgerAll returns the RPC error unchanged", async () => {
    const reportGeneralLedger = vi.fn().mockResolvedValueOnce(page(2, 0, cursor(2))).mockResolvedValueOnce(fail("RATE_LIMITED"));
    expect(await makeAccountingService(fakeRepo({ reportGeneralLedger })).ledgerAll(C, { accountId: A1 })).toEqual({ ok: false, code: "RATE_LIMITED" });
  });

  it("the CSV guard also neutralises cells starting with a tab or a carriage return", async () => {
    const { toCsv } = await import("../service");
    const csv = toCsv(["x"], [["\t=1+1"], ["\rcmd"], ["-5 note"]]);
    expect(csv).toContain("'\t=1+1");
    expect(csv).toContain(`"'\rcmd"`);
    expect(csv).toContain("'-5 note");
  });
});

describe("accountingService opening balances (batches)", () => {
  const IMP = "66666666-6666-4666-8666-666666666666";
  it("sends one batch in the RPC's batch form", async () => {
    const repo = fakeRepo({ openingBalancesApply: vi.fn(async () => ok({ entry_id: D })) });
    await makeAccountingService(repo).applyOpening({
      companyId: C, importId: IMP, batchNo: 2, batchCount: 3,
      rows: [{ accountCode: "1111", branch: "MAIN", debit: "100.5" }, { accountCode: "3111", credit: "100.5" }],
    });
    expect(repo.openingBalancesApply).toHaveBeenCalledWith(C, {
      import_id: IMP, batch_no: 2, batch_count: 3,
      rows: [{ account_code: "1111", branch: "MAIN", debit: 100.5 }, { account_code: "3111", credit: 100.5 }],
    });
  });

  it("undo passes the reason through", async () => {
    const repo = fakeRepo({ openingBalancesUndo: vi.fn(async () => ok({ reversed: 2, entry_ids: [] })) });
    const res = await makeAccountingService(repo).undoOpening({ companyId: C, reason: "خطأ في الملف" });
    expect(repo.openingBalancesUndo).toHaveBeenCalledWith(C, "خطأ في الملف");
    expect(res.ok).toBe(true);
  });
});

describe("accountingService.postJournal with a request id (T002D)", () => {
  const REQ = "77777777-7777-4777-8777-777777777777";
  const input = { companyId: C, branchId: B, entryDate: "2026-12-01", requestId: REQ,
    lines: [{ accountId: A1, debit: "100" }, { accountId: A2, credit: "100" }] };
  const line = (accountId: string, debit: boolean, amount = 100, over: object = {}) => ({ accountId, debit, amount, memo: null, branchId: B, engine: false, ...over });
  const stored = (over: object = {}) => ({ status: "posted", number: "JV-MAIN-000007", mine: true, branchId: B, entryDate: "2026-12-01", description: null, lines: [line(A1, true), line(A2, false)], ...over });
  it("sends request_id with the payload", async () => {
    const repo = fakeRepo();
    await makeAccountingService(repo).saveJournal(input);
    expect(repo.journalSaveDraft).toHaveBeenCalledWith(C, expect.objectContaining({ request_id: REQ }));
  });
  it("a replayed save of an already posted entry returns that post without posting again", async () => {
    const repo = fakeRepo({
      journalSaveDraft: vi.fn(async () => ok({ id: D, status: "posted", replayed: true })),
      storedJournal: vi.fn(async () => stored()),
    });
    const res = await makeAccountingService(repo).postJournal(input);
    expect(repo.journalPost).not.toHaveBeenCalled();
    expect(res).toEqual(ok({ id: D, number: "JV-MAIN-000007", status: "posted", replayed: true }));
  });
  it("a replayed draft is posted", async () => {
    const repo = fakeRepo({ journalSaveDraft: vi.fn(async () => ok({ id: D, status: "draft", replayed: true })) });
    await makeAccountingService(repo).postJournal(input);
    expect(repo.journalPost).toHaveBeenCalledWith(C, D, undefined);
  });
  it("any other replayed status is DOCUMENT_NOT_DRAFT", async () => {
    const repo = fakeRepo({ journalSaveDraft: vi.fn(async () => ok({ id: D, status: "reversed", replayed: true })), storedJournal: vi.fn(async () => stored({ status: "reversed" })) });
    expect(await makeAccountingService(repo).postJournal(input)).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "reversed", by: "changed", recorded: { id: D, label: "JV-MAIN-000007", status: "reversed" } }));
  });
  it("changed after a lost answer: a description or memo the RPC does not compare, an amount, a line fewer: never the old entry's success", async () => {
    const refused = fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", recorded: { id: D, label: "JV-MAIN-000007", status: "posted" } });
    const post = (i: object, was: object = {}) => makeAccountingService(fakeRepo({ journalSaveDraft: vi.fn(async () => ok({ id: D, status: "posted", replayed: true })), storedJournal: vi.fn(async () => stored(was)) })).postJournal({ ...input, ...i });
    expect((await post({})).ok).toBe(true);
    // the rounding line the posting adds is not the user's
    expect((await post({}, { lines: [line(A1, true), line(A2, false), line("r", true, 0.01, { engine: true })] })).ok).toBe(true);
    expect(await post({ description: "إيجار" })).toEqual(refused);
    // a colleague's: this very entry, or another
    const his = await post({}, { mine: false });
    expect(his).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "same", draftId: D, recorded: { id: D, label: "JV-MAIN-000007", status: "posted" } }));
    expect(await post({ description: "إيجار" }, { mine: false })).toMatchObject({ ok: false, detail: { by: "other" } });
    // Bm5: the entry's branch and date, a line's branch
    expect(await post({ branchId: A2 })).toEqual(refused);
    expect(await post({ entryDate: "2026-01-02" })).toEqual(refused);
    expect(await post({ lines: [{ ...input.lines[0], branchId: A2 }, input.lines[1]] })).toEqual(refused);
    expect(await post({ lines: [{ ...input.lines[0], memo: "x" }, input.lines[1]] })).toEqual(refused);
    expect(await post({ lines: [{ accountId: A1, debit: "90" }, { accountId: A2, credit: "90" }] })).toEqual(refused);
    expect(await post({}, { lines: [line(A1, true), line(A2, false), line(A1, true, 5), line(A2, false, 5)] })).toEqual(refused);
  });
  it("«احفظ مسودة» changed after a lost answer saves onto the first press's draft: one draft", async () => {
    const journalSaveDraft = vi.fn().mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] })).mockResolvedValueOnce(ok({ id: D, status: "draft" }));
    const repo = fakeRepo({ journalSaveDraft, recordedUnder: vi.fn(async () => ({ id: D, label: null, status: "draft" })) });
    expect(await makeAccountingService(repo).saveJournal(input)).toEqual(ok({ id: D, status: "draft" }));
    expect(journalSaveDraft.mock.calls[1][1]).toMatchObject({ id: D });
    expect(repo.journalPost).not.toHaveBeenCalled();
  });
});
