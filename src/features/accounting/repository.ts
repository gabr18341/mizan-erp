import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import Decimal from "decimal.js";
import { createServerClient } from "@/lib/supabase/server";
import { draftNow, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { fail, ok, toActionError } from "@/lib/actions/result";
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

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

const num = (v: number | string | null | undefined): string => (v === null || v === undefined ? "0" : String(v));

/**
 * The latest entries whose header is another branch's but which have a line in `branchId` (a draft: a line typed for it), at most `limit`:
 * the latest `limit` of the branch are among them and its own. One filter on the entries would probe the lines of every entry of the
 * company; the branch's latest lines are read instead (journal_lines_branch_date_idx) until they cover `limit` entries, whole days only
 * (inside a day the entries' own order decides, not the lines'). The inter-branch pair is not enough: an entry that balances inside each
 * branch has none.
 */
async function entriesTouching(db: Awaited<ReturnType<typeof createServerClient>>, companyId: string, branchId: string, limit: number): Promise<string[]> {
  const typing = Promise.resolve(db.from("journal_entries").select("id").eq("company_id", companyId).eq("status", "draft").neq("branch_id", branchId)
    .contains("draft_lines", JSON.stringify([{ branch_id: branchId }])).order("entry_date", { ascending: false }).order("created_at", { ascending: false }).limit(limit)); // read beside the lines
  const seen = new Map<string, { id: string; date: string; at: string; own: boolean }>();
  const PAGE = 1000;
  for (let page = 0; page < 20; page++) {
    const { data, error } = await db.from("journal_lines").select("entry_id,entry_date,journal_entries!inner(branch_id,created_at)").eq("company_id", companyId).eq("branch_id", branchId)
      .order("entry_date", { ascending: false }).order("entry_id").order("line_no").range(page * PAGE, page * PAGE + PAGE - 1);
    if (error) readFailed("journal_lines", error);
    const rows = data ?? [];
    for (const l of rows) {
      const e = l.journal_entries as { branch_id: string; created_at: string };
      seen.set(l.entry_id, { id: l.entry_id, date: l.entry_date, at: e.created_at, own: e.branch_id === branchId });
    }
    const last = rows.at(-1)?.entry_date;
    if (rows.length < PAGE || [...seen.values()].filter((e) => e.date !== last).length >= limit) break;
  }
  const latest = [...seen.values()].sort((a, b) => (a.date !== b.date ? (a.date < b.date ? 1 : -1) : a.at < b.at ? 1 : a.at > b.at ? -1 : 0)).slice(0, limit);
  const typed = await typing;
  if (typed.error) readFailed("journal_entries", typed.error);
  return [...latest.filter((e) => !e.own).map((e) => e.id), ...(typed.data ?? []).map((d) => d.id)];
}

/** One function per accounting RPC (TRD 03 §4, §10-11) and per read, same name in camelCase. */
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
  accountDeactivate: (companyId: string, accountId: string) =>
    call((db) => db.rpc("account_deactivate", { p_company_id: companyId, p_account_id: accountId })),
  exchangeRateSet: (companyId: string, currency: string, rate: number) =>
    call((db) => db.rpc("exchange_rate_set", { p_company_id: companyId, p_currency: currency, p_rate: rate })),
  journalSaveDraft: (companyId: string, entry: Json) =>
    call((db) => db.rpc("journal_save_draft", { p_company_id: companyId, p_entry: entry })),
  journalPost: (companyId: string, entryId: string) =>
    call((db) => db.rpc("journal_post", { p_company_id: companyId, p_entry_id: entryId })),
  journalReverse: (companyId: string, entryId: string, reason: string) =>
    call((db) => db.rpc("journal_reverse", { p_company_id: companyId, p_entry_id: entryId, p_reason: reason })),
  cashAccountUpsert: (companyId: string, cashAccount: Json) =>
    call((db) => db.rpc("cash_account_upsert", { p_company_id: companyId, p_cash_account: cashAccount })),
  voucherSaveDraft: (companyId: string, voucher: Json) =>
    call((db) => db.rpc("voucher_save_draft", { p_company_id: companyId, p_voucher: voucher })),
  voucherPost: (companyId: string, voucherId: string) =>
    call((db) => db.rpc("voucher_post", { p_company_id: companyId, p_voucher_id: voucherId })),
  voucherCancel: (companyId: string, voucherId: string, reason: string) =>
    call((db) => db.rpc("voucher_cancel", { p_company_id: companyId, p_voucher_id: voucherId, p_reason: reason })),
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
        .select("id,parent_id,code,name_ar,name_en,type,is_group,currency,normal_balance,system_key,is_control,is_active")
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

  /** The latest entries. With a branch: those of its header, and those of another header with a line in it (shared by both branches). */
  async listJournals(companyId: string, opts: { limit: number; status?: JournalStatus; branchId?: string | null }): Promise<JournalListRow[]> {
    const db = await createServerClient();
    const shared = opts.branchId ? await entriesTouching(db, companyId, opts.branchId, opts.limit) : [];
    let q = db.from("journal_entries")
      .select("id,number,entry_date,status,source_type,description,branch_id,created_at")
      .eq("company_id", companyId);
    if (opts.status) q = q.eq("status", opts.status);
    if (opts.branchId) q = shared.length ? q.or(`branch_id.eq.${opts.branchId},id.in.(${shared.join(",")})`) : q.eq("branch_id", opts.branchId);
    const { data, error } = await q.order("entry_date", { ascending: false }).order("created_at", { ascending: false })
      .limit(opts.limit);
    if (error) readFailed("journal_entries", error);
    const ids = (data ?? []).filter((e) => e.status !== "draft").map((e) => e.id);
    const totals = new Map<string, Decimal>();
    if (ids.length) {
      // PostgREST returns at most max_rows (1000) rows per request, and 100 entries can hold far more lines: read the
      // lines page by page until a short page (bounded: an entry has at most 1000 lines, so 100 x 1000 / PAGE pages).
      const PAGE = 1000;
      const maxPages = Math.ceil((ids.length * 1000) / PAGE) + 1;
      for (let page = 0; page < maxPages; page++) {
        const lines = await db.from("journal_lines").select("entry_id,debit").eq("company_id", companyId).in("entry_id", ids)
          .order("entry_id").order("line_no").range(page * PAGE, page * PAGE + PAGE - 1);
        if (lines.error) readFailed("journal_lines", lines.error);
        const rows = lines.data ?? [];
        for (const l of rows) totals.set(l.entry_id, (totals.get(l.entry_id) ?? new Decimal(0)).plus(String(l.debit)));
        if (rows.length < PAGE) break;
      }
    }
    return (data ?? []).map((e) => ({
      id: e.id,
      number: e.number,
      entryDate: e.entry_date,
      status: e.status as JournalStatus,
      sourceType: e.source_type,
      description: e.description,
      branchId: e.branch_id,
      total: totals.get(e.id)?.toFixed(2) ?? null,
    }));
  },

  async getJournal(companyId: string, id: string): Promise<JournalDetail | null> {
    const db = await createServerClient();
    const { data: e, error } = await db.from("journal_entries")
      .select("id,number,entry_date,status,source_type,description,branch_id,reversal_of,draft_lines,updated_at")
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
    return {
      id: e.id,
      number: e.number,
      entryDate: e.entry_date,
      status: e.status as JournalStatus,
      sourceType: e.source_type,
      description: e.description,
      branchId: e.branch_id,
      reversalOf: e.reversal_of,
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
      db.from("vouchers").select("status,number,posted_by,type,voucher_date,cash_account_id,to_cash_account_id,counter_account_id,amount,reference,notes").eq("company_id", companyId).eq("id", voucherId).maybeSingle(),
    ]);
    if (error) readFailed("vouchers", error);
    return v && { status: v.status, number: v.number, mine: !!me && v.posted_by === me, type: v.type, voucherDate: v.voucher_date, cashAccountId: v.cash_account_id,
      toCashAccountId: v.to_cash_account_id, counterAccountId: v.counter_account_id, amount: Number(v.amount), reference: v.reference, notes: v.notes };
  },

  async listVouchers(
    companyId: string,
    opts: { limit: number; types?: VoucherType[]; statuses?: VoucherStatus[]; branchId?: string | null },
  ): Promise<VoucherRow[]> {
    const db = await createServerClient();
    let q = db.from("vouchers")
      .select("id,number,type,status,voucher_date,branch_id,cash_account_id,to_cash_account_id,counter_account_id,currency,amount,notes,posted_at,created_at")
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
    const { data, error } = await q.order("created_at", { ascending: false }).limit(opts.limit);
    if (error) readFailed("vouchers", error);
    return (data ?? []).map((v) => ({
      id: v.id,
      number: v.number,
      type: v.type as VoucherType,
      status: v.status as VoucherStatus,
      voucherDate: v.voucher_date,
      branchId: v.branch_id,
      cashAccountId: v.cash_account_id,
      toCashAccountId: v.to_cash_account_id,
      counterAccountId: v.counter_account_id,
      currency: v.currency as Currency,
      amount: num(v.amount),
      notes: v.notes,
      postedAt: v.posted_at,
      createdAt: v.created_at,
    }));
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
