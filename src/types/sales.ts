// Shapes of the sales RPCs and reads (T004). Figures are JSON numbers of numeric columns: shown through src/lib/money, never added as floats.
export type Currency = "SDG" | "USD";
export type PaymentMethod = "cash" | "bank" | "credit" | "cash_usd";

/** report_owner_dashboard (migration 20270112000007): a block the caller may not read is absent. */
export type OwnerDashboard = {
  as_of: string;
  branch_scoped: boolean;
  sales_today?: number;
  invoices_today?: number;
  branch_sales?: { branch_id: string; name: string; today: number; month: number }[];
  recent?: { kind: "sales_invoice" | "sales_return" | "receipt"; id: string; number: string; at: string; party: string; amount: number; currency: Currency }[];
  receivables?: { currency: Currency; balance: number; not_due: number; overdue: number; customers: number }[];
  net_profit_month?: number;
  profit_month?: { revenue: number; expense: number; net_income: number };
  cash_balances?: { total: number; boxes: { cash_account_id: string; name: string; kind: "cash" | "bank"; currency: Currency; branch_name: string; balance: number; currency_balance?: number }[] };
  payables?: number;
  low_stock_count: number;
  expiring_count: number;
  alerts: { code: "fx_stale" | "sync_issues" | "negative_stock" | "subscription_ending"; count?: number; ends_at?: string; age_minutes?: number | null }[];
};

export type SummaryGroup = "day" | "branch" | "cashier" | "item" | "category" | "customer" | "payment_method";
export type SalesSummary = {
  from: string;
  to: string;
  group_by: SummaryGroup;
  rows: { key: string; label: string; code?: string | null; qty?: number; invoices: number; sales: number; returns: number; net: number }[];
  totals: { invoices: number; sales: number; returns: number; net: number };
  truncated: boolean;
};

export type ItemProfitability = {
  from: string;
  to: string;
  rows: { key: string; code: string; label: string; qty: number; sales: number; cost: number; margin: number; margin_pct: number | null }[];
  totals: { sales: number; cost: number; margin: number; margin_pct: number | null };
  truncated: boolean;
};

/** report_ar_aging (migration 20270112000004). */
export type ArAging = {
  as_of: string;
  branch_scoped: boolean;
  /** Buckets by days PAST DUE (wave 1): not_due (not yet due), d0_30 = 1–30, d31_60, d61_90, d90_plus = 91+; overdue = the four past-due buckets. */
  rows: { customer_id: string; code: string; name: string; currency: Currency; balance: number; not_due: number; d0_30: number; d31_60: number; d61_90: number; d90_plus: number; overdue: number; credit: number }[];
  totals: { currency: Currency; customers: number; balance: number; not_due: number; overdue: number }[];
  truncated: boolean;
};

/** customer_statement (migration 20270112000001). */
export type CustomerStatement = {
  customer: { id: string; code: string; name: string; currency: Currency };
  from: string | null;
  to: string;
  currency: Currency;
  opening_balance: number;
  rows: { entry_id: string; number: string; entry_date: string; line_no: number; source_type: string; description: string | null; memo: string | null; debit: number; credit: number; balance: number }[];
  totals: { debit: number; credit: number };
  closing_balance: number;
  truncated: boolean;
  branch_scoped: boolean;
};

/** A draft invoice reopened in the sale form (review I-2): what the form needs to continue it; prices are the saved ones. */
export type SaleDraft = {
  id: string; createdBy: string | null; warehouseId: string; customerId: string; discount: string; notes: string;
  lines: { itemId: string; itemUnitId: string; qty: string; price: string; taxId: string | null; code: string; name: string; unitName: string }[];
  payments: { method: PaymentMethod; amount: string; cashAccountId: string; reference: string; attachmentPath: string | null }[];
};

