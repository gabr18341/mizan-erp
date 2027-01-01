import "server-only";
import { alreadyDone, nameKept, onDraft, recordedIn, savedVersion, saveOneDraft } from "@/lib/actions/recorded";
import type { Stored } from "@/lib/actions/recorded";
import Decimal from "decimal.js";
import type { Json } from "@/types/database";
import { csvText } from "@/lib/export/csv";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import type {
  AccountRow,
  IncomeRange,
  LedgerReport,
  RateInfo,
  ReportFilters,
  ReportKind,
  StoredJournal,
  StoredVoucher,
  VoucherRow,
} from "@/types/accounting";
import { accountingRepo } from "./repository";
import type { AccountingRepo } from "./repository";
import type {
  CancelVoucherInput,
  CashAccountInput,
  ClosePeriodInput,
  CloseYearInput,
  CreateAccountInput,
  DeactivateAccountInput,
  ImportAccountInput,
  ExpenseInput,
  JournalInput,
  OpeningInput,
  OpeningStateInput,
  RenameAccountInput,
  ReopenPeriodInput,
  ReverseJournalInput,
  SetExchangeRateInput,
  MappingInput,
  TaxInput,
  TaxKindCorrectInput,
  UndoOpeningInput,
  VoucherInput,
} from "./schemas";

type Res = Promise<ActionResult<Json>>;

const STALE_MS = 24 * 60 * 60 * 1000;
/** General-ledger export: lines per RPC call (the RPC's maximum) and the most lines one CSV may hold. */
export const LEDGER_PAGE = 500;
export const LEDGER_EXPORT_CAP = 20_000;

/** Decimal strings from the forms become JSON numbers for the RPCs (they validate scale and range themselves). */
const n = (v: string | undefined): number | undefined => (v === undefined || v === "" ? undefined : Number(v));

const idOf = (data: Json): string | undefined => (data as { id?: string } | null)?.id;

/** Keeps the draft id on a failed post so the form can retry the same draft instead of creating another one. */
function withDraft<T>(res: ActionResult<T>, draftId: string, version: { version?: string }): ActionResult<T> {
  if (res.ok) return res;
  const detail = res.detail && typeof res.detail === "object" ? { ...(res.detail as object), draftId, ...version } : { draftId, ...version };
  return fail(res.code, detail);
}

const REPORT_RPC = {
  "trial-balance": "reportTrialBalance",
  "income-statement": "reportIncomeStatement",
  "balance-sheet": "reportBalanceSheet",
  "general-ledger": "reportGeneralLedger",
  "cash-movement": "reportCashMovement",
  tax: "reportTax",
  fx: "reportFxDifferences",
  interbranch: "reportInterbranch",
} as const satisfies Record<ReportKind, keyof AccountingRepo>;

/** camelCase filters -> the RPC's p_filters keys (Task 7). */
export function toRpcFilters(f: ReportFilters): Json {
  const out: Record<string, Json> = {};
  if (f.from) out.from = f.from;
  if (f.to) out.to = f.to;
  if (f.asOf) out.as_of = f.asOf;
  if (f.branchIds?.length) out.branch_ids = f.branchIds;
  if (f.byBranch) out.by_branch = true;
  if (f.level) out.level = f.level;
  if (f.accountId) out.account_id = f.accountId;
  if (f.limit) out.limit = f.limit;
  if (f.after) out.after = f.after;
  return out;
}

/**
 * Accounting service: input shaping (form fields -> RPC payloads), draft-then-post coordination and read shaping.
 * No accounting rule lives here: balance, periods, accounts allowed and permissions are decided by the RPCs.
 */
