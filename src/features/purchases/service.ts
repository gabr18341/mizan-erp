import "server-only";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { alreadyDone, nameKept, nameRecorded, onDraft, savedVersion, saveOneDraft, withRow } from "@/lib/actions/recorded";
import type { OneDraft, Stored } from "@/lib/actions/recorded";
import type { Json } from "@/types/database";
import type { ApAging, InvoiceOpen, ApAgingRow, PriceSuggestion, PurchasesSummary, PurchasesSummaryGroup, StoredPurchase, SupplierStatement } from "@/types/purchases";
import { apItemCap, centsText, percentToFraction } from "./purchase-model";
import type { ApItem } from "./purchase-model";
import { countryCode } from "@/lib/text/countries";
import type { ClaimList } from "@/types/claims";
import type { ImportExpensesReport, ImportGroup, ImportState } from "@/types/import-costs";
import { IMPORT_EXPENSES_EXPORT_CAP } from "./export";
import { purchasesRepo } from "./repository";
import type { ClaimInput, ClaimSettleInput, DistributionInput, ImportExpenseInput, OrderInput, PaymentInput, PurchaseInvoiceInput, ReturnInput, SupplierInput } from "./schemas";

type Res<T = Json> = Promise<ActionResult<T>>;
/** T009: the suppliers a report covers, by their kind, country and category. */
export type SupplierOf = { kind?: string; country?: string; categoryId?: string };
const supplierOf = (f: SupplierOf) => ({ supplier_kind: f.kind || undefined, country: f.country || undefined, category_id: f.categoryId || undefined });
const compact = (o: Record<string, Json | undefined>): Record<string, Json> =>
  Object.fromEntries(Object.entries(o).filter(([, v]) => v !== undefined)) as Record<string, Json>;

/** The p_supplier of supplier_upsert: only the keys the input carries (absent = unchanged, null = cleared). */
export function supplierPayload(i: Omit<SupplierInput, "companyId">): Json {
  return compact({
    id: i.id, request_id: i.requestId, name: i.name, code: i.code, phone: i.phone, address: i.address, notes: i.notes, currency: i.currency,
    payment_terms_days: i.paymentTermsDays, is_active: i.isActive,
    // M6 (20270121000006)
    tax_number: i.taxNumber, commercial_registration: i.commercialRegistration, contact_name: i.contactName, email: i.email,
    bank_name: i.bankName, bank_account_no: i.bankAccountNo, iban: i.iban,
    supplier_kind: i.supplierKind, country: i.country, category_id: i.categoryId, credit_limit: i.creditLimit === undefined || i.creditLimit === null ? i.creditLimit : Number(i.creditLimit),
  });
}

/** T009: a file names a country in words; the database keeps its ISO code. */
const withCountryCodes = (rows: Record<string, string>[]) => rows.map((r) => (r.country ? { ...r, country: countryCode(r.country) } : r));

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
      // T013: said exactly when the page said it (null = the invoice's). Nothing is filled in for an older page: without the key the server refuses to let it
      // undo a draft of several warehouses (ref 44)
      warehouse_id: l.warehouseId,
    });
  });
  if (errors.length > 0) return { ok: false, errors };
  return {
    ok: true,
    payload: compact({
      id: i.id, request_id: i.requestId, warehouse_id: i.warehouseId, supplier_id: i.supplierId, supplier_invoice_no: i.supplierInvoiceNo,
      invoice_date: i.invoiceDate, supplier_invoice_date: i.supplierInvoiceDate, due_date: i.dueDate, exchange_rate: i.exchangeRate === undefined ? undefined : Number(i.exchangeRate), order_id: i.orderId, notes: i.notes,
      // T013: as the page said them, or not at all (the server knows an older page by their absence)
      receipt_mode: i.receiptMode, expected_arrival_date: i.expectedArrivalDate,
      lines,
      extra_costs: i.extraCosts.map((x) => compact({ description: x.description, amount: Number(x.amount), paid_by: x.paidBy, cash_account_id: x.paidBy === "cash" ? x.cashAccountId : undefined })),
      payments: i.payments.map((p) => compact({ method: p.method, amount: Number(p.amount), cash_account_id: p.cashAccountId, reference: p.reference })),
    }),
  };
}

