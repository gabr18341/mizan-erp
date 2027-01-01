// View models returned by accountingService reads and consumed by pages and components.
// Amounts travel as decimal strings (src/lib/money formats them); never as binary-float arithmetic in the UI.

export type AccountType = "asset" | "liability" | "equity" | "revenue" | "expense";
export type Side = "debit" | "credit";
export type Currency = "SDG" | "USD";

export type AccountRow = {
  id: string;
  parentId: string | null;
  code: string;
  nameAr: string;
  nameEn: string | null;
  type: AccountType;
  isGroup: boolean;
  currency: Currency;
  normalBalance: Side;
  systemKey: string | null;
  /** Control account (1141 / 1131 / 2111, and 1133 for wholesale): no manual journal line, no direct opening balance. The server decides; this only keeps pickers honest. */
  isControl: boolean;
  /** T013: an account of import expenses, by its usual way of sharing; absent or null = it is none */
  importBasis?: "value" | "weight" | "quantity" | null;
  isActive: boolean;
  /** Linked to a cash box or bank account (cash_accounts.account_id). */
  isCashBox: boolean;
};

export type RateInfo = {
  currency: "USD";
  rate: string;
  effectiveAt: string;
  /** Older than 24 hours at the time of the read (RATE_STALE is a warning, never an error). */
  stale: boolean;
};

export type CashAccountRow = {
  id: string;
  accountId: string;
  branchId: string;
  kind: "cash" | "bank";
  name: string;
  currency: Currency;
  isActive: boolean;
  code: string | null;
};

export type JournalStatus = "draft" | "posted" | "reversed";

/** One period of report_income_ranges; `restricted` = it holds a cost he may not see, and no figure is given (the statement refuses it). */
export type IncomeRange = { from: string; to: string } & ({ restricted: true } | { restricted?: undefined; revenue: number; expense: number; net_income: number });

export type JournalListRow = {
  id: string;
  number: string | null;
  entryDate: string;
  status: JournalStatus;
  sourceType: string;
  description: string | null;
  branchId: string;
  total: string | null;
};

export type JournalLine = {
  accountId: string;
  branchId: string | null;
  /** Automatic inter-branch (1155) line: the other branch. */
  counterpartyBranchId?: string | null;
  debit: string;
  credit: string;
  currency: Currency | null;
  memo: string | null;
};

export type JournalDetail = {
  id: string;
  /** its version, as the server wrote it */
  updatedAt?: string;
  number: string | null;
  entryDate: string;
  status: JournalStatus;
  sourceType: string;
  description: string | null;
  branchId: string;
  reversalOf: string | null;
  /** a reversal: the kind of the entry it reverses (its lines are the same); null = not readable */
  reversedType?: string | null;
  /** the approval entry of a payroll run of one branch: that branch; null = a run of every branch, or not readable */
  runBranchId?: string | null;
  lines: JournalLine[];
};

export type VoucherType = "receipt" | "payment" | "transfer" | "expense";
export type VoucherStatus = "draft" | "posted" | "cancelled";

export type VoucherRow = {
  id: string;
  number: string | null;
  type: VoucherType;
  status: VoucherStatus;
  voucherDate: string;
  branchId: string;
  cashAccountId: string;
  toCashAccountId: string | null;
  counterAccountId: string | null;
  /** T009: who was paid or who paid, when he is no customer, supplier or employee */
  counterpartyName: string | null;
  /** the voucher settles a customer's, supplier's or employee's account: its paper is on that party's own pages */
  hasParty: boolean;
  currency: Currency;
  amount: string;
  notes: string | null;
  postedAt: string | null;
  createdAt: string;
};

export type FiscalPeriodRow = {
  id: string;
  yearId: string;
  startDate: string;
  endDate: string;
  status: "open" | "closed";
  closedAt: string | null;
};

export type FiscalYearRow = {
  id: string;
  startDate: string;
  endDate: string;
  status: "open" | "closed";
  periods: FiscalPeriodRow[];
};

