// The purchase screens' reads (T005 Task 11). Amounts are numeric columns read as JSON numbers: formatted through their string form.
// Every figure here is cost (owner decision q8): RLS and the RPCs return nothing of it to a member without inventory.cost.view.
import type { Currency, DocPartyIdentity } from "./sales";

export type { Currency, DocPartyIdentity };

export type SupplierRow = {
  id: string; code: string; name: string; phone: string | null; address: string | null; currency: Currency;
  paymentTermsDays: number | null; notes: string | null; isActive: boolean;
  /** M6 (20270121000006): legal and contact data, read with the supplier */
  taxNumber: string | null; commercialRegistration: string | null; contactName: string | null; email: string | null;
  /** T009 (20270123000003): the country as its ISO code, the category by its id, the credit limit in his currency (a decimal text) */
  supplierKind?: SupplierKind | null; country?: string | null; categoryId?: string | null; creditLimit?: string | null;
};
export type SupplierKind = "local" | "imported";

/**
 * M6: where a supplier is paid (public.supplier_bank: read only with purchases.suppliers.manage or purchases.payment.post). `changedAt` /
 * `changedBy` = when and by whom the bank data last really changed (the database stamps them); `changedByName` = that member's e-mail (the
 * one they were invited with; null for the owner's own row, who has none) and `changedByRole` = their role (the screen names a member with
 * no e-mail by it); both null when the member is not found. `firstEntry` = that stamp is the first entry of the data, not a change of it.
 */
export type SupplierBank = {
  supplierId: string; bankName: string | null; bankAccountNo: string | null; iban: string | null;
  changedAt: string; changedBy: string | null; changedByName: string | null; changedByRole: string | null; firstEntry: boolean;
};

export type SupplierOpening = {
  id: string; status: "posted" | "undone"; entryDate: string; currency: Currency; amount: number; branchId: string;
  lines: { lineNo: number; amount: number; dueDate: string | null; reference: string | null }[];
};

/** supplier_statement (20270120000002 D). The balance is what we owe: credit - debit. */
export type SupplierStatement = {
  supplier: { id: string; code: string; name: string; currency: Currency };
  from: string | null; to: string | null; currency: Currency; opening_balance: number;
  rows: { entry_id: string; number: string | null; entry_date: string; line_no: number; source_type: string; description: string | null; memo: string | null; debit: number; credit: number; balance: number }[];
  totals: { debit: number; credit: number }; closing_balance: number; truncated: boolean; branch_scoped: boolean;
};

export type RefName = { id: string; code: string; name: string };
export type ItemRef = { id: string; code: string; name: string; trackBatches: boolean };
export type UnitRef = { id: string; name: string };

export type OrderStatus = "draft" | "sent" | "partly_received" | "received" | "closed" | "cancelled";
export type OrderRow = {
  id: string; number: string; status: OrderStatus; source: "manual" | "shortages"; supplierId: string; supplierName: string; orderDate: string;
  expectedDate: string | null; currency: Currency; warehouseId: string; branchId: string;
};
export type OrderLine = {
  id: string; lineNo: number; itemId: string; itemCode: string; itemName: string; unitId: string; unitName: string; qty: number; factor: number;
  unitCost: number | null; receivedQty: number; /** T013: on posted later purchases, not arrived yet */ inTransitQty?: number; note: string | null; trackBatches: boolean;
  /** T009, for the paper: the quantity in the base unit, the item's weight and volume per base unit, and its customs code (an imported supplier's order only) */
  baseQty: number; weightKg?: string | null; volumeM3?: string | null; hsCode?: string | null;
};
export type OrderDetail = OrderRow & {
  /** M7: the supplier's tax number and registration as the order shows them (snapshot first); supplierName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  /** the company as the order was issued (T7-A1), null for a draft: what its paper and its share link show */
  sellerSnapshot?: unknown;
  /** T013: an invoice that is not cancelled names one of its lines: its items cannot change any more */ invoiced?: boolean;
  notes: string | null; closeReason: string | null; supplierPhone: string | null; supplierActive: boolean; warehouseName: string; warehouseAddress?: string | null; warehouseActive: boolean; lines: OrderLine[] };

/** What is still owed on a purchase invoice now (purchasesService.invoiceOpen), in its currency. `debt`: the id a payment names it with, while it is among the open debts this member reads. */
export type InvoiceOpen = { state: "known"; open: string; debt?: string } | { state: "none"; debt?: string } | { state: "unknown" };

