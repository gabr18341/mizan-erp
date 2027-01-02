import type { CashConfirm } from "@/lib/actions/negative-cash";
// Shapes of the sales RPCs and reads (T004). Figures are JSON numbers of numeric columns: shown through src/lib/money, never added as floats.
export type Currency = "SDG" | "USD";
/** T012: the goods leave with the invoice, or later against numbered notes. */
export type DeliveryMode = "immediate" | "later";
/** How far an invoice delivered later has come (sales_invoice_deliveries): the quantities of its lines added up in their own units. */
export type DeliveryState = { status: "none" | "partial" | "done"; sold: string; delivered: string; cancelled: string };
export type PaymentMethod = "cash" | "bank" | "credit" | "cash_usd";
/** The documents a share link (share_link_create / share_link_revoke) may name; quotes since migration 20270113000021. */
export type ShareDocType = "sales_invoice" | "sales_return" | "customer_receipt" | "sales_quote" | "purchase_order" | "customer_statement";

/**
 * M7 (migration 20270121000007): what a document page shows of its party besides the name - his tax number and commercial registration as
 * the document was issued (its party_snapshot), else as he is now (src/types/party.ts partyShown). Optional: an older reader leaves it out.
 */
export type DocPartyIdentity = { taxNumber: string | null; commercialRegistration: string | null };

/** report_owner_dashboard (migration 20270112000007): a block the caller may not read is absent. */
export type OwnerDashboard = {
  as_of: string;
  branch_scoped: boolean;
  sales_today?: number;
  invoices_today?: number;
  branch_sales?: { branch_id: string; name: string; today: number; month: number }[];
  /** kind purchase_invoice since migration 20270120000006 (only for a caller who reads purchase invoices: inventory.cost.view + a purchases right). */
  recent?: { kind: "sales_invoice" | "sales_return" | "receipt" | "purchase_invoice"; id: string; number: string; at: string; party: string; amount: number; currency: Currency }[];
  receivables?: { currency: Currency; balance: number; not_due: number; overdue: number; customers: number }[];
  net_profit_month?: number;
  profit_month?: { revenue: number; expense: number; net_income: number };
  cash_balances?: { total: number; boxes: { cash_account_id: string; name: string; kind: "cash" | "bank"; currency: Currency; branch_name: string; balance: number; currency_balance?: number }[] };
  payables?: number;
  /** migration 20270120000006: per currency, owed to suppliers and due within 7 days (overdue included); for a caller who reads the AP aging. */
  payables_due_7d?: { currency: Currency; amount: number; overdue: number; balance: number; suppliers: number }[];
  low_stock_count: number;
  expiring_count: number;
  alerts: { code: "fx_stale" | "sync_issues" | "negative_stock" | "subscription_ending"; count?: number; ends_at?: string; age_minutes?: number | null }[];
};

/** The dashboard's trends (src/app/(app)/[companyId]/dashboard-trends.ts), read from the existing reports; a block absent = not readable. */
export type TrendPeriod = "today" | "7d" | "month";
export type DayRange = { from: string; to: string };
export type TrendChange = {
  /** the percentage change, one decimal; null when the earlier figure is zero (no honest percentage) */
  pct: number | null;
  dir: "up" | "down" | "flat";
  /** good news: a rise is good for sales and profit, bad for expenses; null = no judgement (nothing changed, or nothing to compare with) */
  good: boolean | null;
};
export type TrendCompared = { current: number; previous: number; change: TrendChange };
export type DashboardTrends = {
  period: TrendPeriod;
  current: DayRange;
  previous: DayRange;
  sales?: TrendCompared & { points: { day: string; prevDay: string | null; current: number; previous: number | null }[] };
  categories?: { key: string; label: string; net: number }[];
  months?: { from: string; to: string; revenue: number; expense: number; net: number }[];
  profit?: TrendCompared;
  expense?: TrendCompared;
  /** a report this member reads did not answer (the network, a time limit, too many requests): its blocks are missing, and the page says so */
  failed?: boolean;
};
/** What the page gives the dashboard before the trends are read: the period, the reports this member reads, and the read under way. */
export type TrendsBlock = { period: TrendPeriod; sales: boolean; profit: boolean; load: DashboardTrends | Promise<DashboardTrends> };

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
  rows: { key: string; code: string; label: string; qty: number; sales: number; cost: number; margin: number; margin_pct: number | null; /** of the cost, what came after the goods were sold (T013 PR 5b); absent when nothing did */ late_cost?: number }[];
  totals: { sales: number; cost: number; margin: number; margin_pct: number | null; late_cost?: number };
  truncated: boolean;
};

