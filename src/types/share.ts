// The answer of public_document_view (migration 20270112000005, decision F): one document, no id of any kind, no cost.
// Amounts are JSON numbers from numeric columns (2 decimals; qty up to 6, unit_price 4); format them through their string form.

export type Currency = "SDG" | "USD";
export type SharedDocType = "sales_invoice" | "sales_return" | "customer_receipt" | "sales_quote" | "purchase_order" | "customer_statement";
export type SharedStatus = "posted" | "cancelled";

export type SharedLine = {
  line_no: number;
  item_name_ar: string;
  item_name_en: string | null;
  unit_name_ar: string;
  unit_name_en: string | null;
  qty: number;
  unit_price: number;
  discount: number;
  tax_amount: number;
  line_total: number;
};

export type SharedPayment = { method: "cash" | "bank" | "credit" | "cash_usd"; currency: Currency; amount: number; change_amount: number };

/**
 * The seller (public_document_view `company`): its name, and since migration 20270121000003 (M3) its legal identity, each null when not set.
 * The identity keys are optional: an older server sends {name} only. Since migration 20270122000001 (T7-A1) it is the seller as the document
 * was issued (its seller_snapshot; a document of before T7-A1: the company's name only), the company's live row only for a draft quote or order.
 */
export type SharedCompany = {
  name: string;
  legal_name?: string | null; name_en?: string | null; tax_number?: string | null; commercial_registration?: string | null;
  address?: string | null; city?: string | null; country?: string | null; phone?: string | null; email?: string | null;
};

/**
 * The document's party (M7, migration 20270121000007): as the document was issued (its snapshot), else as he is now. Since T7-A3b (migration
 * 20270122000004, the owner's rule of 2026-12-20; T7-A3, 20270122000002, sent them for a company's invoice only) the tax number and the
 * commercial registration are sent ONLY on a sales invoice link, for any customer, company or individual (as the invoice was issued; null
 * when not set, as for the cash customer): every other link - a return, a quote, a receipt, and a purchase order's supplier - is {name}
 * without them, so both keys are optional and the views print them only when set and not blank.
 * T8-4 (migration 20270122000012, the owner's decision of 2026-12-23): a sales invoice and a quote also carry the customer's phone and
 * address as they are now, each key only when something is written; never for the walk-in customer, and on no other document.
 * Nothing else of the party reaches the public page (no e-mail, contact, national ID or bank data).
 */
export type SharedParty = { name: string; tax_number?: string | null; commercial_registration?: string | null; phone?: string | null; address?: string | null; /** T009 (20270123000008): his English name as the document was issued, when he had one */ name_en?: string };

/** T009: a bank account the company prints under its invoices and quotes (settings.print_bank_accounts, today's). */
export type PrintBankAccount = { bank_name: string; account_name: string; account_no: string; iban?: string };

/** T009: what the company prints under an invoice and a quote, each key only when it is set. */
type Closing = { invoice_footer?: string; bank_accounts?: PrintBankAccount[] };

type SharedBranch = { name_ar: string; name_en: string | null; address: string | null; phone: string | null; city?: string };

type Common = {
  company: SharedCompany;
  branch: SharedBranch | null;
  customer: SharedParty | null;
};

export type SharedInvoice = Common & Closing & {
  type: "sales_invoice";
  document: {
    number: string; date: string; due_date: string | null; status: SharedStatus; currency: Currency;
    subtotal: number; discount_total: number; tax_total: number; total: number;
    paid_amount: number; balance_due: number; open_amount: number; change_amount: number; notes: string | null;
    /** T009: the customer's own purchase order number; absent = none */
    customer_po_number?: string;
  };
  lines: SharedLine[];
  payments: SharedPayment[];
};

export type SharedReturn = Common & {
  type: "sales_return";
  document: {
    number: string; date: string; status: SharedStatus; original_number: string | null; currency: Currency;
    subtotal: number; discount_total: number; tax_total: number; total: number;
    cash_refund: number; balance_credit: number; notes: string | null;
    /** T012: the credit note of goods that were never delivered; absent = a return */
    undelivered?: boolean;
  };
  lines: SharedLine[];
  payments: SharedPayment[];
};