export function makeAccountingService(repo: AccountingRepo) {
  return {
    currentUserId: () => repo.currentUserId(),

    // ---------------------------------------------------------------- reads
    listAccounts: (companyId: string): Promise<AccountRow[]> => repo.listAccounts(companyId),
    listCashAccounts: (companyId: string, branchId?: string | null) => repo.listCashAccounts(companyId, branchId),
    listJournals: (companyId: string, branchId?: string | null, limit = 100) => repo.listJournals(companyId, { limit, branchId }),
    getJournal: (companyId: string, id: string) => repo.getJournal(companyId, id),
    /** `q` (T009) finds a voucher by its number, the name on it, its reference or its notes. */
    listVouchers: (companyId: string, branchId?: string | null, opts: { q?: string; limit?: number } = {}) =>
      repo.listVouchers(companyId, { limit: opts.limit ?? 100, branchId, types: ["receipt", "payment", "transfer", "expense"], ...(opts.q ? { q: opts.q } : {}) }),
    /** One voucher that has no customer, supplier or employee, for its paper (T009); null = none the member reads. */
    voucher: (companyId: string, id: string) => repo.voucher(companyId, id),
    /**
     * «آخر العمليات» of the merchant: posted and cancelled expenses only. A draft left by a failed post was never booked,
     * so it must not read «دفعت مصروف ...».
     */
    recentExpenses: (companyId: string, branchId?: string | null, limit = 10): Promise<VoucherRow[]> =>
      repo.listVouchers(companyId, { limit, branchId, types: ["expense"], statuses: ["posted", "cancelled"] }),
    listFiscalYears: (companyId: string) => repo.listFiscalYears(companyId),
    hasOpeningEntries: (companyId: string, from: string, to: string) => repo.hasOpeningEntries(companyId, from, to),
    listOpeningImportBatches: (companyId: string) => repo.listOpeningImportBatches(companyId),
    /**
     * Task CC: whether the opening tools are closed to this caller because the company's opening data holds stock cost the caller
     * may not see. Read with the existing opening_balances_validate and no rows: its cost guard answers before any row work
     * (INSUFFICIENT_PERMISSION, detail.code cost_restricted); for everyone else the empty list is a plain VALIDATION_FAILED.
     */
    async openingToolsRestricted(companyId: string): Promise<boolean> {
      const res = await repo.openingBalancesValidate(companyId, []);
      return !res.ok && res.code === "INSUFFICIENT_PERMISSION" && (res.detail as { code?: string } | undefined)?.code === "cost_restricted";
    },
    /** T002D: the reads the opening page does on load (import rows the caller may see, fiscal years), for the undo dialog. */
    async openingState(i: OpeningStateInput): Res {
      const [batches, years] = await Promise.all([repo.listOpeningImportBatches(i.companyId), repo.listFiscalYears(i.companyId)]);
      return ok({ batches, years: years.map((y) => ({ id: y.id, startDate: y.startDate, endDate: y.endDate })) } as unknown as Json);
    },
    listTaxes: (companyId: string) => repo.listTaxes(companyId),
    listMappings: (companyId: string) => repo.listMappings(companyId),
    setMapping: (i: MappingInput): Res => repo.accountMappingSet(i.companyId, i.key, i.accountId, i.branchId),

    async currentRate(companyId: string, now = Date.now()): Promise<RateInfo | null> {
      const r = await repo.latestRate(companyId);
      if (!r) return null;
      return { currency: "USD", rate: r.rate, effectiveAt: r.effectiveAt, stale: now - Date.parse(r.effectiveAt) > STALE_MS };
    },

    report: (kind: ReportKind, companyId: string, filters: ReportFilters): Res =>
      repo[REPORT_RPC[kind]](companyId, toRpcFilters(filters)),

    /** Revenue, expense and profit of several periods in one read: the income statement's own figures (report_income_ranges). */
    incomeRanges: (companyId: string, ranges: { from: string; to: string }[], branchIds?: string[]): Promise<ActionResult<{ ranges: IncomeRange[] }>> =>
      repo.reportIncomeRanges(companyId, { ranges, ...(branchIds?.length ? { branch_ids: branchIds } : {}) }) as Promise<ActionResult<never>>,

    /**
     * The whole general ledger of the filters for export: pages of `pageSize` lines followed through `next` until it is
     * null, stopping at `cap` lines (truncated = more lines exist than were returned). Totals and opening come from the
     * RPC (they always cover the whole range); rows are the concatenated pages.
     */
    async ledgerAll(
      companyId: string,
      filters: ReportFilters,
      opts: { pageSize?: number; cap?: number } = {},
    ): Promise<ActionResult<{ report: LedgerReport; truncated: boolean }>> {
      const pageSize = opts.pageSize ?? LEDGER_PAGE;
      const cap = opts.cap ?? LEDGER_EXPORT_CAP;
      const rows: LedgerReport["rows"] = [];
      let first: LedgerReport | null = null;
      let last: LedgerReport | null = null;
      let after: ReportFilters["after"] = undefined;
      for (;;) {
        const res = await repo.reportGeneralLedger(companyId, toRpcFilters({ ...filters, limit: pageSize, after }));
        if (!res.ok) return res;
        const page = res.data as unknown as LedgerReport;
        first ??= page;
        last = page;
        rows.push(...(page.rows ?? []));
        if (!page.next) break;
        if (rows.length >= cap) break;
        after = page.next;
      }
      const truncated = rows.length > cap || (rows.length >= cap && !!last?.next);
      return ok({
        report: { ...first!, rows: rows.slice(0, cap), next: null, closing_balance: last!.closing_balance },
        truncated,
      });
    },

    // ---------------------------------------------------------------- chart of accounts
    createAccount: async (i: CreateAccountInput): Res =>
      nameKept(await repo.accountUpsert(i.companyId, {
        ...withRequest(i),
        parent_id: i.parentId,
        code: i.code,
        name_ar: i.nameAr,
        name_en: i.nameEn ?? null,
        type: i.type,
        is_group: i.isGroup,
        normal_balance: i.normalBalance,
      }), (id) => repo.recordedAs("accounts", i.companyId, id), i.code, { unique: true }),
    renameAccount: (i: RenameAccountInput): Res =>
      repo.accountUpsert(i.companyId, { id: i.id, name_ar: i.nameAr, name_en: i.nameEn ?? null }),
    /** T013 PR 4a: an account of import expenses, by its usual way of sharing; null: no longer one */
    setImportAccount: (i: ImportAccountInput): Res => repo.importAccountSet(i.companyId, i.accountId, i.basis),
    deactivateAccount: (i: DeactivateAccountInput): Res => repo.accountDeactivate(i.companyId, i.accountId),

    // ---------------------------------------------------------------- rates
    setExchangeRate: (i: SetExchangeRateInput): Res => repo.exchangeRateSet(i.companyId, i.currency, Number(i.rate)),

    // ---------------------------------------------------------------- journals
    saveJournal: (i: JournalInput): Res => saveAndPost(journalDocument(repo, i), null),

    /**
     * Saves the draft, then posts it. A failed post keeps the draft (its id is returned in detail.draftId). After a lost answer (T002D) the
     * entry the first press saved is the one that is completed and posted; posted already, it is a success only with the same content.
     */
    postJournal: (i: JournalInput): Res => saveAndPost(journalDocument(repo, i), (id) => repo.journalPost(i.companyId, id, i.cashConfirm)),

    reverseJournal: (i: ReverseJournalInput): Res => repo.journalReverse(i.companyId, i.entryId, i.reason, i.cashConfirm),

    // ---------------------------------------------------------------- cash boxes and vouchers
    upsertCashAccount: async (i: CashAccountInput): Res =>
      nameKept(await repo.cashAccountUpsert(i.companyId, {
        ...withRequest(i),
        ...(i.id ? { id: i.id } : { kind: i.kind, branch_id: i.branchId ?? null, currency: i.currency ?? "SDG" }),
        name: i.name,
        name_en: i.nameEn ?? null,
        ...(i.isActive === undefined ? {} : { is_active: i.isActive }),
      }), (id) => repo.recordedAs("cash_accounts", i.companyId, id), i.name),

    async postVoucher(i: VoucherInput): Res {
      return saveAndPostVoucher(repo, i.companyId, {
        ...(i.id ? { id: i.id } : {}),
        ...(i.requestId ? { request_id: i.requestId } : {}),
        type: i.type,
        ...(i.voucherDate ? { voucher_date: i.voucherDate } : {}),
        cash_account_id: i.cashAccountId,
        ...(i.type === "transfer"
          ? { to_cash_account_id: i.toCashAccountId ?? null }
          : { counter_account_id: i.counterAccountId ?? null, ...(i.counterpartyName ? { counterparty_name: i.counterpartyName } : {}) }),
        amount: Number(i.amount),
        reference: i.reference || null,
        notes: i.notes || null,
      }, i.version, i.cashConfirm);
    },

    /** «دفعت مصروف»: an expense voucher, saved and posted in one step. */
    async postExpense(i: ExpenseInput): Res {
      return saveAndPostVoucher(repo, i.companyId, {
        ...(i.id ? { id: i.id } : {}),
        ...(i.requestId ? { request_id: i.requestId } : {}),
        type: "expense",
        cash_account_id: i.cashAccountId,
        category_account_id: i.categoryAccountId,
        amount: Number(i.amount),
        ...(i.counterpartyName ? { counterparty_name: i.counterpartyName } : {}),
        notes: i.notes || null,
      }, i.version, i.cashConfirm);
    },

    cancelVoucher: (i: CancelVoucherInput): Res => repo.voucherCancel(i.companyId, i.voucherId, i.reason, i.cashConfirm),

    // ---------------------------------------------------------------- periods
    closePeriod: (i: ClosePeriodInput): Res => repo.fiscalPeriodClose(i.companyId, i.periodId),
    reopenPeriod: (i: ReopenPeriodInput): Res => repo.fiscalPeriodReopen(i.companyId, i.periodId, i.reason),
    closeYear: (i: CloseYearInput): Res => repo.fiscalYearClose(i.companyId, i.yearId),

    // ---------------------------------------------------------------- taxes
    upsertTax: async (i: TaxInput): Res =>
      nameKept(await repo.taxUpsert(i.companyId, {
        ...withRequest(i),
        ...(i.id ? { id: i.id } : {}),
        name_ar: i.nameAr,
        rate: Number(i.rate),
        is_inclusive: i.isInclusive,
        account_out: i.accountOut,
        account_in: i.accountIn,
        ...(i.isActive === undefined ? {} : { is_active: i.isActive }),
        ...(i.kind === undefined ? {} : { kind: i.kind }),
      }), (id) => repo.recordedAs("taxes", i.companyId, id), i.nameAr),
    /** T7-A2: the one audited correction of a legacy 0% tax's kind (no amount changes). */
    correctTaxKind: (i: TaxKindCorrectInput): Res => repo.taxKindCorrect(i.companyId, i.taxId, i.kind, i.reason),

    // ---------------------------------------------------------------- opening balances
    validateOpening: (i: OpeningInput): Res => repo.openingBalancesValidate(i.companyId, openingRows(i)),
    applyOpening: (i: OpeningInput): Res => repo.openingBalancesApply(i.companyId, openingRows(i)),
    undoOpening: (i: UndoOpeningInput): Res => repo.openingBalancesUndo(i.companyId, i.reason),
  };
}

