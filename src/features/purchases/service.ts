import "server-only";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { ApAging, ApAgingRow, PriceSuggestion, PurchasesSummary, PurchasesSummaryGroup, SupplierStatement } from "@/types/purchases";
import { percentToFraction } from "./purchase-model";
import type { ApItem } from "./purchase-model";
import { purchasesRepo } from "./repository";
import type { OrderInput, PaymentInput, PurchaseInvoiceInput, ReturnInput, SupplierInput } from "./schemas";

type Res<T = Json> = Promise<ActionResult<T>>;
const compact = (o: Record<string, Json | undefined>): Record<string, Json> =>
  Object.fromEntries(Object.entries(o).filter(([, v]) => v !== undefined)) as Record<string, Json>;

/** The p_supplier of supplier_upsert: only the keys the input carries (absent = unchanged, null = cleared). */
export function supplierPayload(i: Omit<SupplierInput, "companyId">): Json {
  return compact({
    id: i.id, name: i.name, code: i.code, phone: i.phone, address: i.address, notes: i.notes, currency: i.currency,
    payment_terms_days: i.paymentTermsDays, is_active: i.isActive,
    // M6 (20270121000006)
    tax_number: i.taxNumber, commercial_registration: i.commercialRegistration, contact_name: i.contactName, email: i.email,
    bank_name: i.bankName, bank_account_no: i.bankAccountNo, iban: i.iban,
  });
}

/** The p_order of purchase_order_save (20270120000003 D). */
export function orderPayload(i: Omit<OrderInput, "companyId">): Json {
  return compact({
    id: i.id, request_id: i.requestId, warehouse_id: i.warehouseId, supplier_id: i.supplierId, order_date: i.orderDate,
    expected_date: i.expectedDate, notes: i.notes, status: i.status,
    lines: i.lines?.map((l) => compact({ item_id: l.itemId, unit_id: l.unitId, qty: Number(l.qty), unit_cost: l.unitCost === undefined ? undefined : Number(l.unitCost), note: l.note })),
  });
}

/**
 * The p_invoice of purchase_invoice_save_draft (20270120000004 D). The discount the person typed is a PERCENT; the RPC stores a FRACTION
 * (carry 4): an invalid percent is refused here with the server's own shape ({line, field:'discount', code:'invalid'}).
 */
export function invoicePayload(i: PurchaseInvoiceInput): { ok: true; payload: Json } | { ok: false; errors: { line: number; field: string; code: string }[] } {
  const errors: { line: number; field: string; code: string }[] = [];
  const lines = i.lines.map((l, k) => {
    const fraction = percentToFraction(l.discountPercent ?? "");
    if (fraction === null) errors.push({ line: k + 1, field: "discount", code: "invalid" });
    return compact({
      item_id: l.itemId, unit_id: l.unitId, qty: Number(l.qty), unit_cost: Number(l.unitCost), discount: fraction && fraction !== "0" ? fraction : undefined,
      tax_id: l.taxId, batch_no: l.batchNo, expiry_date: l.expiryDate, order_line_id: l.orderLineId, note: l.note,
    });
  });
  if (errors.length > 0) return { ok: false, errors };
  return {
    ok: true,
    payload: compact({
      id: i.id, request_id: i.requestId, warehouse_id: i.warehouseId, supplier_id: i.supplierId, supplier_invoice_no: i.supplierInvoiceNo,
      invoice_date: i.invoiceDate, due_date: i.dueDate, exchange_rate: i.exchangeRate === undefined ? undefined : Number(i.exchangeRate), order_id: i.orderId, notes: i.notes,
      lines,
      extra_costs: i.extraCosts.map((x) => compact({ description: x.description, amount: Number(x.amount), paid_by: x.paidBy, cash_account_id: x.paidBy === "cash" ? x.cashAccountId : undefined })),
      payments: i.payments.map((p) => compact({ method: p.method, amount: Number(p.amount), cash_account_id: p.cashAccountId, reference: p.reference })),
    }),
  };
}