/** taxes.kind (T006 M1): a zero-rated or exempt tax carries rate 0; a VAT return reports their supplies apart. */
export const TAX_KINDS = ["standard", "zero", "exempt"] as const;
export type TaxKind = (typeof TAX_KINDS)[number];

/** The kind of a stored row; anything the client does not know is read as standard (the column's default). */
export function toTaxKind(value: unknown): TaxKind {
  return (TAX_KINDS as readonly unknown[]).includes(value) ? (value as TaxKind) : "standard";
}

/** A zero-rated or exempt tax carries the rate 0 (taxes_kind_rate_check): the form sets it and locks the field. */
export function taxKindLocksRate(kind: TaxKind): boolean {
  return kind !== "standard";
}

/** May this pair be saved? (tax_upsert's rate/kind_not_zero) A rate that is not a number is left to the rate rule. */
export function taxKindRateAgree(kind: TaxKind, rate: string): boolean {
  if (!taxKindLocksRate(kind)) return true;
  const n = Number(rate);
  return Number.isNaN(n) || n === 0;
}

/**
 * The kinds a legacy 0% standard tax may be corrected to, once (tax_kind_correct, T007 Task 4 / T7-A2, migration 20270122000003).
 */
export const CORRECTABLE_TAX_KINDS = ["exempt", "zero"] as const;
export type CorrectableTaxKind = (typeof CORRECTABLE_TAX_KINDS)[number];

export type TaxRow = {
  id: string;
  nameAr: string;
  rate: string;
  isInclusive: boolean;
  accountOut: string | null;
  accountIn: string | null;
  isActive: boolean;
  kind: TaxKind;
  /** T7-A2: when the kind was corrected (tax_kind_correct, once); null = never */
  kindCorrectedAt: string | null;
};

export const REPORT_KINDS = [
  "trial-balance",
  "income-statement",
  "balance-sheet",
  "general-ledger",
  "cash-movement",
  "tax",
  "fx",
  "interbranch",
] as const;
export type ReportKind = (typeof REPORT_KINDS)[number];

export function isReportKind(v: unknown): v is ReportKind {
  return typeof v === "string" && (REPORT_KINDS as readonly string[]).includes(v);
}

/** Warning shape of TB / BS / opening balances (Task 6 / 7): 3214 is not zero. */
export type OpeningWarning = { code: "OPENING_NOT_ZERO" | "INTERBRANCH_NOT_ZERO"; balance: number; side: Side };

/** Report payloads as the RPCs return them (Task 7 report). Numbers are JSON numbers from numeric. */
export type StatementRow = {
  account_id: string;
  parent_id: string | null;
  code: string;
  name_ar: string;
  name_en: string | null;
  type: AccountType;
  is_group: boolean;
  level: number;
  system_key: string | null;
  opening?: number;
  debit?: number;
  credit?: number;
  balance: number;
  closing_debit?: number;
  closing_credit?: number;
  computed?: number;
  /** Balance sheet of one branch: a credit 1155 shown as a liability under 21 (Task 7b). Same account_id as 1155. */
  reclassified?: boolean;
};

export type BranchBreakdown = {
  branch_id: string;
  branch_name: string;
  rows: StatementRow[];
  totals: Record<string, number | boolean>;
};

export type StatementReport = {
  from?: string;
  to?: string;
  as_of?: string;
  rows: StatementRow[];
  totals: Record<string, number | boolean>;
  warnings: OpeningWarning[];
  branches?: BranchBreakdown[];
};