function journalPayload(i: JournalInput): Json {
  return {
    ...(i.id ? { id: i.id } : {}),
    ...(i.requestId ? { request_id: i.requestId } : {}),
    branch_id: i.branchId,
    entry_date: i.entryDate,
    description: i.description || null,
    lines: i.lines.map((l) => ({
      account_id: l.accountId,
      ...(n(l.debit) ? { debit: n(l.debit)! } : {}),
      ...(n(l.credit) ? { credit: n(l.credit)! } : {}),
      ...(l.memo ? { memo: l.memo } : {}),
      ...(l.branchId ? { branch_id: l.branchId } : {}),
    })),
  };
}

/** The batch form of opening_balances_validate / _apply (one batch of one import). */
function openingRows(i: OpeningInput): Json {
  return {
    import_id: i.importId,
    batch_no: i.batchNo,
    batch_count: i.batchCount,
    rows: i.rows.map((r) => ({
      account_code: r.accountCode,
      ...(r.branch ? { branch: r.branch } : {}),
      ...(n(r.debit) ? { debit: n(r.debit)! } : {}),
      ...(n(r.credit) ? { credit: n(r.credit)! } : {}),
    })),
  };
}

/** The request id of a create; an edit is keyed by its id. */
const withRequest = (i: { id?: string; requestId?: string }) => (i.requestId && !i.id ? { request_id: i.requestId } : {});

