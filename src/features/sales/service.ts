import "server-only";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import { changedVersion, colleagues, nameKept, nameRecorded, recordedIn, savedVersion, withRow } from "@/lib/actions/recorded";
import type { Json } from "@/types/database";
import type { ArAging, AttachmentRef, CustomerStatement, ItemProfitability, OwnerDashboard, PostedSale, QuoteInput, QuoteStatus, SaleInput, SalesSummary, ShareDocType, SummaryGroup } from "@/types/sales";
import { parseUnits } from "@/lib/money/decimal-text";
import { salesRepo } from "./repository";
import type { SalesRepo } from "./repository";

type Res<T = Json> = Promise<ActionResult<T>>;
export type ReportRange = { from?: string; to?: string; branchIds?: string[] };

function filters(r: ReportRange, extra: Record<string, Json> = {}): Json {
  const f: Record<string, Json> = { ...extra };
  if (r.from) f.from = r.from;
  if (r.to) f.to = r.to;
  if (r.branchIds?.length) f.branch_ids = r.branchIds;
  return f;
}

/** The invoice payload of sales_invoice_save_draft (decision B of migration 20270112000002) from the form. */
export function salePayload(i: SaleInput): Json {
  // no tax_id and no price_list_id: absent = the item's tax (S22) and the customer's list (S21), as the server fills them
  return {
    request_id: i.requestId,
    ...(i.draftId ? { id: i.draftId, ...(i.version ? { expected_updated_at: i.version } : {}) } : {}),
    warehouse_id: i.warehouseId,
    ...(i.customerId ? { customer_id: i.customerId } : {}),
    // the currency the form priced in (the customer's): a customer whose currency changed meanwhile is refused (currency/mismatch)
    ...(i.currency ? { currency: i.currency } : {}),
    ...(i.notes ? { notes: i.notes } : {}),
    // cleared on a draft: said, since a key that is not sent keeps what is stored
    ...(i.customerPoNumber ? { customer_po_number: i.customerPoNumber } : i.draftId ? { customer_po_number: null } : {}),
    ...(i.discount && Number(i.discount) > 0 ? { discount: i.discount } : {}),
    // T012: said on a draft too, since a key that is not sent keeps what is stored
    ...(i.deliveryMode === "later" ? { delivery_mode: "later" } : i.draftId ? { delivery_mode: "immediate" } : {}),
    lines: i.lines.map((l) => ({ item_id: l.itemId, item_unit_id: l.itemUnitId, qty: Number(l.qty), unit_price: Number(l.unitPrice), ...(l.warehouseId ? { warehouse_id: l.warehouseId } : {}) })),
    payments: i.payments.map((p) => ({
      method: p.method,
      amount: Number(p.amount),
      // required on every payment: dollars handed over on a pound invoice, else the invoice's currency (a dollar customer's, nav round N1)
      currency: p.method === "cash_usd" ? "USD" : i.currency ?? "SDG",
      ...(p.cashAccountId ? { cash_account_id: p.cashAccountId } : {}),
      ...(p.reference ? { reference: p.reference } : {}),
      ...(p.attachmentPath ? { attachment_path: p.attachmentPath } : {}),
    })).map((p) => Object.fromEntries(Object.entries(p).filter(([, v]) => v !== undefined)) as Json),
  };
}

/**
 * The p_quote of sales_quote_save from the form: amounts as JSON numbers like the sale's; no tax_id (the item's, S22) and no price list
 * unless the member chose one (pos.price.override; else the customer's, S21). An empty valid_until is sent as null on a replace (cleared),
 * left out on a create.
 */
export function quotePayload(i: QuoteInput): Json {
  return {
    request_id: i.requestId,
    ...(i.id ? { id: i.id } : {}),
    branch_id: i.branchId,
    ...(i.customerId ? { customer_id: i.customerId } : {}),
    ...(i.currency ? { currency: i.currency } : {}),
    ...(i.quoteDate ? { quote_date: i.quoteDate } : {}),
    ...(i.validUntil ? { valid_until: i.validUntil } : i.id ? { valid_until: null } : {}),
    ...(i.priceListId ? { price_list_id: i.priceListId } : {}),
    ...(i.discount && Number(i.discount) > 0 ? { discount: i.discount } : {}),
    ...(i.notes ? { notes: i.notes } : i.id ? { notes: null } : {}),
    ...(i.customerPoNumber ? { customer_po_number: i.customerPoNumber } : i.id ? { customer_po_number: null } : {}),
    lines: i.lines.map((l) => ({ item_id: l.itemId, item_unit_id: l.itemUnitId, qty: Number(l.qty), unit_price: Number(l.unitPrice), ...(l.warehouseId ? { warehouse_id: l.warehouseId } : {}) })),
  };
}