export type SharedReceipt = Common & {
  type: "customer_receipt";
  document: { number: string; date: string; status: SharedStatus; currency: Currency; amount: number; method: "cash" | "bank"; reference: string | null };
  lines: [];
  allocations: { number: string; currency: Currency; amount: number }[];
  /** the earlier debts it settled by name (migration 20270113000015): an opening balance or another earlier debt; absent from an older server */
  debit_allocations?: { kind: "opening_balance" | "earlier_debt"; date: string; reference: string | null; currency: Currency; amount: number }[];
  /** the part left on the customer's account, in the receipt's currency */
  on_account?: number | null;
};

/**
 * A quote (migration 20270113000021 decision C): any status is shared; `expired` is judged on the server in the company's zone (Review
 * Focus 1), never from the visitor's clock. No payments.
 */
export type SharedQuote = Common & Closing & {
  type: "sales_quote";
  document: {
    number: string; date: string; valid_until: string | null; expired: boolean; status: "draft" | "sent" | "accepted" | "rejected" | "converted";
    currency: Currency; subtotal: number; discount_total: number; tax_total: number; total: number; notes: string | null;
    customer_po_number?: string;
  };
  lines: SharedLine[];
};

/**
 * A purchase order sent to the supplier (migration 20270120000003 decision G): no cost of any kind (the supplier sets the price), no
 * received quantity; the supplier instead of a customer. Any status is shared (a closed or cancelled order says so).
 */
export type SharedPurchaseOrder = {
  type: "purchase_order";
  company: SharedCompany;
  branch: SharedBranch | null;
  supplier: SharedParty | null;
  document: { number: string; date: string; expected_date: string | null; status: "draft" | "sent" | "partly_received" | "received" | "closed" | "cancelled"; notes: string | null;
    /** T009: the order's warehouse, when it has an address */
    delivery?: { name_ar: string; name_en: string | null; address: string };
    /** T009: the load, when an item of the order has a weight or a volume; partial: another one has none */
    weight_kg?: number; weight_partial?: boolean; volume_m3?: number; volume_partial?: boolean };
  /** hs_code: an imported supplier's order only */
  lines: { line_no: number; item_name_ar: string; item_name_en: string | null; unit_name_ar: string; unit_name_en: string | null; qty: number; hs_code?: string }[];
};

/**
 * A payslip (migration 20270120000009 D): one employee's line of an approved or paid run. No bank account, no id, no account, no other
 * employee, no employer contribution, no adjustment reason. A correction run's slip holds its deltas only; the corrected run's number is
 * not returned (carry 5: the page says it is a correction of the month).
 */
export type SharedPayslip = {
  type: "payslip";
  company: SharedCompany;
  branch: SharedBranch | null;
  employee: { name: string; code: string };
  document: {
    number: string; month: string; kind: "regular" | "correction"; status: "approved" | "paid"; currency: "SDG"; salary_currency: "SDG" | "USD"; salary_basic: number;
    days_served: number; absent_days: number; late_minutes: number; overtime_hours: number; basic: number; absence: number; late: number; overtime: number;
    allowances: number; deductions: number; adjustments: number; advances: number; net: number; paid_amount: number;
  };
  lines: { kind: "allowance" | "deduction"; code: string; name_ar: string; amount: number }[];
  adjustments: { kind: "bonus" | "penalty" | "end_of_service" | "other"; amount: number }[];
};

/**
 * A customer's account statement (migration 20270122000005, T7-C): frozen when the link was made, nothing read live, so `as_of` is the
 * day it is true for and the page says so. The customer is {name} alone (no tax number, phone or id); the lines carry the journal
 * entry's number (what customer_statement returns), never an invoice or receipt id. `truncated`: more than 2000 lines, only the first
 * are here. `branch_scoped`: always false since the statement is the whole account or nothing (only a member of every branch can make the link); a true one is refused by the page, never shown. The link lives 7 days.
 */
export type SharedStatement = {
  type: "customer_statement";
  company: SharedCompany;
  branch: null;
  customer: { name: string; name_en?: string };
  document: {
    as_of: string; from: string; to: string; currency: Currency;
    opening_balance: number; closing_balance: number; debit_total: number; credit_total: number;
    truncated: boolean; branch_scoped: boolean;
  };
  lines: { date: string; source_type: string; number: string; debit: number; credit: number; balance: number }[];
};

export type SharedDocument = SharedInvoice | SharedReturn | SharedReceipt | SharedQuote | SharedPurchaseOrder | SharedPayslip | SharedStatement;