/** The p_return of purchase_return_post (20270120000005 A): only the keys of its kind (a key of the other kind is refused not_allowed). */
export function returnPayload(i: Omit<ReturnInput, "companyId" | "requestId">): Json {
  const common = { kind: i.kind, invoice_id: i.invoiceId, supplier_id: i.invoiceId ? undefined : i.supplierId, return_date: i.returnDate, supplier_ref: i.supplierRef, notes: i.notes };
  if (i.kind === "price_credit") {
    return compact({ ...common, branch_id: i.invoiceId ? undefined : i.branchId, amount: i.amount === undefined ? undefined : Number(i.amount), tax_id: i.taxId });
  }
  // a line of the invoice, or (no invoice) an item with its price and, for a batch item, its batch (20270120000005 A)
  return compact({ ...common, warehouse_id: i.warehouseId, lines: (i.lines ?? []).map((l) => ("originalLineId" in l
    ? { original_line_id: l.originalLineId, qty: Number(l.qty) }
    : compact({ item_id: l.itemId, unit_id: l.unitId, qty: Number(l.qty), unit_cost: Number(l.unitCost), tax_id: l.taxId, batch_id: l.batchId }))) });
}

/** The p_payment of supplier_payment_post (20270120000006 C). */
export function paymentPayload(i: Omit<PaymentInput, "companyId">): Json {
  return compact({
    request_id: i.requestId, supplier_id: i.supplierId, cash_account_id: i.cashAccountId, amount: Number(i.amount), payment_date: i.paymentDate,
    reference: i.reference, notes: i.notes, attachment_path: i.attachmentPath, discount_earned: i.discountEarned === undefined ? undefined : Number(i.discountEarned),
    allocations: i.allocations?.map((a) => ({ document_type: a.documentType, document_id: a.documentId, amount: Number(a.amount) })),
  });
}

const repo = purchasesRepo;
const asRes = <T,>(r: Res) => r as unknown as Res<T>;