/** report_ar_aging (migration 20270112000004). */
export type ArAging = {
  as_of: string;
  branch_scoped: boolean;
  /** Buckets by days PAST DUE (wave 1): not_due (not yet due), d0_30 = 1–30, d31_60, d61_90, d90_plus = 91+; overdue = the four past-due buckets. */
  rows: { customer_id: string; code: string; name: string; currency: Currency; balance: number; not_due: number; d0_30: number; d31_60: number; d61_90: number; d90_plus: number; overdue: number; credit: number;
    /** only with the customer_id filter: his open debts, oldest due first (N6 contract) */
    items?: ArAgingItem[] }[];
  totals: { currency: Currency; customers: number; balance: number; not_due: number; overdue: number }[];
  truncated: boolean;
};

/**
 * One open debt of a customer (report_ar_aging {customer_id} items, migration 20270113000014): an invoice (invoice_id) or another debit
 * (debit_id = its journal line, the key a receipt allocation names). `open` = the most a receipt may allocate to it now; `owed` = what is
 * still owed after the credits on account. Amounts in the customer's currency.
 */
export type ArAgingItem = {
  kind: "invoice" | "debit"; invoice_id: string | null; debit_id: string | null; number: string | null; source_type: string | null;
  entry_number: string | null; reference: string | null; doc_date: string; due_date: string | null; days_past_due: number;
  currency: Currency; original: number; open: number; owed: number; amount: number;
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
  /** its version, as the server wrote it */
  updatedAt?: string;
  id: string; createdBy: string | null; warehouseId: string; customerId: string; discount: string; notes: string;
  /** T009: the number of the customer's own purchase order ("" = none) */
  customerPoNumber?: string;
  /** T012 */
  deliveryMode?: DeliveryMode;
  lines: { itemId: string; itemUnitId: string; qty: string; price: string; taxId: string | null; code: string; name: string; unitName: string; /** T012: null = the invoice's own */ warehouseId?: string | null; factor?: string; service?: boolean }[];
  payments: { method: PaymentMethod; amount: string; cashAccountId: string; reference: string; attachmentPath: string | null }[];
};

/** A tax as the sale form computes it (the item's tax, S22). */
export type SaleTax = { id: string; rate: string; inclusive: boolean; active: boolean };
/** A price list as the sale form needs it: which one prices the chosen customer (S21). */
export type SalePriceList = { id: string; isDefault: boolean; isActive: boolean };
/** Who may approve on a branch (a hint from role defaults; the RPC decides). */
export type SaleApprover = { memberId: string; email: string | null; role: string };

/** Where a WhatsApp message to a customer goes; `customerPhoneIs` = his WhatsApp number, absent = his phone (or none) */
export type SendsTo = { customerPhone: string | null; customerPhoneIs?: "whatsapp" };

/** `whatsapp`: where his messages go when set, else `phone` (T009); `nameEn`: printed on English and bilingual papers */
export type CustomerRow = { id: string; code: string; name: string; nameEn?: string | null; phone: string | null; /** T009 */ phone2?: string | null; whatsapp?: string | null; currency: Currency; isCash: boolean; priceListId: string | null };

/** M5 (migration 20270121000005): what a customer is; the cash customer is always an individual. */
export type CustomerType = "individual" | "company";

