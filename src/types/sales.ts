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
  receivables?: { currency: Currency; balance: number; overdue: number; customers: number }[];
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
  rows: { customer_id: string; code: string; name: string; currency: Currency; balance: number; d0_30: number; d31_60: number; d61_90: number; d90_plus: number; overdue: number; credit: number }[];
  totals: { currency: Currency; customers: number; balance: number; overdue: number }[];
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

export type CustomerRow = { id: string; code: string; name: string; phone: string | null; currency: Currency; isCash: boolean; priceListId: string | null };
export type WarehouseRef = { id: string; code: string; name: string; branchId: string };
export type CashBoxRef = { id: string; name: string; kind: "cash" | "bank"; currency: Currency; branchId: string };

export type InvoiceListRow = {
  id: string; number: string | null; date: string | null; status: "draft" | "posted" | "cancelled"; customerId: string; customerName: string;
  currency: Currency; total: string; balanceDue: string; origin: "backoffice" | "pos";
};

export type InvoiceDetail = InvoiceListRow & {
  branchId: string; customerPhone: string | null; paidAmount: string; dueDate: string | null; notes: string | null;
  lines: { id: string; lineNo: number; itemName: string; qty: string; unitPrice: string; lineTotal: string }[];
  payments: { method: PaymentMethod; currency: Currency; amount: string; reference: string | null; hasAttachment: boolean }[];
};

/** What the sale form sends (one «اعتمد البيع»: save the draft and post it). */
export type SaleInput = {
  companyId: string;
  requestId: string;
  warehouseId: string;
  customerId?: string;
  notes?: string;
  lines: { itemId: string; itemUnitId: string; qty: string; unitPrice: string }[];
  payments: { method: PaymentMethod; amount: string; cashAccountId?: string; reference?: string; attachmentPath?: string }[];
};