/** What the customers screen sends (schemas.customerSchema after parsing): absent = unchanged, null = cleared. */
export type CustomerInput = {
  id?: string; requestId?: string; name?: string; code?: string | null; phone?: string | null; address?: string | null; notes?: string | null;
  currency?: "SDG" | "USD"; creditLimit?: string | null; paymentTermsDays?: number | null; priceListId?: string | null; branchIds?: string[]; isActive?: boolean;
  /** M5 (migration 20270121000005) */
  customerType?: "individual" | "company"; taxNumber?: string | null; commercialRegistration?: string | null; nationalId?: string | null;
  contactName?: string | null; email?: string | null;
  /** T009 (20270123000002) */
  city?: string | null; categoryId?: string | null; phone2?: string | null; whatsapp?: string | null; nameEn?: string | null; passportNo?: string | null;
};

/** The p_customer of customer_upsert (migration 20270112000001): only the keys the input carries; the limit as a JSON number. */
export function customerPayload(i: CustomerInput): Json {
  const out: Record<string, Json> = {};
  const put = (k: string, v: Json | undefined) => { if (v !== undefined) out[k] = v; };
  put("id", i.id);
  put("request_id", i.requestId);
  put("name", i.name);
  put("code", i.code);
  put("phone", i.phone);
  put("address", i.address);
  put("notes", i.notes);
  put("currency", i.currency);
  put("credit_limit", i.creditLimit === undefined ? undefined : i.creditLimit === null ? null : Number(i.creditLimit));
  put("payment_terms_days", i.paymentTermsDays);
  put("price_list_id", i.priceListId);
  put("branch_ids", i.branchIds);
  put("is_active", i.isActive);
  put("customer_type", i.customerType);
  put("tax_number", i.taxNumber);
  put("commercial_registration", i.commercialRegistration);
  put("national_id", i.nationalId);
  put("contact_name", i.contactName);
  put("email", i.email);
  put("city", i.city);
  put("category_id", i.categoryId);
  put("phone2", i.phone2);
  put("whatsapp", i.whatsapp);
  put("name_en", i.nameEn);
  put("passport_no", i.passportNo);
  return out;
}

type SavedDraft = {
  id: string; number: string | null; status: string; total?: number | string; replayed?: boolean; customer_id?: string;
  lines?: { line_no: number; item_id?: string; item_unit_id?: string; qty?: number | string; unit_price: number | string; list_price: number | string | null; tax_id: string | null }[];
};

/** Two decimal texts or JSON numbers equal as numbers ("2650.00000000" = 2650). */
export function sameNumber(a: number | string, b: number | string): boolean {
  const x = parseUnits(String(a), 8);
  const y = parseUnits(String(b), 8);
  return x !== null && x === y;
}

/**
 * What the save computed that the form did not (review I-1, I-3): a line whose list price is not the price the form sent (the customer's
 * list or the dollar rate moved, or the form's lookup was stale), then a total other than the form's (a tax changed while the form was
 * open). The refusal has the shape the form already handles: unit_price/not_list_price {line, list_price}; total/changed {total} with the
 * lines' taxes, so the form can refresh, show the server's total and let the user pay it on the same draft.
 */
export function draftMismatch(i: SaleInput, doc: SavedDraft): { errors: Record<string, unknown>[]; lines?: { line: number; tax_id: string | null }[] } | null {
  const prices = (doc.lines ?? []).filter((l) => l.list_price === null || !sameNumber(l.list_price, l.unit_price))
    .map((l) => ({ field: "unit_price", code: "not_list_price", line: l.line_no, list_price: l.list_price === null ? null : Number(l.list_price) }));
  if (prices.length > 0) return { errors: prices };
  if (i.expectedTotal !== undefined && doc.total !== undefined && !sameNumber(doc.total, i.expectedTotal)) {
    return { errors: [{ field: "total", code: "changed", total: Number(doc.total) }], lines: (doc.lines ?? []).map((l) => ({ line: l.line_no, tax_id: l.tax_id })) };
  }
  return null;
}