/**
 * A row of the customers screen (nav round N1). `branchIds` are the restriction rows the reader can see (RLS); allBranches = open to every branch.
 * M5: the type, tax number and commercial registration (columns every member reads).
 */
export type CustomerListRow = CustomerRow & {
  isActive: boolean; creditLimit: string | null; allBranches: boolean; branchIds: string[];
  customerType: CustomerType; taxNumber: string | null; commercialRegistration: string | null;
  /** T009; the category's id: its name comes with the page's categories */
  city: string | null; categoryId: string | null; phone2: string | null; whatsapp: string | null; nameEn: string | null;
};

/**
 * One customer as the edit form needs it (customers row read under RLS). M5: the contact and e-mail; the national ID is NOT a column the
 * table gives (column privileges): `nationalId` is read through customer_national_id for a member who manages customers, else undefined.
 */
export type CustomerDetail = CustomerListRow & {
  address: string | null; paymentTermsDays: number | null; notes: string | null; contactName: string | null; email: string | null;
  nationalId?: string | null;
  /** T009: read and hidden as the national ID, by the same RPC */
  passportNo?: string | null;
};

/** M5: a customer_upsert / import warning: another customer the caller can see holds the same tax number or registration. */
export type DuplicateIdentity = { field: "tax_number" | "commercial_registration"; customerId: string; customerCode: string; customerName: string; count: number };
export type WarehouseRef = { id: string; code: string; name: string; branchId: string; isDefaultSales?: boolean };
export type CashBoxRef = { id: string; name: string; kind: "cash" | "bank"; currency: Currency; branchId: string };

/**
 * `openAmount` is what is still owed, from public.sales_invoice_open (balance_due minus the posted receipts' allocations); null when the
 * reader may not read the allocations (the screen then says it cannot show it). Never the frozen balance_due.
 */
export type InvoiceListRow = {
  id: string; number: string | null; date: string | null; status: "draft" | "posted" | "cancelled"; customerId: string; customerName: string;
  currency: Currency; total: string; openAmount: string | null; origin: "backoffice" | "pos";
  /** T009: the number of the customer's own purchase order */
  customerPoNumber?: string | null;
  /** T012: an invoice delivered later; null = its goods left with it */
  delivery?: DeliveryState | null;
  /** drafts only: the user who made it and his e-mail (only one's own draft is continued, R1-I-1) */
  createdBy?: string | null; creatorName?: string | null;
};

/** A batch a sold line left from (base units). */
/** Which stored receipt image to open: the server reads the path itself (under the user's RLS), the browser never holds it. */
export type AttachmentRef = { kind: "payment"; documentId: string; lineNo: number } | { kind: "receipt"; voucherId: string };

export type InvoiceLineBatch = { batchId: string; baseQty: string; batchNo: string | null; expiry: string | null };

/** paidAmount and balanceDue are the FROZEN figures of the sale (paid at the sale / sold on credit); allocated = collected later (null = not readable). */
export type InvoiceDetail = InvoiceListRow & {
  /** whether the member reading it wrote it (a draft of another member is not his to change) */
  mine?: boolean;
  /** M7: the customer's tax number and registration as the document shows them (snapshot first); customerName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  /** customerPhone: where a WhatsApp message to him goes (his WhatsApp number, else his phone), here and on the documents below */
  branchId: string; warehouseId: string; customerPhone: string | null; customerPhoneIs?: "whatsapp"; customerIsCash: boolean; paidAmount: string; balanceDue: string; allocated: string | null; dueDate: string | null; notes: string | null;
  deliveryMode?: DeliveryMode;
  /** the real moment of its post (its date may be an earlier day) */
  postedAt?: string | null;
  /** T014-4: a cancelled invoice: why, who (his e-mail, else his role), when (YYYY-MM-DD HH:MM in the company's zone) and the entry that reverses it (none: it was a draft) */
  cancelled?: { reason: string | null; by: { email: string | null; role: string } | null; at: string | null; reversalId: string | null } | null;
  /** T012: `warehouse` = where the line was sold from; `delivery` = of an invoice delivered later, in the line's unit (`returned`: what came back of the delivered).
   *  The batches of such an invoice are those its notes took. */
  lines: { id: string; lineNo: number; itemName: string; qty: string; factor: string; unitPrice: string; lineTotal: string; batches: InvoiceLineBatch[];
    warehouse?: { id: string; nameAr: string; nameEn: string | null } | null; delivery?: { delivered: string; cancelled: string; remaining: string } }[];
  payments: { lineNo: number; method: PaymentMethod; currency: Currency; amount: string; reference: string | null; hasAttachment: boolean }[];
};

