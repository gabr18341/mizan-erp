import "server-only";
import { checkedPost } from "@/lib/actions/negative-cash";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { leaveIfClosed, readFailed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { draftNow, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import { identityTerm } from "@/lib/search/identity-term";
import { PURCHASE_INVOICES_EXPORT_CAP, SUPPLIERS_EXPORT_CAP } from "./export";
import { partyShown } from "@/types/party";
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import type { ClaimDetail, ClaimFigures, ClaimImport, ClaimLine, ClaimList, ClaimRow, ClaimSettlement } from "@/types/claims";
import { carried } from "@/lib/purchases/distribute";
import type { ExpenseBill, ExpenseDoc, NewExpenseForm } from "@/types/import-expense";
import type { Basis, DistributionRow, DistributionSource, EntryDistributions, OpenExpense, ShareLine, SourceBasis, UnallocatedReport } from "@/types/distributions";
import type { ImportAmounts, ImportCosts, ImportExpensesReport, KindName } from "@/types/import-costs";
import type {
  Currency, ExtraCost, InvoicePayment, ItemRef, ReceivedBatch, OrderDetail, OrderLine, OrderRow, OrderStatus, PurchaseInvoiceDetail, PurchaseInvoiceRow, ReceiptMode, ReceiptState, ReturnDetail,
  ReturnRow, StoredPurchase, SupplierBank, SupplierOpening, SupplierPaymentDetail, SupplierPaymentRow, SupplierRow, UnitRef,
} from "@/types/purchases";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One purchases RPC with the user's session client (RLS and the RPC's own authorization apply). Payload warnings become ActionResult warnings. */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    // never log arguments or details: they hold costs, suppliers and phone numbers
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string").map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

const uniq = <T,>(xs: (T | null | undefined)[]) => [...new Set(xs.filter((x): x is T => x !== null && x !== undefined))];
const n = (v: unknown) => (v === null || v === undefined ? 0 : Number(v));
/** a figure in piastres; a quantity in millionths */
const piastres = (v: unknown) => parseUnits(String(v ?? 0), 2) ?? BigInt(0), millionths = (v: unknown) => parseUnits(String(v ?? 0), 6) ?? BigInt(0);

/** Names of the items, units, suppliers, warehouses and boxes a list names (one read per kind, no embedding: several FKs reach items). */
async function itemsOf(db: Db, companyId: string, ids: string[]): Promise<Map<string, ItemRef>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("items").select("id,code,name_ar,track_batches").eq("company_id", companyId).in("id", ids);
  if (error) readFailed("items", error);
  return new Map((data ?? []).map((i) => [i.id, { id: i.id, code: i.code, name: i.name_ar, trackBatches: i.track_batches }]));
}
/** T009: what an order's paper says of its goods. */
async function loadOf(db: Db, companyId: string, ids: string[]): Promise<Map<string, { weightKg: string | null; volumeM3: string | null; hsCode: string | null }>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("items").select("id,weight_kg,volume_m3,hs_code").eq("company_id", companyId).in("id", ids);
  if (error) readFailed("items", error);
  const s = (v: number | string | null) => (v === null || v === undefined ? null : String(v));
  return new Map((data ?? []).map((i) => [i.id, { weightKg: s(i.weight_kg), volumeM3: s(i.volume_m3), hsCode: i.hs_code ?? null }]));
}
async function unitsOf(db: Db, companyId: string, ids: string[]): Promise<Map<string, UnitRef>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("units").select("id,name_ar").eq("company_id", companyId).in("id", ids);
  if (error) readFailed("units", error);
  return new Map((data ?? []).map((u) => [u.id, { id: u.id, name: u.name_ar }]));
}
async function suppliersOf(db: Db, companyId: string, ids: string[]): Promise<Map<string, { name: string; phone: string | null; isActive: boolean; termsDays: number | null; tax_number: string | null; commercial_registration: string | null; imported: boolean }>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("suppliers").select("id,name,phone,is_active,payment_terms_days,tax_number,commercial_registration,supplier_kind").eq("company_id", companyId).in("id", ids);
  if (error) readFailed("suppliers", error);
  return new Map((data ?? []).map((s) => [s.id, { name: s.name, phone: s.phone, isActive: s.is_active, termsDays: s.payment_terms_days,
    tax_number: s.tax_number, commercial_registration: s.commercial_registration, imported: s.supplier_kind === "imported" }]));
}

/** M7: the supplier a document page shows - its snapshot (as issued) first, else the supplier as he is now. */
function docSupplier(snapshot: unknown, live: { name: string; tax_number: string | null; commercial_registration: string | null } | null | undefined):
  { supplierName: string; partyIdentity: { taxNumber: string | null; commercialRegistration: string | null } } {
  const p = partyShown(snapshot, live);
  return { supplierName: p.name, partyIdentity: { taxNumber: p.taxNumber, commercialRegistration: p.commercialRegistration } };
}
async function warehousesOf(db: Db, companyId: string, ids: string[]): Promise<Map<string, { name: string; isActive: boolean; address: string | null }>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("warehouses").select("id,name_ar,is_active,address").eq("company_id", companyId).in("id", ids);
  if (error) readFailed("warehouses", error);
  return new Map((data ?? []).map((w) => [w.id, { name: w.name_ar, isActive: w.is_active, address: w.address }]));
}

const supplierRow = (s: Database["public"]["Tables"]["suppliers"]["Row"]): SupplierRow => ({
  id: s.id, code: s.code, name: s.name, phone: s.phone, address: s.address, currency: s.currency as Currency,
  paymentTermsDays: s.payment_terms_days, notes: s.notes, isActive: s.is_active,
  taxNumber: s.tax_number, commercialRegistration: s.commercial_registration, contactName: s.contact_name, email: s.email,
  supplierKind: s.supplier_kind as SupplierRow["supplierKind"], country: s.country, categoryId: s.category_id, creditLimit: s.credit_limit === null ? null : String(s.credit_limit),
});

/**
 * Members by user id with what the app names them by: the e-mail they were invited with, and their role for the one who has none (the
 * owner's own row: the screen says «المالك», as StockApproval / SaleApproval do). Who changed a supplier's bank data (M6).
 */
async function membersOf(db: Db, companyId: string, userIds: string[]): Promise<Map<string, { email: string | null; role: string }>> {
  if (userIds.length === 0) return new Map();
  const { data, error } = await db.from("company_members").select("user_id,invited_email,role").eq("company_id", companyId).in("user_id", userIds);
  if (error) readFailed("company_members", error);
  return new Map((data ?? []).filter((m) => m.user_id).map((m) => [m.user_id as string, { email: m.invited_email, role: m.role }]));
}

/**
 * The or-filter of a suppliers search (null = nothing typed): the name, code and phone as typed; the tax number and the commercial
 * registration by the customers search's rule (identityTerm: the typed Arabic-Indic and Persian digits made ASCII, the separators kept, a
 * run of blanks or dots as '_'), so «300 777» and «300.777» find a stored «300-777» (polish S1). What would break the filter (% _ , and
 * brackets) becomes a blank, as before; a quote, backslash, colon or star is dropped, as the customers search drops it, so none can act as a
 * LIKE escape (polish N2).
 */