type Document = Parameters<typeof saveOneDraft>[0];

/** One document per form: its draft saved (saveOneDraft), then posted; `post` null = the draft alone. */
async function saveAndPost(doc: Document, post: ((id: string) => Res) | null): Res {
  const replay = (was: Stored) => ok({ id: was.id, number: was.number, status: "posted", replayed: true });
  const one = await saveOneDraft(doc);
  if ("refused" in one) return one.refused;
  if ("posted" in one) return replay(one.posted);
  if (!post) return ok(one.saved);
  const id = idOf(one.saved)!;
  const posted = await post(id);
  if (posted.ok || posted.code !== "DOCUMENT_NOT_DRAFT") return withDraft(posted, id, savedVersion(one.saved));
  // another press won the race, or another member posted or cancelled it
  const done = await alreadyDone(id, doc.stored, posted);
  return "posted" in done ? replay(done.posted) : recordedIn(done.refused) ? done.refused : withDraft(done.refused, id, savedVersion(one.saved));
}

const same = (a: unknown, b: string | null | undefined) => String(a ?? "").trim() === (b ?? "").trim();

/** The voucher the form sends IS the stored one. The date counts when the form has one (an expense has none). */
export function sameVoucher(p: Record<string, Json>, v: StoredVoucher): boolean {
  return same(p.type, v.type) && Number(p.amount) === v.amount && same(p.cash_account_id, v.cashAccountId) && same(p.to_cash_account_id, v.toCashAccountId)
    && same(p.counter_account_id ?? p.category_account_id, v.counterAccountId) && (p.voucher_date === undefined || same(p.voucher_date, v.voucherDate))
    && same(p.reference, v.reference) && same(p.notes, v.notes) && same(p.counterparty_name, v.counterpartyName);
}