/** What a posted invoice holds, as far as the sale form decides it (repository.postedSale). */
export type PostedSale = {
  warehouseId: string; customerId: string; currency: string; discount: string; total: string; notes: string | null; customerPoNumber?: string | null; deliveryMode?: string;
  lines: { itemId: string; itemUnitId: string; qty: string; unitPrice: string; warehouseId?: string | null }[];
  payments: { method: string; currency: string; amount: string; cashAccountId: string | null; reference: string | null }[];
};

/** What the sale form sends (one «اعتمد البيع»: save the draft and post it). */
export type SaleInput = {
  companyId: string;
  requestId: string;
  /** the draft an earlier refused attempt left: saved again (replaced) instead of a new one, so a retry leaves no hidden draft (E4-I4) */
  draftId?: string;
  /** the version of that draft the form holds */
  version?: string;
  warehouseId: string;
  customerId?: string;
  /** the invoice's currency = the customer's (a dollar customer's invoice is USD, nav round N1); absent = SDG. The server checks it. */
  currency?: Currency;
  notes?: string;
  /** T009: the number of the customer's own purchase order */
  customerPoNumber?: string;
  /** the invoice discount (an amount, up to 2 decimals) */
  discount?: string;
  /** the total the form computed: a save that computes another one is not posted (review I-3) */
  expectedTotal?: string;
  /** the dollar rate a cash_usd payment was valued at: a different rate in force is not posted (review C-1) */
  usdRate?: string;
  /** T012: absent = now */
  deliveryMode?: DeliveryMode;
  lines: { itemId: string; itemUnitId: string; qty: string; unitPrice: string; /** T012: absent = the invoice's */ warehouseId?: string }[];
  payments: { method: PaymentMethod; amount: string; cashAccountId?: string; reference?: string; attachmentPath?: string }[];
  /** the boxes he was shown below zero and said yes to (cash_checked_post) */
  cashConfirm?: CashConfirm;
};

/** A customer's live opening balance (customer_openings, status 'posted'; nav round N4 item 1). Amounts in the customer's currency. */
export type CustomerOpening = {
  id: string; branchId: string; entryDate: string; currency: Currency; amount: string;
  lines: { lineNo: number; amount: string; dueDate: string | null; reference: string | null }[];
};

