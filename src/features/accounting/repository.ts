import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import Decimal from "decimal.js";
import { leaveIfClosed, readFailed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { draftNow, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { fail, ok, toActionError } from "@/lib/actions/result";
import { checkedPost } from "@/lib/actions/negative-cash";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type {
  AccountRow,
  AccountType,
  CashAccountRow,
  Currency,
  FiscalYearRow,
  MappingRow,
  JournalDetail,
  JournalListRow,
  JournalStatus,
  Side,
  TaxRow,
  VoucherDetail,
  VoucherRow,
  VoucherStatus,
  VoucherType, StoredJournal, StoredVoucher,
} from "@/types/accounting";
import { toTaxKind } from "@/types/accounting";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/**
 * Runs one RPC with the user's session client (RLS and in-RPC authorization apply). Warnings the RPC returns inside
 * its payload (`warnings: [{code, ...}]`, e.g. RATE_STALE, OPENING_NOT_ZERO) are lifted into the ActionResult.
 */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    // Never log arguments or details: they can hold amounts and names.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string")
        .map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

const num = (v: number | string | null | undefined): string => (v === null || v === undefined ? "0" : String(v));

/** One function per accounting RPC (TRD 03 §4, §10-11) and per read, same name in camelCase. */
const VOUCHER_ROW = "id,number,type,status,voucher_date,branch_id,cash_account_id,to_cash_account_id,counter_account_id,currency,amount,notes,posted_at,created_at,counterparty_name,party_type" as const;
type VoucherDb = Pick<Database["public"]["Tables"]["vouchers"]["Row"], "id" | "number" | "type" | "status" | "voucher_date" | "branch_id" | "cash_account_id" | "to_cash_account_id"
  | "counter_account_id" | "currency" | "amount" | "notes" | "posted_at" | "created_at" | "counterparty_name" | "party_type">;
const voucherRow = (v: VoucherDb): VoucherRow => ({
  id: v.id,
  number: v.number,
  type: v.type as VoucherType,
  status: v.status as VoucherStatus,
  voucherDate: v.voucher_date,
  branchId: v.branch_id,
  cashAccountId: v.cash_account_id,
  toCashAccountId: v.to_cash_account_id,
  counterAccountId: v.counter_account_id,
  counterpartyName: v.counterparty_name ?? null,
  hasParty: !!v.party_type,
  currency: v.currency as Currency,
  amount: num(v.amount),
  notes: v.notes,
  postedAt: v.posted_at,
  createdAt: v.created_at,
});

export const accountingRepo = {
  recordedUnder,
  recordedAs,
  draftNow,
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------------ RPCs (writes)
  accountUpsert: (companyId: string, account: Json) =>
    call((db) => db.rpc("account_upsert", { p_company_id: companyId, p_account: account })),
  importAccountSet: (companyId: string, accountId: string, basis: string | null) =>
    call((db) => db.rpc("import_account_set", { p_company_id: companyId, p_account_id: accountId, p_basis: basis as string })),
  accountDeactivate: (companyId: string, accountId: string) =>
    call((db) => db.rpc("account_deactivate", { p_company_id: companyId, p_account_id: accountId })),
  exchangeRateSet: (companyId: string, currency: string, rate: number) =>
    call((db) => db.rpc("exchange_rate_set", { p_company_id: companyId, p_currency: currency, p_rate: rate })),
  journalSaveDraft: (companyId: string, entry: Json) =>
    call((db) => db.rpc("journal_save_draft", { p_company_id: companyId, p_entry: entry })),
  // what may take a cash box or a bank account below zero goes through cash_checked_post: the function named, as it is, and the question
  journalPost: (companyId: string, entryId: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "journal_post", { entry_id: entryId }, confirm))),
  journalReverse: (companyId: string, entryId: string, reason: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "journal_reverse", { entry_id: entryId, reason }, confirm))),
  cashAccountUpsert: (companyId: string, cashAccount: Json) =>
    call((db) => db.rpc("cash_account_upsert", { p_company_id: companyId, p_cash_account: cashAccount })),
  voucherSaveDraft: (companyId: string, voucher: Json) =>
    call((db) => db.rpc("voucher_save_draft", { p_company_id: companyId, p_voucher: voucher })),
  voucherPost: (companyId: string, voucherId: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "voucher_post", { voucher_id: voucherId }, confirm))),
  voucherCancel: (companyId: string, voucherId: string, reason: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "voucher_cancel", { voucher_id: voucherId, reason }, confirm))),
  fiscalPeriodClose: (companyId: string, periodId: string) =>
    call((db) => db.rpc("fiscal_period_close", { p_company_id: companyId, p_period_id: periodId })),
  fiscalPeriodReopen: (companyId: string, periodId: string, reason: string) =>
    call((db) => db.rpc("fiscal_period_reopen", { p_company_id: companyId, p_period_id: periodId, p_reason: reason })),
  fiscalYearClose: (companyId: string, yearId: string) =>
    call((db) => db.rpc("fiscal_year_close", { p_company_id: companyId, p_year_id: yearId })),
  /** account_mapping_set (nav round N4 item 2): {id, key, branch_id, account_id}. */
  accountMappingSet: (companyId: string, key: string, accountId: string, branchId: string | null) =>
    call((db) => db.rpc("account_mapping_set", { p_company_id: companyId, p_key: key, p_account_id: accountId, p_branch_id: branchId ?? undefined })),
  taxUpsert: (companyId: string, tax: Json) =>
    call((db) => db.rpc("tax_upsert", { p_company_id: companyId, p_tax: tax })),
  /** tax_kind_correct (T7-A2): the one correction of a legacy 0% tax's kind; {id, kind, kind_corrected_at}. */
  taxKindCorrect: (companyId: string, taxId: string, kind: string, reason: string) =>
    call((db) => db.rpc("tax_kind_correct", { p_company_id: companyId, p_tax_id: taxId, p_kind: kind, p_reason: reason })),
  openingBalancesValidate: (companyId: string, rows: Json) =>
    call((db) => db.rpc("opening_balances_validate", { p_company_id: companyId, p_rows: rows })),
  openingBalancesApply: (companyId: string, rows: Json) =>
    call((db) => db.rpc("opening_balances_apply", { p_company_id: companyId, p_rows: rows })),
  openingBalancesUndo: (companyId: string, reason: string) =>
    call((db) => db.rpc("opening_balances_undo", { p_company_id: companyId, p_reason: reason })),

  // ------------------------------------------------------------------ report RPCs (reads)
  reportTrialBalance: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_trial_balance", { p_company_id: companyId, p_filters: filters })),
  reportIncomeStatement: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_income_statement", { p_company_id: companyId, p_filters: filters })),
  reportIncomeRanges: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_income_ranges", { p_company_id: companyId, p_filters: filters })),
  reportBalanceSheet: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_balance_sheet", { p_company_id: companyId, p_filters: filters })),
  reportGeneralLedger: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_general_ledger", { p_company_id: companyId, p_filters: filters })),
  reportCashMovement: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_cash_movement", { p_company_id: companyId, p_filters: filters })),
  reportTax: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_tax", { p_company_id: companyId, p_filters: filters })),
  reportFxDifferences: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_fx_differences", { p_company_id: companyId, p_filters: filters })),
  reportInterbranch: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_interbranch", { p_company_id: companyId, p_filters: filters })),

  // ------------------------------------------------------------------ table reads (RLS decides what is visible)
  async listAccounts(companyId: string): Promise<AccountRow[]> {
    const db = await createServerClient();
    const [accounts, boxes] = await Promise.all([
      db.from("accounts")
        .select("id,parent_id,code,name_ar,name_en,type,is_group,currency,normal_balance,system_key,is_control,is_active,import_basis")
        .eq("company_id", companyId).order("code"),
      db.from("cash_accounts").select("account_id").eq("company_id", companyId),
    ]);
    if (accounts.error) readFailed("accounts", accounts.error);
    if (boxes.error) readFailed("cash_accounts", boxes.error);
    const boxIds = new Set((boxes.data ?? []).map((b) => b.account_id));
    return (accounts.data ?? []).map((a) => ({
      id: a.id,
      parentId: a.parent_id,
      code: a.code,
      nameAr: a.name_ar,
      nameEn: a.name_en,
      type: a.type as AccountType,
      isGroup: a.is_group,
      currency: a.currency as Currency,
      normalBalance: a.normal_balance as Side,
      systemKey: a.system_key,
      isControl: a.is_control,
      isActive: a.is_active,
      importBasis: a.import_basis as AccountRow["importBasis"],
      isCashBox: boxIds.has(a.id),
    }));
  },

  /** The boxes the member can see; `branchId` only for the boxes' own page (a form's box may be of any of his branches). */
  async listCashAccounts(companyId: string, branchId?: string | null): Promise<CashAccountRow[]> {
    const db = await createServerClient();
    let q = db.from("cash_accounts").select("id,account_id,branch_id,kind,name,currency,is_active,accounts(code)").eq("company_id", companyId);
    if (branchId) q = q.eq("branch_id", branchId);
    const { data, error } = await q.order("created_at");
    if (error) readFailed("cash_accounts", error);
    return (data ?? []).map((c) => ({
      id: c.id,
      accountId: c.account_id,
      branchId: c.branch_id,
      kind: c.kind as "cash" | "bank",
      name: c.name,
      currency: c.currency as Currency,
      isActive: c.is_active,
      code: (c.accounts as { code?: string } | null)?.code ?? null,
    }));
  },

  /** The latest USD rate, or null when none was ever entered. */
  async latestRate(companyId: string): Promise<{ rate: string; effectiveAt: string } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("exchange_rates").select("rate,effective_at")
      .eq("company_id", companyId).eq("currency", "USD")
      .order("effective_at", { ascending: false }).limit(1).maybeSingle();
    if (error) readFailed("exchange_rates", error);
    return data ? { rate: num(data.rate), effectiveAt: data.effective_at } : null;
  },

  /** The entries of a branch (its own and those with a line on it), or of every branch he covers; the RPC applies the table's own rules (journal_list). */
  async listJournals(companyId: string, opts: { limit: number; branchId?: string | null }): Promise<JournalListRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.rpc("journal_list", { p_company_id: companyId, p_filters: { limit: opts.limit, ...(opts.branchId ? { branch_id: opts.branchId } : {}) } });
    if (error) readFailed("journal_list", error);
    const { rows } = data as { rows: { id: string; number: string | null; entry_date: string; status: string; source_type: string; description: string | null; branch_id: string; total: number | string | null }[] };
    return rows.map((e) => ({
      id: e.id,
      number: e.number,
      entryDate: e.entry_date,
      status: e.status as JournalStatus,
      sourceType: e.source_type,
      description: e.description,
      branchId: e.branch_id,
      total: e.total === null ? null : new Decimal(String(e.total)).toFixed(2),
    }));
  },

  async getJournal(companyId: string, id: string): Promise<JournalDetail | null> {
    const db = await createServerClient();
    const { data: e, error } = await db.from("journal_entries")
      .select("id,number,entry_date,status,source_type,source_id,description,branch_id,reversal_of,draft_lines,updated_at")
      .eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("journal_entries", error);
    if (!e) return null;
    let lines: JournalDetail["lines"];
    if (e.status === "draft") {
      const raw = Array.isArray(e.draft_lines) ? (e.draft_lines as Record<string, unknown>[]) : [];
      lines = raw.map((l) => ({
        accountId: String(l.account_id ?? ""),
        branchId: typeof l.branch_id === "string" ? l.branch_id : null,
        debit: l.debit === undefined || l.debit === null ? "" : String(l.debit),
        credit: l.credit === undefined || l.credit === null ? "" : String(l.credit),
        currency: (l.currency as Currency | undefined) ?? null,
        memo: typeof l.memo === "string" ? l.memo : null,
      }));
    } else {
      const res = await db.from("journal_lines")
        .select("account_id,branch_id,counterparty_branch_id,debit,credit,currency,amount_currency,memo,line_no")
        .eq("company_id", companyId).eq("entry_id", id).order("line_no");
      if (res.error) readFailed("journal_lines", res.error);
      lines = (res.data ?? []).map((l) => ({
        accountId: l.account_id,
        branchId: l.branch_id,
        counterpartyBranchId: l.counterparty_branch_id,
        debit: Number(l.debit) > 0 ? num(l.debit) : "",
        credit: Number(l.credit) > 0 ? num(l.credit) : "",
        currency: l.currency as Currency,
        memo: l.memo,
      }));
    }
    // which branches its lines can have (journal-branches.ts): a reversal's as its original's, a payroll run's as the run's
    let origin = { type: e.source_type, source: e.source_id };
    if (e.reversal_of) {
      const o = await db.from("journal_entries").select("source_type,source_id").eq("company_id", companyId).eq("id", e.reversal_of).maybeSingle();
      if (o.error) readFailed("journal_entries", o.error);
      origin = { type: o.data?.source_type ?? "", source: o.data?.source_id ?? "" };
    }
    let runBranchId: string | null = null;
    if (origin.type === "payroll_run") {
      const run = await db.from("payroll_runs").select("branch_id").eq("company_id", companyId).eq("id", origin.source).maybeSingle();
      if (run.error) readFailed("payroll_runs", run.error);
      runBranchId = run.data?.branch_id ?? null;
    }
    return {
      id: e.id,
      number: e.number,
      entryDate: e.entry_date,
      status: e.status as JournalStatus,
      sourceType: e.source_type,
      description: e.description,
      branchId: e.branch_id,
      reversalOf: e.reversal_of,
      reversedType: e.reversal_of ? origin.type || null : null,
      runBranchId,
      updatedAt: e.updated_at,
      lines,
    };
  },

  /** Active (not undone) rows of opening_import_batches (RLS: accounting.opening): one per applied batch. */
  async listOpeningImportBatches(companyId: string): Promise<{ importId: string; fiscalYearId: string; batchCount: number }[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("opening_import_batches").select("import_id,fiscal_year_id,batch_count")
      .eq("company_id", companyId).is("undone_at", null);
    if (error) readFailed("opening_import_batches", error);
    return (data ?? []).map((r) => ({ importId: r.import_id, fiscalYearId: r.fiscal_year_id, batchCount: r.batch_count }));
  },

  /** Whether posted opening entries exist dated from..to (the current fiscal year): the owner's undo is offered then. */
  async hasOpeningEntries(companyId: string, from: string, to: string): Promise<boolean> {
    const db = await createServerClient();
    const { count, error } = await db.from("journal_entries").select("id", { count: "exact", head: true })
      .eq("company_id", companyId).eq("source_type", "opening").eq("status", "posted")
      .gte("entry_date", from).lte("entry_date", to);
    if (error) readFailed("journal_entries", error);
    return (count ?? 0) > 0;
  },

  /** A manual entry as it is stored, to compare with what a form sends again after a lost answer. */
  async storedJournal(companyId: string, entryId: string): Promise<StoredJournal | null> {
    const db = await createServerClient();
    const [me, entry, lines] = await Promise.all([
      accountingRepo.currentUserId(),
      db.from("journal_entries").select("status,number,posted_by,branch_id,entry_date,description").eq("company_id", companyId).eq("id", entryId).maybeSingle(),
      db.from("journal_lines").select("account_id,debit,amount_currency,memo,branch_id,counterparty_branch_id").eq("company_id", companyId).eq("entry_id", entryId).order("line_no"),
    ]);
    if (entry.error) readFailed("journal_entries", entry.error);
    if (lines.error) readFailed("journal_lines", lines.error);
    if (!entry.data) return null;
    const rounding = await db.from("accounts").select("id").eq("company_id", companyId).eq("system_key", "rounding");
    if (rounding.error) readFailed("accounts", rounding.error);
    const e = entry.data;
    return {
      status: e.status, number: e.number, mine: !!me && e.posted_by === me, branchId: e.branch_id, entryDate: e.entry_date, description: e.description,
      lines: (lines.data ?? []).map((l) => ({ accountId: l.account_id, debit: Number(l.debit) > 0, amount: Number(l.amount_currency), memo: l.memo, branchId: l.branch_id,
        engine: l.counterparty_branch_id !== null || (rounding.data ?? []).some((r) => r.id === l.account_id) })),
    };
  },

  /** A voucher as it is stored, for the same comparison. */
  async storedVoucher(companyId: string, voucherId: string): Promise<StoredVoucher | null> {
    const db = await createServerClient();
    const [me, { data: v, error }] = await Promise.all([
      accountingRepo.currentUserId(),
      db.from("vouchers").select("status,number,posted_by,type,voucher_date,cash_account_id,to_cash_account_id,counter_account_id,amount,reference,notes,counterparty_name").eq("company_id", companyId).eq("id", voucherId).maybeSingle(),
    ]);
    if (error) readFailed("vouchers", error);
    return v && { status: v.status, number: v.number, mine: !!me && v.posted_by === me, type: v.type, voucherDate: v.voucher_date, cashAccountId: v.cash_account_id,
      toCashAccountId: v.to_cash_account_id, counterAccountId: v.counter_account_id, amount: Number(v.amount), reference: v.reference, notes: v.notes, counterpartyName: v.counterparty_name };
  },

  /** A voucher that settles no party's account, for its page and paper (T009): one of a customer, a supplier or an employee has its own page. */
  async voucher(companyId: string, id: string): Promise<VoucherDetail | null> {
    const db = await createServerClient();
    const { data: v, error } = await db.from("vouchers").select(`${VOUCHER_ROW},reference,exchange_rate,cancel_reason,seller_snapshot,journal_entry_id`)
      .eq("company_id", companyId).eq("id", id).is("party_type", null).maybeSingle();
    if (error) readFailed("voucher", error);
    if (!v) return null;
    const boxes = await db.from("cash_accounts").select("id,name").eq("company_id", companyId).in("id", [v.cash_account_id, v.to_cash_account_id].filter((x): x is string => !!x));
    if (boxes.error) readFailed("cash_accounts", boxes.error);
    const box = (of: string | null) => (boxes.data ?? []).find((b) => b.id === of)?.name ?? null;
    return {
      ...voucherRow(v), reference: v.reference, exchangeRate: v.exchange_rate === null ? null : Number(v.exchange_rate), cancelReason: v.cancel_reason,
      boxName: box(v.cash_account_id), toBoxName: box(v.to_cash_account_id), sellerSnapshot: v.seller_snapshot, entryId: v.journal_entry_id,
    };
  },

  async listVouchers(
    companyId: string,
    opts: { limit: number; types?: VoucherType[]; statuses?: VoucherStatus[]; branchId?: string | null; q?: string },
  ): Promise<VoucherRow[]> {
    const db = await createServerClient();
    let q = db.from("vouchers")
      .select(VOUCHER_ROW)
      .eq("company_id", companyId);
    if (opts.types?.length) q = q.in("type", opts.types);
    if (opts.statuses?.length) q = q.in("status", opts.statuses);
    if (opts.branchId) {
      // a transfer is of the paying box's branch (branch_id) and of the receiving one's: only a list with transfers asks for the boxes
      const boxes = opts.types && !opts.types.includes("transfer") ? { data: [], error: null }
        : await db.from("cash_accounts").select("id").eq("company_id", companyId).eq("branch_id", opts.branchId);
      if (boxes.error) readFailed("cash_accounts", boxes.error);
      const into = (boxes.data ?? []).map((b) => b.id);
      q = into.length ? q.or(`branch_id.eq.${opts.branchId},to_cash_account_id.in.(${into.join(",")})`) : q.eq("branch_id", opts.branchId);
    }
    const term = opts.q?.trim().replace(/[%_,()"\\*]/g, " ").trim();
    // a second or(): both must hold (the branch, and the words)
    if (term) q = q.or(["number", "counterparty_name", "reference", "notes"].map((c) => `${c}.ilike.%${term}%`).join(","));
    const { data, error } = await q.order("created_at", { ascending: false }).limit(opts.limit);
    if (error) readFailed("vouchers", error);
    return (data ?? []).map(voucherRow);
  },

  async listFiscalYears(companyId: string): Promise<FiscalYearRow[]> {
    const db = await createServerClient();
    const [years, periods] = await Promise.all([
      db.from("fiscal_years").select("id,start_date,end_date,status").eq("company_id", companyId)
        .order("start_date", { ascending: false }),
      db.from("fiscal_periods").select("id,fiscal_year_id,start_date,end_date,status,closed_at").eq("company_id", companyId)
        .order("start_date"),
    ]);
    if (years.error) readFailed("fiscal_years", years.error);
    if (periods.error) readFailed("fiscal_periods", periods.error);
    return (years.data ?? []).map((y) => ({
      id: y.id,
      startDate: y.start_date,
      endDate: y.end_date,
      status: y.status as "open" | "closed",
      periods: (periods.data ?? []).filter((p) => p.fiscal_year_id === y.id).map((p) => ({
        id: p.id,
        yearId: p.fiscal_year_id,
        startDate: p.start_date,
        endDate: p.end_date,
        status: p.status as "open" | "closed",
        closedAt: p.closed_at,
      })),
    }));
  },

  /** Which account each system key uses: the company default (branchId null) and the branch overrides the reader may see (RLS: branch scope). */
  async listMappings(companyId: string): Promise<MappingRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("account_mappings").select("key,branch_id,account_id").eq("company_id", companyId).order("key");
    if (error) readFailed("account_mappings", error);
    return (data ?? []).map((m) => ({ key: m.key, branchId: m.branch_id, accountId: m.account_id }));
  },

  async listTaxes(companyId: string): Promise<TaxRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("taxes")
      .select("id,name_ar,rate,is_inclusive,account_out,account_in,is_active,kind,kind_corrected_at").eq("company_id", companyId).order("created_at");
    if (error) readFailed("taxes", error);
    return (data ?? []).map((t) => ({
      id: t.id,
      nameAr: t.name_ar,
      rate: num(t.rate),
      isInclusive: t.is_inclusive,
      accountOut: t.account_out,
      accountIn: t.account_in,
      isActive: t.is_active,
      kind: toTaxKind(t.kind),
      kindCorrectedAt: t.kind_corrected_at,
    }));
  },
};

export type AccountingRepo = typeof accountingRepo;