export type LedgerReport = {
  from: string;
  to: string;
  limit: number;
  account: { id: string; code: string; name_ar: string; name_en: string | null; type: AccountType; is_group: boolean };
  currency?: Currency;
  opening_balance: number;
  closing_balance: number;
  rows: {
    /** null on an aggregated line (T005 8b: the payroll / advance vouchers a caller may not read, one line per day, account and branch). */
    entry_id: string | null;
    /** null on an aggregated line (it names no document). */
    number: string | null;
    entry_date: string;
    line_no: number;
    account_code: string;
    branch_id: string;
    source_type: string;
    description: string | null;
    memo: string | null;
    currency: Currency;
    amount_currency: number;
    debit: number;
    credit: number;
    balance: number;
    /** The other branch of an inter-branch (1155) line; null on every other account. */
    counterparty_branch_id?: string | null;
    /** True on the aggregated line «رواتب وسلف» (amount only, no entry, number, memo or party). */
    aggregated?: boolean;
  }[];
  next: { entry_date: string; number: string; line_no: number } | null;
  totals: { opening: number; debit: number; credit: number; closing: number };
  /** True when lines of cost-restricted entries were left out for a caller without inventory.cost.view. */
  restricted_lines_omitted?: boolean;
};

export type CashReport = {
  from: string;
  to: string;
  rows: {
    cash_account_id: string;
    code: string;
    name: string;
    kind: "cash" | "bank";
    currency: Currency;
    branch_name: string;
    opening: number;
    in: number;
    out: number;
    closing: number;
    currency_amounts?: { currency: Currency; opening: number; in: number; out: number; closing: number };
  }[];
  totals: { opening: number; in: number; out: number; closing: number };
};

export type TaxReport = {
  from: string;
  to: string;
  rows: { account_id: string; code: string; name_ar: string; name_en: string | null; kind: "output" | "input"; debit: number; credit: number; net: number }[];
  totals: { output: number; input: number; net_payable: number };
  /**
   * T006 M1: the taxable value (SDG, net of discounts and of tax) of the window per tax kind. purchases is null for a caller without
   * inventory.cost.view. Optional: a result from before the migration has none.
   */
  supplies?: { sales: TaxSupplies; purchases: TaxSupplies | null };
};

export type TaxSupplies = Record<TaxKind, number>;

export type FxReport = {
  from: string;
  to: string;
  rows: { key: "fx_gain" | "fx_loss"; account_id: string; code: string; name_ar: string; name_en: string | null; debit: number; credit: number; amount: number }[];
  totals: { fx_gain: number; fx_loss: number; net: number };
};

/** report_interbranch (Task 7b). balance = debit - credit of the branch toward the counterparty. */
export type InterbranchReport = {
  as_of: string;
  rows: { branch_id: string; branch_name: string; counterparty_branch_id: string; counterparty_name: string; balance: number; side: Side }[];
  pairs: { branch_a: string; branch_b: string; a_toward_b: number; b_toward_a: number; matched: boolean }[];
  totals: { company_balance: number };
  warnings: OpeningWarning[];
};

export type ReportFilters = {
  from?: string;
  to?: string;
  asOf?: string;
  branchIds?: string[];
  byBranch?: boolean;
  level?: number;
  accountId?: string;
  limit?: number;
  after?: { entry_date: string; number: string; line_no: number };
};

/** One row of account_mappings: the account a system key posts to, for the company (branchId null) or one branch. */
export type MappingRow = { key: string; branchId: string | null; accountId: string };

/** A voucher no longer a draft, as far as the form decides it (repository.storedVoucher). */
/** One voucher without a party, for its page and paper (T009). */
export type VoucherDetail = VoucherRow & { reference: string | null; exchangeRate: number | null; cancelReason: string | null; boxName: string | null; toBoxName: string | null; sellerSnapshot: unknown; /** its journal entry; null: a draft */ entryId: string | null };
export type StoredVoucher = {
  status: string; number: string | null; mine: boolean; type: string; voucherDate: string; cashAccountId: string; toCashAccountId: string | null; counterAccountId: string | null;
  amount: number; reference: string | null; notes: string | null;
  /** T009: who was paid or who paid, when he is no customer, supplier or employee */
  counterpartyName?: string | null;
};
/** The same for a manual journal entry; `engine` = a line the posting may have added itself (rounding, between branches). */
export type StoredJournal = {
  status: string; number: string | null; mine: boolean; branchId: string; entryDate: string; description: string | null;
  lines: { accountId: string; debit: boolean; amount: number; memo: string | null; branchId: string; engine: boolean }[];
};