export const purchasesService = {
  currentUserId: repo.currentUserId,
  suppliers: repo.suppliers,
  /** The suppliers list whole, for the Excel export (the same filters as `suppliers`). */
  suppliersAll: repo.suppliersAll,
  supplier: repo.supplier,
  supplierOpening: repo.supplierOpening,
  supplierBanks: repo.supplierBanks,
  orders: repo.orders,
  order: repo.order,
  invoices: repo.invoices,
  invoice: repo.invoice,
  returns: repo.returns,
  returnDoc: repo.returnDoc,
  payments: repo.payments,
  payment: repo.payment,
  companyZone: repo.companyZone,
  itemFlags: repo.itemFlags,
  itemBatches: repo.itemBatches,
  findSupplier: repo.findSupplier,

  saveSupplier: (companyId: string, i: Omit<SupplierInput, "companyId">) =>
    asRes<{ id: string; code: string; created: boolean; bank_changed?: boolean }>(repo.upsertSupplier(companyId, supplierPayload(i))),
  deactivateSupplier: repo.deactivateSupplier,
  setOpening: (companyId: string, i: { requestId: string; supplierId: string; branchId?: string; lines: { amount: string; dueDate?: string; reference?: string }[] }) =>
    repo.openingSet(companyId, compact({
      request_id: i.requestId, supplier_id: i.supplierId, branch_id: i.branchId,
      lines: i.lines.map((l) => compact({ amount: Number(l.amount), due_date: l.dueDate, reference: l.reference })),
    })),
  undoOpening: repo.openingUndo,
  importValidate: (companyId: string, kind: "suppliers" | "customers", rows: Record<string, string>[]) =>
    kind === "suppliers" ? repo.importSuppliersValidate(companyId, rows) : repo.importCustomersValidate(companyId, rows),
  importApply: (companyId: string, kind: "suppliers" | "customers", rows: Record<string, string>[], requestId: string, fileName?: string) => {
    const body = compact({ rows, request_id: requestId, file_name: fileName });
    return kind === "suppliers" ? repo.importSuppliersApply(companyId, body) : repo.importCustomersApply(companyId, body);
  },

  async statement(companyId: string, supplierId: string, from: string | null, to: string | null): Promise<ActionResult<SupplierStatement>> {
    return (await repo.statement(companyId, supplierId, from, to)) as unknown as ActionResult<SupplierStatement>;
  },

  saveOrder: (companyId: string, i: Omit<OrderInput, "companyId">) => repo.saveOrder(companyId, orderPayload(i)),
  closeOrder: repo.closeOrder,
  ordersFromShortages: repo.ordersFromShortages,

  async saveInvoiceDraft(companyId: string, i: PurchaseInvoiceInput): Res {
    const p = invoicePayload(i);
    if (!p.ok) return fail("VALIDATION_FAILED", { errors: p.errors });
    return repo.saveInvoiceDraft(companyId, p.payload);
  },
  /**
   * «احفظ ورحّل» as ONE idempotent step (Review Focus 2): the save carries the form's request id (a second press finds the same draft) and the
   * post its own (a second press is replayed: replayed:true, nothing written). Whatever the timing, one press or two make ONE invoice.
   */
  async confirmInvoice(companyId: string, i: PurchaseInvoiceInput, postRequestId: string): Res<{ draftId: string; post: Json | null; failed?: ActionResult<Json> }> {
    const saved = await purchasesService.saveInvoiceDraft(companyId, i);
    if (!saved.ok) return saved;
    const draftId = String((saved.data as { id?: unknown } | null)?.id ?? "");
    const posted = await repo.postInvoice(companyId, draftId, postRequestId);
    // the draft stays saved when the post is refused: the form keeps it (its id) and says why
    if (!posted.ok) return ok({ draftId, post: null, failed: posted });
    return ok({ draftId, post: posted.data }, posted.warnings);
  },
  postInvoice: repo.postInvoice,
  cancelInvoice: repo.cancelInvoice,
  setDefaultPrice: (companyId: string, itemId: string, unitId: string, price: string) => repo.setDefaultPrice(companyId, itemId, unitId, Number(price)),

  postReturn: (companyId: string, requestId: string, i: Omit<ReturnInput, "companyId" | "requestId">) => repo.postReturn(companyId, returnPayload(i), requestId),
  postPayment: (companyId: string, i: Omit<PaymentInput, "companyId">) => repo.postPayment(companyId, paymentPayload(i)),
  paymentAttachmentPath: repo.paymentAttachmentPath,
  signAttachment: repo.signAttachment,

  /** report_ap_aging; null when the member may not read it (INSUFFICIENT_PERMISSION) or it failed. */
  async apAging(companyId: string, filters: { branchIds?: string[]; supplierId?: string } = {}): Promise<ApAging | null> {
    const res = await repo.apAging(companyId, compact({ branch_ids: filters.branchIds?.length ? filters.branchIds : undefined, supplier_id: filters.supplierId }));
    return res.ok ? (res.data as unknown as ApAging) : null;
  },
  /** The same read with its refusal kept (the Excel export answers 403 or 429 as the RPC did). */
  async apAgingResult(companyId: string, filters: { branchIds?: string[] } = {}): Promise<ActionResult<ApAging>> {
    return (await repo.apAging(companyId, compact({ branch_ids: filters.branchIds?.length ? filters.branchIds : undefined }))) as unknown as ActionResult<ApAging>;
  },
  /** One supplier's open debts (the payment form): his row of the aging, with its items. */
  async supplierDebts(companyId: string, supplierId: string): Promise<ActionResult<{ row: ApAgingRow | null; items: ApItem[] }>> {
    const res = await repo.apAging(companyId, { supplier_id: supplierId });
    if (!res.ok) return res;
    const row = ((res.data as unknown as ApAging).rows ?? [])[0] ?? null;
    return ok({ row, items: row?.items ?? [] });
  },
  async summary(companyId: string, f: { from?: string; to?: string; groupBy?: PurchasesSummaryGroup; branchIds?: string[] }): Promise<ActionResult<PurchasesSummary>> {
    return (await repo.summary(companyId, compact({ from: f.from, to: f.to, group_by: f.groupBy, branch_ids: f.branchIds?.length ? f.branchIds : undefined }))) as unknown as ActionResult<PurchasesSummary>;
  },
};

export type { PriceSuggestion };