/**
 * The invoice the form sends IS the stored one. Everything the form decides is compared; what it leaves to the server (the date, the due date,
 * the rate, the box of an extra cost) is compared with what the server fills in, so clearing a typed date or rate is a change too. Not told apart: the
 * due date where the quick form shows none.
 */
export function samePurchase(i: PurchaseInvoiceInput, p: StoredPurchase): boolean {
  const id = (a?: string | null, b?: string | null) => (a ?? "").toLowerCase() === (b ?? "").toLowerCase();
  const text = (a?: string | null, b?: string | null) => (a ?? "").trim() === (b ?? "").trim();
  return id(i.warehouseId, p.warehouseId) && id(i.supplierId, p.supplierId) && id(i.orderId, p.orderId) && text(i.supplierInvoiceNo, p.supplierInvoiceNo) && text(i.notes, p.notes)
    && (i.invoiceDate ?? p.auto.date) === p.invoiceDate && (i.dueDate === undefined || (i.dueDate ?? p.auto.dueDate) === p.dueDate)
    && (i.receiptMode ?? "immediate") === (p.receiptMode ?? "immediate") && (i.expectedArrivalDate === undefined || i.expectedArrivalDate === (p.expectedArrivalDate ?? null))
    && (i.supplierInvoiceDate === undefined || i.supplierInvoiceDate === (p.supplierInvoiceDate ?? null))
    && (p.currency !== "USD" || (i.exchangeRate === undefined ? p.auto.rate : Number(i.exchangeRate)) === p.exchangeRate)
    && i.lines.length === p.lines.length && i.lines.every((l, k) => {
      const s = p.lines[k];
      return id(l.itemId, s.itemId) && id(l.unitId, s.unitId) && Number(l.qty) === s.qty && Number(l.unitCost) === s.unitCost && Number(percentToFraction(l.discountPercent ?? "") ?? "0") === s.discount
        && id(l.taxId, s.taxId) && text(l.batchNo, s.batchNo) && text(l.expiryDate, s.expiryDate) && id(l.orderLineId, s.orderLineId) && id(l.warehouseId ?? i.warehouseId, s.warehouseId ?? p.warehouseId);
    })
    && i.extraCosts.length === p.extraCosts.length && i.extraCosts.every((x, k) => {
      const s = p.extraCosts[k];
      return Number(x.amount) === s.amount && x.paidBy === s.paidBy && text(x.description, s.description) && (x.paidBy !== "cash" || id(x.cashAccountId || p.auto.extraBox, s.cashAccountId));
    })
    && i.payments.length === p.payments.length && i.payments.every((x, k) => {
      const s = p.payments[k];
      return x.method === s.method && Number(x.amount) === s.amount && (!x.cashAccountId || id(x.cashAccountId, s.cashAccountId)) && text(x.reference, s.reference);
    });
}

type RpcInvoice = { supplier_id?: string; warehouse_id?: string; total?: number; paid_amount?: number; extra_costs_total?: number; /** T013: named only by a later one */ receipt_mode?: string; expected_arrival_date?: string | null; lines?: { item_id: string; unit_id: string; qty: number; unit_cost: number; line_total: number; /** only where it is not the invoice's */ warehouse_id?: string | null }[] };
/** The post took what the save stored, by the two answers: another member's save in between posts content this user did not see. */
function postedAsSaved(saved: Json, posted: Json): boolean {
  const key = (d: RpcInvoice) => JSON.stringify([d.supplier_id, d.warehouse_id, d.total, d.paid_amount, d.extra_costs_total, d.receipt_mode ?? "immediate", d.expected_arrival_date ?? null, d.lines?.map((l) => [l.item_id, l.unit_id, l.qty, l.unit_cost, l.line_total, l.warehouse_id ?? null])]);
  return key((saved ?? {}) as RpcInvoice) === key((posted ?? {}) as RpcInvoice);
}