export function supplierSearchFilter(q: string | null | undefined): string | null {
  const term = q?.trim().replace(/[%_,()]/g, " ").replace(/["'\\:*]/g, "").trim();
  if (!term) return null;
  const id = identityTerm(q ?? "");
  return `name.ilike.%${term}%,code.ilike.%${term}%,phone.ilike.%${term}%`
    + (id !== null ? `,tax_number.ilike.%${id}%,commercial_registration.ilike.%${id}%` : "");
}

/** T009: the suppliers of one kind, country or category. */
type SupplierFilters = { status?: "active" | "inactive" | "all"; q?: string; kind?: string; country?: string; categoryId?: string };

/** The suppliers screen's query: its filters (active / stopped / all, the search words) and its order (by code, then id). */
function supplierListQuery(db: Awaited<ReturnType<typeof createServerClient>>, companyId: string, opts: SupplierFilters) {
  let q = db.from("suppliers").select("*").eq("company_id", companyId);
  if (opts.status === "active" || opts.status === undefined) q = q.eq("is_active", true);
  else if (opts.status === "inactive") q = q.eq("is_active", false);
  if (opts.kind) q = q.eq("supplier_kind", opts.kind);
  if (opts.country) q = q.eq("country", opts.country);
  if (opts.categoryId) q = q.eq("category_id", opts.categoryId);
  const filter = supplierSearchFilter(opts.q);
  if (filter) q = q.or(filter);
  return q.order("code").order("id");
}

type PurchaseInvoiceFilters = { status?: "draft" | "posted" | "cancelled"; supplierId?: string; branchId?: string | null; /** T013: only the later ones with goods still to arrive */ unreceived?: boolean };
const inUnit = (base: number | null, factor: number) => Number((n(base ?? 0) / n(factor)).toFixed(6));
/** T013: how much of a later purchase arrived; the relation is one row, or none (an immediate one). */
function receiptOf(r: unknown): ReceiptState | null {
  const x = (Array.isArray(r) ? r[0] : r) as { status: string; ordered_qty: number; received_qty: number; short_qty: number } | null | undefined;
  return x ? { status: x.status as ReceiptState["status"], ordered: n(x.ordered_qty), received: n(x.received_qty), short: n(x.short_qty) } : null;
}

/** The purchase invoices list (rows `from`..`to`), newest first; without a status: everything but the drafts. */
async function invoiceRows(db: Db, companyId: string, opts: PurchaseInvoiceFilters, from: number, to: number): Promise<PurchaseInvoiceRow[]> {
  let q = db.from("purchase_invoices").select("id,number,status,supplier_id,supplier_invoice_no,supplier_invoice_date,invoice_date,due_date,known_due_date,currency,total,balance_due,created_at,receipt_mode,purchase_invoice_receipts(status,ordered_qty,received_qty,short_qty)").eq("company_id", companyId);
  q = opts.status ? q.eq("status", opts.status) : q.neq("status", "draft");
  if (opts.supplierId) q = q.eq("supplier_id", opts.supplierId);
  if (opts.branchId) q = q.eq("branch_id", opts.branchId);
  if (opts.unreceived) q = q.eq("status", "posted").in("purchase_invoice_receipts.status", ["none", "partial"]).not("purchase_invoice_receipts", "is", null);
  const { data, error } = await q.order("created_at", { ascending: false }).order("id").range(from, to);
  if (error) readFailed("purchase invoices", error);
  const sup = await suppliersOf(db, companyId, uniq((data ?? []).map((i) => i.supplier_id)));
  return (data ?? []).map((i) => ({
    id: i.id, number: i.number, status: i.status as PurchaseInvoiceRow["status"], supplierId: i.supplier_id, supplierName: sup.get(i.supplier_id)?.name ?? "",
    supplierInvoiceNo: i.supplier_invoice_no, supplierInvoiceDate: i.supplier_invoice_date, invoiceDate: i.invoice_date, dueDate: i.due_date, knownDueDate: i.known_due_date, currency: i.currency as Currency, total: n(i.total), balanceDue: n(i.balance_due),
    createdAt: i.created_at, supplierTermsDays: sup.get(i.supplier_id)?.termsDays ?? null, receiptMode: i.receipt_mode as ReceiptMode, receipt: i.status === "posted" ? receiptOf(i.purchase_invoice_receipts) : null,
  }));
}

type DistributionData = {
  id: string; number: string; status: string; distribution_date: string; amount: number; transit: number; inventory: number; cogs: number; loss: number; notes: string | null; invoice_id: string; invoice_number: string; created_at: string;
  created_by: string | null; cancel_date: string | null; cancel_reason: string | null; cancelled_by: string | null; replaces: { number: string } | null; replaced_by: { number: string } | null; requests: (string | null)[];
  sources: { line_no: number; amount: number; shares: { invoice_line_id: string; amount: number }[]; hidden?: true; journal_line_id: string; entry_id: string; number: string; date: string; source_type: string; source_id: string; code: string;
    name_ar: string; name_en: string | null; description: string | null; basis: string; debit: number; tax: number; remaining: number }[];
};
type NameData = { code?: string; name_ar?: string; name_en?: string | null };
const kindName = (k: NameData): KindName => ({ code: k.code ?? "", nameAr: k.name_ar ?? "", nameEn: k.name_en ?? null });
type ImportCostsData = {
  invoice: { id: string; number: string; date: string; currency: string; exchange_rate: number; total: number; is_import: boolean; incoterm: string | null; branch_id: string; supplier: { id: string; name: string }; receipt_status: "none" | "partial" | "done" };
  kinds: (NameData & { account_id?: string; hidden?: true; amount: number; pct: number | null })[];
  lines: (Record<"ordered" | "received" | "short" | "open" | "returned" | "kept" | "goods" | "extra" | "from_lost" | "claimed" | "credit" | "left" | "total" | "on_the_way", number>
    & { line_id: string; line_no: number; item_id: string; code: string; name_ar: string; name_en: string | null; unit: string; shares: { account_id?: string; amount: number }[]; unit_cost: number | null })[];
  sums: Record<"goods" | "extra" | "distributed" | "all" | "kept" | "on_the_way" | "claims_open" | "claims_accepted" | "claims_refused" | "lost" | "credit" | "returned" | "cents", number>;
};
type ImportExpensesData = {
  totals: ImportAmounts; groups: (ImportAmounts & NameData & { key: string; name?: string; number?: string })[];
  rows: (NameData & { journal_line_id: string; entry_id: string; number: string; document_number: string | null; source_type: string; source_id: string; date: string; supplier: { id: string; name: string } | null; currency: string; amount_currency: number;
    amount: number; distributed: number; remaining: number; invoices: { id?: string; number?: string; amount: number }[] })[];
};
type UnallocatedData = { count: number; found: number; remaining: number; other: number; net: number; date_from: string | null; date_to: string; all_branches: boolean;
  rows: { journal_line_id: string; entry_id: string; number: string; date: string; source_type: string; source_id: string; code: string; name_ar: string; name_en: string | null; basis: string; branch: string; description: string | null;
    currency: string; amount_currency: number; amount: number; distributed: number; remaining: number; available: number; tax: number }[] };
const distributionOf = (d: DistributionData): DistributionRow => ({
  id: d.id, number: d.number, status: d.status as DistributionRow["status"], date: d.distribution_date, amount: n(d.amount), transit: n(d.transit), inventory: n(d.inventory), cogs: n(d.cogs), loss: n(d.loss), notes: d.notes, invoiceId: d.invoice_id,
  invoiceNumber: d.invoice_number, createdAt: d.created_at, createdBy: d.created_by, cancelDate: d.cancel_date, cancelReason: d.cancel_reason, cancelledBy: d.cancelled_by, replaces: d.replaces?.number ?? null, replacedBy: d.replaced_by?.number ?? null,
  requests: uniq(d.requests),
  sources: d.sources.map((s): DistributionSource => {
    const common = { lineNo: s.line_no, amount: n(s.amount), shares: s.shares.map((h) => ({ invoiceLineId: h.invoice_line_id, amount: n(h.amount) })) };
    return s.hidden ? { ...common, hidden: true } : { ...common, hidden: false, journalLineId: s.journal_line_id, entryId: s.entry_id, number: s.number, date: s.date, sourceType: s.source_type, sourceId: s.source_id, code: s.code, nameAr: s.name_ar,
      nameEn: s.name_en, description: s.description, basis: s.basis as SourceBasis, debit: n(s.debit), tax: n(s.tax), remaining: n(s.remaining) };
  }),
});

/** T013 PR 4b: what a payment's credit lines are: a supplier's bill with its number, when he reads it, or another debt (an opening balance). A line he may not read is not in the map. */
async function debtsOf(db: Db, companyId: string, lineIds: string[]): Promise<Map<string, { debt: "bill" | "other"; number: string | null; ref?: string | null; billId?: string }>> {
  if (lineIds.length === 0) return new Map();
  const lines = await db.from("journal_lines").select("id,entry_id").eq("company_id", companyId).in("id", lineIds);
  if (lines.error) readFailed("supplier payment debts", lines.error);
  const entries = uniq((lines.data ?? []).map((l) => l.entry_id));
  if (entries.length === 0) return new Map();
  const [kinds, bills] = await Promise.all([
    db.from("journal_entries").select("id,source_type").eq("company_id", companyId).in("id", entries),
    db.from("purchase_expenses").select("id,number,reference,journal_entry_id").eq("company_id", companyId).in("journal_entry_id", entries),
  ]);
  if (kinds.error) readFailed("supplier payment debts", kinds.error);
  if (bills.error) readFailed("supplier payment bills", bills.error);
  const kindOf = new Map((kinds.data ?? []).map((e) => [e.id, e.source_type])), billOf = new Map((bills.data ?? []).map((b) => [b.journal_entry_id, b]));
  return new Map((lines.data ?? []).filter((l) => kindOf.has(l.entry_id)).map((l) => {
    const b = billOf.get(l.entry_id);
    return [l.id, kindOf.get(l.entry_id) === "purchase_expense" ? { debt: "bill" as const, number: b?.number ?? null, ref: b?.reference ?? null, billId: b?.id } : { debt: "other" as const, number: null }];
  }));
}
/** The standing payments that name the supplier's line of each entry; an entry whose line this member may not read is not in the map. */
async function paymentsOf(db: Db, companyId: string, entryIds: string[]): Promise<Map<string, { id: string; number: string; date: string; amount: number }[]>> {
  if (entryIds.length === 0) return new Map();
  const lines = await db.from("journal_lines").select("id,entry_id").eq("company_id", companyId).in("entry_id", entryIds).eq("party_type", "supplier");
  if (lines.error) readFailed("bill lines", lines.error);
  const ids = (lines.data ?? []).map((l) => l.id);
  if (ids.length === 0) return new Map();
  const al = await db.from("voucher_allocations").select("voucher_id,document_id,amount").eq("company_id", companyId).eq("document_type", "supplier_credit").in("document_id", ids);
  if (al.error) readFailed("bill payments", al.error);
  const vs = uniq((al.data ?? []).map((a) => a.voucher_id));
  const v = vs.length ? await db.from("vouchers").select("id,number,voucher_date").eq("company_id", companyId).eq("status", "posted").in("id", vs).order("voucher_date") : { data: [], error: null };
  if (v.error) readFailed("bill payment vouchers", v.error);
  return new Map((lines.data ?? []).map((l) => [l.entry_id, (v.data ?? []).flatMap((x) => (al.data ?? []).filter((a) => a.voucher_id === x.id && a.document_id === l.id).map((a) => ({ id: x.id, number: x.number ?? "", date: x.voucher_date, amount: n(a.amount) })))]));
}

/** the claims one page shows */
const CLAIMS_SHOWN = 200;
const CLAIM_COLUMNS = "id,number,status,branch_id,supplier_id,invoice_id,claim_date,currency,goods_amount,freight_amount,tax_amount,open_amount,open_freight,open_tax,party_snapshot,client_request_id,cancel_request_id";
type ClaimData = { client_request_id: string; cancel_request_id: string | null; id: string; number: string; status: string; branch_id: string; supplier_id: string; invoice_id: string; claim_date: string; currency: string; goods_amount: number; freight_amount: number;
  tax_amount: number; open_amount: number; open_freight: number; open_tax: number; party_snapshot: Json | null };
async function claimRows(db: Db, companyId: string, rows: ClaimData[]): Promise<ClaimRow[]> {
  if (rows.length === 0) return [];
  const [sup, inv, last] = await Promise.all([
    suppliersOf(db, companyId, uniq(rows.map((r) => r.supplier_id))),
    db.from("purchase_invoices").select("id,number").eq("company_id", companyId).in("id", uniq(rows.map((r) => r.invoice_id))),
    db.from("purchase_claim_settlements").select("id,claim_id,line_no,outcome,amount,tax_amount,status,client_request_id,cancel_request_id").eq("company_id", companyId).in("claim_id", rows.map((r) => r.id)).order("line_no"),
  ]);
  if (inv.error) readFailed("purchase claim invoices", inv.error);
  if (last.error) readFailed("purchase claim answers", last.error);
  const numberOf = new Map((inv.data ?? []).map((i) => [i.id, i.number]));
  const lastOf = new Map((last.data ?? []).filter((x) => x.status === "posted").map((x) => [x.claim_id, { id: x.id, outcome: x.outcome as "accepted" | "rejected", amount: n(x.amount), tax: n(x.tax_amount) }])); // in the order of their lines: the last stays
  return rows.map((r) => ({
    id: r.id, number: r.number, status: r.status as ClaimRow["status"], branchId: r.branch_id, supplierId: r.supplier_id, supplierName: docSupplier(r.party_snapshot, sup.get(r.supplier_id)).supplierName,
    invoiceId: r.invoice_id, invoiceNumber: numberOf.get(r.invoice_id) ?? null, date: r.claim_date, currency: r.currency as Currency, amount: Number((n(r.goods_amount) + n(r.freight_amount)).toFixed(2)),
    tax: n(r.tax_amount), open: n(r.open_amount), openTax: n(r.open_tax), freight: n(r.freight_amount), openFreight: n(r.open_freight), lastSettlement: lastOf.get(r.id) ?? null,
    requests: uniq([r.client_request_id, r.cancel_request_id, ...(last.data ?? []).filter((x) => x.claim_id === r.id).flatMap((x) => [x.client_request_id, x.cancel_request_id])]),
  }));
}

export const purchasesRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------ suppliers (20270120000002)
  upsertSupplier: (companyId: string, payload: Json) => call((db) => db.rpc("supplier_upsert", { p_company_id: companyId, p_supplier: payload })),
  deactivateSupplier: (companyId: string, supplierId: string) => call((db) => db.rpc("supplier_deactivate", { p_company_id: companyId, p_supplier_id: supplierId })),
  statement: (companyId: string, supplierId: string, from: string | null, to: string | null) =>
    call((db) => db.rpc("supplier_statement", { p_company_id: companyId, p_supplier_id: supplierId, p_from: from ?? undefined, p_to: to ?? undefined })),
  openingSet: (companyId: string, payload: Json) => call((db) => db.rpc("supplier_opening_set", { p_company_id: companyId, p_opening: payload })),
  openingUndo: (companyId: string, openingId: string, reason: string) =>
    call((db) => db.rpc("supplier_opening_undo", { p_company_id: companyId, p_opening_id: openingId, p_reason: reason })),
  importSuppliersValidate: (companyId: string, rows: Json) => call((db) => db.rpc("import_suppliers_validate", { p_company_id: companyId, p_rows: rows })),
  importSuppliersApply: (companyId: string, rows: Json) => call((db) => db.rpc("import_suppliers_apply", { p_company_id: companyId, p_rows: rows })),
  importCustomersValidate: (companyId: string, rows: Json) => call((db) => db.rpc("import_customers_validate", { p_company_id: companyId, p_rows: rows })),
  importCustomersApply: (companyId: string, rows: Json) => call((db) => db.rpc("import_customers_apply", { p_company_id: companyId, p_rows: rows })),

  async suppliers(companyId: string, opts: SupplierFilters & { limit?: number } = {}): Promise<SupplierRow[]> {
    const db = await createServerClient();
    const { data, error } = await supplierListQuery(db, companyId, opts).limit(opts.limit ?? 500);
    if (error) readFailed("suppliers", error);
    return (data ?? []).map(supplierRow);
  },

  /**
   * The suppliers screen's list, ALL of it (the Excel export, T007 Task 15): the same query, filters and order as `suppliers`, read in pages
   * of 1000 (PostgREST's max_rows) up to SUPPLIERS_EXPORT_CAP rows. `cut` = there were more: a partial file is never silent.
   */
  async suppliersAll(companyId: string, opts: SupplierFilters = {}): Promise<{ rows: SupplierRow[]; cut: boolean }> {
    const db = await createServerClient();
    const out: SupplierRow[] = [];
    for (let from = 0; from <= SUPPLIERS_EXPORT_CAP; from += 1000) {
      const { data, error } = await supplierListQuery(db, companyId, opts).range(from, from + 999);
      if (error) readFailed("suppliers", error);
      const page = data ?? [];
      out.push(...page.map(supplierRow));
      if (page.length < 1000) break;
    }
    return { rows: out.slice(0, SUPPLIERS_EXPORT_CAP), cut: out.length > SUPPLIERS_EXPORT_CAP };
  },

  async supplier(companyId: string, id: string): Promise<SupplierRow | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("suppliers").select("*").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("supplier", error);
    return data ? supplierRow(data) : null;
  },

  /**
   * M6: the bank data of one supplier (`supplierId`: his card), or of every supplier whose bank data changed since `changedSince` (ISO; the
   * payment screen's warning: one small read, no list of ids in the address), from supplier_bank under RLS (purchases.suppliers.manage or
   * purchases.payment.post; anyone else reads none: an empty map), with the member who last changed it (e-mail and role) and whether that
   * was the first entry of the data or a change of it.
   */
  async supplierBanks(companyId: string, opts: { supplierId: string } | { changedSince: string }): Promise<Map<string, SupplierBank>> {
    const db = await createServerClient();
    let q = db.from("supplier_bank").select("supplier_id,bank_name,bank_account_no,iban,bank_changed_at,bank_changed_by,bank_first_entry").eq("company_id", companyId);
    q = "supplierId" in opts ? q.eq("supplier_id", opts.supplierId) : q.gte("bank_changed_at", opts.changedSince);
    const { data, error } = await q.order("bank_changed_at", { ascending: false }).limit(1000);
    if (error) readFailed("supplier bank", error);
    const people = await membersOf(db, companyId, uniq((data ?? []).map((b) => b.bank_changed_by)));
    return new Map((data ?? []).map((b) => {
      const who = b.bank_changed_by ? people.get(b.bank_changed_by) : undefined;
      return [b.supplier_id, {
        supplierId: b.supplier_id, bankName: b.bank_name, bankAccountNo: b.bank_account_no, iban: b.iban, changedAt: b.bank_changed_at,
        changedBy: b.bank_changed_by, changedByName: who?.email ?? null, changedByRole: who?.role ?? null, firstEntry: b.bank_first_entry,
      }];
    }));
  },

  /** The supplier's opening (the last one entered; an undone one stays readable so it can be entered again). null = none or not readable. */
  async supplierOpening(companyId: string, supplierId: string): Promise<SupplierOpening | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("supplier_openings").select("id,status,entry_date,currency,amount,branch_id")
      .eq("company_id", companyId).eq("supplier_id", supplierId).order("created_at", { ascending: false }).limit(1).maybeSingle();
    if (error) return null; // RLS: a member who may not read openings sees the form only
    if (!data) return null;
    const lines = await db.from("supplier_opening_lines").select("line_no,amount,due_date,reference").eq("company_id", companyId).eq("opening_id", data.id).order("line_no");
    return {
      id: data.id, status: data.status as SupplierOpening["status"], entryDate: data.entry_date, currency: data.currency as Currency, amount: n(data.amount), branchId: data.branch_id,
      lines: (lines.data ?? []).map((l) => ({ lineNo: l.line_no, amount: n(l.amount), dueDate: l.due_date, reference: l.reference })),
    };
  },

  // ------------------------------------------------------------ purchase orders (20270120000003)
  saveOrder: (companyId: string, payload: Json) => call((db) => db.rpc("purchase_order_save", { p_company_id: companyId, p_order: payload })),
  closeOrder: (companyId: string, orderId: string, reason: string) => call((db) => db.rpc("purchase_order_close", { p_company_id: companyId, p_order_id: orderId, p_reason: reason })),
  ordersFromShortages: (companyId: string, warehouseId: string) =>
    call((db) => db.rpc("purchase_order_from_shortages", { p_company_id: companyId, p_warehouse_id: warehouseId })),

  async orders(companyId: string, opts: { open?: boolean; supplierId?: string; branchId?: string | null; limit?: number } = {}): Promise<OrderRow[]> {
    const db = await createServerClient();
    let q = db.from("purchase_orders").select("id,number,status,source,supplier_id,order_date,expected_date,currency,warehouse_id,branch_id").eq("company_id", companyId);
    if (opts.open) q = q.in("status", ["draft", "sent", "partly_received"]);
    if (opts.supplierId) q = q.eq("supplier_id", opts.supplierId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    const { data, error } = await q.order("order_date", { ascending: false }).order("number", { ascending: false }).limit(opts.limit ?? 100);
    if (error) readFailed("purchase orders", error);
    const sup = await suppliersOf(db, companyId, uniq((data ?? []).map((o) => o.supplier_id)));
    return (data ?? []).map((o) => ({
      id: o.id, number: o.number, status: o.status as OrderStatus, source: o.source as OrderRow["source"], supplierId: o.supplier_id, supplierName: sup.get(o.supplier_id)?.name ?? "",
      orderDate: o.order_date, expectedDate: o.expected_date, currency: o.currency as Currency, warehouseId: o.warehouse_id, branchId: o.branch_id,
    }));
  },

  async order(companyId: string, id: string): Promise<OrderDetail | null> {
    const db = await createServerClient();
    const [o, lines] = await Promise.all([
      db.from("purchase_orders").select("*").eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("purchase_order_lines").select("*").eq("company_id", companyId).eq("order_id", id).order("line_no"),
    ]);
    if (o.error) readFailed("purchase order", o.error);
    if (lines.error) readFailed("purchase order lines", lines.error);
    if (!o.data) return null;
    const ls = lines.data ?? [];
    const [items, units, sup, wh, load] = await Promise.all([
      itemsOf(db, companyId, uniq(ls.map((l) => l.item_id))), unitsOf(db, companyId, uniq(ls.map((l) => l.unit_id))),
      suppliersOf(db, companyId, [o.data.supplier_id]), warehousesOf(db, companyId, [o.data.warehouse_id]), loadOf(db, companyId, uniq(ls.map((l) => l.item_id))),
    ]);
    const s = sup.get(o.data.supplier_id);
    // the rule of purchase_order_save (T013): its items are written anew by an edit, so not while an invoice, saved or posted, names one of them
    const named = ls.length === 0 ? null : await db.from("purchase_invoice_lines").select("id,purchase_invoices!inner(status)").eq("company_id", companyId).in("order_line_id", ls.map((l) => l.id)).neq("purchase_invoices.status", "cancelled").limit(1);
    if (named?.error) readFailed("invoices of the order", named.error);
    return {
      invoiced: (named?.data ?? []).length > 0,
      id: o.data.id, number: o.data.number, status: o.data.status as OrderStatus, source: o.data.source as OrderRow["source"], supplierId: o.data.supplier_id,
      ...docSupplier(o.data.party_snapshot, s), supplierPhone: s?.phone ?? null, supplierActive: s?.isActive ?? true, orderDate: o.data.order_date, expectedDate: o.data.expected_date,
      currency: o.data.currency as Currency, warehouseId: o.data.warehouse_id, branchId: o.data.branch_id, warehouseName: wh.get(o.data.warehouse_id)?.name ?? "", warehouseAddress: wh.get(o.data.warehouse_id)?.address ?? null,
      warehouseActive: wh.get(o.data.warehouse_id)?.isActive ?? true, notes: o.data.notes, closeReason: o.data.close_reason, sellerSnapshot: o.data.seller_snapshot,
      lines: ls.map((l): OrderLine => ({
        id: l.id, lineNo: l.line_no, itemId: l.item_id, itemCode: items.get(l.item_id)?.code ?? "", itemName: items.get(l.item_id)?.name ?? "", unitId: l.unit_id,
        unitName: units.get(l.unit_id)?.name ?? "", qty: n(l.qty), factor: n(l.factor), unitCost: l.unit_cost === null ? null : n(l.unit_cost), receivedQty: n(l.received_qty), inTransitQty: n(l.in_transit_qty),
        note: l.note, trackBatches: items.get(l.item_id)?.trackBatches ?? false,
        baseQty: n(l.base_qty), weightKg: load.get(l.item_id)?.weightKg ?? null, volumeM3: load.get(l.item_id)?.volumeM3 ?? null, hsCode: s?.imported ? load.get(l.item_id)?.hsCode ?? null : null,
      })),
    };
  },

  // ------------------------------------------------------------ purchase invoices (20270120000004)
  saveInvoiceDraft: (companyId: string, payload: Json) => call((db) => db.rpc("purchase_invoice_save_draft", { p_company_id: companyId, p_invoice: payload })),
  // what is paid at once or later: through cash_checked_post, which asks before the box goes below zero
  postInvoice: (companyId: string, invoiceId: string, requestId: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "purchase_invoice_post", { invoice_id: invoiceId, request_id: requestId }, confirm))),
  cancelInvoice: (companyId: string, invoiceId: string, reason: string) =>
    call((db) => db.rpc("purchase_invoice_cancel", { p_company_id: companyId, p_invoice_id: invoiceId, p_reason: reason })),

  async invoices(companyId: string, opts: PurchaseInvoiceFilters & { limit?: number } = {}): Promise<PurchaseInvoiceRow[]> {
    return invoiceRows(await createServerClient(), companyId, opts, 0, (opts.limit ?? 100) - 1);
  },

  /** The list whole, for the Excel export: read in pages of 1000 (PostgREST's max_rows) up to PURCHASE_INVOICES_EXPORT_CAP; `cut` = there were more. */
  async invoicesAll(companyId: string, opts: PurchaseInvoiceFilters = {}): Promise<{ rows: PurchaseInvoiceRow[]; cut: boolean }> {
    const db = await createServerClient();
    const out: PurchaseInvoiceRow[] = [];
    for (let from = 0; from <= PURCHASE_INVOICES_EXPORT_CAP; from += 1000) {
      const page = await invoiceRows(db, companyId, opts, from, from + 999);
      out.push(...page);
      if (page.length < 1000) break;
    }
    return { rows: out.slice(0, PURCHASE_INVOICES_EXPORT_CAP), cut: out.length > PURCHASE_INVOICES_EXPORT_CAP };
  },

  async invoice(companyId: string, id: string): Promise<PurchaseInvoiceDetail | null> {
    const db = await createServerClient();
    const [inv, lines, extras, pays] = await Promise.all([
      db.from("purchase_invoices").select("*").eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("purchase_invoice_lines").select("*").eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("purchase_invoice_extra_costs").select("*").eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("document_payments").select("line_no,method,cash_account_id,currency,amount,reference").eq("company_id", companyId)
        .eq("document_type", "purchase_invoice").eq("document_id", id).neq("method", "credit").order("line_no"),
    ]);
    if (inv.error) readFailed("purchase invoice", inv.error);
    if (!inv.data) return null;
    if (lines.error) readFailed("purchase invoice lines", lines.error);
    if (extras.error) readFailed("purchase invoice extra costs", extras.error); // printed: a cost or a payment left out would be a wrong paper
    if (pays.error) readFailed("purchase invoice payments", pays.error);
    const i = inv.data;
    const ls = lines.data ?? [];
    const boxIds = uniq([...(extras.data ?? []), ...(pays.data ?? [])].map((x) => x.cash_account_id));
    const [items, units, sup, wh, order, returned, boxes] = await Promise.all([
      itemsOf(db, companyId, uniq(ls.map((l) => l.item_id))), unitsOf(db, companyId, uniq(ls.map((l) => l.unit_id))),
      suppliersOf(db, companyId, [i.supplier_id]), warehousesOf(db, companyId, uniq([i.warehouse_id, ...ls.map((l) => l.warehouse_id)])),
      i.order_id ? db.from("purchase_orders").select("number").eq("company_id", companyId).eq("id", i.order_id).maybeSingle() : Promise.resolve({ data: null, error: null }),
      i.status === "posted" ? db.from("purchase_return_lines").select("original_line_id,base_qty").eq("company_id", companyId).in("original_line_id", ls.map((l) => l.id))
        : Promise.resolve({ data: [] as { original_line_id: string | null; base_qty: number }[], error: null }),
      boxIds.length ? db.from("cash_accounts").select("id,name").eq("company_id", companyId).in("id", boxIds) : Promise.resolve({ data: [], error: null }),
    ]);
    if (order.error) readFailed("purchase invoice order", order.error);
    if (returned.error) readFailed("purchase invoice returns", returned.error);
    if (boxes.error) readFailed("purchase invoice boxes", boxes.error);
    // T013: what arrived of a later purchase, line by line (its notes are among its stock slips, under its page)
    const [state, arrived] = i.receipt_mode === "later" && i.status === "posted" ? await Promise.all([
      db.from("purchase_invoice_receipts").select("status,ordered_qty,received_qty,short_qty").eq("company_id", companyId).eq("invoice_id", id).maybeSingle(),
      db.from("purchase_line_receipts").select("line_id,received_qty,short_qty,open_qty").eq("company_id", companyId).eq("invoice_id", id),
    ]) : [null, null];
    if (state?.error) readFailed("purchase receipts", state.error);
    if (arrived?.error) readFailed("purchase line receipts", arrived.error);
    const arrivedOf = new Map((arrived?.data ?? []).map((r) => [r.line_id, r]));
    const returnedBase: Record<string, number> = {};
    for (const r of (returned.data ?? []) as { original_line_id: string | null; base_qty: number }[]) {
      if (r.original_line_id) returnedBase[r.original_line_id] = (returnedBase[r.original_line_id] ?? 0) + n(r.base_qty);
    }
    const draftPays = Array.isArray(i.draft_payments) ? (i.draft_payments as PurchaseInvoiceDetail["draftPayments"]) : [];
    return {
      id: i.id, number: i.number, status: i.status as PurchaseInvoiceDetail["status"], supplierId: i.supplier_id, ...docSupplier(i.party_snapshot, sup.get(i.supplier_id)),
      supplierActive: sup.get(i.supplier_id)?.isActive ?? true, supplierTermsDays: sup.get(i.supplier_id)?.termsDays ?? null, supplierInvoiceNo: i.supplier_invoice_no, supplierInvoiceDate: i.supplier_invoice_date,
      invoiceDate: i.invoice_date, dueDate: i.due_date, knownDueDate: i.known_due_date, currency: i.currency as Currency,
      total: n(i.total), balanceDue: n(i.balance_due), createdAt: i.created_at, branchId: i.branch_id, warehouseId: i.warehouse_id,
      warehouseName: wh.get(i.warehouse_id)?.name ?? "", orderId: i.order_id, orderNumber: (order.data as { number: string } | null)?.number ?? null,
      exchangeRate: i.exchange_rate === null ? null : n(i.exchange_rate), notes: i.notes, subtotal: n(i.subtotal), discountTotal: n(i.discount_total), taxTotal: n(i.tax_total),
      extraCostsTotal: n(i.extra_costs_total), supplierExtraAmount: n(i.supplier_extra_amount), paidAmount: n(i.paid_amount), totalBase: i.total_base === null ? null : n(i.total_base), cancelReason: i.cancel_reason,
      createdBy: i.created_by, updatedAt: i.updated_at, receiptMode: i.receipt_mode as ReceiptMode, expectedArrivalDate: i.expected_arrival_date, receipt: receiptOf(state?.data),
      draftPayments: draftPays, returnedBase, importOf: { isImport: i.is_import ?? false, incoterm: i.incoterm ?? null, billOfLading: i.bill_of_lading ?? null, customsNo: i.customs_declaration_no ?? null }, boxNames: Object.fromEntries((boxes.data ?? []).map((b) => [b.id, b.name])),
      lines: ls.map((l) => ({
        id: l.id, lineNo: l.line_no, itemId: l.item_id, itemCode: items.get(l.item_id)?.code ?? "", itemName: items.get(l.item_id)?.name ?? "", unitId: l.unit_id,
        unitName: units.get(l.unit_id)?.name ?? "", qty: n(l.qty), factor: n(l.factor), baseQty: n(l.base_qty), unitCost: n(l.unit_cost), discount: n(l.discount),
        taxId: l.tax_id, gross: n(l.gross), discountAmount: n(l.discount_amount), net: n(l.net), taxAmount: n(l.tax_amount), lineTotal: n(l.line_total),
        batchNo: l.batch_no, expiryDate: l.expiry_date, batchId: l.batch_id, orderLineId: l.order_line_id, unitCostBase: l.unit_cost_base === null ? null : n(l.unit_cost_base),
        allocatedExtra: l.allocated_extra_cost_base === null ? null : n(l.allocated_extra_cost_base), note: l.note,
        trackBatches: items.get(l.item_id)?.trackBatches ?? false, warehouseId: l.warehouse_id ?? i.warehouse_id, warehouseName: wh.get(l.warehouse_id ?? i.warehouse_id)?.name ?? "",
        receipt: ((r) => (r ? { received: inUnit(r.received_qty, l.factor), short: inUnit(r.short_qty, l.factor), open: inUnit(r.open_qty, l.factor) } : null))(arrivedOf.get(l.id)),
      })),
      extraCosts: (extras.data ?? []).map((x): ExtraCost => ({ lineNo: x.line_no, description: x.description, amount: n(x.amount), paidBy: x.paid_by as ExtraCost["paidBy"], cashAccountId: x.cash_account_id, accountId: x.account_id })),
      payments: (pays.data ?? []).map((p): InvoicePayment => ({ lineNo: p.line_no, method: p.method, cashAccountId: p.cash_account_id, currency: p.currency as Currency, amount: n(p.amount), reference: p.reference })),
    };
  },

  /** An invoice as it is stored, to compare with what a form sends again after a lost answer. Every failed read throws: nothing is judged on half of it. */
  async storedInvoice(companyId: string, id: string): Promise<StoredPurchase | null> {
    const db = await createServerClient();
    const [me, inv, lines, extras, pays, zone] = await Promise.all([
      purchasesRepo.currentUserId(),
      db.from("purchase_invoices").select("status,number,posted_by,posted_at,warehouse_id,supplier_id,supplier_invoice_no,supplier_invoice_date,invoice_date,due_date,exchange_rate,order_id,notes,currency,receipt_mode,expected_arrival_date")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("purchase_invoice_lines").select("item_id,unit_id,qty,unit_cost,discount,tax_id,batch_no,expiry_date,order_line_id,warehouse_id").eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("purchase_invoice_extra_costs").select("description,amount,paid_by,cash_account_id").eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("document_payments").select("method,amount,cash_account_id,reference").eq("company_id", companyId)
        .eq("document_type", "purchase_invoice").eq("document_id", id).neq("method", "credit").order("line_no"),
      purchasesRepo.companyZone(companyId),
    ]);
    for (const r of [inv, lines, extras, pays]) if (r.error) readFailed("stored purchase invoice", r.error);
    const i = inv.data;
    if (!i) return null;
    const dayOf = (at: string) => new Date(at).toLocaleDateString("en-CA", { timeZone: zone });
    const posted = i.posted_at ? dayOf(i.posted_at) : null;
    const terms = await db.from("suppliers").select("payment_terms_days").eq("company_id", companyId).eq("id", i.supplier_id).maybeSingle();
    if (terms.error) readFailed("supplier terms", terms.error);
    const days = terms.data?.payment_terms_days ?? null;
    // an extra cost paid in cash with no box named: the box the save takes (purchase_invoice_save_draft)
    let extraBox: string | null = null;
    if ((extras.data ?? []).some((x) => x.paid_by === "cash")) {
      const wh = await db.from("warehouses").select("branch_id").eq("company_id", companyId).eq("id", i.warehouse_id).maybeSingle();
      if (wh.error) readFailed("warehouse", wh.error);
      const [boxes, mapped] = await Promise.all([
        db.from("cash_accounts").select("id,account_id").eq("company_id", companyId).eq("branch_id", wh.data?.branch_id ?? "").eq("kind", "cash").eq("currency", "SDG").eq("is_active", true).order("created_at").order("id"),
        db.from("account_mappings").select("account_id,branch_id").eq("company_id", companyId).eq("key", "cash"),
      ]);
      if (boxes.error) readFailed("boxes", boxes.error);
      if (mapped.error) readFailed("mappings", mapped.error);
      const own = (b: { account_id: string }) => (mapped.data ?? []).some((m) => m.account_id === b.account_id && (m.branch_id === null || m.branch_id === wh.data?.branch_id));
      extraBox = ((boxes.data ?? []).find(own) ?? boxes.data?.[0])?.id ?? null;
    }
    let rate: number | null = null;
    if (i.currency === "USD" && i.posted_at && i.invoice_date) {
      // the rate of the date as the post reads it (private.sales_rate_at): the last one of that day or before, else the one in force at the post
      const rates = await db.from("exchange_rates").select("rate,effective_at").eq("company_id", companyId).eq("currency", "USD").lte("effective_at", i.posted_at)
        .order("effective_at", { ascending: false }).limit(1000);
      if (rates.error) readFailed("rates", rates.error);
      const at = (rates.data ?? []).find((r) => dayOf(r.effective_at) <= i.invoice_date!) ?? rates.data?.[0];
      rate = at ? n(at.rate) : null;
    }
    // the due date the post fills: the supplier's own invoice date (else the invoice date) + his terms; without terms none
    const dueFrom = i.supplier_invoice_date ?? i.invoice_date;
    const due = dueFrom && days !== null ? new Date(Date.parse(`${dueFrom}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10) : null;
    return {
      status: i.status, number: i.number, mine: !!me && i.posted_by === me, warehouseId: i.warehouse_id, supplierId: i.supplier_id, supplierInvoiceNo: i.supplier_invoice_no, supplierInvoiceDate: i.supplier_invoice_date,
      invoiceDate: i.invoice_date, dueDate: i.due_date, exchangeRate: i.exchange_rate === null ? null : n(i.exchange_rate), orderId: i.order_id, notes: i.notes, currency: i.currency, receiptMode: i.receipt_mode, expectedArrivalDate: i.expected_arrival_date,
      auto: { date: posted, dueDate: due, rate, extraBox },
      lines: (lines.data ?? []).map((l) => ({ itemId: l.item_id, unitId: l.unit_id, qty: n(l.qty), unitCost: n(l.unit_cost), discount: n(l.discount), taxId: l.tax_id, batchNo: l.batch_no,
        expiryDate: l.expiry_date, orderLineId: l.order_line_id, warehouseId: l.warehouse_id })),
      extraCosts: (extras.data ?? []).map((x) => ({ description: x.description, amount: n(x.amount), paidBy: x.paid_by, cashAccountId: x.cash_account_id })),
      payments: (pays.data ?? []).map((p) => ({ method: p.method, amount: n(p.amount), cashAccountId: p.cash_account_id, reference: p.reference })),
    };
  },
  recordedUnder,
  recordedAs,
  draftNow,

  // ------------------------------------------------------------ returns and credit notes (20270120000005)
  postReturn: (companyId: string, payload: Json, requestId: string) =>
    call((db) => db.rpc("purchase_return_post", { p_company_id: companyId, p_return: payload, p_request_id: requestId })),

  async returns(companyId: string, opts: { supplierId?: string; branchId?: string | null; limit?: number } = {}): Promise<ReturnRow[]> {
    const db = await createServerClient();
    let q = db.from("purchase_returns").select("id,number,kind,status,supplier_id,original_invoice_id,return_date,currency,total").eq("company_id", companyId);
    if (opts.supplierId) q = q.eq("supplier_id", opts.supplierId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    const { data, error } = await q.order("created_at", { ascending: false }).limit(opts.limit ?? 100);
    if (error) readFailed("purchase returns", error);
    const rows = data ?? [];
    const [sup, invs] = await Promise.all([
      suppliersOf(db, companyId, uniq(rows.map((r) => r.supplier_id))),
      (async () => {
        const ids = uniq(rows.map((r) => r.original_invoice_id));
        if (ids.length === 0) return new Map<string, string | null>();
        const { data: d } = await db.from("purchase_invoices").select("id,number").eq("company_id", companyId).in("id", ids);
        return new Map((d ?? []).map((x) => [x.id, x.number]));
      })(),
    ]);
    return rows.map((r) => ({
      id: r.id, number: r.number, kind: r.kind as ReturnRow["kind"], cancelled: r.status === "cancelled", supplierId: r.supplier_id, supplierName: sup.get(r.supplier_id)?.name ?? "",
      originalInvoiceId: r.original_invoice_id, originalNumber: r.original_invoice_id ? invs.get(r.original_invoice_id) ?? null : null,
      returnDate: r.return_date, currency: r.currency as Currency, total: n(r.total),
    }));
  },

  async returnDoc(companyId: string, id: string): Promise<ReturnDetail | null> {
    const db = await createServerClient();
    const [r, lines] = await Promise.all([
      db.from("purchase_returns").select("*").eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("purchase_return_lines").select("*").eq("company_id", companyId).eq("return_id", id).order("line_no"),
    ]);
    if (r.error) readFailed("purchase return", r.error);
    if (lines.error) readFailed("purchase return lines", lines.error); // printed: a return without its lines would read as a credit note
    if (!r.data) return null;
    const ls = lines.data ?? [];
    const [items, units, sup, wh, inv, batches] = await Promise.all([
      itemsOf(db, companyId, uniq(ls.map((l) => l.item_id))), unitsOf(db, companyId, uniq(ls.map((l) => l.unit_id))),
      suppliersOf(db, companyId, [r.data.supplier_id]), warehousesOf(db, companyId, uniq([r.data.warehouse_id])),
      r.data.original_invoice_id ? db.from("purchase_invoices").select("number").eq("company_id", companyId).eq("id", r.data.original_invoice_id).maybeSingle() : Promise.resolve({ data: null, error: null }),
      (async () => {
        const ids = uniq(ls.map((l) => l.batch_id));
        if (ids.length === 0) return new Map<string, string>();
        const { data: d, error } = await db.from("batches").select("id,batch_no").eq("company_id", companyId).in("id", ids);
        if (error) readFailed("purchase return batches", error);
        return new Map((d ?? []).map((b) => [b.id, b.batch_no]));
      })(),
    ]);
    if (inv.error) readFailed("purchase return invoice", inv.error);
    const d = r.data;
    // T013: the claim whose acceptance this credit note is
    const from = d.claim_settlement_id ? await db.from("purchase_claim_settlements").select("claim:purchase_claims!purchase_claim_settlements_company_id_claim_id_fkey(id,number)")
      .eq("company_id", companyId).eq("id", d.claim_settlement_id).maybeSingle() : null;
    if (from?.error) readFailed("purchase return claim", from.error); // printed: without it the credit note would not say what it is for
    const claimOf = (from?.data?.claim ?? null) as { id: string; number: string } | null;
    return {
      id: d.id, number: d.number, kind: d.kind as ReturnRow["kind"], cancelled: d.status === "cancelled", claim: claimOf, supplierId: d.supplier_id, ...docSupplier(d.party_snapshot, sup.get(d.supplier_id)),
      originalInvoiceId: d.original_invoice_id, originalNumber: (inv.data as { number: string | null } | null)?.number ?? null, returnDate: d.return_date,
      currency: d.currency as Currency, total: n(d.total), supplierRef: d.supplier_ref, notes: d.notes, warehouseName: d.warehouse_id ? wh.get(d.warehouse_id)?.name ?? null : null,
      branchId: d.branch_id, subtotal: n(d.subtotal), freightAmount: n(d.freight_amount), discountTotal: n(d.discount_total), taxTotal: n(d.tax_total), inventoryAmount: n(d.inventory_amount), cogsAmount: n(d.cogs_amount),
      lines: ls.map((l) => ({ lineNo: l.line_no, itemName: items.get(l.item_id)?.name ?? "", unitName: units.get(l.unit_id)?.name ?? "", qty: n(l.qty), unitCost: n(l.unit_cost),
        taxAmount: n(l.tax_amount), lineTotal: n(l.line_total), batchNo: l.batch_id ? batches.get(l.batch_id) ?? null : null })),
    };
  },

  // ------------------------------------------------------------ import expenses and their distribution (T013 PR 4a)
  setImport: (companyId: string, invoiceId: string, data: Json) => call((db) => db.rpc("purchase_import_set", { p_company_id: companyId, p_invoice_id: invoiceId, p_import: data })),
  postDistribution: (companyId: string, distribution: Json) => call((db) => db.rpc("expense_distribution_post", { p_company_id: companyId, p_distribution: distribution })),
  cancelDistribution: (companyId: string, id: string, reason: string, requestId: string) =>
    call((db) => db.rpc("expense_distribution_cancel", { p_company_id: companyId, p_distribution_id: id, p_reason: reason, p_request_id: requestId })),

  /** The distributions of a purchase, the last first. */
  async distributions(companyId: string, invoiceId: string): Promise<DistributionRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.rpc("expense_distributions_read", { p_company_id: companyId, p_filters: { invoice_id: invoiceId } });
    if (error) readFailed("expense distributions", error);
    return ((data as { rows: DistributionData[] }).rows).map(distributionOf);
  },
  /** What was distributed of an entry on an account of import expenses; null: it has no line on one, or this member may not read it. */
  async entryDistributions(companyId: string, entryId: string): Promise<EntryDistributions | null> {
    const db = await createServerClient();
    const { data, error } = await db.rpc("expense_distributions_read", { p_company_id: companyId, p_filters: { entry_id: entryId } });
    if (error?.message === "NOT_FOUND" || error?.message === "INSUFFICIENT_PERMISSION") return null;
    if (error) readFailed("expense distributions of an entry", error);
    const d = data as unknown as { entry: { amount: number; distributed: number; remaining: number }; rows: (Partial<DistributionData> & { number: string; status: string; entry_amount: number })[] };
    if (!(n(d.entry.amount) > 0)) return null;
    return { amount: n(d.entry.amount), distributed: n(d.entry.distributed), remaining: n(d.entry.remaining),
      rows: d.rows.filter((r) => r.status === "posted").map((r) => ({ number: r.number, amount: n(r.entry_amount), invoiceId: r.invoice_id ?? null, invoiceNumber: r.invoice_number ?? null })) };
  },
  async unallocated(companyId: string, filters: { [k: string]: Json | undefined } = {}): Promise<ActionResult<UnallocatedReport>> {
    const res = await call((db) => db.rpc("report_unallocated_import_expenses", { p_company_id: companyId, p_filters: filters }));
    if (!res.ok) return res;
    const d = res.data as unknown as UnallocatedData;
    return ok({ count: d.count, found: d.found, remaining: n(d.remaining), other: n(d.other), net: n(d.net), dateFrom: d.date_from, dateTo: d.date_to, allBranches: d.all_branches,
      rows: d.rows.map((r): OpenExpense => ({ journalLineId: r.journal_line_id, entryId: r.entry_id, number: r.number, date: r.date, sourceType: r.source_type, sourceId: r.source_id, code: r.code, nameAr: r.name_ar, nameEn: r.name_en, basis: r.basis as Basis,
        branch: r.branch, description: r.description, currency: r.currency, amountCurrency: n(r.amount_currency), amount: n(r.amount), distributed: n(r.distributed), remaining: n(r.remaining), available: n(r.available), tax: n(r.tax) })) });
  },
  // ------------------------------------------------------------ what a shipment cost, and the import expenses (T013 PR 5b): they only read
  async importCosts(companyId: string, invoiceId: string): Promise<ActionResult<ImportCosts>> {
    const res = await call((db) => db.rpc("report_import_costs", { p_company_id: companyId, p_invoice_id: invoiceId }));
    if (!res.ok) return res;
    const d = res.data as unknown as ImportCostsData, i = d.invoice, s = d.sums;
    return ok({
      invoice: { id: i.id, number: i.number, date: i.date, currency: i.currency as Currency, exchangeRate: n(i.exchange_rate), total: n(i.total), isImport: i.is_import, incoterm: i.incoterm, branchId: i.branch_id, supplier: i.supplier, receiptStatus: i.receipt_status },
      kinds: d.kinds.map((k) => ({ accountId: k.account_id ?? null, name: k.hidden ? null : kindName(k), amount: n(k.amount), pct: k.pct })),
      lines: d.lines.map((l) => ({ id: l.line_id, lineNo: l.line_no, itemId: l.item_id, code: l.code, nameAr: l.name_ar, nameEn: l.name_en, unit: l.unit, ordered: n(l.ordered), received: n(l.received), short: n(l.short), open: n(l.open), returned: n(l.returned), kept: n(l.kept),
        goods: n(l.goods), extra: n(l.extra), shares: l.shares.map((h) => ({ accountId: h.account_id ?? null, amount: n(h.amount) })), fromLost: n(l.from_lost), claimed: n(l.claimed), credit: n(l.credit), left: n(l.left), total: n(l.total), onTheWay: n(l.on_the_way), unitCost: l.unit_cost })),
      sums: { goods: n(s.goods), extra: n(s.extra), distributed: n(s.distributed), all: n(s.all), kept: n(s.kept), onTheWay: n(s.on_the_way), claimsOpen: n(s.claims_open), claimsAccepted: n(s.claims_accepted), claimsRefused: n(s.claims_refused), lost: n(s.lost),
        credit: n(s.credit), returned: n(s.returned), cents: n(s.cents) },
    });
  },
  async importExpenses(companyId: string, filters: { [k: string]: Json | undefined } = {}): Promise<ActionResult<ImportExpensesReport>> {
    const res = await call((db) => db.rpc("report_import_expenses", { p_company_id: companyId, p_filters: filters }));
    if (!res.ok) return res;
    const d = res.data as unknown as ImportExpensesData;
    const sums = (x: ImportAmounts): ImportAmounts => ({ count: n(x.count), amount: n(x.amount), distributed: n(x.distributed), remaining: n(x.remaining) });
    return ok({
      totals: sums(d.totals), groups: (d.groups ?? []).map((g) => ({ ...sums(g), key: g.key, name: g.code ? kindName(g) : g.name ?? g.number ?? null })),
      rows: (d.rows ?? []).map((r) => ({ journalLineId: r.journal_line_id, entryId: r.entry_id, number: r.number, documentNumber: r.document_number, sourceType: r.source_type, sourceId: r.source_id, date: r.date, kind: kindName(r), supplier: r.supplier, currency: r.currency,
        amountCurrency: n(r.amount_currency), amount: n(r.amount), distributed: n(r.distributed), remaining: n(r.remaining), invoices: r.invoices.map((i) => ({ id: i.id ?? null, number: i.number ?? null, amount: n(i.amount) })) })),
    });
  },
  // ------------------------------------------------------------ an expense of an import, from the window or the report (T013 PR 4b)
  /** Paid from a box: through the question of a box below zero. Owed to a supplier: no money moves. */
  postImportExpense: (companyId: string, expense: Json, paid: boolean, confirm?: CashConfirm) => call((db) => (paid
    ? db.rpc("cash_checked_post", checkedPost(companyId, "import_expense_post", { expense }, confirm)) : db.rpc("import_expense_post", { p_company_id: companyId, p_expense: expense }))),
  cancelImportExpense: (companyId: string, id: string, reason: string, requestId: string) =>
    call((db) => db.rpc("import_expense_cancel", { p_company_id: companyId, p_expense_id: id, p_reason: reason, p_request_id: requestId })),

  async newExpenseForm(companyId: string): Promise<NewExpenseForm> {
    const db = await createServerClient();
    const [acc, box, sup, tax, rate, zone] = await Promise.all([
      db.from("accounts").select("id,code,name_ar,name_en,import_basis,import_customs").eq("company_id", companyId).eq("is_active", true).not("import_basis", "is", null).order("code"),
      db.from("cash_accounts").select("id,name,currency,branch_id").eq("company_id", companyId).eq("is_active", true).order("name"),
      db.from("suppliers").select("id,name,currency,payment_terms_days").eq("company_id", companyId).eq("is_active", true).order("name").limit(1000),
      db.from("taxes").select("rate").eq("company_id", companyId).eq("is_active", true).eq("kind", "standard").gt("rate", 0).order("created_at").limit(1),
      db.from("exchange_rates").select("rate").eq("company_id", companyId).eq("currency", "USD").lte("effective_at", new Date().toISOString()).order("effective_at", { ascending: false }).limit(1).maybeSingle(),
      purchasesRepo.companyZone(companyId),
    ]);
    for (const r of [acc, box, sup, tax, rate]) if (r.error) readFailed("new import expense", r.error);
    return {
      accounts: (acc.data ?? []).map((a) => ({ id: a.id, code: a.code, nameAr: a.name_ar, nameEn: a.name_en, basis: a.import_basis as Basis, customs: a.import_customs })),
      boxes: (box.data ?? []).map((b) => ({ id: b.id, name: b.name, currency: b.currency as Currency, branchId: b.branch_id })),
      suppliers: (sup.data ?? []).map((s) => ({ id: s.id, name: s.name, currency: s.currency as Currency, termsDays: s.payment_terms_days })),
      taxPercent: tax.data?.[0] ? String(tax.data[0].rate) : null, usdRate: rate.data ? String(rate.data.rate) : null, today: new Date().toLocaleDateString("en-CA", { timeZone: zone }),
    };
  },
  /** The documents of a distribution's expenses, as far as this member reads them. */
  async expenseDocs(companyId: string, docs: { type: ExpenseDoc["type"]; id: string }[]): Promise<ExpenseDoc[]> {
    const db = await createServerClient();
    const of = (type: ExpenseDoc["type"]) => docs.filter((d) => d.type === type).map((d) => d.id);
    const [v, b] = await Promise.all([
      of("voucher").length ? db.from("vouchers").select("id,number,status").eq("company_id", companyId).in("id", of("voucher")) : null,
      of("purchase_expense").length ? db.from("purchase_expenses").select("id,number,status,journal_entry_id").eq("company_id", companyId).in("id", of("purchase_expense")) : null,
    ]);
    if (v?.error) readFailed("expense vouchers", v.error);
    if (b?.error) readFailed("expense bills", b.error);
    const paid = await paymentsOf(db, companyId, (b?.data ?? []).map((x) => x.journal_entry_id));
    return [...(v?.data ?? []).map((x): ExpenseDoc => ({ type: "voucher", id: x.id, number: x.number ?? "", status: x.status, paid: false })),
      ...(b?.data ?? []).map((x): ExpenseDoc => ({ type: "purchase_expense", id: x.id, number: x.number, status: x.status, paid: paid.has(x.journal_entry_id) ? paid.get(x.journal_entry_id)!.length > 0 : null }))];
  },
  async expenseBill(companyId: string, id: string): Promise<ExpenseBill | null> {
    const db = await createServerClient();
    const { data: b, error } = await db.from("purchase_expenses").select("*").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("expense bill", error);
    if (!b) return null;
    const [sup, acc, paid] = await Promise.all([suppliersOf(db, companyId, [b.supplier_id]), db.from("accounts").select("code,name_ar,name_en").eq("company_id", companyId).eq("id", b.account_id).maybeSingle(),
      paymentsOf(db, companyId, [b.journal_entry_id])]);
    if (acc.error) readFailed("expense bill account", acc.error);
    const s = sup.get(b.supplier_id);
    return {
      id: b.id, number: b.number, status: b.status as ExpenseBill["status"], branchId: b.branch_id, supplierId: b.supplier_id, supplierName: s?.name ?? "", supplierTermsDays: s?.termsDays ?? null,
      account: { code: acc.data?.code ?? "", nameAr: acc.data?.name_ar ?? "", nameEn: acc.data?.name_en ?? null }, currency: b.currency as Currency, amount: n(b.amount), tax: n(b.tax_amount), exchangeRate: n(b.exchange_rate),
      amountBase: n(b.amount_base), taxBase: n(b.tax_base), date: b.expense_date, documentDate: b.document_date, dueDate: b.due_date, knownDueDate: b.known_due_date, reference: b.reference, description: b.description,
      hasAttachment: !!b.attachment_path, entryId: b.journal_entry_id, cancelDate: b.cancel_date, cancelReason: b.cancel_reason, cancelRequestId: b.cancel_request_id, payments: paid.get(b.journal_entry_id) ?? null,
    };
  },
  async billAttachmentPath(companyId: string, id: string): Promise<string | null> {
    const db = await createServerClient();
    const { data } = await db.from("purchase_expenses").select("attachment_path").eq("company_id", companyId).eq("id", id).maybeSingle();
    return data?.attachment_path ?? null;
  },

  /** The goods a distribution is shared over. `replacing`: the one under edit, whose part is taken out of the cost as its undo will take it. */
  async shareLines(companyId: string, invoiceId: string, replacing?: string): Promise<ShareLine[]> {
    const db = await createServerClient();
    const [lines, state] = await Promise.all([
      db.from("purchase_invoice_lines").select("id,item_id,unit_id,qty,factor,net").eq("company_id", companyId).eq("invoice_id", invoiceId).order("line_no"),
      db.from("purchase_line_receipts").select("line_id,ordered_qty,received_qty,open_qty,weight_kg").eq("company_id", companyId).eq("invoice_id", invoiceId),
    ]);
    if (lines.error) readFailed("distribution lines", lines.error);
    if (state.error) readFailed("distribution receipts", state.error);
    const ls = lines.data ?? [], ids = ls.map((l) => l.id);
    const [items, units, load, costs, back, spread] = await Promise.all([
      itemsOf(db, companyId, uniq(ls.map((l) => l.item_id))), unitsOf(db, companyId, uniq(ls.map((l) => l.unit_id))), loadOf(db, companyId, uniq(ls.map((l) => l.item_id))),
      db.from("purchase_line_costs").select("line_id,goods_total,expense_total,expense_transit").eq("company_id", companyId).in("line_id", ids),
      db.from("purchase_return_lines").select("original_line_id,base_qty").eq("company_id", companyId).in("original_line_id", ids),
      replacing ? db.from("purchase_cost_spreads").select("line_id,amount,live_qty,returned_qty").eq("company_id", companyId).eq("source_type", "expense_distribution").eq("source_id", replacing).eq("undo", false) : null,
    ]);
    if (costs.error) readFailed("distribution costs", costs.error);
    if (back.error) readFailed("distribution returns", back.error);
    if (spread?.error) readFailed("distribution spreads", spread.error);
    const six = (v: unknown) => parseUnits(String(v ?? 0), 6) ?? BigInt(0), cents = (v: unknown) => parseUnits(String(v ?? 0), 2) ?? BigInt(0);
    const stateOf = new Map((state.data ?? []).map((r) => [r.line_id, r])), costOf = new Map((costs.data ?? []).map((r) => [r.line_id, r])), putOf = new Map((spread?.data ?? []).map((r) => [r.line_id, r]));
    return ls.flatMap((l): ShareLine[] => {
      const s = stateOf.get(l.id), k = costOf.get(l.id), put = putOf.get(l.id);
      if (!s || !k) return [];
      const returned = (back.data ?? []).filter((r) => r.original_line_id === l.id).reduce((sum, r) => sum + six(r.base_qty), BigInt(0));
      const own = put ? carried({ amount: cents(put.amount), live: six(put.live_qty), returnedThen: six(put.returned_qty) },
        { open: six(s.open_qty), received: six(s.received_qty), returned, transit: cents(k.expense_transit), arrived: cents(k.expense_total) - cents(k.expense_transit) }) : BigInt(0);
      const perUnit = load.get(l.item_id)?.weightKg ?? null;
      return [{ id: l.id, itemName: items.get(l.item_id)?.name ?? "", unitName: units.get(l.unit_id)?.name ?? "", factor: String(l.factor), qty: String(l.qty), ordered: String(s.ordered_qty),
        u: unitsToFixed(six(s.open_qty) + six(s.received_qty) - returned, 6), net: String(l.net),
        weight: s.weight_kg !== null ? String(s.weight_kg) : perUnit === null ? null : unitsToFixed((parseUnits(perUnit, 6) ?? BigInt(0)) * six(s.ordered_qty), 12).replace(/\.?0+$/, ""),
        before: unitsToFixed(cents(k.goods_total) + cents(k.expense_total) - own, 2) }];
    });
  },
  /** The lines of a receipt note: whose shares its page shows. */
  async noteLineIds(companyId: string, noteId: string): Promise<string[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("receipt_note_lines").select("invoice_line_id").eq("company_id", companyId).eq("note_id", noteId);
    if (error) readFailed("receipt note lines", error);
    return uniq((data ?? []).map((l) => l.invoice_line_id));
  },

  // ------------------------------------------------------------ claims (T013 PR 3)
  postClaim: (companyId: string, claim: Json) => call((db) => db.rpc("purchase_claim_post", { p_company_id: companyId, p_claim: claim })),
  settleClaim: (companyId: string, settle: Json) => call((db) => db.rpc("purchase_claim_settle", { p_company_id: companyId, p_settle: settle })),
  cancelClaim: (companyId: string, claimId: string, reason: string, requestId: string) =>
    call((db) => db.rpc("purchase_claim_cancel", { p_company_id: companyId, p_claim_id: claimId, p_reason: reason, p_request_id: requestId })),
  cancelSettlement: (companyId: string, settlementId: string, reason: string, requestId: string) =>
    call((db) => db.rpc("purchase_claim_settlement_cancel", { p_company_id: companyId, p_settlement_id: settlementId, p_reason: reason, p_request_id: requestId })),

  /**
   * The claims, the oldest first; `open` = those the supplier has not answered in full. No more than `limit` are given, and `total` says how many there are: a page that shows a part says so.
   */
  async claims(companyId: string, opts: { open?: boolean; invoiceId?: string; branchId?: string | null; limit?: number } = {}): Promise<{ rows: ClaimRow[]; total: number }> {
    const db = await createServerClient();
    let q = db.from("purchase_claims").select(CLAIM_COLUMNS, { count: "exact" }).eq("company_id", companyId);
    if (opts.open) q = q.eq("status", "open");
    if (opts.invoiceId) q = q.eq("invoice_id", opts.invoiceId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    const oldest = { ascending: !!(opts.open || opts.invoiceId) };
    const { data, error, count } = await q.order("claim_date", oldest).order("created_at", oldest).limit(opts.limit ?? CLAIMS_SHOWN);
    if (error) readFailed("purchase claims", error);
    const rows = await claimRows(db, companyId, (data ?? []) as unknown as ClaimData[]);
    return { rows, total: count ?? rows.length };
  },
  /** What is still open of every claim, by supplier and currency, read to the end: a total of the rows on the page would be short of the others. */
  async claimsOpen(companyId: string, branchId?: string | null): Promise<ClaimList["open"]> {
    const db = await createServerClient();
    const sums = new Map<string, { amount: bigint; tax: bigint }>();
    for (let from = 0; ; from += 1000) {
      let q = db.from("purchase_claims").select("supplier_id,currency,open_amount,open_tax").eq("company_id", companyId).eq("status", "open");
      if (branchId) q = q.eq("branch_id", branchId);
      const { data, error } = await q.order("id").range(from, from + 999);
      if (error) readFailed("purchase claims totals", error);
      for (const c of data ?? []) {
        const key = `${c.supplier_id}:${c.currency}`, was = sums.get(key) ?? { amount: BigInt(0), tax: BigInt(0) };
        sums.set(key, { amount: was.amount + (parseUnits(String(c.open_amount), 2) ?? BigInt(0)), tax: was.tax + (parseUnits(String(c.open_tax), 2) ?? BigInt(0)) });
      }
      if ((data ?? []).length < 1000) break;
    }
    return Object.fromEntries([...sums].map(([k, v]) => [k, { amount: unitsToFixed(v.amount, 2), tax: unitsToFixed(v.tax, 2) }]));
  },
  async claim(companyId: string, id: string): Promise<ClaimDetail | null> {
    const db = await createServerClient();
    const [head, lines, answers] = await Promise.all([
      db.from("purchase_claims").select(`${CLAIM_COLUMNS},notes,cancel_reason,cancel_date`).eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("purchase_claim_lines").select("line_no,item_id,unit_id,qty,reason,net,tax_amount").eq("company_id", companyId).eq("claim_id", id).order("line_no"),
      db.from("purchase_claim_settlements").select("id,line_no,outcome,settle_date,amount,freight_amount,tax_amount,supplier_ref,status,purchase_return_id").eq("company_id", companyId).eq("claim_id", id).order("line_no"),
    ]);
    if (head.error) readFailed("purchase claim", head.error);
    if (lines.error) readFailed("purchase claim lines", lines.error);
    if (answers.error) readFailed("purchase claim settlements", answers.error);
    if (!head.data) return null;
    const h = head.data as unknown as ClaimData & { notes: string | null; cancel_reason: string | null; cancel_date: string | null };
    const ls = lines.data ?? [], ss = answers.data ?? [], notes = uniq(ss.map((x) => x.purchase_return_id));
    const [[row], items, units, credits] = await Promise.all([
      claimRows(db, companyId, [h]), itemsOf(db, companyId, uniq(ls.map((l) => l.item_id))), unitsOf(db, companyId, uniq(ls.map((l) => l.unit_id))),
      notes.length ? db.from("purchase_returns").select("id,number").eq("company_id", companyId).in("id", notes) : Promise.resolve({ data: [], error: null }),
    ]);
    if (credits.error) readFailed("purchase claim credit notes", credits.error);
    const numberOf = new Map((credits.data ?? []).map((x) => [x.id, x.number]));
    return {
      ...row, notes: h.notes, cancelReason: h.cancel_reason, cancelDate: h.cancel_date,
      lines: ls.map((l): ClaimLine => ({ lineNo: l.line_no, itemId: l.item_id, itemName: items.get(l.item_id)?.name ?? "", unitName: units.get(l.unit_id)?.name ?? "", qty: n(l.qty), reason: l.reason as ClaimLine["reason"], net: n(l.net), tax: n(l.tax_amount) })),
      settlements: ss.map((x): ClaimSettlement => ({ id: x.id, lineNo: x.line_no, outcome: x.outcome as ClaimSettlement["outcome"], date: x.settle_date, amount: n(x.amount), freight: n(x.freight_amount), tax: n(x.tax_amount), supplierRef: x.supplier_ref,
        cancelled: x.status === "cancelled", returnId: x.purchase_return_id, returnNumber: x.purchase_return_id ? numberOf.get(x.purchase_return_id) ?? null : null })),
    };
  },
  /**
   * What «أغلق الباقي» needs to say what a claim with its freight asks (T013 PR 5a): of each line what it still carries of distributed expenses and what its goods are worth, and the
   * price credits not taken off yet, as private.purchase_currency_share reckons them. An import has no line tax.
   */
  async claimBasis(companyId: string, inv: { id: string; lines: { id: string; factor: number; baseQty: number; net: number }[] }): Promise<{ lines: Record<string, ClaimFigures>; credit: ClaimImport["credit"]; kept: boolean }> {
    const db = await createServerClient(), ids = inv.lines.map((l) => l.id);
    const [costs, state, credits, back] = await Promise.all([
      db.from("purchase_line_costs").select("line_id,expense_transit::text").eq("company_id", companyId).in("line_id", ids),
      db.from("purchase_line_receipts").select("line_id,open_qty::text,short_qty").eq("company_id", companyId).eq("invoice_id", inv.id),
      db.from("purchase_returns").select("subtotal,tax_total").eq("company_id", companyId).eq("original_invoice_id", inv.id).eq("kind", "price_credit"),
      db.from("purchase_return_lines").select("original_line_id,base_qty,net").eq("company_id", companyId).in("original_line_id", ids),
    ]);
    if (costs.error) readFailed("purchase line costs", costs.error);
    if (state.error) readFailed("purchase line receipts", state.error);
    if (credits.error) readFailed("purchase price credits", credits.error);
    if (back.error) readFailed("purchase returned lines", back.error);
    const openOf = new Map((state.data ?? []).map((r) => [r.line_id, r])), costOf = new Map((costs.data ?? []).map((c) => [c.line_id, c.expense_transit]));
    const taken = (id: string) => millionths(openOf.get(id)?.short_qty) + (back.data ?? []).filter((b) => b.original_line_id === id).reduce((a, b) => a + millionths(b.base_qty), BigInt(0));
    const lines = Object.fromEntries(inv.lines.filter((l) => costOf.has(l.id) && openOf.has(l.id)).map((l): [string, ClaimFigures] => [l.id, { expenseTransit: String(costOf.get(l.id)), factor: String(l.factor), baseOpen: String(openOf.get(l.id)!.open_qty),
      ordered: String(l.baseQty), taken: unitsToFixed(taken(l.id), 6), net: String(l.net) }]));
    const kept = inv.lines.some((l) => openOf.has(l.id) && millionths(openOf.get(l.id)?.open_qty) === BigInt(0) && millionths(l.baseQty) > taken(l.id));
    const given = (credits.data ?? []).reduce((a, c) => a + piastres(c.subtotal) + piastres(c.tax_total), BigInt(0));
    if (given === BigInt(0)) return { lines, credit: null, kept };
    const claims = await db.from("purchase_claims").select("goods_amount").eq("company_id", companyId).eq("invoice_id", inv.id).neq("status", "cancelled");
    if (claims.error) readFailed("purchase claims", claims.error);
    // what was taken, at its first value and as it was netted: the difference is what the credits have been taken off by already
    const first = inv.lines.reduce((a, l) => a + roundDiv(piastres(l.net) * taken(l.id), millionths(l.baseQty)), BigInt(0));
    const netted = [...(back.data ?? []).map((b) => b.net), ...(claims.data ?? []).map((c) => c.goods_amount)].reduce<bigint>((a, v) => a + piastres(v), BigInt(0));
    const left = given - (first - netted), held = inv.lines.reduce((a, l) => a + piastres(l.net), BigInt(0)) - first;
    return { lines, credit: { left: unitsToFixed(left > BigInt(0) ? left : BigInt(0), 2), held: unitsToFixed(held, 2) }, kept };
  },
  /**
   * What a purchase received by notes brought in, line by line and batch by batch, less what went back of it (base quantities): a return names the batch it takes, and
   * only one that came in with this invoice (T013 PR 3).
   */
  async receivedBatches(companyId: string, inv: { id: string; lines: { id: string }[] }): Promise<ReceivedBatch[]> {
    const db = await createServerClient();
    const [notes, back] = await Promise.all([
      db.from("receipt_notes").select("receipt_note_lines!receipt_note_lines_company_id_note_id_fkey(invoice_line_id,batch_id,base_qty)").eq("company_id", companyId).eq("invoice_id", inv.id).eq("status", "posted"),
      db.from("purchase_return_lines").select("original_line_id,batch_id,base_qty").eq("company_id", companyId).in("original_line_id", inv.lines.map((l) => l.id)),
    ]);
    if (notes.error) readFailed("purchase receipt lines", notes.error);
    if (back.error) readFailed("purchase returned lines", back.error);
    const all = new Map<string, ReceivedBatch>();
    for (const l of (notes.data ?? []).flatMap((x) => x.receipt_note_lines as unknown as { invoice_line_id: string; batch_id: string | null; base_qty: number }[])) {
      const key = `${l.invoice_line_id}:${l.batch_id}`, was = all.get(key);
      all.set(key, { lineId: l.invoice_line_id, batchId: l.batch_id, batchNo: null, expiry: null, received: (was?.received ?? 0) + n(l.base_qty), returned: 0 });
    }
    for (const r of back.data ?? []) {
      const was = all.get(`${r.original_line_id}:${r.batch_id}`);
      if (was) was.returned += n(r.base_qty);
    }
    const ids = uniq([...all.values()].map((x) => x.batchId));
    if (ids.length > 0) {
      const { data, error } = await db.from("batches").select("id,batch_no,expiry_date").eq("company_id", companyId).in("id", ids);
      if (error) readFailed("batches", error);
      const of = new Map((data ?? []).map((b) => [b.id, b]));
      for (const x of all.values()) if (x.batchId) { x.batchNo = of.get(x.batchId)?.batch_no ?? null; x.expiry = of.get(x.batchId)?.expiry_date ?? null; }
    }
    return [...all.values()].sort((a, b) => (a.expiry ?? "").localeCompare(b.expiry ?? "") || (a.batchNo ?? "").localeCompare(b.batchNo ?? ""));
  },

  // ------------------------------------------------------------ supplier payments, aging, summary (20270120000006)
  postPayment: (companyId: string, payload: Json, confirm?: CashConfirm) => call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "supplier_payment_post", { payment: payload }, confirm))),
  apAging: (companyId: string, filters: Json = {}) => call((db) => db.rpc("report_ap_aging", { p_company_id: companyId, p_filters: filters })),
  summary: (companyId: string, filters: Json = {}) => call((db) => db.rpc("report_purchases_summary", { p_company_id: companyId, p_filters: filters })),

  async payments(companyId: string, opts: { supplierId?: string; branchId?: string | null; limit?: number } = {}): Promise<SupplierPaymentRow[]> {
    const db = await createServerClient();
    let q = db.from("vouchers").select("id,number,status,party_id,voucher_date,currency,amount,discount_amount,reference,attachment_path")
      .eq("company_id", companyId).eq("type", "payment").eq("party_type", "supplier").neq("status", "draft");
    if (opts.supplierId) q = q.eq("party_id", opts.supplierId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId); // the paying box's branch, whatever invoices it settles
    const { data, error } = await q.order("voucher_date", { ascending: false }).order("created_at", { ascending: false }).limit(opts.limit ?? 100);
    if (error) readFailed("supplier payments", error);
    const sup = await suppliersOf(db, companyId, uniq((data ?? []).map((v) => v.party_id)));
    return (data ?? []).map((v) => ({
      id: v.id, number: v.number, status: v.status, supplierId: v.party_id ?? "", supplierName: v.party_id ? sup.get(v.party_id)?.name ?? "" : "", date: v.voucher_date,
      currency: v.currency as Currency, amount: n(v.amount), discount: n(v.discount_amount), reference: v.reference, hasAttachment: !!v.attachment_path,
    }));
  },

  async payment(companyId: string, id: string): Promise<SupplierPaymentDetail | null> {
    const db = await createServerClient();
    const { data: v, error } = await db.from("vouchers").select("*").eq("company_id", companyId).eq("id", id).eq("type", "payment").eq("party_type", "supplier").maybeSingle();
    if (error) readFailed("supplier payment", error);
    if (!v) return null;
    const [sup, box, allocs] = await Promise.all([
      suppliersOf(db, companyId, uniq([v.party_id])),
      db.from("cash_accounts").select("name").eq("company_id", companyId).eq("id", v.cash_account_id).maybeSingle(),
      db.from("voucher_allocations").select("document_type,document_id,amount").eq("company_id", companyId).eq("voucher_id", id),
    ]);
    if (allocs.error) readFailed("supplier payment allocations", allocs.error); // printed: without them the payment would read as an advance
    const rows = (allocs.data ?? []) as { document_type: string; document_id: string; amount: number }[];
    const invIds = rows.filter((a) => a.document_type === "purchase_invoice").map((a) => a.document_id);
    const nums = invIds.length ? await db.from("purchase_invoices").select("id,number").eq("company_id", companyId).in("id", invIds) : { data: [], error: null };
    if (nums.error) readFailed("supplier payment invoices", nums.error);
    if (box.error) readFailed("supplier payment box", box.error);
    const numOf = new Map((nums.data ?? []).map((x) => [x.id, x.number]));
    const debts = await debtsOf(db, companyId, rows.filter((a) => a.document_type === "supplier_credit").map((a) => a.document_id));
    return {
      id: v.id, number: v.number, status: v.status, supplierId: v.party_id ?? "", ...docSupplier(v.party_snapshot, v.party_id ? sup.get(v.party_id) : null), date: v.voucher_date,
      currency: v.currency as Currency, amount: n(v.amount), discount: n(v.discount_amount), reference: v.reference, hasAttachment: !!v.attachment_path,
      boxName: box.data?.name ?? "", notes: v.notes, exchangeRate: v.exchange_rate === null ? null : n(v.exchange_rate), branchId: v.branch_id, cancelReason: v.cancel_reason, sellerSnapshot: v.seller_snapshot,
      allocations: rows.map((a) => ({ documentType: a.document_type, documentId: a.document_id, number: numOf.get(a.document_id) ?? null, amount: n(a.amount), ...(a.document_type === "supplier_credit" ? { debt: null, ...debts.get(a.document_id) } : {}) })),
    };
  },

  /** The stored path of a supplier payment's receipt image (RLS: vouchers_select decides). */
  async paymentAttachmentPath(companyId: string, voucherId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data } = await db.from("vouchers").select("attachment_path").eq("company_id", companyId).eq("id", voucherId).eq("type", "payment").maybeSingle();
    return data?.attachment_path ?? null;
  },

  /** A 60-second link to a receipt image, signed with the user's session (the bucket's select policy applies). */
  async signAttachment(path: string): Promise<ActionResult<{ url: string }>> {
    const db = await createServerClient();
    const { data, error } = await db.storage.from("payment-attachments").createSignedUrl(path, 60);
    return error || !data?.signedUrl ? fail("NOT_FOUND") : ok({ url: data.signedUrl });
  },

  // ------------------------------------------------------------ the price after a purchase (PRD 05 §4)
  /**
   * The default list's price of one unit of an item changed to `price`, every other list price kept: item_upsert takes `prices` as the
   * item's COMPLETE set (20261218000001 A), so the set is read and sent back with this one value replaced. inventory.items.manage and
   * inventory.prices.manage are the RPC's.
   */
  async setDefaultPrice(companyId: string, itemId: string, unitId: string, price: number): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const [lists, prices, ius] = await Promise.all([
      db.from("price_lists").select("id,is_default").eq("company_id", companyId),
      db.from("item_prices").select("price_list_id,item_unit_id,price").eq("company_id", companyId).eq("item_id", itemId),
      db.from("item_units").select("id,unit_id").eq("company_id", companyId).eq("item_id", itemId),
    ]);
    if (lists.error || prices.error || ius.error) return fail("UNKNOWN");
    const def = (lists.data ?? []).find((l) => l.is_default);
    if (!def) return fail("VALIDATION_FAILED", { errors: [{ field: "price_list_id", code: "not_found" }] });
    const unitOf = new Map((ius.data ?? []).map((u) => [u.id, u.unit_id]));
    const set = (prices.data ?? []).map((p) => ({ price_list_id: p.price_list_id, unit_id: unitOf.get(p.item_unit_id) ?? "", price: Number(p.price) }))
      .filter((p) => p.unit_id && !(p.price_list_id === def.id && p.unit_id === unitId));
    set.push({ price_list_id: def.id, unit_id: unitId, price });
    return call((d) => d.rpc("item_upsert", { p_company_id: companyId, p_item: { id: itemId, prices: set } }));
  },

  /** The default list's current price per (item, unit) the suggestions name (the post result says it too; read again after an edit). */
  async defaultListId(companyId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data } = await db.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).maybeSingle();
    return data?.id ?? null;
  },

  /** Which items keep batches (a tracked item needs its batch number and expiry on a purchase line: BATCH_REQUIRED). */
  async itemFlags(companyId: string, ids: string[]): Promise<ItemRef[]> {
    const db = await createServerClient();
    return [...(await itemsOf(db, companyId, ids)).values()];
  },

  /** The batches of an item that hold stock in a warehouse, earliest expiry first (a goods return without an invoice names one). */
  async itemBatches(companyId: string, itemId: string, warehouseId: string): Promise<{ id: string; batchNo: string; expiry: string | null; qty: number }[]> {
    const db = await createServerClient();
    const bal = await db.from("stock_balances").select("batch_id,qty").eq("company_id", companyId).eq("item_id", itemId).eq("warehouse_id", warehouseId).gt("qty", 0);
    if (bal.error) readFailed("stock_balances", bal.error);
    const ids = uniq((bal.data ?? []).map((b) => b.batch_id));
    if (ids.length === 0) return [];
    const { data, error } = await db.from("batches").select("id,batch_no,expiry_date").eq("company_id", companyId).in("id", ids);
    if (error) readFailed("batches", error);
    const qty = new Map((bal.data ?? []).filter((b) => b.batch_id).map((b) => [b.batch_id as string, n(b.qty)]));
    return (data ?? []).map((b) => ({ id: b.id, batchNo: b.batch_no, expiry: b.expiry_date, qty: qty.get(b.id) ?? 0 }))
      .sort((a, b) => (a.expiry ?? "\uffff").localeCompare(b.expiry ?? "\uffff") || a.batchNo.localeCompare(b.batchNo));
  },


  /** Today in the company's zone (the server's date of a document without one). */
  async companyZone(companyId: string): Promise<string> {
    const db = await createServerClient();
    const { data } = await db.from("companies").select("timezone").eq("id", companyId).maybeSingle();
    return data?.timezone ?? "Africa/Khartoum";
  },
};

export type PurchasesRepo = typeof purchasesRepo;