export type InvoiceStatus = "draft" | "posted" | "cancelled";
/** `balanceDue` is frozen at the post (what went on the supplier's account that day): never what is still owed (purchasesService.invoiceOpen). */
export type PurchaseInvoiceRow = {
  /** T009: the date on the supplier's own invoice: an automatic due date is counted from it; invoiceDate is the day of recording (the entry, the rate, the period) */
  supplierInvoiceDate?: string | null;
  id: string; number: string | null; status: InvoiceStatus; supplierId: string; supplierName: string; supplierInvoiceNo: string | null;
  invoiceDate: string | null; currency: Currency; total: number; balanceDue: number; createdAt: string;
  /** M2: posted: the date it is due (null: a supplier without terms at its post, due on its invoice date + his terms now); draft: null = automatic (the date + the supplier's terms, resolved at post) */
  dueDate: string | null;
  /** T009: posted: the day it is due by its own dates, as the server and its aging read it (the stored due date, else the supplier's invoice date); null: by invoiceDate + his terms now */
  knownDueDate?: string | null;
  /** M2: the supplier's payment terms now (a draft's automatic due date follows them; so does a posted invoice without a stored date, as the aging counts it) */
  supplierTermsDays: number | null;
  /** T013: its goods come in with it, or later by receipt notes */
  receiptMode?: ReceiptMode;
  /** a posted later one: how much of it arrived (null: none, or the member may not read it) */
  receipt?: ReceiptState | null;
};
export type ReceiptMode = "immediate" | "later";
/** Quantities, each line in its own unit («40 of 100»). */
export type ReceiptState = { status: "none" | "partial" | "done"; ordered: number; received: number; short: number };
export type PurchaseInvoiceLine = {
  id: string; lineNo: number; itemId: string; itemCode: string; itemName: string; unitId: string; unitName: string; qty: number; factor: number; baseQty: number;
  unitCost: number; discount: number; taxId: string | null; gross: number; discountAmount: number; net: number; taxAmount: number; lineTotal: number;
  batchNo: string | null; expiryDate: string | null; batchId: string | null; orderLineId: string | null; unitCostBase: number | null; allocatedExtra: number | null; note: string | null; trackBatches: boolean;
  /** T013: where it is received: its own warehouse, else the invoice's */
  warehouseId: string; warehouseName: string;
  /** of a posted later purchase, in the line's unit */
  receipt?: { received: number; short: number; open: number } | null;
};
export type ExtraCost = { lineNo: number; description: string | null; amount: number; paidBy: "cash" | "supplier"; cashAccountId: string | null; accountId: string };
export type InvoicePayment = { lineNo: number; method: string; cashAccountId: string | null; currency: Currency; amount: number; reference: string | null };
export type PurchaseInvoiceDetail = PurchaseInvoiceRow & {
  /** its version, as the server wrote it */
  updatedAt?: string;
  /** T013: when a later purchase is awaited */
  expectedArrivalDate?: string | null;
  /** M7: the supplier's tax number and registration as the document shows them (snapshot first); supplierName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  branchId: string; warehouseId: string; warehouseName: string; orderId: string | null; orderNumber: string | null; exchangeRate: number | null; notes: string | null;
  subtotal: number; discountTotal: number; taxTotal: number; extraCostsTotal: number;
  /** the part of the extra costs the supplier paid, in the invoice's currency: inside balanceDue, outside total */
  supplierExtraAmount: number;
  /** paid when it was posted; later payments are not in it */
  paidAmount: number; totalBase: number | null;
  cancelReason: string | null; createdBy: string | null; supplierActive: boolean;
  /** the names of the boxes its payments and costs came from, a stopped box too */
  boxNames: Record<string, string>;
  lines: PurchaseInvoiceLine[]; extraCosts: ExtraCost[]; payments: InvoicePayment[];
  /** the draft's payments (saved with the draft, written as rows at post) */
  draftPayments: { method: "cash" | "bank"; amount: number; cash_account_id?: string; reference?: string }[];
  /** what the purchase returns and credit notes of it took, per original line (base quantity) */
  returnedBase: Record<string, number>;
  /** T013: what an import says of itself (absent in previews that know none) */
  importOf?: ImportOf;
};
export type ImportOf = { isImport: boolean; incoterm: string | null; billOfLading: string | null; customsNo: string | null };