/** `replayed`: that sale was recorded by an earlier press, nothing by this one. */
type Sold = { id: string; number: string | null; replayed?: true };
type SentPayment = { method: string; amount: number | string; currency: string };
type PostedInvoice = {
  id: string; number: string | null; total?: number | string; customer_id?: string; lines?: { line_no: number; item_id?: string; item_unit_id?: string; qty: number | string; unit_price: number | string }[];
  payments?: { line_no?: number; method: string; amount: number | string; currency: string }[];
};

/** The posted invoice is the one this user saved: same customer, total and lines (item, unit, quantity, price), else someone saved it in between. */
export function sameContent(saved: SavedDraft, posted: PostedInvoice, sent?: SentPayment[]): boolean {
  if (sent && posted.payments) {
    // the payments this call sent (method, amount, currency, in the order sent) against the ones the post returned (final wave, W4 m-1)
    const b = [...posted.payments].sort((x, y) => (x.line_no ?? 0) - (y.line_no ?? 0));
    if (b.length !== sent.length || !sent.every((p, i) => b[i].method === p.method && b[i].currency === p.currency && sameNumber(b[i].amount, p.amount))) return false;
  }
  const other = (a?: string, b?: string) => a !== undefined && b !== undefined && a !== b;
  if (other(saved.customer_id, posted.customer_id)) return false;
  if (saved.total !== undefined && posted.total !== undefined && !sameNumber(saved.total, posted.total)) return false;
  const a = saved.lines ?? [];
  const b = posted.lines;
  if (!b) return true;
  if (a.length !== b.length) return false;
  return a.every((l) => {
    const p = b.find((x) => x.line_no === l.line_no) as { item_id?: string; item_unit_id?: string; qty?: number | string; unit_price: number | string } | undefined;
    const q = (l as { qty?: number | string }).qty;
    return !!p && !other(l.item_id, p.item_id) && !other(l.item_unit_id, p.item_unit_id) && sameNumber(p.unit_price, l.unit_price) && (q === undefined || p.qty === undefined || sameNumber(p.qty, q));
  });
}

/**
 * The sale the form sends IS the posted invoice: the same customer, warehouse, delivery, lines (each from its warehouse), discount, total, payments, notes and the customer's order number. What only the
 * server decides counts only when the form said it (no customer = the cash one, no box = the branch's own). The receipt image is left out:
 * a form reopened after a reload no longer has it.
 */
export function sameSale(i: SaleInput, p: PostedSale): boolean {
  const said = (a: string | undefined, b: string | null) => !a || a.toLowerCase() === b?.toLowerCase();
  const text = (a?: string | null) => (a ?? "").trim();
  return said(i.warehouseId, p.warehouseId) && said(i.customerId, p.customerId) && (i.currency ?? "SDG") === p.currency
    && sameNumber(i.discount ?? "0", p.discount) && (i.expectedTotal === undefined || sameNumber(i.expectedTotal, p.total)) && text(i.notes) === text(p.notes) && text(i.customerPoNumber) === text(p.customerPoNumber)
    && (i.deliveryMode ?? "immediate") === (p.deliveryMode ?? "immediate")
    && i.lines.length === p.lines.length && i.lines.every((l, n) => said(l.itemId, p.lines[n].itemId) && said(l.itemUnitId, p.lines[n].itemUnitId)
      && (l.warehouseId ?? i.warehouseId).toLowerCase() === (p.lines[n].warehouseId ?? p.warehouseId).toLowerCase()
      && sameNumber(l.qty, p.lines[n].qty) && sameNumber(l.unitPrice, p.lines[n].unitPrice))
    && i.payments.length === p.payments.length && i.payments.every((x, n) => {
      const y = p.payments[n];
      return x.method === y.method && (x.method === "cash_usd" ? "USD" : i.currency ?? "SDG") === y.currency && sameNumber(x.amount, y.amount)
        && said(x.cashAccountId, y.cashAccountId) && text(x.reference) === text(y.reference);
    });
}

/** T009: the customers of one city (its whole name) or of one category. */
export type PartyFilter = { city?: string; categoryId?: string };
const agingFilters = (branchId: string | null, limit?: number, of: PartyFilter = {}) => ({
  ...(branchId ? { branch_ids: [branchId] } : {}), ...(limit ? { limit } : {}), ...(of.city ? { city: of.city } : {}), ...(of.categoryId ? { category_id: of.categoryId } : {}),
});