/** The p_return of purchase_return_post (20270120000005 A): only the keys of its kind (a key of the other kind is refused not_allowed). */
export function returnPayload(i: Omit<ReturnInput, "companyId" | "requestId">): Json {
  const common = { kind: i.kind, invoice_id: i.invoiceId, supplier_id: i.invoiceId ? undefined : i.supplierId, return_date: i.returnDate, supplier_ref: i.supplierRef, notes: i.notes };
  if (i.kind === "price_credit") {
    return compact({ ...common, branch_id: i.invoiceId ? undefined : i.branchId, amount: i.amount === undefined ? undefined : Number(i.amount), tax_id: i.taxId });
  }
  // a line of the invoice, or (no invoice) an item with its price and, for a batch item, its batch (20270120000005 A)
  return compact({ ...common, warehouse_id: i.warehouseId, lines: (i.lines ?? []).map((l) => ("originalLineId" in l
    ? compact({ original_line_id: l.originalLineId, qty: Number(l.qty), batch_id: l.batchId })
    : compact({ item_id: l.itemId, unit_id: l.unitId, qty: Number(l.qty), unit_cost: Number(l.unitCost), tax_id: l.taxId, batch_id: l.batchId }))) });
}

/** The p_claim of purchase_claim_post (T013 PR 3). */
export function claimPayload(i: Omit<ClaimInput, "companyId">): Json {
  return compact({
    request_id: i.requestId, invoice_id: i.invoiceId, claim_date: i.claimDate, notes: i.notes, outcome: i.outcome, supplier_ref: i.outcome === "open" ? undefined : i.supplierRef,
    includes_expenses: i.includesExpenses,
    lines: i.lines.map((l) => ({ invoice_line_id: l.invoiceLineId, unit_id: l.unitId, qty: Number(l.qty), reason: l.reason })),
  });
}
/** The p_distribution of expense_distribution_post (T013 PR 4a). */
export function distributionPayload(i: Omit<DistributionInput, "companyId">): Json {
  return compact({
    request_id: i.requestId, invoice_id: i.invoiceId, receipt_note_id: i.receiptNoteId, distribution_date: i.date, notes: i.notes,
    sources: i.sources.map((s) => compact({ journal_line_id: s.journalLineId, amount_base: Number(s.amount), basis: s.basis, shares: s.shares?.map((h) => ({ invoice_line_id: h.invoiceLineId, amount: Number(h.amount) })) })),
    weights: i.weights?.length ? i.weights.map((w) => ({ invoice_line_id: w.invoiceLineId, weight_kg: Number(w.weightKg) })) : undefined,
    replaces: i.replaces ? { distribution_id: i.replaces.distributionId, reason: i.replaces.reason } : undefined,
  });
}
/** The p_expense of import_expense_post (T013 PR 4b): a box takes no tax and none of the days of a supplier's paper. */
export function importExpensePayload(i: Omit<ImportExpenseInput, "companyId" | "cashConfirm">): Json {
  const bill = i.payee.type === "supplier";
  return compact({
    request_id: i.requestId, account_id: i.accountId, currency: i.currency, amount: Number(i.amount),
    payee: i.payee.type === "supplier" ? { type: "supplier", supplier_id: i.payee.supplierId, branch_id: i.payee.branchId } : { type: "cash", cash_account_id: i.payee.cashAccountId },
    tax_amount: bill && i.taxAmount !== undefined ? Number(i.taxAmount) : undefined, exchange_rate: i.exchangeRate === undefined ? undefined : Number(i.exchangeRate),
    expense_date: i.date, document_date: bill ? i.documentDate : undefined, due_date: bill ? i.dueDate : undefined, reference: i.reference, description: i.description, attachment_path: i.attachmentPath,
  });
}
/** The p_settle of purchase_claim_settle. */
export function claimSettlePayload(i: Omit<ClaimSettleInput, "companyId">): Json {
  return compact({ request_id: i.requestId, claim_id: i.claimId, outcome: i.outcome, amount: Number(i.amount), settle_date: i.settleDate, supplier_ref: i.supplierRef });
}

/** The p_payment of supplier_payment_post (20270120000006 C). */
export function paymentPayload(i: Omit<PaymentInput, "companyId">): Json {
  return compact({
    request_id: i.requestId, supplier_id: i.supplierId, cash_account_id: i.cashAccountId, amount: Number(i.amount), payment_date: i.paymentDate,
    reference: i.reference, notes: i.notes, attachment_path: i.attachmentPath, discount_earned: i.discountEarned === undefined ? undefined : Number(i.discountEarned),
    confirm_surplus: i.confirmSurplus === undefined ? undefined : Number(i.confirmSurplus),
    allocations: i.allocations?.map((a) => ({ document_type: a.documentType, document_id: a.documentId, amount: Number(a.amount) })),
  });
}