/** A tax as the sale form computes it (the item's tax, S22). */
export type SaleTax = { id: string; rate: string; inclusive: boolean; active: boolean };
/** A price list as the sale form needs it: which one prices the chosen customer (S21). */
export type SalePriceList = { id: string; isDefault: boolean; isActive: boolean };
/** Who may approve on a branch (a hint from role defaults; the RPC decides). */
export type SaleApprover = { memberId: string; email: string | null; role: string };

export type CustomerRow = { id: string; code: string; name: string; phone: string | null; currency: Currency; isCash: boolean; priceListId: string | null };

/** A row of the customers screen (nav round N1). `branchIds` are the restriction rows the reader can see (RLS); allBranches = open to every branch. */
export type CustomerListRow = CustomerRow & { isActive: boolean; creditLimit: string | null; allBranches: boolean; branchIds: string[] };

/** One customer as the edit form needs it (customers row read under RLS). */
export type CustomerDetail = CustomerListRow & { address: string | null; paymentTermsDays: number | null; notes: string | null };
export type WarehouseRef = { id: string; code: string; name: string; branchId: string; isDefaultSales?: boolean };
export type CashBoxRef = { id: string; name: string; kind: "cash" | "bank"; currency: Currency; branchId: string };

/**
 * `openAmount` is what is still owed, from public.sales_invoice_open (balance_due minus the posted receipts' allocations); null when the
 * reader may not read the allocations (the screen then says it cannot show it). Never the frozen balance_due.
 */
export type InvoiceListRow = {
  id: string; number: string | null; date: string | null; status: "draft" | "posted" | "cancelled"; customerId: string; customerName: string;
  currency: Currency; total: string; openAmount: string | null; origin: "backoffice" | "pos";
  /** drafts only: the user who made it and his e-mail (only one's own draft is continued, R1-I-1) */
  createdBy?: string | null; creatorName?: string | null;
};

/** A batch a sold line left from (base units). */
export type InvoiceLineBatch = { batchId: string; baseQty: string; batchNo: string | null; expiry: string | null };

/** paidAmount and balanceDue are the FROZEN figures of the sale (paid at the sale / sold on credit); allocated = collected later (null = not readable). */
export type InvoiceDetail = InvoiceListRow & {
  branchId: string; warehouseId: string; customerPhone: string | null; customerIsCash: boolean; paidAmount: string; balanceDue: string; allocated: string | null; dueDate: string | null; notes: string | null;
  lines: { id: string; lineNo: number; itemName: string; qty: string; factor: string; unitPrice: string; lineTotal: string; batches: InvoiceLineBatch[] }[];
  payments: { method: PaymentMethod; currency: Currency; amount: string; reference: string | null; hasAttachment: boolean }[];
};

/** What the sale form sends (one «اعتمد البيع»: save the draft and post it). */
export type SaleInput = {
  companyId: string;
  requestId: string;
  /** the draft an earlier refused attempt left: saved again (replaced) instead of a new one, so a retry leaves no hidden draft (E4-I4) */
  draftId?: string;
  warehouseId: string;
  customerId?: string;
  /** the invoice's currency = the customer's (a dollar customer's invoice is USD, nav round N1); absent = SDG. The server checks it. */
  currency?: Currency;
  notes?: string;
  /** the invoice discount (an amount, up to 2 decimals) */
  discount?: string;
  /** the total the form computed: a save that computes another one is not posted (review I-3) */
  expectedTotal?: string;
  /** the dollar rate a cash_usd payment was valued at: a different rate in force is not posted (review C-1) */
  usdRate?: string;
  lines: { itemId: string; itemUnitId: string; qty: string; unitPrice: string }[];
  payments: { method: PaymentMethod; amount: string; cashAccountId?: string; reference?: string; attachmentPath?: string }[];
};

/** A customer's live opening balance (customer_openings, status 'posted'; nav round N4 item 1). Amounts in the customer's currency. */
export type CustomerOpening = {
  id: string; branchId: string; entryDate: string; currency: Currency; amount: string;
  lines: { lineNo: number; amount: string; dueDate: string | null; reference: string | null }[];
};