/** The entry the form sends IS the stored one: its lines first, then only what the posting adds itself (rounding, between branches). */
export function sameJournal(i: JournalInput, e: StoredJournal): boolean {
  const sent = i.lines.map((l) => ({ ...l, d: n(l.debit) ?? 0, c: n(l.credit) ?? 0 }));
  return same(i.branchId, e.branchId) && same(i.entryDate, e.entryDate) && same(i.description, e.description) && e.lines.length >= sent.length
    && sent.every((l, k) => {
      const s = e.lines[k];
      return same(l.accountId, s.accountId) && l.d > 0 === s.debit && (l.d > 0 ? l.d : l.c) === s.amount && same(l.memo, s.memo) && same(l.branchId ?? i.branchId, s.branchId);
    })
    && e.lines.slice(sent.length).every((l) => l.engine);
}

function journalDocument(repo: AccountingRepo, i: JournalInput): Document {
  return {
    draftId: i.id, version: i.version,
    save: (id, version) => repo.journalSaveDraft(i.companyId, { ...(journalPayload(i) as Record<string, Json>), ...onDraft(id, version) }),
    byRequest: () => repo.recordedUnder("journal_entries", i.companyId, i.requestId ?? ""),
    stored: async (id) => {
      const e = await repo.storedJournal(i.companyId, id);
      return e && { id, number: e.number, status: e.status, mine: e.mine, same: sameJournal(i, e) };
    },
    draft: (id) => repo.draftNow("journal_entries", i.companyId, id),
  };
}

function saveAndPostVoucher(repo: AccountingRepo, companyId: string, payload: Record<string, Json>, version: string | undefined, confirm: CashConfirm | undefined): Res {
  return saveAndPost({
    draftId: payload.id as string | undefined, version,
    save: (id, v) => repo.voucherSaveDraft(companyId, { ...payload, ...onDraft(id, v) }),
    byRequest: () => repo.recordedUnder("vouchers", companyId, String(payload.request_id ?? "")),
    stored: async (id) => {
      const v = await repo.storedVoucher(companyId, id);
      return v && { id, number: v.number, status: v.status, mine: v.mine, same: sameVoucher(payload, v) };
    },
    draft: (id) => repo.draftNow("vouchers", companyId, id),
  }, (id) => repo.voucherPost(companyId, id, confirm));
}