const repo = purchasesRepo;
/** What the invoice holds now against what the form sends. */
async function storedInvoice(companyId: string, id: string, i: PurchaseInvoiceInput): Promise<Stored | null> {
  const p = await repo.storedInvoice(companyId, id);
  return p && { id, number: p.number, status: p.status, mine: p.mine, same: samePurchase(i, p) };
}
const asRes = <T,>(r: Res) => r as unknown as Res<T>;

/** T013 PR 5b: what the report of import expenses covers; the branch is the expense's own. */
export type ImportFilters = { from?: string; to?: string; branchIds?: string[]; state?: ImportState; groupBy?: ImportGroup };
const importExpenses = (companyId: string, f: ImportFilters & { limit?: number; offset?: number } = {}) => repo.importExpenses(companyId, compact({ date_from: f.from, date_to: f.to,
  branch_ids: f.branchIds?.length ? f.branchIds : undefined, state: f.state, group_by: f.groupBy, limit: f.limit, offset: f.offset }));
/** The file of that report: its expenses 200 at a time, up to the cap; `cut` when there are more. */
async function importExpensesAll(companyId: string, f: ImportFilters): Promise<ActionResult<ImportExpensesReport & { cut: boolean }>> {
  const first = await importExpenses(companyId, { ...f, limit: 200 });
  if (!first.ok) return first;
  const rows = [...first.data.rows], { count } = first.data.totals;
  while (rows.length < Math.min(count, IMPORT_EXPENSES_EXPORT_CAP)) {
    const next = await importExpenses(companyId, { ...f, limit: 200, offset: rows.length });
    if (!next.ok) return next;
    if (next.data.rows.length === 0) break;
    rows.push(...next.data.rows);
  }
  return ok({ ...first.data, rows, cut: count > rows.length });
}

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
  invoicesAll: repo.invoicesAll,
  invoice: repo.invoice,
  returns: repo.returns,
  returnDoc: repo.returnDoc,
  receivedBatches: repo.receivedBatches,
  /** The claims of one purchase; those of a page, with what is open of all of them. */
  invoiceClaims: (companyId: string, invoiceId: string) => repo.claims(companyId, { invoiceId, limit: 1000 }),
  async claims(companyId: string, opts: { open: boolean; branchId: string | null }): Promise<ClaimList> {
    const [list, open] = await Promise.all([repo.claims(companyId, opts), repo.claimsOpen(companyId, opts.branchId)]);
    return { ...list, open };
  },
  claim: repo.claim,
  claimBasis: repo.claimBasis,
  payments: repo.payments,
  payment: repo.payment,
  companyZone: repo.companyZone,
  itemFlags: repo.itemFlags,
  itemBatches: repo.itemBatches,

  saveSupplier: async (companyId: string, i: Omit<SupplierInput, "companyId">) =>
    nameKept(await asRes<{ id: string; code: string; created: boolean; bank_changed?: boolean }>(repo.upsertSupplier(companyId, supplierPayload(i))),
      (id) => withRow(repo.recordedAs("suppliers", companyId, id), (x) => repo.supplier(companyId, x)), i.name),
  deactivateSupplier: repo.deactivateSupplier,
  setOpening: async (companyId: string, i: { requestId: string; supplierId: string; branchId?: string; lines: { amount: string; dueDate?: string; reference?: string }[] }) =>
    nameRecorded(await repo.openingSet(companyId, compact({
      request_id: i.requestId, supplier_id: i.supplierId, branch_id: i.branchId,
      lines: i.lines.map((l) => compact({ amount: Number(l.amount), due_date: l.dueDate, reference: l.reference })),
    })), () => repo.recordedUnder("supplier_openings", companyId, i.requestId)),
  undoOpening: repo.openingUndo,
  importValidate: (companyId: string, kind: "suppliers" | "customers", rows: Record<string, string>[]) =>
    kind === "suppliers" ? repo.importSuppliersValidate(companyId, withCountryCodes(rows)) : repo.importCustomersValidate(companyId, rows),
  importApply: async (companyId: string, kind: "suppliers" | "customers", rows: Record<string, string>[], requestId: string, fileName?: string) => {
    const body = compact({ rows: kind === "suppliers" ? withCountryCodes(rows) : rows, request_id: requestId, file_name: fileName });
    return nameRecorded(await (kind === "suppliers" ? repo.importSuppliersApply(companyId, body) : repo.importCustomersApply(companyId, body)),
      () => repo.recordedUnder("import_jobs", companyId, requestId));
  },

  async statement(companyId: string, supplierId: string, from: string | null, to: string | null): Promise<ActionResult<SupplierStatement>> {
    return (await repo.statement(companyId, supplierId, from, to)) as unknown as ActionResult<SupplierStatement>;
  },

  saveOrder: async (companyId: string, i: Omit<OrderInput, "companyId">) =>
    nameRecorded(await repo.saveOrder(companyId, orderPayload(i)), () => repo.recordedUnder("purchase_orders", companyId, i.requestId)),
  closeOrder: repo.closeOrder,
  ordersFromShortages: repo.ordersFromShortages,

  /** The invoice on the form, saved as ONE draft whatever was edited since a lost answer (saveOneDraft). */
  async oneInvoice(companyId: string, i: PurchaseInvoiceInput): Promise<OneDraft> {
    const p = invoicePayload(i);
    if (!p.ok) return { refused: fail("VALIDATION_FAILED", { errors: p.errors }) };
    return saveOneDraft({
      draftId: i.id, version: i.version,
      save: (id, version) => repo.saveInvoiceDraft(companyId, { ...(p.payload as Record<string, Json>), ...onDraft(id, version) }),
      byRequest: () => repo.recordedUnder("purchase_invoices", companyId, i.requestId),
      stored: (id) => storedInvoice(companyId, id, i),
      draft: (id) => repo.draftNow("purchase_invoices", companyId, id),
    });
  },
  /** «احفظ كمسودة». An invoice an earlier press posted already with this content is opened as it is (`status` says it is posted). */
  async saveInvoiceDraft(companyId: string, i: PurchaseInvoiceInput): Res {
    const one = await purchasesService.oneInvoice(companyId, i);
    if ("refused" in one) return one.refused;
    return "posted" in one ? ok({ id: one.posted.id, number: one.posted.number, status: "posted", replayed: true }) : ok(one.saved);
  },
  /**
   * «احفظ ورحّل» as ONE idempotent step (Review Focus 2). The form sends ONE request id per invoice on the screen, whatever is edited. Whatever
   * the timing, the presses make one invoice that holds what was pressed last, or the refusal names the invoice an earlier press recorded.
   */
  async confirmInvoice(companyId: string, i: PurchaseInvoiceInput, postRequestId: string, confirm?: CashConfirm): Res<{ draftId: string; version?: string; post: Json | null; failed?: ActionResult<Json> }> {
    const replay = async (was: Stored): Res<{ draftId: string; post: Json | null }> => {
      // posted already with this content: its own post answers again (with the price suggestions) when it was this form's
      const again = await repo.postInvoice(companyId, was.id, postRequestId);
      return ok({ draftId: was.id, post: { ...(again.ok ? (again.data as Record<string, Json>) : { id: was.id, number: was.number }), replayed: true } });
    };
    const one = await purchasesService.oneInvoice(companyId, i);
    if ("refused" in one) return one.refused;
    if ("posted" in one) return replay(one.posted);
    const draftId = String((one.saved as { id?: unknown } | null)?.id ?? "");
    const posted = await repo.postInvoice(companyId, draftId, postRequestId, confirm);
    if (!posted.ok && posted.code === "DOCUMENT_NOT_DRAFT") {
      // another press won the race, or another member posted or cancelled it
      const done = await alreadyDone(draftId, (id) => storedInvoice(companyId, id, i), posted);
      return "posted" in done ? replay(done.posted) : done.refused;
    }
    // the draft stays saved when the post is refused: the form keeps it (its id) and says why
    if (!posted.ok) return ok({ draftId, ...savedVersion(one.saved), post: null, failed: posted });
    if (!postedAsSaved(one.saved, posted.data)) {
      const number = (posted.data as { number?: string } | null)?.number ?? null;
      return fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", recorded: { id: draftId, label: number, status: "posted" } });
    }
    return ok({ draftId, post: posted.data }, posted.warnings);
  },
  postInvoice: repo.postInvoice,
  cancelInvoice: repo.cancelInvoice,
  setDefaultPrice: (companyId: string, itemId: string, unitId: string, price: string) => repo.setDefaultPrice(companyId, itemId, unitId, Number(price)),

  postReturn: async (companyId: string, requestId: string, i: Omit<ReturnInput, "companyId" | "requestId">) =>
    nameRecorded(await repo.postReturn(companyId, returnPayload(i), requestId), () => repo.recordedUnder("purchase_returns", companyId, requestId)),
  postClaim: async (companyId: string, i: Omit<ClaimInput, "companyId">) =>
    nameRecorded(await repo.postClaim(companyId, claimPayload(i)), () => repo.recordedUnder("purchase_claims", companyId, i.requestId)),
  settleClaim: async (companyId: string, i: Omit<ClaimSettleInput, "companyId">) =>
    nameRecorded(await repo.settleClaim(companyId, claimSettlePayload(i)), () => repo.recordedUnder("purchase_claim_settlements", companyId, i.requestId)),
  cancelClaim: repo.cancelClaim,
  // T013 PR 4a
  /** null: it could not be read now (the calls of a minute are limited, and these are counted): the page stands and says so, and never «none» */
  distributions: (companyId: string, invoiceId: string) => repo.distributions(companyId, invoiceId).catch(() => null),
  entryDistributions: (companyId: string, entryId: string) => repo.entryDistributions(companyId, entryId).catch(() => "unread" as const),
  unallocated: repo.unallocated,
  // T013 PR 5b
  importCosts: repo.importCosts, importExpenses, importExpensesAll,
  noteLineIds: repo.noteLineIds,
  setImport: (companyId: string, i: { invoiceId: string; isImport: boolean; incoterm?: string; billOfLading?: string; customsNo?: string }) =>
    repo.setImport(companyId, i.invoiceId, i.isImport ? compact({ is_import: true, incoterm: i.incoterm, bill_of_lading: i.billOfLading, customs_declaration_no: i.customsNo }) : { is_import: false }),
  /** What the window opens with: the goods, and the newest expenses not distributed yet. */
  async distributionForm(companyId: string, i: { invoiceId: string; replacing?: string }) {
    const [lines, expenses] = await Promise.all([repo.shareLines(companyId, i.invoiceId, i.replacing), repo.unallocated(companyId, { limit: 200 })]);
    return expenses.ok ? ok({ lines, expenses: expenses.data }) : expenses;
  },
  findExpenses: (companyId: string, search: string) => repo.unallocated(companyId, search ? { limit: 200, search } : { limit: 200 }),
  postDistribution: (companyId: string, i: Omit<DistributionInput, "companyId">) => repo.postDistribution(companyId, distributionPayload(i)),
  cancelDistribution: repo.cancelDistribution,
  cancelSettlement: repo.cancelSettlement,
  // T013 PR 4b
  newExpenseForm: repo.newExpenseForm,
  postImportExpense: async (companyId: string, i: Omit<ImportExpenseInput, "companyId">) =>
    nameRecorded(await repo.postImportExpense(companyId, importExpensePayload(i), i.payee.type === "cash", i.cashConfirm),
      async () => (await repo.recordedUnder("purchase_expenses", companyId, i.requestId)) ?? repo.recordedUnder("vouchers", companyId, i.requestId)),
  cancelImportExpense: repo.cancelImportExpense,
  expenseDocs: repo.expenseDocs,
  expenseBill: repo.expenseBill,
  billAttachmentPath: repo.billAttachmentPath,
  /** What is still owed on a bill, in its currency, by the rule of an invoice (invoiceOpen). */
  async billOpen(companyId: string, b: { number: string; status: string; supplierId: string }): Promise<InvoiceOpen> {
    return purchasesService.openOf(companyId, b, (x) => x.source_type === "purchase_expense" && x.number === b.number);
  },
  postPayment: async (companyId: string, i: Omit<PaymentInput, "companyId">) =>
    nameRecorded(await repo.postPayment(companyId, paymentPayload(i), i.cashConfirm), () => repo.recordedUnder("vouchers", companyId, i.requestId)),
  paymentAttachmentPath: repo.paymentAttachmentPath,
  signAttachment: repo.signAttachment,

  /** report_ap_aging; null when the member may not read it (INSUFFICIENT_PERMISSION) or it failed. */
  async apAging(companyId: string, filters: { branchIds?: string[]; supplierId?: string } & SupplierOf = {}): Promise<ApAging | null> {
    const res = await repo.apAging(companyId, compact({ branch_ids: filters.branchIds?.length ? filters.branchIds : undefined, supplier_id: filters.supplierId, ...supplierOf(filters) }));
    return res.ok ? (res.data as unknown as ApAging) : null;
  },
  /** The same read with its refusal kept (the Excel export answers 403 or 429 as the RPC did). */
  async apAgingResult(companyId: string, filters: { branchIds?: string[] } & SupplierOf = {}): Promise<ActionResult<ApAging>> {
    return (await repo.apAging(companyId, compact({ branch_ids: filters.branchIds?.length ? filters.branchIds : undefined, ...supplierOf(filters) }))) as unknown as ActionResult<ApAging>;
  },
  /**
   * What is still owed on a posted purchase invoice NOW, in its currency: the invoice's `owed` in the supplier's open items (report_ap_aging,
   * private.supplier_open_items), the one rule of the payables aging, the payment form and the supplier's statement: what the post left on
   * his account, less the posted payments that name it, less the debits on account (returns, advances) applied to his oldest debt first.
   * Never `balanceDue`, which the post froze. Three answers: `known`; `none` = there is nothing to say (not posted: not asked at all) or this
   * member may not be told (no right to what suppliers are owed, or not every branch: another branch's payment would be missing from it);
   * `unknown` = the read failed or was refused for now (the reports are limited to 30 calls a minute, shared with the payables screen and the
   * payment form): the page stands and says so, never a figure.
   */
  invoiceOpen: (companyId: string, inv: { id: string; status: string; supplierId: string }): Promise<InvoiceOpen> =>
    purchasesService.openOf(companyId, inv, (x) => x.kind === "invoice" && x.invoice_id === inv.id),
  async openOf(companyId: string, inv: { status: string; supplierId: string }, isIt: (x: ApItem) => boolean): Promise<InvoiceOpen> {
    if (inv.status !== "posted") return { state: "none" };
    let res: ActionResult<unknown>;
    try { res = await repo.apAging(companyId, { supplier_id: inv.supplierId }); } catch { return { state: "unknown" }; }
    if (!res.ok) return { state: res.code === "INSUFFICIENT_PERMISSION" ? "none" : "unknown" };
    const aging = res.data as ApAging | null;
    if (!aging || !Array.isArray(aging.rows)) return { state: "unknown" };
    // an invoice with nothing left is not among the items (and a supplier owed nothing has no row)
    const item = aging.rows[0]?.items?.find(isIt), id = item?.invoice_id ?? item?.credit_id, debt = id ? { debt: id } : {};
    if (aging.branch_scoped !== false) return { state: "none", ...debt };
    return { state: "known", open: item ? centsText(apItemCap(item)) : "0.00", ...debt };
  },
  /** One supplier's open debts (the payment form): his row of the aging, with its items. */
  async supplierDebts(companyId: string, supplierId: string): Promise<ActionResult<{ row: ApAgingRow | null; items: ApItem[]; /** of the member's branches alone */ branchScoped: boolean }>> {
    const res = await repo.apAging(companyId, { supplier_id: supplierId });
    if (!res.ok) return res;
    const aging = res.data as unknown as ApAging, row = (aging.rows ?? [])[0] ?? null;
    return ok({ row, items: row?.items ?? [], branchScoped: aging.branch_scoped !== false });
  },
  async summary(companyId: string, f: { from?: string; to?: string; groupBy?: PurchasesSummaryGroup; branchIds?: string[] } & SupplierOf): Promise<ActionResult<PurchasesSummary>> {
    return (await repo.summary(companyId, compact({ from: f.from, to: f.to, group_by: f.groupBy, branch_ids: f.branchIds?.length ? f.branchIds : undefined, ...supplierOf(f) }))) as unknown as ActionResult<PurchasesSummary>;
  },
};

export type { PriceSuggestion };