export function makeSalesService(repo: SalesRepo) {
  /**
   * Posts a draft. A post of an invoice that is already posted is the same success (another press won the race). Any other refusal keeps
   * the draft's id for the form (it saves that draft again on the next press: no second, hidden draft) and the context of an approval.
   */
  async function postDraft(companyId: string, id: string, approval: Json | null, saveWarnings: Warning[] = [], saved?: SavedDraft, sale?: SaleInput, confirm: CashConfirm | undefined = sale?.cashConfirm): Res<Sold> {
    const sent = sale?.payments.map((p) => ({ method: p.method, amount: p.amount, currency: p.method === "cash_usd" ? "USD" : sale.currency ?? "SDG" }));
    const posted = await repo.postInvoice(companyId, id, approval, confirm);
    if (posted.ok) {
      const p = posted.data as PostedInvoice;
      // another user saved this draft between our save and our post: it was posted with content this user did not see (R1-I-1)
      if (saved && !sameContent(saved, p, sent)) return fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id: p.id, number: p.number });
      const seen = new Set(posted.warnings.map((w) => w.code));
      return ok({ id: p.id, number: p.number }, [...posted.warnings, ...saveWarnings.filter((w) => !seen.has(w.code))]);
    }
    if (posted.code === "DOCUMENT_NOT_DRAFT") return notDraft(companyId, id, posted.detail, sale);
    return fail(posted.code, { ...(posted.detail as object | undefined), draftId: id, ...savedVersion(saved) });
  }

  /**
   * The draft is no longer a draft (R1-I-1). Posted by THIS user (an earlier press whose answer was lost, or the other press of a double
   * click): that sale is the success, and `replayed` says nothing new was recorded. But only when it IS that sale: lines changed after the
   * lost answer, or the next customer's sale typed over it, are not on the invoice (by "changed": the goods would leave with no invoice). An
   * approved post (no `sale`) sends no content: it posts the draft as saved. Posted by someone else: never a success, the form names it and links to
   * it; `same` says whether it is this very sale (then no further press may record it again), and is absent when no content was sent. Cancelled: the draft id is
   * dropped (no draftId in the answer), so the next press saves the form's content as a new draft.
   */
  async function notDraft(companyId: string, id: string, detail: unknown, sale?: SaleInput): Res<Sold> {
    const [state, me] = await Promise.all([repo.invoiceState(companyId, id), repo.currentUserId()]);
    if (state?.status === "posted") {
      if (me && state.postedBy === me) {
        const was = sale ? await repo.postedSale(companyId, id) : null;
        if (sale && !(was && sameSale(sale, was))) return fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "changed", id, number: state.number });
        return ok({ id, number: state.number, replayed: true });
      }
      // a read that failed says nothing of his content: no `same`, so the form keeps its ids and the next press asks again
      const his = sale && (await repo.postedSale(companyId, id).catch(() => undefined));
      return fail("DOCUMENT_NOT_DRAFT", { status: "posted", by: "other", id, number: state.number, ...(sale && his !== undefined ? { same: !!his && sameSale(sale, his) } : {}) });
    }
    if (state?.status === "cancelled") return fail("DOCUMENT_NOT_DRAFT", { status: "cancelled", by: "other" });
    return fail("DOCUMENT_NOT_DRAFT", { ...(detail as object | undefined), draftId: id });
  }

  async function data<T>(r: Promise<ActionResult<Json>>): Promise<T | null> {
    const res = await r;
    return res.ok ? (res.data as unknown as T) : null;
  }

  return {
    currentUserId: () => repo.currentUserId(),

    dashboard: (companyId: string, branchIds?: string[]) => data<OwnerDashboard>(repo.dashboard(companyId, filters({ branchIds }))),
    /** `customerCategoryId`: the documents of the customers of one category (T009) */
    salesSummary: (companyId: string, group: SummaryGroup, range: ReportRange, customerCategoryId?: string) =>
      repo.salesSummary(companyId, filters(range, { group_by: group, ...(customerCategoryId ? { customer_category_id: customerCategoryId } : {}) })) as Res<unknown> as Res<SalesSummary>,
    itemProfitability: (companyId: string, range: ReportRange) =>
      repo.itemProfitability(companyId, filters(range)) as Res<unknown> as Res<ItemProfitability>,
    /** `branchId` narrows it to one branch (the debts page follows the shell, as alerts_counts' ar_overdue does); `limit` above the RPC's 1,000 rows. */
    arAging: (companyId: string, branchId: string | null = null, limit?: number, of?: PartyFilter) => data<ArAging>(repo.arAging(companyId, agingFilters(branchId, limit, of))),
    /** The same read with its refusal kept: the Excel export answers 403 or 429 as the RPC did, where the page shows only «تعذّر». */
    arAgingResult: async (companyId: string, branchId: string | null = null, of?: PartyFilter): Promise<ActionResult<ArAging>> => (await repo.arAging(companyId, agingFilters(branchId, undefined, of))) as unknown as ActionResult<ArAging>,
    /** One customer's aging row (report_ar_aging {customer_id}; review M3: never cut by the 1,000-debtor limit); null = not readable. */
    customerAging: async (companyId: string, customerId: string): Promise<{ row: ArAging["rows"][number] | null; balance: number } | null> => {
      const a = await data<ArAging>(repo.arAging(companyId, { customer_id: customerId }));
      if (!a) return null;
      const row = a.rows.find((r) => r.customer_id === customerId) ?? null;
      return { row, balance: row?.balance ?? 0 };
    },
    statement: (companyId: string, customerId: string, from: string | null, to: string | null) =>
      repo.statement(companyId, customerId, from, to) as Res<unknown> as Res<CustomerStatement>,

    customers: repo.customers,
    customerNumbers: repo.customerNumbers,
    customerList: repo.customerList,
    /** The customers list whole, for the Excel export (the same filters and branch rule as `customerList`). */
    customerListAll: repo.customerListAll,
    customerDetail: repo.customerDetail,
    priceListOptions: repo.priceListOptions,

    /**
     * customer_upsert from the customers screen or the sale form's quick add (nav round N1): {id, code, created}; M5: + customer_type, and the
     * duplicate-number warnings (TAX_NUMBER_IN_USE / COMMERCIAL_REGISTRATION_IN_USE, the suppliers' shape) as the result's warnings.
     */
    saveCustomer: async (companyId: string, input: CustomerInput) =>
      nameKept(await repo.upsertCustomer(companyId, customerPayload(input)), (id) => withRow(repo.recordedAs("customers", companyId, id), (x) => repo.customer(companyId, x)), input.name) as Res<unknown> as Res<{ id: string; code: string; created: boolean; replayed?: boolean }>,
    /** M5, T009: the national ID and passport number of one customer (customer_national_id: sales.customers.manage, the customer visible); null = none or not readable. */
    customerIdNumbers: repo.customerIdNumbers,
    customerCities: repo.customerCities,
    /** M5: the type a new customer starts with (the company's activity: wholesale = company). */
    customerTypeDefault: repo.customerTypeDefault,
    /** M5: the code and name of customers named by a duplicate warning (RLS: only those the reader sees). */
    customerRefs: repo.customerRefs,
    /** «أوقف العميل» (customer_deactivate); reactivating is saveCustomer {id, isActive: true}. */
    deactivateCustomer: (companyId: string, customerId: string) => repo.deactivateCustomer(companyId, customerId),
    customerOpening: repo.customerOpening,
    /** customer_opening_set (nav round N4 item 1): the payload of the contract; amounts as JSON numbers in the customer's currency. */
    setOpening: async (companyId: string, i: { requestId: string; customerId: string; branchId?: string; lines: { amount: string; dueDate?: string; reference?: string }[] }) =>
      nameRecorded(await repo.openingSet(companyId, {
        request_id: i.requestId, customer_id: i.customerId, ...(i.branchId ? { branch_id: i.branchId } : {}),
        lines: i.lines.map((l) => ({ amount: Number(l.amount), ...(l.dueDate ? { due_date: l.dueDate } : {}), ...(l.reference ? { reference: l.reference } : {}) })),
      }), () => repo.recordedUnder("customer_openings", companyId, i.requestId)),
    undoOpening: (companyId: string, openingId: string, reason: string) => repo.openingUndo(companyId, openingId, reason),
    taxes: repo.taxes,
    usdRate: repo.usdRate,
    priceStep: repo.priceStep,
    draft: repo.draft,
    priceLists: repo.priceLists,
    customer: repo.customer,
    warehouses: repo.warehouses,
    cashBoxes: repo.cashBoxes,
    invoices: repo.invoices,
    /** The invoices list for the Excel export (the same tab, search and branch rule as `invoices`). */
    invoicesAll: repo.invoicesAll,
    whatsappTemplates: repo.whatsappTemplates,
    returns: repo.returns,
    returnDoc: repo.returnDoc,
    receipts: repo.receipts,
    receipt: repo.receipt,
    invoice: repo.invoice,

    /**
     * «اعتمد البيع»: save the draft and post it, as ONE idempotent step. The request id makes a second press (a double click, a retry after a
     * lost answer) find the same draft (the RPC replays it), and a post of an invoice that is already posted is the same success, not an
     * error: whatever the timing, one press or two make ONE invoice. Never when that invoice holds another content (notDraft).
     */
    async confirmSale(i: SaleInput): Res<Sold> {
      const keep = (detail: object) => (i.draftId ? { ...detail, draftId: i.draftId, ...(i.version ? { version: i.version } : {}) } : detail);
      // a dollar payment was valued at the rate the form showed: the post uses the rate in force now (review C-1)
      if (i.usdRate !== undefined && i.payments.some((p) => p.method === "cash_usd")) {
        const rate = await repo.usdRate(i.companyId);
        if (rate === null) return fail("VALIDATION_FAILED", keep({ errors: [{ field: "exchange_rate", code: "missing" }] }));
        if (!sameNumber(rate, i.usdRate)) return fail("VALIDATION_FAILED", keep({ errors: [{ field: "exchange_rate", code: "changed", rate: Number(rate) }] }));
      }
      let saved = await repo.saveInvoiceDraft(i.companyId, salePayload(i));
      if (!saved.ok) {
        // the draft is no longer a draft: posted by this user (a lost answer) = success; by another user, or cancelled = said so (R1-I-1)
        if (i.draftId && saved.code === "DOCUMENT_NOT_DRAFT") return notDraft(i.companyId, i.draftId, saved.detail, i);
        // a colleague changed it since the version this form holds: named, and the next press, with the version now, puts this content in its place
        const changed = changedVersion(saved);
        if (i.draftId && changed) return colleagues(i.draftId, changed);
        return i.draftId ? fail(saved.code, keep((saved.detail as object | undefined) ?? {})) : saved;
      }
      let doc = saved.data as SavedDraft;
      // the request id found an invoice already posted. The server compared this content with the draft's FIRST one only (request_hash is not
      // written again when the draft is replaced), and does not ask who posted it: both are checked here, as for a draft id
      if (doc.status === "posted") return notDraft(i.companyId, doc.id, null, i);
      if (doc.status !== "draft") return fail("DOCUMENT_NOT_DRAFT", { status: doc.status, id: doc.id });
      // the request id found a draft an earlier press left, given as it is now, unchecked: what is on this screen is saved onto it, under the
      // draft's lock, and that is posted. A colleague's change to it (another customer, a transport cost) is not wiped unseen: it is named
      // first, and the next press, which carries the draft's id, puts this content in its place
      if (doc.replayed && !i.draftId) {
        const now = await repo.draftNow("sales_invoices", i.companyId, doc.id);
        if (now?.other) return colleagues(doc.id, now.version, now.number);
        saved = await repo.saveInvoiceDraft(i.companyId, salePayload({ ...i, draftId: doc.id, version: now?.version }));
        const changed = changedVersion(saved);
        if (changed) return colleagues(doc.id, changed);
        if (!saved.ok) return saved.code === "DOCUMENT_NOT_DRAFT" ? notDraft(i.companyId, doc.id, saved.detail, i) : fail(saved.code, { ...((saved.detail as object | undefined) ?? {}), draftId: doc.id, ...(now ? { version: now.version } : {}) });
        doc = saved.data as SavedDraft;
      }
      // nothing is posted at a price or a total the user did not see (review I-1, I-3): checked for EVERY caller, the holders of
      // pos.price.override included (the server's own not_list_price check skips them)
      const mismatch = draftMismatch(i, doc);
      if (mismatch) return fail("VALIDATION_FAILED", { ...mismatch, draftId: doc.id, ...savedVersion(doc) });
      return postDraft(i.companyId, doc.id, null, saved.warnings, doc, i);
    },

    /** The draft posted again with the approvals its refusal asked for (no save in between: the tokens are bound to the draft's version). */
    async postSaleDraft(companyId: string, invoiceId: string, approval: { discount_token?: string; credit_token?: string }, usdRate?: string, confirm?: CashConfirm): Res<Sold> {
      // the dollars were valued at the form's rate; minutes may pass while the PIN is asked (R1-m-1)
      if (usdRate !== undefined) {
        const rate = await repo.usdRate(companyId);
        if (rate === null) return fail("VALIDATION_FAILED", { errors: [{ field: "exchange_rate", code: "missing" }], draftId: invoiceId });
        if (!sameNumber(rate, usdRate)) return fail("VALIDATION_FAILED", { errors: [{ field: "exchange_rate", code: "changed", rate: Number(rate) }], draftId: invoiceId });
      }
      return postDraft(companyId, invoiceId, approval as Json, [], undefined, undefined, confirm);
    },

    /** A draft left by a refused sale the user gives up (sales.invoice.cancel at its branch; a draft is cancelled without a reason). */
    cancelDraft: (companyId: string, invoiceId: string) => repo.cancelInvoice(companyId, invoiceId),

    cancelInvoice: repo.cancelPosted,
    cancelFacts: repo.cancelFacts,
    countsAfterSale: repo.countsAfterSale,

    /** approval_request_v2 for a sales invoice: the permission follows the context's reason (discount / credit), never the browser. */
    async requestApproval(companyId: string, approverMemberId: string, pin: string, context: { type: "sales_invoice"; id: string; reason: string }): Res<{ token: string }> {
      const permission = context.reason.startsWith("credit:") ? "sales.credit.override" : "sales.discount.approve";
      const res = await repo.approvalRequest(companyId, approverMemberId, pin, permission, context as Json);
      if (!res.ok) return res;
      const d = res.data as { ok?: boolean; approval_token?: string; locked_until?: string } | null;
      if (!d?.ok || !d.approval_token) return fail("INVALID_APPROVER", d?.locked_until ? { locked_until: d.locked_until, reason: "pin" } : { reason: "pin" });
      return ok({ token: d.approval_token });
    },
    approvers: (companyId: string, branchId: string, kind: "discount" | "credit") =>
      repo.approvers(companyId, branchId, kind === "credit" ? "sales.credit.override" : "sales.discount.approve"),

    /**
     * A return refunds exactly its total, and only the server knows it to the cent (each line's share of the invoice's discounts and tax).
     * The form sends what it computed; when the server says payments/sum_mismatch for a single refund, it is sent again once with the
     * server's total (same request id: nothing was written by the refused call).
     */
    async postReturn(companyId: string, payload: Json, confirm?: CashConfirm): Res {
      const named = (r: ActionResult<Json>) => nameRecorded(r, () => repo.recordedUnder("sales_returns", companyId, String((payload as { request_id?: unknown }).request_id ?? "")));
      const res = await named(await repo.postReturn(companyId, payload, confirm));
      // a repeat after a lost answer: the first press may have been recorded at the server's own total (below), cents away from the form's. The
      // same content at that total is answered as the return it is; the request id is taken, so nothing is written either way
      const was = recordedIn(res);
      const sent = payload as { payments?: { amount: number }[] };
      if (was && sent.payments?.length === 1) {
        const doc = await repo.returnDoc(companyId, was.id).catch(() => null);
        const again = doc ? await repo.postReturn(companyId, { ...sent, payments: [{ ...sent.payments[0], amount: Number(doc.total) }] } as Json, confirm) : null;
        return again?.ok ? again : res;
      }
      if (res.ok || res.code !== "VALIDATION_FAILED") return res;
      const errors = (res.detail as { errors?: { field?: string; code?: string; total?: number }[] } | undefined)?.errors ?? [];
      const p = payload as { payments?: { amount: number }[] };
      if (errors.length !== 1 || errors[0].field !== "payments" || errors[0].code !== "sum_mismatch" || typeof errors[0].total !== "number" || p.payments?.length !== 1) return res;
      return named(await repo.postReturn(companyId, { ...p, payments: [{ ...p.payments[0], amount: errors[0].total }] } as Json, confirm));
    },
    postReceipt: async (companyId: string, payload: Json) =>
      nameRecorded(await repo.postReceipt(companyId, payload), () => repo.recordedUnder("vouchers", companyId, String((payload as { request_id?: unknown }).request_id ?? ""))),
    uploadPaymentAttachment: repo.uploadPaymentAttachment,

    /**
     * «افتح الصورة»: a 60-second link to the stored receipt image of a payment or a receipt. The path is read under the caller's RLS (a row of another
     * branch is absent) and the link is signed with the caller's session (the bucket policy checks again). NOT_FOUND = no row, no image, or the
     * storage refused: one answer for all three. Any other failure is UNKNOWN (the screen says it could not be read now).
     */
    async openAttachment(companyId: string, ref: AttachmentRef): Res<{ url: string }> {
      const path = await repo.attachmentPath(companyId, ref);
      if (!path.ok) return path;
      if (!path.data) return fail("NOT_FOUND");
      return repo.signAttachment(path.data);
    },

    // ---------------------------------------------------------- quotes (Task 9)
    quotes: repo.quotes,
    quotesAll: repo.quotesAll,
    quote: repo.quote,
    companyToday: repo.companyToday,
    /** sales_quote_save from the form: {id, number}. */
    async saveQuote(companyId: string, input: QuoteInput): Res<{ id: string; number: string }> {
      const res = await nameRecorded(await repo.saveQuote(companyId, quotePayload(input)), () => repo.recordedUnder("sales_quotes", companyId, input.requestId));
      if (!res.ok) return res;
      const d = res.data as { id: string; number: string };
      return ok({ id: d.id, number: d.number }, res.warnings);
    },
    /** «أُرسل» / «قبله العميل» / «رفضه العميل» (and «مدّد الصلاحية»): sales_quote_save {id, status?, valid_until?} with no lines. */
    async updateQuote(companyId: string, id: string, patch: { status?: Exclude<QuoteStatus, "draft" | "converted">; validUntil?: string | null }): Res<null> {
      const res = await repo.saveQuote(companyId, {
        id, ...(patch.status ? { status: patch.status } : {}), ...(patch.validUntil !== undefined ? { valid_until: patch.validUntil } : {}),
      });
      return res.ok ? ok(null, res.warnings) : res;
    },
    /** «حوّله إلى فاتورة»: the draft invoice's id. */
    async convertQuote(companyId: string, id: string): Res<{ invoiceId: string }> {
      const res = await repo.quoteToInvoice(companyId, id);
      if (!res.ok) return res;
      return typeof res.data === "string" ? ok({ invoiceId: res.data }) : fail("UNKNOWN");
    },

    /** The live share token of a document (the client puts it into /share/<token> on its own origin). */
    async shareToken(companyId: string, docType: ShareDocType, docId: string): Res<{ token: string }> {
      const res = await repo.shareLink(companyId, docType, docId);
      if (!res.ok) return res;
      return ok({ token: String(res.data) });
    },

    /** «ألغِ الرابط»: the document's live links stop working; revoked = how many were live (0 = none was) */
    async revokeShareLinks(companyId: string, docType: ShareDocType, docId: string): Res<{ revoked: number }> {
      const res = await repo.revokeShareLinks(companyId, docType, docId);
      if (!res.ok) return res;
      return ok({ revoked: Number((res.data as { revoked?: unknown } | null)?.revoked ?? 0) });
    },

    /**
     * What a debt reminder links to (T7-C): the customer's statement, frozen now (share_link_create 'customer_statement'; every call counts
     * against the 30 per 10 minutes, so exactly one is made). `number` stays the oldest open invoice's number, for the company texts that
     * were written around it; null when there is none.
     */
    async reminder(companyId: string, customerId: string, withLink = true): Res<{ token: string | null; number: string | null; linkLimited?: boolean }> {
      const inv = await repo.oldestOpenInvoice(companyId, customerId);
      // a statement link is the whole account, made only by a member who covers every branch: any other member (or a shell that was stale)
      // sends the reminder as text, with no link (the server's bare NOT_FOUND is the same answer, so it is not an error here)
      if (!withLink) return ok({ token: null, number: inv?.number ?? null });
      const res = await repo.shareLink(companyId, "customer_statement", customerId);
      if (!res.ok) {
        // a reminder must never fail to go out because its link could not be made: NOT_FOUND (stale shell), VALIDATION_FAILED (a database
        // not yet at the statement migration) and RATE_LIMITED (30 links per 10 minutes) send the text with no link; RATE_LIMITED says so
        if (res.code === "NOT_FOUND" || res.code === "VALIDATION_FAILED") return ok({ token: null, number: inv?.number ?? null });
        if (res.code === "RATE_LIMITED") return ok({ token: null, number: inv?.number ?? null, linkLimited: true });
        return res;
      }
      return ok({ token: String(res.data), number: inv?.number ?? null });
    },
  };
}

export type SalesService = ReturnType<typeof makeSalesService>;
export const salesService = makeSalesService(salesRepo);