/** A report as a flat table for export: column keys (labels are the caller's) and rows of plain cells. */
export type ReportTable = { columns: string[]; rows: (string | number)[][] };

const name = (r: { name_ar: string; name_en?: string | null }, locale: string) =>
  locale === "en" && r.name_en ? r.name_en : r.name_ar;

/** Shapes a report payload (Task 7 result shapes) into rows for CSV export. Figures are passed through unchanged. */
/** labels.payrollAggregated: the translated label of the ledger's aggregated payroll / advances line (T005 8b; default: the server's description). */
export function reportTable(kind: ReportKind, data: unknown, locale: string, labels: { payrollAggregated?: string } = {}): ReportTable {
  const d = data as Record<string, unknown> & { rows?: Record<string, unknown>[] };
  const rows = d?.rows ?? [];
  const nm = (r: Record<string, unknown>) => name(r as { name_ar: string; name_en?: string | null }, locale);
  switch (kind) {
    case "trial-balance":
      return {
        columns: ["code", "account", "opening", "debit", "credit", "closingDebit", "closingCredit"],
        rows: rows.map((r) => [String(r.code), nm(r), num(r.opening), num(r.debit), num(r.credit), num(r.closing_debit), num(r.closing_credit)]),
      };
    case "income-statement":
    case "balance-sheet":
      return { columns: ["code", "account", "balance"], rows: rows.map((r) => [String(r.code), nm(r), num(r.balance)]) };
    case "general-ledger":
      return {
        columns: ["date", "number", "description", "debit", "credit", "balance"],
        rows: rows.map((r) => [String(r.entry_date), String(r.number ?? ""),
          String(r.aggregated ? labels.payrollAggregated ?? r.description ?? "" : r.memo ?? r.description ?? ""), num(r.debit), num(r.credit), num(r.balance)]),
      };
    case "cash-movement":
      return {
        columns: ["code", "box", "branch", "opening", "in", "out", "closing"],
        rows: rows.map((r) => [String(r.code), String(r.name), String(r.branch_name ?? ""), num(r.opening), num(r.in), num(r.out), num(r.closing)]),
      };
    case "tax":
      return {
        columns: ["code", "account", "kind", "debit", "credit", "net"],
        rows: rows.map((r) => [String(r.code), nm(r), String(r.kind), num(r.debit), num(r.credit), num(r.net)]),
      };
    case "fx":
      return {
        columns: ["code", "account", "debit", "credit", "amount"],
        rows: rows.map((r) => [String(r.code), nm(r), num(r.debit), num(r.credit), num(r.amount)]),
      };
    case "interbranch":
      // balance = debit - credit: «له على» (owed to the branch) in the debit column, «عليه لـ» in the credit column.
      return {
        columns: ["branch", "counterparty", "owedBy", "owedTo"],
        rows: rows.map((r) => {
          // decimal.js on the balance's own text: no float arithmetic on amounts
          const b = new Decimal(String(r.balance ?? 0));
          return [String(r.branch_name), String(r.counterparty_name), b.gt(0) ? b.toFixed() : "", b.lt(0) ? b.neg().toFixed() : ""];
        }),
      };
  }
}

const num = (v: unknown): number | string => (typeof v === "number" ? v : v == null ? "" : String(v));

/**
 * RFC 4180 CSV with a UTF-8 BOM so Excel opens Arabic text correctly: the one builder of the app (src/lib/export/csv.ts, T007 Task 13).
 * Text cells starting with = + - @ tab or carriage return are prefixed with ' so a spreadsheet never reads them as a formula.
 */
export const toCsv = (header: string[], rows: (string | number)[][]): string => csvText(header, rows);

export type AccountingService = ReturnType<typeof makeAccountingService>;

export const accountingService = makeAccountingService(accountingRepo);