/** What an invoice no longer a draft holds, as far as the purchase form decides it (repository.storedInvoice). */
export type StoredPurchase = {
  status: string; number: string | null; mine: boolean; warehouseId: string; supplierId: string; supplierInvoiceNo: string | null; supplierInvoiceDate?: string | null; invoiceDate: string | null; dueDate: string | null;
  exchangeRate: number | null; orderId: string | null; notes: string | null; currency: string; receiptMode?: string; expectedArrivalDate?: string | null;
  /** what the server fills when the form leaves it out: the day of the post, the date + the supplier's terms, the rate of the date */
  auto: { date: string | null; dueDate: string | null; rate: number | null; extraBox: string | null };
  lines: { itemId: string; unitId: string; qty: number; unitCost: number; discount: number; taxId: string | null; batchNo: string | null; expiryDate: string | null; orderLineId: string | null;
    /** null: the invoice's */ warehouseId: string | null }[];
  extraCosts: { description: string | null; amount: number; paidBy: string; cashAccountId: string | null }[];
  payments: { method: string; amount: number; cashAccountId: string | null; reference: string | null }[];
};

export type PriceSuggestion = { item_id: string; unit_id: string; old_cost: number; new_cost: number; current_price: number | null; price_currency: Currency; margin_pct: number | null };

/** T013: what came in of an invoice line in one batch (null: the item keeps none), and what of it went back; base quantities */
export type ReceivedBatch = { lineId: string; batchId: string | null; batchNo: string | null; expiry: string | null; received: number; returned: number };
/** T013: `claim_credit` is the credit note a supplier gives by accepting a claim: made and cancelled by the claim's settlement */
export type ReturnKind = "goods" | "price_credit" | "claim_credit";
export type ReturnRow = {
  id: string; number: string; kind: ReturnKind; /** only a claim's credit note can be cancelled */ cancelled?: boolean; supplierId: string; supplierName: string; originalInvoiceId: string | null;
  originalNumber: string | null; returnDate: string; currency: Currency; total: number;
};
export type ReturnLine = { lineNo: number; itemName: string; unitName: string; qty: number; unitCost: number; taxAmount: number; lineTotal: number; batchNo: string | null };
export type ReturnDetail = ReturnRow & {
  /** T013: the claim whose acceptance it is */
  claim?: { id: string; number: string } | null;
  /** M7: the supplier's tax number and registration as the return shows them (snapshot first); supplierName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  /** T013 PR 5a: of a claim's credit note, the part of its total that is freight and expenses */
  freightAmount?: number;
  branchId: string; subtotal: number; discountTotal: number;
  supplierRef: string | null; notes: string | null; warehouseName: string | null; taxTotal: number; inventoryAmount: number; cogsAmount: number; lines: ReturnLine[] };

export type SupplierPaymentRow = {
  id: string; number: string | null; status: string; supplierId: string; supplierName: string; date: string; currency: Currency; amount: number;
  discount: number; reference: string | null; hasAttachment: boolean;
};
export type SupplierPaymentDetail = SupplierPaymentRow & {
  /** M7: the supplier's tax number and registration as the document shows them (snapshot first); supplierName is the snapshot's name too */
  partyIdentity?: DocPartyIdentity;
  /** the company as the voucher was issued (T7-A1): what its paper shows */
  sellerSnapshot?: unknown;
  branchId: string; cancelReason: string | null;
  boxName: string; notes: string | null; exchangeRate: number | null;
  /** `debt` of a credit line: a supplier's bill (T013 PR 4b), another debt, or null: this member may not read which. `ref`: the bill's number on his paper; `billId`: its page */
  allocations: { documentType: string; documentId: string; number: string | null; amount: number; debt?: "bill" | "other" | null; ref?: string | null; billId?: string }[];
};

/** report_ap_aging (20270120000006 E). */
export type ApAgingRow = {
  supplier_id: string; code: string; name: string; currency: Currency; balance: number; not_due: number; d0_30: number; d31_60: number; d61_90: number;
  d90_plus: number; overdue: number; due_7d: number; advance: number;
  items?: import("@/features/purchases/purchase-model").ApItem[];
};
export type ApAging = { rows: ApAgingRow[]; totals?: { currency: Currency; balance: number; overdue: number; due_7d: number; suppliers?: number }[]; truncated?: boolean;
  /** the caller does not cover every branch: what other branches paid or returned is not in it */
  branch_scoped?: boolean };

export type PurchasesSummaryGroup = "supplier" | "item" | "day";
export type PurchasesSummary = {
  from: string; to: string; group_by: PurchasesSummaryGroup;
  rows: { key: string; label: string; code?: string | null; qty?: number; invoices: number; purchases: number; returns: number; net: number }[];
  totals: { invoices: number; purchases: number; returns: number; net: number };
  truncated?: boolean;
};

/** One row of the shortages (report_low_stock) the «حوّل النقص إلى أمر» screen shows. */
export type ShortageResult = { orders: { id: string; number: string; supplier_id: string; lines: number }[]; unassigned: string[]; on_order: string[];
  /** T009: short items that are not bought (named only when there are some) */
  not_purchasable?: string[] };