/** A posted (or cancelled) sales return in the returns list (nav round N4 item 3). */
export type ReturnListRow = {
  id: string; number: string; date: string; status: "posted" | "cancelled"; customerId: string; customerName: string; currency: Currency; total: string;
  invoiceId: string | null; invoiceNumber: string | null;
  /** T012: the credit note cancels goods that were never delivered; nothing came back */
  undelivered?: boolean;
};
/** One sales return's document page: header, lines, refund rows. cashRefund / balanceCredit are the frozen split of its total. */
export type ReturnDetail = ReturnListRow & {
  /** M7: the customer's tax number and registration as the document shows them (snapshot first); customerName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  customerPhone: string | null; customerPhoneIs?: "whatsapp"; customerIsCash: boolean; subtotal: string; discountTotal: string; taxTotal: string; cashRefund: string; balanceCredit: string; notes: string | null;
  lines: { lineNo: number; itemName: string; qty: string; unitPrice: string; lineTotal: string }[];
  refunds: { method: PaymentMethod; currency: Currency; amount: string }[];
};

/** A customer receipt (a T002 receipt voucher with a customer party) in the receipts list. */
export type ReceiptListRow = {
  id: string; number: string | null; date: string; status: "posted" | "cancelled"; customerId: string; customerName: string; currency: Currency; amount: string; boxName: string;
};
/**
 * One receipt's document page. `invoices` and `debits` are its named settlements (voucher_allocations, in the debt's currency; a debit is a
 * non-invoice debt such as an opening line, N6); the rest of its amount is on account and pays the oldest debt (O39). `debits` details
 * (source, date, entry number) are null where the reader may not read the journal.
 */
export type ReceiptDetail = ReceiptListRow & {
  /** M7: the customer's tax number and registration as the document shows them (snapshot first); customerName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  customerPhone: string | null; customerPhoneIs?: "whatsapp"; reference: string | null; notes: string | null; exchangeRate: string | null; cancelReason: string | null; hasAttachment: boolean;
  invoices: { invoiceId: string; number: string | null; currency: Currency; amount: string; ratePay: string }[];
  debits: { debitId: string; sourceType: string | null; date: string | null; entryNumber: string | null; reference: string | null; currency: Currency; amount: string; ratePay: string }[];
};

// ------------------------------------------------------------------ quotes (عروض الأسعار, T004 follow-ups Task 9)
/** A quote's life (migration 20270112000002 decision K): converted is set by sales_quote_to_invoice only. */
export type QuoteStatus = "draft" | "sent" | "accepted" | "rejected" | "converted";

/** A row of the quotes list (sales_quotes read under RLS: sales_quotes_select). `expired` is judged on the server in the company's zone. */
export type QuoteRow = {
  id: string; number: string; date: string; validUntil: string | null; status: QuoteStatus; customerId: string; customerName: string;
  currency: Currency; total: string; expired: boolean;
  /** T009: the number of the customer's own purchase order */
  customerPoNumber?: string | null;
};

/** One quote as its page and its edit form need it; `invoice` = the invoice it became (null = none, or not readable). */
export type QuoteDetail = QuoteRow & {
  /** M7: the customer's tax number and registration as the document shows them (snapshot first); customerName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  branchId: string; customerPhone: string | null; customerPhoneIs?: "whatsapp"; customerIsCash: boolean;
  /** false = the customer was stopped after the quote was written: it no longer converts (customer_id/inactive) */
  customerActive: boolean; priceListId: string | null; discount: string;
  subtotal: string; discountTotal: string; taxTotal: string; notes: string | null; createdBy: string | null;
  lines: { lineNo: number; itemId: string; itemUnitId: string; code: string; name: string; unitName: string; qty: string; price: string;
    /** the list price resolved at the save (null = the list had none): a price other than it converts only for a holder of pos.price.override */
    listPrice: string | null; taxId: string | null; lineTotal: string; /** T012: null = the invoice's own, when it becomes one */ warehouseId?: string | null }[];
  invoice: { id: string; number: string | null; status: "draft" | "posted" | "cancelled" } | null;
};

/** What the quote form sends to sales_quote_save (a create without `id`, a replace with it). */
export type QuoteInput = {
  /** T009: the number of the customer's own purchase order */
  customerPoNumber?: string;
  requestId: string;
  id?: string;
  branchId: string;
  customerId?: string;
  /** the customer's currency, as the form priced in it (a customer whose currency changed meanwhile is refused: currency/mismatch) */
  currency?: Currency;
  quoteDate?: string;
  /** "" or absent = no end date */
  validUntil?: string;
  /** only for a holder of pos.price.override; absent = the customer's list (S21), as the server fills it */
  priceListId?: string;
  discount?: string;
  notes?: string;
  lines: { itemId: string; itemUnitId: string; qty: string; unitPrice: string; /** T012: absent = the branch's sales warehouse at the conversion */ warehouseId?: string }[];
};
