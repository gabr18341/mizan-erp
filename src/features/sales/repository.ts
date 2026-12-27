import "server-only";
import { checkedPost } from "@/lib/actions/negative-cash";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { leaveIfClosed, readFailed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { draftNow, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { todayIso } from "@/lib/date/dates";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import { signFailure } from "./attachment";
import { countsThatSaw } from "./counted-after";
import { isExpired } from "./quote-rules";
import { defaultCustomerType } from "./customer-model";
import { CUSTOMERS_EXPORT_CAP, SALES_DOCS_EXPORT_CAP } from "./export";
import { asciiDigits, identityTerm } from "@/lib/search/identity-term";
import { dropHidden } from "@/lib/search/number-term";
import { partyShown } from "@/types/party";
import { inLineUnit } from "@/lib/inventory/deliveries";
import { sumDecimal } from "@/lib/money/decimal-sum";
import type { DeliveryState, PostedSale, AttachmentRef, CashBoxRef, CustomerDetail, CustomerType, CustomerOpening, ReceiptDetail, ReceiptListRow, ReturnDetail, ReturnListRow, CustomerListRow, CustomerRow, InvoiceDetail, InvoiceLineBatch, InvoiceListRow, PaymentMethod, QuoteDetail, QuoteRow, QuoteStatus, SaleApprover, SaleDraft, SalePriceList, SaleTax, SendsTo, ShareDocType, WarehouseRef } from "@/types/sales";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One sales RPC with the user's session client (RLS and the RPC's own authorization apply). Payload warnings become ActionResult warnings. */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    // Never log arguments or details: they hold amounts, customers and phone numbers.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string").map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

/** M5: the stored type ('individual' | 'company'); anything else (never stored: the column's check) reads as an individual. */
const customerTypeOf = (v: string): CustomerType => (v === "company" ? "company" : "individual");

const PAYMENT_BUCKET = "payment-attachments";

/**
 * What is still owed on each invoice, from public.sales_invoice_open (the client read path of the open amount, E4-C2): balance_due minus the
 * posted receipts' allocations. allocated / open are null when the reader may not read the allocations: the screen then shows no figure.
 */
async function openAmounts(db: Db, companyId: string, ids: string[]): Promise<Map<string, { open: string | null; allocated: string | null }>> {
  const out = new Map<string, { open: string | null; allocated: string | null }>();
  for (let i = 0; i < ids.length; i += 200) {
    const { data, error } = await db.from("sales_invoice_open").select("invoice_id,open_amount,allocated").eq("company_id", companyId).in("invoice_id", ids.slice(i, i + 200));
    if (error) readFailed("open amounts", error);
    for (const r of data ?? []) out.set(r.invoice_id, { open: r.open_amount === null ? null : String(r.open_amount), allocated: r.allocated === null ? null : String(r.allocated) });
  }
  return out;
}

type StateRow = { status: string; sold_qty: number; delivered_qty: number; cancelled_qty: number };
/** T012: how far an invoice delivered later has come, from the row beside it; none = its goods left with it. */
function deliveryState(row: unknown): DeliveryState | null {
  const d = (Array.isArray(row) ? row[0] : row) as StateRow | null | undefined;
  return d ? { status: d.status as DeliveryState["status"], sold: String(d.sold_qty), delivered: String(d.delivered_qty), cancelled: String(d.cancelled_qty) } : null;
}

/** T012: what is delivered, cancelled and left of each line of an invoice delivered later (base unit), and the batches its standing notes took. */
async function lineDeliveries(db: Db, companyId: string, invoiceId: string): Promise<{ lines: Map<string, { delivered: string; cancelled: string; remaining: string }>; batches: Map<string, InvoiceLineBatch[]> }> {
  const [res, notes] = await Promise.all([
    db.from("sales_line_reservations").select("line_id,delivered_qty,cancelled_qty,reserved_qty").eq("company_id", companyId).eq("invoice_id", invoiceId),
    db.from("delivery_note_lines").select("invoice_line_id,batch_id,base_qty,batches(batch_no,expiry_date),delivery_notes!inner(invoice_id,status)").eq("company_id", companyId)
      .eq("delivery_notes.invoice_id", invoiceId).eq("delivery_notes.status", "posted").not("batch_id", "is", null),
  ]);
  if (res.error) readFailed("line deliveries", res.error);
  if (notes.error) readFailed("delivered batches", notes.error);
  const batches = new Map<string, InvoiceLineBatch[]>();
  for (const n of notes.data ?? []) {
    if (!n.batch_id) continue;
    const b = n.batches as { batch_no: string | null; expiry_date: string | null } | null;
    const list = batches.get(n.invoice_line_id) ?? [];
    const same = list.find((x) => x.batchId === n.batch_id);
    if (same) same.baseQty = sumDecimal([same.baseQty, String(n.base_qty)], 6) ?? same.baseQty;
    else list.push({ batchId: n.batch_id, baseQty: String(n.base_qty), batchNo: b?.batch_no ?? null, expiry: b?.expiry_date ?? null });
    batches.set(n.invoice_line_id, list);
  }
  for (const list of batches.values()) list.sort(batchOrder);
  return { lines: new Map((res.data ?? []).map((r) => [r.line_id, { delivered: String(r.delivered_qty), cancelled: String(r.cancelled_qty), remaining: String(r.reserved_qty ?? 0) }])), batches };
}
// the server's own order: earlier expiry first, then batch number
const batchOrder = (a: InvoiceLineBatch, b: InvoiceLineBatch) => (a.expiry ?? "\uffff").localeCompare(b.expiry ?? "\uffff") || (a.batchNo ?? "").localeCompare(b.batchNo ?? "");

/** The company's time zone (its calendar day for dates without one). */
async function companyZone(db: Db, companyId: string): Promise<string> {
  const { data } = await db.from("companies").select("timezone").eq("id", companyId).maybeSingle();
  return data?.timezone ?? "Africa/Khartoum";
}

/** YYYY-MM-DD HH:MM of a moment in the company's zone. */
const minuteIn = (at: string, zone: string) => new Intl.DateTimeFormat("sv-SE", { timeZone: zone, dateStyle: "short", timeStyle: "short" }).format(new Date(at));

/** Members by user id, shown by e-mail (the role is not needed here): who made a draft. */
async function memberNames(db: Db, companyId: string): Promise<Map<string, string>> {
  const { data, error } = await db.from("company_members").select("user_id,invited_email").eq("company_id", companyId);
  if (error) readFailed("company_members", error);
  return new Map((data ?? []).filter((m) => m.user_id).map((m) => [m.user_id as string, m.invited_email ?? ""]));
}

/** Who did something, as the other documents name him: his e-mail, else his role (who made the company was never invited: he has no e-mail here). */
async function memberOf(db: Db, companyId: string, userId: string): Promise<{ email: string | null; role: string } | null> {
  const { data, error } = await db.from("company_members").select("invited_email,role").eq("company_id", companyId).eq("user_id", userId).limit(1).maybeSingle();
  if (error) readFailed("company_members", error);
  return data ? { email: data.invited_email, role: data.role } : null;
}

/** The batches each line of a posted invoice left from (a return of a line sold from several batches asks which, M-2). Quantities only. */
async function lineBatches(db: Db, companyId: string, invoiceId: string): Promise<Map<string, InvoiceLineBatch[]>> {
  const { data, error } = await db.from("sales_invoice_line_batches").select("line_id,batch_id,base_qty,batches(batch_no,expiry_date)")
    .eq("company_id", companyId).eq("invoice_id", invoiceId);
  if (error) readFailed("invoice batches", error);
  const out = new Map<string, InvoiceLineBatch[]>();
  for (const r of data ?? []) {
    const b = r.batches as { batch_no: string | null; expiry_date: string | null } | null;
    const list = out.get(r.line_id) ?? [];
    list.push({ batchId: r.batch_id, baseQty: String(r.base_qty), batchNo: b?.batch_no ?? null, expiry: b?.expiry_date ?? null });
    out.set(r.line_id, list);
  }
  for (const list of out.values()) list.sort(batchOrder);
  return out;
}

/** Invoice numbers by id (RLS: the invoices the reader may see). */
async function invoiceNumbers(db: Db, companyId: string, ids: string[]): Promise<Map<string, string | null>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("sales_invoices").select("id,number").eq("company_id", companyId).in("id", ids.slice(0, 500));
  if (error) readFailed("invoice numbers", error);
  return new Map((data ?? []).map((i) => [i.id, i.number]));
}

/** Customers' names and phones by id; M7: and their tax number and registration (what a document shows when it has no snapshot). */
async function customerNames(db: Db, companyId: string, ids: string[]): Promise<Map<string, { name: string; name_en: string | null; phone: string | null; whatsapp: string | null; tax_number: string | null; commercial_registration: string | null }>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("customers").select("id,name,name_en,phone,whatsapp,tax_number,commercial_registration").eq("company_id", companyId).in("id", ids.slice(0, 500));
  if (error) readFailed("customer names", error);
  return new Map((data ?? []).map((c) => [c.id, { name: c.name, name_en: c.name_en, phone: c.phone, whatsapp: c.whatsapp, tax_number: c.tax_number, commercial_registration: c.commercial_registration }]));
}

/** M7: the customer a document page shows - its snapshot (as issued) first, else the customer as he is now. */
type LiveCustomer = { name: string; tax_number: string | null; commercial_registration: string | null } | null | undefined;
function docCustomer(snapshot: unknown, live: LiveCustomer): { customerName: string; partyIdentity: { taxNumber: string | null; commercialRegistration: string | null } } {
  const p = partyShown(snapshot, live);
  return { customerName: p.name, partyIdentity: { taxNumber: p.taxNumber, commercialRegistration: p.commercialRegistration } };
}

/** Cash box / bank names by id. */
async function boxNames(db: Db, companyId: string, ids: string[]): Promise<Map<string, string>> {
  if (ids.length === 0) return new Map();
  const { data, error } = await db.from("cash_accounts").select("id,name").eq("company_id", companyId).in("id", ids.slice(0, 500));
  if (error) readFailed("cash box names", error);
  return new Map((data ?? []).map((b) => [b.id, b.name]));
}

/**
 * What a named non-invoice debit is (its journal line: the entry's source, date and number; an opening line's reference). Read under RLS:
 * a reader without the journal (journal_lines_select) gets nothing, and the page then names it «دين سابق» only.
 */
async function debitDetails(db: Db, companyId: string, ids: string[]): Promise<Map<string, { sourceType: string; date: string; entryNumber: string | null; reference: string | null }>> {
  const out = new Map<string, { sourceType: string; date: string; entryNumber: string | null; reference: string | null }>();
  if (ids.length === 0) return out;
  const { data, error } = await db.from("journal_lines").select("id,line_no,entry_date,journal_entries(number,source_type,source_id)").eq("company_id", companyId).in("id", ids.slice(0, 500));
  if (error) return out; // not readable: the page names it generically
  const openings: { id: string; opening: string; line: number }[] = [];
  for (const l of data ?? []) {
    const e = l.journal_entries as { number: string | null; source_type: string; source_id: string | null } | null;
    out.set(l.id, { sourceType: e?.source_type ?? "", date: l.entry_date, entryNumber: e?.number ?? null, reference: null });
    if (e?.source_type === "customer_opening" && e.source_id) openings.push({ id: l.id, opening: e.source_id, line: l.line_no });
  }
  if (openings.length > 0) {
    const { data: ol } = await db.from("customer_opening_lines").select("opening_id,line_no,reference").eq("company_id", companyId).in("opening_id", [...new Set(openings.map((o) => o.opening))]);
    for (const o of openings) {
      const ref = (ol ?? []).find((x) => x.opening_id === o.opening && x.line_no === o.line)?.reference ?? null;
      const cur = out.get(o.id);
      if (cur) cur.reference = ref;
    }
  }
  return out;
}

/**
 * The words of a customers search, safe inside a PostgREST or-filter (no comma, bracket, quote, backslash, wildcard or dot), at most 3.
 * A phone typed as 0912 345 678 or +249912345678 is searched by its last 9 digits, so it finds the stored +249912345678.
 */
export function searchTerms(q: string): string[] {
  const latin = asciiDigits(dropHidden(q));
  const digits = latin.replace(/[\s+\-().]/g, "");
  if (/^\d{6,15}$/.test(digits)) return [digits.slice(-9)];
  return latin.split(/\s+/).map((w) => w.replace(/[,()"'\\*%._:]/g, "")).filter((w) => w.length > 0).slice(0, 3).map((w) => w.slice(0, 50));
}

// The number as typed (identityTerm, wave-2 fix M5) is shared with the suppliers search (polish S1): src/lib/search/identity-term.ts.
export { identityTerm };

/**
 * The or-filters of a customers search, one per word (PostgREST ANDs them: every word must match), over his names, code, numbers and legal numbers. A one-term search whose number as
 * typed differs from its term (the phone shortcut turned «300-777» into «300777», or a dot was dropped) also searches the tax number and
 * the registration for the number as typed (identityTerm), so a stored «300-777» is found.
 */
export function customerSearchFilters(q: string): string[] {
  const terms = searchTerms(q);
  const id = terms.length === 1 ? identityTerm(q) : null;
  return terms.map((t) => `name.ilike.*${t}*,code.ilike.*${t}*,phone.ilike.*${t}*,phone2.ilike.*${t}*,whatsapp.ilike.*${t}*,name_en.ilike.*${t}*,tax_number.ilike.*${t}*,commercial_registration.ilike.*${t}*`
    + (id !== null && id !== t ? `,tax_number.ilike.*${id}*,commercial_registration.ilike.*${id}*` : ""));
}

/** A list keyset "<quote_date>|<number>" as values safe inside a PostgREST or-filter (the number is double-quoted), or null. */
export function quoteKeyset(before: string | null | undefined): { date: string; number: string } | null {
  const m = /^(\d{4}-\d{2}-\d{2})\|([^"\\,()]{1,60})$/.exec(before ?? "");
  return m ? { date: m[1], number: m[2] } : null;
}

const QUOTE_STATUSES = new Set(["draft", "sent", "accepted", "rejected", "converted"]);

/** A quote's list row; expired only while it could still be converted (draft, sent, accepted), as sales_quote_to_invoice judges it. */
function quoteRow(r: { id: string; number: string; quote_date: string; valid_until: string | null; status: string; customer_id: string; currency: string; total: number; customer_po_number: string | null; customers: unknown },
  today: string): QuoteRow {
  const status = (QUOTE_STATUSES.has(r.status) ? r.status : "draft") as QuoteStatus;
  return { id: r.id, number: r.number, date: r.quote_date, validUntil: r.valid_until, status, customerId: r.customer_id,
    customerName: (r.customers as { name: string } | null)?.name ?? "", currency: r.currency as QuoteRow["currency"], total: String(r.total), customerPoNumber: r.customer_po_number,
    expired: isExpired(r.valid_until, today) && (status === "draft" || status === "sent" || status === "accepted") };
}

/** T009: `city` is the whole name, whatever the case (report_ar_aging's rule); `categoryId` a category of the company. */
type CustomerListFilters = { q?: string; status?: "active" | "inactive" | "all"; branchId?: string | null; city?: string; categoryId?: string };

/**
 * The customers screen's query: its columns and its filters (every search word must match; active / stopped / all), ordered the cash
 * customer first, then by name. The caller adds the last order key (id) and the window.
 */
function customerListQuery(db: Awaited<ReturnType<typeof createServerClient>>, companyId: string, opts: CustomerListFilters) {
  const cols = "id,code,name,phone,currency,is_cash_customer,price_list_id,is_active,credit_limit,all_branches,customer_type,tax_number,commercial_registration,city,category_id,phone2,whatsapp,name_en,customer_branches(branch_id)" as const;
  // with a branch: open to all of them, or one of his rows is that branch. `here` is an empty embed used only by the condition, so
  // customer_branches still names every branch he is open to
  let q = opts.branchId
    ? db.from("customers").select(`${cols},here:customer_branches()`).eq("company_id", companyId).eq("here.branch_id", opts.branchId).or("all_branches.is.true,here.not.is.null")
    : db.from("customers").select(cols).eq("company_id", companyId);
  if (opts.status !== "all") q = q.eq("is_active", opts.status !== "inactive");
  if (opts.city) q = q.ilike("city", opts.city.replace(/[\\%_]/g, "\\$&"));
  if (opts.categoryId) q = q.eq("category_id", opts.categoryId);
  // every word must match (one or-filter per word: PostgREST ANDs them); M5: the tax number and the registration are searched too
  for (const f of customerSearchFilters(opts.q ?? "")) q = q.or(f);
  return q.order("is_cash_customer", { ascending: false }).order("name");
}

function customerListRow(c: {
  id: string; code: string; name: string; phone: string | null; currency: string; is_cash_customer: boolean; price_list_id: string | null; is_active: boolean;
  credit_limit: number | null; all_branches: boolean; customer_type: string; tax_number: string | null; commercial_registration: string | null; customer_branches: unknown;
  city: string | null; category_id: string | null; phone2: string | null; whatsapp: string | null; name_en: string | null;
}): CustomerListRow {
  const branchIds = ((c.customer_branches ?? []) as { branch_id: string }[]).map((b) => b.branch_id);
  return { id: c.id, code: c.code, name: c.name, phone: c.phone, currency: c.currency as CustomerRow["currency"], isCash: c.is_cash_customer,
    priceListId: c.price_list_id, isActive: c.is_active, creditLimit: c.credit_limit === null ? null : String(c.credit_limit),
    allBranches: c.all_branches, branchIds, customerType: customerTypeOf(c.customer_type), taxNumber: c.tax_number,
    commercialRegistration: c.commercial_registration, city: c.city, categoryId: c.category_id, phone2: c.phone2, whatsapp: c.whatsapp, nameEn: c.name_en };
}

/**
 * What a documents search looks for (T009): a part of the customer's order number, or a document's whole number. The part is found by a function of the
 * database (sales_invoices_by_po, sales_quotes_by_po: it asks for the member's rights once and uses an index); the whole number by the lists' own table.
 */
export function documentTerms(q: string | undefined): { po: string; numbers: string[] } | null {
  const po = asciiDigits(dropHidden(q ?? "")).replace(/\s+/g, " ").trim().slice(0, 60).trim();
  if (!po) return null;
  const number = po.replace(/["\\,()]/g, "");
  return { po, numbers: [...new Set([number, number.toUpperCase()])].filter(Boolean) };
}
/** The rows of both searches, each once, in the list's order (`at`: what it is ordered by, the latest first). */
const together = <T extends { id: string }>(a: T[], b: T[], at: (r: T) => string) => [...new Map([...a, ...b].map((r) => [r.id, r])).values()].sort((x, y) => (at(x) < at(y) ? 1 : at(x) > at(y) ? -1 : 0));

async function allPages<T extends { id: string }>(read: (from: number, to: number) => Promise<T[]>): Promise<{ rows: T[]; cut: boolean }> {
  const out: T[] = [];
  const seen = new Set<string>(); // a search finds a document by its order number on one page and by its own number on another: it is listed once
  for (let from = 0; from <= SALES_DOCS_EXPORT_CAP; from += 1000) {
    const page = await read(from, from + 999);
    out.push(...page.filter((r) => !seen.has(r.id) && seen.add(r.id)));
    if (page.length < 1000) break;
  }
  return { rows: out.slice(0, SALES_DOCS_EXPORT_CAP), cut: out.length > SALES_DOCS_EXPORT_CAP };
}

type InvoiceListFilters = { status?: string; customerId?: string; branchId?: string | null; /** a part of the customer's order number, or the invoice's number */ q?: string;
  /** T012: only those with goods still to deliver */ undelivered?: boolean };
/** The invoices list's rows `from`..`to`; without a status: everything but the drafts. */
async function invoiceListRows(db: Db, companyId: string, opts: InvoiceListFilters, from: number, to: number): Promise<InvoiceListRow[]> {
  // drafts only on their own tab (I-2: a draft a refused sale left is listed there, to continue or cancel), newest first (R1-m-4)
  const drafts = opts.status === "draft";
  const list = (po?: string) => {
    let q = (po === undefined ? db.from("sales_invoices") : db.rpc("sales_invoices_by_po", { p_company_id: companyId, p_q: po }))
      .select("id,number,invoice_date,status,customer_id,currency,total,origin,posted_at,created_at,created_by,customer_po_number,customers(name),sales_invoice_deliveries(status,sold_qty,delivered_qty,cancelled_qty)")
      .eq("company_id", companyId);
    if (opts.undelivered) q = q.eq("status", "posted").in("sales_invoice_deliveries.status", ["none", "partial"]).not("sales_invoice_deliveries", "is", null);
    q = opts.status ? q.eq("status", opts.status) : q.neq("status", "draft");
    if (opts.customerId) q = q.eq("customer_id", opts.customerId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    return q;
  };
  const page = (q: ReturnType<typeof list>) => (drafts ? q.order("created_at", { ascending: false }) : q.order("posted_at", { ascending: false, nullsFirst: false })).order("id").range(from, to);
  const terms = documentTerms(opts.q);
  const found = await Promise.all(terms ? [page(list(terms.po)), page(list().in("number", terms.numbers))] : [page(list())]);
  for (const f of found) if (f.error) readFailed("invoices", f.error);
  const data = terms ? together(found[0]?.data ?? [], found[1]?.data ?? [], (i) => (drafts ? i.created_at : i.posted_at ?? "")) : found[0]?.data ?? [];
  // a draft has no invoice date: its creation day in the COMPANY's zone (R1-m-5), and who made it (R1-I-1)
  const [zone, people] = drafts ? await Promise.all([companyZone(db, companyId), memberNames(db, companyId)]) : ["Africa/Khartoum", new Map<string, string>()];
  const open = await openAmounts(db, companyId, data.map((i) => i.id));
  return data.map((i) => ({
    id: i.id, number: i.number, date: i.invoice_date ?? (i.status === "draft" ? todayIso(zone, new Date(i.created_at)) : null),
    ...(drafts ? { createdBy: i.created_by, creatorName: i.created_by ? people.get(i.created_by) ?? null : null } : {}), status: i.status as InvoiceListRow["status"], customerId: i.customer_id,
    customerName: (i.customers as { name: string } | null)?.name ?? "", currency: i.currency as InvoiceListRow["currency"], customerPoNumber: i.customer_po_number, delivery: deliveryState(i.sales_invoice_deliveries),
    total: String(i.total), openAmount: open.get(i.id)?.open ?? null, origin: i.origin as InvoiceListRow["origin"],
  }));
}

type QuoteListFilters = { status?: QuoteStatus; branchId?: string | null; q?: string };
async function quoteListRows(db: Db, companyId: string, f: QuoteListFilters & { before?: string | null }, from: number, to: number) {
  const key = quoteKeyset(f.before);
  const list = (po?: string) => {
    let q = (po === undefined ? db.from("sales_quotes") : db.rpc("sales_quotes_by_po", { p_company_id: companyId, p_q: po })).select("id,number,quote_date,valid_until,status,customer_id,currency,total,customer_po_number,customers(name)").eq("company_id", companyId);
    if (f.status) q = q.eq("status", f.status);
    if (f.branchId) q = q.eq("branch_id", f.branchId);
    if (key) q = q.or(`quote_date.lt.${key.date},and(quote_date.eq.${key.date},number.lt."${key.number}")`);
    return q;
  };
  const page = (q: ReturnType<typeof list>) => q.order("quote_date", { ascending: false }).order("number", { ascending: false }).range(from, to);
  const terms = documentTerms(f.q);
  const found = await Promise.all(terms ? [page(list(terms.po)), page(list().in("number", terms.numbers))] : [page(list())]);
  for (const x of found) if (x.error) readFailed("quotes", x.error);
  return terms ? together(found[0]?.data ?? [], found[1]?.data ?? [], (r) => `${r.quote_date}|${r.number}`) : found[0]?.data ?? [];
}

/** Where a WhatsApp message to him goes, and which of his numbers that is (T009): the WhatsApp number, else the phone. */
const sendsTo = (c: { phone: string | null; whatsapp: string | null } | null | undefined): SendsTo =>
  (c?.whatsapp ? { customerPhone: c.whatsapp, customerPhoneIs: "whatsapp" } : { customerPhone: c?.phone ?? null });

export const salesRepo = {
  recordedUnder,
  recordedAs,
  draftNow,
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------ reports
  dashboard: (companyId: string, filters: Json = {}) =>
    call((db) => db.rpc("report_owner_dashboard", { p_company_id: companyId, p_filters: filters })),
  salesSummary: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_sales_summary", { p_company_id: companyId, p_filters: filters })),
  itemProfitability: (companyId: string, filters: Json) =>
    call((db) => db.rpc("report_item_profitability", { p_company_id: companyId, p_filters: filters })),
  arAging: (companyId: string, filters: Json = {}) =>
    call((db) => db.rpc("report_ar_aging", { p_company_id: companyId, p_filters: filters })),
  statement: (companyId: string, customerId: string, from: string | null, to: string | null) =>
    call((db) => db.rpc("customer_statement", { p_company_id: companyId, p_customer_id: customerId, p_from: from ?? undefined, p_to: to ?? undefined })),

  // ------------------------------------------------------------ documents
  saveInvoiceDraft: (companyId: string, payload: Json) =>
    call((db) => db.rpc("sales_invoice_save_draft", { p_company_id: companyId, p_invoice: payload })),
  // the pounds given back for dollars, and a refund in cash: through cash_checked_post, which asks before the box goes below zero
  postInvoice: (companyId: string, invoiceId: string, approval: Json | null, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "sales_invoice_post", { invoice_id: invoiceId, approval: approval ?? undefined }, confirm))),
  postReturn: (companyId: string, payload: Json, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "sales_return_post", { return: payload }, confirm))),
  postReceipt: (companyId: string, payload: Json) =>
    call((db) => db.rpc("customer_receipt_post", { p_company_id: companyId, p_receipt: payload })),
  cancelInvoice: (companyId: string, invoiceId: string) =>
    call((db) => db.rpc("sales_invoice_cancel", { p_company_id: companyId, p_invoice_id: invoiceId, p_reason: "" })),
  // what was paid goes back: through cash_checked_post, which asks before the box goes below zero
  cancelPosted: (companyId: string, invoiceId: string, reason: string, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "sales_invoice_cancel", { invoice_id: invoiceId, reason }, confirm))),
  /** What stands against cancelling it and is not on its page: the total of its returns and credit notes. */
  async cancelFacts(companyId: string, invoiceId: string): Promise<{ returned: string | null }> {
    const db = await createServerClient();
    const { data, error } = await db.from("sales_returns").select("total").eq("company_id", companyId).eq("original_invoice_id", invoiceId);
    if (error) readFailed("returns of the invoice", error);
    return { returned: sumDecimal((data ?? []).map((r) => String(r.total))) };
  },
  /**
   * The posted counts that may have found its goods on the shelf (T014-4; the warning of its cancel, CountedAfterSale): posted after it, with an item it took out
   * of the stock counted after the sale. Read as the member himself: any member of the branch reads its moves and its counts.
   */
  async countsAfterSale(companyId: string, inv: Pick<InvoiceDetail, "id" | "postedAt">): Promise<{ id: string; number: string }[]> {
    if (!inv.postedAt) return [];
    const db = await createServerClient();
    const moves = await db.from("stock_moves").select("item_id,warehouse_id,move_date,created_at")
      .eq("company_id", companyId).eq("source_type", "sales_invoice").eq("source_id", inv.id).eq("move_type", "sale");
    if (moves.error) readFailed("moves of the sale", moves.error);
    const sold = moves.data ?? [];
    if (sold.length === 0) return [];
    const [zone, lines] = await Promise.all([companyZone(db, companyId), db.from("stock_count_lines").select("item_id,counted_at,stock_counts!inner(id,number,warehouse_id,started_at)")
      .eq("company_id", companyId).in("item_id", [...new Set(sold.map((m) => m.item_id))]).not("counted_qty", "is", null)
      .eq("stock_counts.status", "posted").gt("stock_counts.posted_at", inv.postedAt).in("stock_counts.warehouse_id", [...new Set(sold.map((m) => m.warehouse_id))])
      .order("counted_at", { ascending: false })]);
    if (lines.error) readFailed("counts after the sale", lines.error);
    return countsThatSaw(sold, lines.data ?? [], zone).slice(0, 3);
  },
  /** A token bound to one sales invoice (TRD 03 §2.3). A wrong PIN is an ok answer {ok:false, code:'INVALID_APPROVER', locked_until?}. */
  approvalRequest: (companyId: string, approverMemberId: string, pin: string, permission: string, context: Json) =>
    call((db) => db.rpc("approval_request_v2", { p_company_id: companyId, p_approver_member_id: approverMemberId, p_pin: pin, p_permission: permission, p_context: context })),
  shareLink: (companyId: string, docType: ShareDocType, docId: string) =>
    call((db) => db.rpc("share_link_create", { p_company_id: companyId, p_doc_type: docType, p_doc_id: docId })),
  /** share_link_revoke: every live link of the document stops working ({revoked: n}); the next send makes a new one (nav N4b item 9) */
  revokeShareLinks: (companyId: string, docType: ShareDocType, docId: string) =>
    call((db) => db.rpc("share_link_revoke", { p_company_id: companyId, p_doc_type: docType, p_doc_id: docId })),

  /** Stores a Bankak receipt image under the company's folder; the storage policy checks the permission. Returns the path. */
  async uploadPaymentAttachment(companyId: string, file: File): Promise<ActionResult<{ path: string }>> {
    const db = await createServerClient();
    const ext = file.type === "application/pdf" ? "pdf" : file.type === "image/png" ? "png" : file.type === "image/webp" ? "webp" : "jpg";
    const path = `${companyId}/${crypto.randomUUID()}.${ext}`;
    const { error } = await db.storage.from(PAYMENT_BUCKET).upload(path, file, { contentType: file.type, upsert: false });
    if (error) {
      console.error("upload failed", { what: "payment attachment" });
      return fail("INSUFFICIENT_PERMISSION");
    }
    return ok({ path });
  },

  /**
   * The stored path of a payment's or a receipt's image, read with the user's client: RLS (document_payments_select / vouchers_select) decides, so a row
   * of another branch is simply absent. null = no row or no image. A failed read is UNKNOWN (never thrown: the viewer shows a sentence).
   */
  async attachmentPath(companyId: string, ref: AttachmentRef): Promise<ActionResult<string | null>> {
    const db = await createServerClient();
    const { data, error } = ref.kind === "payment"
      ? await db.from("document_payments").select("attachment_path").eq("company_id", companyId).eq("document_type", "sales_invoice")
          .eq("document_id", ref.documentId).eq("line_no", ref.lineNo).maybeSingle()
      : await db.from("vouchers").select("attachment_path").eq("company_id", companyId).eq("id", ref.voucherId).eq("type", "receipt").maybeSingle();
    if (error) {
      console.error("read failed", { what: "attachment path", code: error.code });
      return fail("UNKNOWN");
    }
    return ok(data?.attachment_path ?? null);
  },

  /** A 60-second link to the image, signed with the user's session (the bucket's select policy applies: only an image a readable document names). */
  async signAttachment(path: string): Promise<ActionResult<{ url: string }>> {
    const db = await createServerClient();
    const { data, error } = await db.storage.from(PAYMENT_BUCKET).createSignedUrl(path, 60);
    if (error || !data?.signedUrl) {
      const why = error ? signFailure(error as { message?: string; status?: number | string; statusCode?: number | string }) : "failed";
      if (why === "failed") console.error("sign failed", { what: "payment attachment" });
      return fail(why === "not_found" ? "NOT_FOUND" : "UNKNOWN");
    }
    return ok({ url: data.signedUrl });
  },

  // ------------------------------------------------------------ reads (RLS decides what is visible)
  async customers(companyId: string): Promise<CustomerRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("customers")
      .select("id,code,name,name_en,phone,phone2,whatsapp,currency,is_cash_customer,price_list_id")
      .eq("company_id", companyId).eq("is_active", true).order("is_cash_customer", { ascending: false }).order("name").limit(2000);
    if (error) readFailed("customers", error);
    return (data ?? []).map((c) => ({ id: c.id, code: c.code, name: c.name, nameEn: c.name_en, phone: c.phone, phone2: c.phone2, whatsapp: c.whatsapp, currency: c.currency as CustomerRow["currency"],
      isCash: c.is_cash_customer, priceListId: c.price_list_id }));
  },

  /** T009: the numbers and the English name of these customers, stopped ones too, whatever their count: what a list of debtors is searched by. */
  async customerNumbers(companyId: string, ids: string[]): Promise<Map<string, Pick<CustomerRow, "phone" | "phone2" | "whatsapp" | "nameEn">>> {
    if (ids.length === 0) return new Map();
    const db = await createServerClient();
    const parts = await Promise.all(Array.from({ length: Math.ceil(ids.length / 200) }, (_, i) =>
      db.from("customers").select("id,name_en,phone,phone2,whatsapp").eq("company_id", companyId).in("id", ids.slice(i * 200, (i + 1) * 200))));
    const out = new Map<string, Pick<CustomerRow, "phone" | "phone2" | "whatsapp" | "nameEn">>();
    for (const { data, error } of parts) {
      if (error) readFailed("customer numbers", error);
      for (const c of data ?? []) out.set(c.id, { phone: c.phone, phone2: c.phone2, whatsapp: c.whatsapp, nameEn: c.name_en });
    }
    return out;
  },

  // ------------------------------------------------------------ customers screen (nav round N1)
  /** customer_upsert: {id, code, created}. */
  upsertCustomer: (companyId: string, payload: Json) =>
    call((db) => db.rpc("customer_upsert", { p_company_id: companyId, p_customer: payload })),
  /** customer_deactivate: {id, is_active:false}. */
  deactivateCustomer: (companyId: string, customerId: string) =>
    call((db) => db.rpc("customer_deactivate", { p_company_id: companyId, p_customer_id: customerId })),

  /**
   * The customers screen's list, read under RLS (a member sees the customers open to his branches): search by name, code or phone,
   * active / stopped / all, and, when the shell has a current branch, only the customers open to it (all branches or a row for it).
   * The cash customer first, then by name; at most `limit` rows (more = `more`).
   */
  async customerList(companyId: string, opts: CustomerListFilters & { limit?: number } = {}): Promise<{ rows: CustomerListRow[]; more: boolean }> {
    const db = await createServerClient();
    const limit = opts.limit ?? 300;
    const { data, error } = await customerListQuery(db, companyId, opts).order("id").limit(limit + 1);
    if (error) readFailed("customers", error);
    const rows = (data ?? []).map(customerListRow);
    return { rows: rows.slice(0, limit), more: rows.length > limit };
  },

  /**
   * The customers screen's list, ALL of it (the Excel export, T007 Task 15): the same query, filters, order and branch rule as customerList,
   * read in pages of 1000 (PostgREST's max_rows) up to CUSTOMERS_EXPORT_CAP rows. `cut` = there were more: a partial file is never silent.
   */
  async customerListAll(companyId: string, opts: CustomerListFilters = {}): Promise<{ rows: CustomerListRow[]; cut: boolean }> {
    const db = await createServerClient();
    const out: CustomerListRow[] = [];
    let read = 0;
    for (let from = 0; from <= CUSTOMERS_EXPORT_CAP; from += 1000) {
      const { data, error } = await customerListQuery(db, companyId, opts).order("id").range(from, from + 999);
      if (error) readFailed("customers", error);
      const page = data ?? [];
      read += page.length;
      out.push(...page.map(customerListRow));
      if (page.length < 1000) break;
    }
    return { rows: out.slice(0, CUSTOMERS_EXPORT_CAP), cut: read > CUSTOMERS_EXPORT_CAP };
  },

  /**
   * One customer for the edit form (RLS: null when the reader may not see it). M5: the type and the legal data the table gives every reader;
   * NOT national_id (no column privilege: customerNationalId reads it).
   */
  async customerDetail(companyId: string, id: string): Promise<CustomerDetail | null> {
    const db = await createServerClient();
    const { data: c, error } = await db.from("customers")
      .select("id,code,name,phone,address,currency,is_cash_customer,price_list_id,is_active,credit_limit,payment_terms_days,all_branches,notes,customer_type,tax_number,commercial_registration,contact_name,email,city,category_id,phone2,whatsapp,name_en,customer_branches(branch_id)")
      .eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("customer", error);
    if (!c) return null;
    return { id: c.id, code: c.code, name: c.name, phone: c.phone, address: c.address, currency: c.currency as CustomerRow["currency"],
      isCash: c.is_cash_customer, priceListId: c.price_list_id, isActive: c.is_active, creditLimit: c.credit_limit === null ? null : String(c.credit_limit),
      paymentTermsDays: c.payment_terms_days, allBranches: c.all_branches, notes: c.notes,
      branchIds: ((c.customer_branches ?? []) as { branch_id: string }[]).map((b) => b.branch_id),
      customerType: customerTypeOf(c.customer_type), taxNumber: c.tax_number, commercialRegistration: c.commercial_registration,
      contactName: c.contact_name, email: c.email, city: c.city, categoryId: c.category_id, phone2: c.phone2, whatsapp: c.whatsapp, nameEn: c.name_en };
  },

  /**
   * M5, T009: a customer's national ID and passport number (customer_national_id: sales.customers.manage and the customer visible to the reader). null = none recorded,
   * or the reader may not read it (NOT_FOUND / INSUFFICIENT_PERMISSION); any other failure throws like the other reads.
   */
  async customerIdNumbers(companyId: string, id: string): Promise<{ nationalId: string | null; passportNo: string | null }> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("customer_national_id", { p_company_id: companyId, p_customer_id: id });
    if (error) {
      const code = toActionError({ ...error, status }).code;
      if (code === "NOT_FOUND" || code === "INSUFFICIENT_PERMISSION") return { nationalId: null, passportNo: null };
      readFailed("customer national id", error);
    }
    const v = data as { national_id?: unknown; passport_no?: unknown } | null;
    const text = (x: unknown) => (typeof x === "string" ? x : null);
    return { nationalId: text(v?.national_id), passportNo: text(v?.passport_no) };
  },

  /** T009: the cities written so far on the customers the reader sees, each once, the latest customers' first (suggestions, not a list to choose from). */
  async customerCities(companyId: string): Promise<string[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("customers").select("city").eq("company_id", companyId).not("city", "is", null).order("updated_at", { ascending: false }).limit(1000);
    if (error) readFailed("customer cities", error);
    return [...new Set((data ?? []).map((c) => c.city as string))].sort((a, b) => a.localeCompare(b, "ar"));
  },

  /** M5: the type a new customer starts with, from the company's activity (companies is readable by every member). */
  async customerTypeDefault(companyId: string): Promise<CustomerType> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("activity_type").eq("id", companyId).maybeSingle();
    if (error) readFailed("company activity", error);
    return defaultCustomerType(data?.activity_type);
  },

  /** M5: the code and name of the customers a duplicate warning names, read under RLS (a customer the reader cannot see is simply absent). */
  async customerRefs(companyId: string, ids: string[]): Promise<{ id: string; code: string; name: string }[]> {
    if (ids.length === 0) return [];
    const db = await createServerClient();
    const { data, error } = await db.from("customers").select("id,code,name").eq("company_id", companyId).in("id", ids.slice(0, 10));
    if (error) readFailed("customer refs", error);
    return (data ?? []).map((c) => ({ id: c.id, code: c.code, name: c.name }));
  },

  // ------------------------------------------------------------ customer opening balance (nav round N4 item 1)
  /** customer_opening_set: {id, status, entry_date, currency, amount, lines…}. */
  openingSet: (companyId: string, payload: Json) =>
    call((db) => db.rpc("customer_opening_set", { p_company_id: companyId, p_opening: payload })),
  /** customer_opening_undo (owner): {id, status:'undone', undo_entry_id}. */
  openingUndo: (companyId: string, openingId: string, reason: string) =>
    call((db) => db.rpc("customer_opening_undo", { p_company_id: companyId, p_opening_id: openingId, p_reason: reason })),
  /** The customer's live opening with its lines (RLS: accounting.opening or sales.customers.view at its branch); null = none or not readable. */
  async customerOpening(companyId: string, customerId: string): Promise<CustomerOpening | null> {
    const db = await createServerClient();
    const { data: o, error } = await db.from("customer_openings").select("id,branch_id,entry_date,currency,amount")
      .eq("company_id", companyId).eq("customer_id", customerId).eq("status", "posted").maybeSingle();
    if (error) readFailed("customer opening", error);
    if (!o) return null;
    const lines = await db.from("customer_opening_lines").select("line_no,amount,due_date,reference").eq("company_id", companyId).eq("opening_id", o.id).order("line_no");
    if (lines.error) readFailed("customer opening lines", lines.error);
    return { id: o.id, branchId: o.branch_id, entryDate: o.entry_date, currency: o.currency as CustomerOpening["currency"], amount: String(o.amount),
      lines: (lines.data ?? []).map((l) => ({ lineNo: l.line_no, amount: String(l.amount), dueDate: l.due_date, reference: l.reference })) };
  },

  /** The price lists a customer may be given (name for the select). */
  async priceListOptions(companyId: string): Promise<{ id: string; name: string; isDefault: boolean; isActive: boolean }[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("price_lists").select("id,name_ar,is_default,is_active").eq("company_id", companyId).order("name_ar");
    if (error) readFailed("price lists", error);
    return (data ?? []).map((l) => ({ id: l.id, name: l.name_ar, isDefault: l.is_default, isActive: l.is_active }));
  },

  async customer(companyId: string, id: string): Promise<CustomerRow | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("customers")
      .select("id,code,name,name_en,phone,whatsapp,currency,is_cash_customer,price_list_id").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("customer", error);
    return data ? { id: data.id, code: data.code, name: data.name, nameEn: data.name_en, phone: data.phone, whatsapp: data.whatsapp, currency: data.currency as CustomerRow["currency"],
      isCash: data.is_cash_customer, priceListId: data.price_list_id } : null;
  },

  async warehouses(companyId: string): Promise<WarehouseRef[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("warehouses").select("id,code,name_ar,branch_id,is_active,kind,is_default_sales")
      .eq("company_id", companyId).eq("is_active", true).order("code");
    if (error) readFailed("warehouses", error);
    return (data ?? []).filter((w) => w.kind !== "transit" && w.branch_id)
      .map((w) => ({ id: w.id, code: w.code, name: w.name_ar, branchId: w.branch_id as string, ...(w.is_default_sales ? { isDefaultSales: true } : {}) }));
  },

  /**
   * The USD rate a sale of TODAY is posted at (private.current_rate at the post instant: the latest rate in force now, the same order as the
   * server), or null when the company has none. Readable by every member (RLS).
   */
  async usdRate(companyId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("exchange_rates").select("rate")
      .eq("company_id", companyId).eq("currency", "USD").lte("effective_at", new Date().toISOString())
      .order("effective_at", { ascending: false }).order("created_at", { ascending: false }).order("id", { ascending: false }).limit(1).maybeSingle();
    if (error) readFailed("exchange rate", error);
    return data ? String(data.rate) : null;
  },

  /** companies.settings.price_rounding_step when it is a JSON number (the server ignores any other shape); null = to the cent. */
  async priceStep(companyId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("settings").eq("id", companyId).maybeSingle();
    if (error) readFailed("company settings", error);
    const v = (data?.settings as { price_rounding_step?: unknown } | null)?.price_rounding_step;
    return typeof v === "number" ? String(v) : null;
  },

  /** The company's own WhatsApp texts (settings.whatsapp_template, migration 20270113000004); {} when none is set. */
  async whatsappTemplates(companyId: string): Promise<Partial<Record<"invoice" | "sales_return" | "customer_receipt" | "statement" | "reminder", string>>> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("settings").eq("id", companyId).maybeSingle();
    if (error) readFailed("company settings", error);
    const v = (data?.settings as { whatsapp_template?: unknown } | null)?.whatsapp_template;
    if (!v || typeof v !== "object" || Array.isArray(v)) return {};
    return Object.fromEntries(Object.entries(v as Record<string, unknown>).filter(([, x]) => typeof x === "string")) as Record<string, string>;
  },

  /** Who posted an invoice and its status (a draft another user posted or cancelled meanwhile is not this user's success, R1-I-1). */
  async invoiceState(companyId: string, id: string): Promise<{ status: string; number: string | null; postedBy: string | null } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("sales_invoices").select("status,number,posted_by").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("invoice state", error);
    return data ? { status: data.status, number: data.number, postedBy: data.posted_by } : null;
  },

  /** What a posted invoice holds, to compare with the sale a form sends again under its draft id (T007c round 5). */
  async postedSale(companyId: string, id: string): Promise<PostedSale | null> {
    const db = await createServerClient();
    const [inv, lines, pays] = await Promise.all([
      db.from("sales_invoices").select("warehouse_id,customer_id,currency,invoice_discount,total,notes,customer_po_number,delivery_mode").eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_invoice_lines").select("item_id,item_unit_id,qty,unit_price,warehouse_id").eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("document_payments").select("method,currency,amount,cash_account_id,reference").eq("company_id", companyId).eq("document_type", "sales_invoice").eq("document_id", id).order("line_no"),
    ]);
    if (inv.error) readFailed("posted sale", inv.error);
    if (lines.error) readFailed("posted sale lines", lines.error);
    if (pays.error) readFailed("posted sale payments", pays.error);
    const i = inv.data;
    return i && {
      warehouseId: i.warehouse_id, customerId: i.customer_id, currency: i.currency, discount: String(i.invoice_discount), total: String(i.total), notes: i.notes, customerPoNumber: i.customer_po_number, deliveryMode: i.delivery_mode,
      lines: (lines.data ?? []).map((l) => ({ itemId: l.item_id, itemUnitId: l.item_unit_id, qty: String(l.qty), unitPrice: String(l.unit_price), warehouseId: l.warehouse_id })),
      payments: (pays.data ?? []).map((p) => ({ method: p.method, currency: p.currency, amount: String(p.amount), cashAccountId: p.cash_account_id, reference: p.reference })),
    };
  },

  /** A draft invoice to continue in the form (I-2): its header, lines (with what the form shows of each item) and its draft payments. */
  async draft(companyId: string, id: string): Promise<SaleDraft | null> {
    const db = await createServerClient();
    const [inv, lines] = await Promise.all([
      db.from("sales_invoices").select("id,status,warehouse_id,customer_id,invoice_discount,notes,customer_po_number,draft_payments,created_by,updated_at,delivery_mode")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_invoice_lines").select("line_no,item_id,item_unit_id,qty,unit_price,tax_id,warehouse_id,factor,items(code,name_ar,kind),item_units(units(name_ar))")
        .eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
    ]);
    if (inv.error) readFailed("draft", inv.error);
    if (lines.error) readFailed("draft lines", lines.error);
    const d = inv.data;
    if (!d || d.status !== "draft") return null;
    const pays = Array.isArray(d.draft_payments) ? (d.draft_payments as Record<string, unknown>[]) : [];
    return {
      id: d.id, updatedAt: d.updated_at, createdBy: d.created_by, warehouseId: d.warehouse_id, customerId: d.customer_id, discount: String(d.invoice_discount ?? 0), notes: d.notes ?? "", customerPoNumber: d.customer_po_number ?? "", deliveryMode: d.delivery_mode === "later" ? "later" : "immediate",
      lines: (lines.data ?? []).map((l) => {
        const item = l.items as { code: string; name_ar: string; kind: string } | null;
        const unit = (l.item_units as { units: { name_ar: string } | null } | null)?.units;
        return { itemId: l.item_id, itemUnitId: l.item_unit_id, qty: String(l.qty), price: String(l.unit_price), taxId: l.tax_id,
          code: item?.code ?? "", name: item?.name_ar ?? "", unitName: unit?.name_ar ?? "", warehouseId: l.warehouse_id, factor: String(l.factor), ...(item?.kind === "service" ? { service: true } : {}) };
      }),
      payments: pays.filter((p) => typeof p.method === "string").map((p) => ({
        method: p.method as PaymentMethod, amount: String(p.amount ?? ""), cashAccountId: typeof p.cash_account_id === "string" ? p.cash_account_id : "",
        reference: typeof p.reference === "string" ? p.reference : "", attachmentPath: typeof p.attachment_path === "string" ? p.attachment_path : null,
      })),
    };
  },

  /** The company's taxes as the sale form computes them (the line's tax is the item's, S22). Readable by every member. */
  async taxes(companyId: string): Promise<SaleTax[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("taxes").select("id,rate,is_inclusive,is_active").eq("company_id", companyId);
    if (error) readFailed("taxes", error);
    return (data ?? []).map((t) => ({ id: t.id, rate: String(t.rate), inclusive: t.is_inclusive, active: t.is_active }));
  },

  /** The price lists, to know which one prices a customer (S21: his own while active, else the default). */
  async priceLists(companyId: string): Promise<SalePriceList[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("price_lists").select("id,is_default,is_active").eq("company_id", companyId);
    if (error) readFailed("price lists", error);
    return (data ?? []).map((l) => ({ id: l.id, isDefault: l.is_default, isActive: l.is_active }));
  },

  /**
   * Who may be asked to approve on `branchId`: active members other than the caller whose role grants `permission` by default and who
   * cover the branch. A hint (company overrides are not readable by every member): the RPC decides.
   */
  async approvers(companyId: string, branchId: string, permission: string): Promise<SaleApprover[]> {
    const db = await createServerClient();
    const me = await salesRepo.currentUserId();
    const roles = await db.from("role_permissions").select("role_code").eq("permission", permission);
    if (roles.error) readFailed("role_permissions", roles.error);
    const codes = (roles.data ?? []).map((r) => r.role_code);
    if (codes.length === 0) return [];
    const [members, links] = await Promise.all([
      db.from("company_members").select("id,user_id,invited_email,role,all_branches").eq("company_id", companyId).eq("status", "active").in("role", codes),
      db.from("member_branches").select("member_id,branch_id").eq("company_id", companyId).eq("branch_id", branchId),
    ]);
    if (members.error) readFailed("company_members", members.error);
    if (links.error) readFailed("member_branches", links.error);
    const covered = new Set((links.data ?? []).map((l) => l.member_id));
    return (members.data ?? []).filter((m) => m.user_id && m.user_id !== me && (m.all_branches || covered.has(m.id)))
      .map((m) => ({ memberId: m.id, email: m.invited_email, role: m.role }));
  },

  async cashBoxes(companyId: string): Promise<CashBoxRef[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("cash_accounts").select("id,name,kind,currency,branch_id")
      .eq("company_id", companyId).eq("is_active", true).order("name");
    if (error) readFailed("cash boxes", error);
    return (data ?? []).map((b) => ({ id: b.id, name: b.name, kind: b.kind as CashBoxRef["kind"], currency: b.currency as CashBoxRef["currency"], branchId: b.branch_id }));
  },

  invoices: async (companyId: string, opts: InvoiceListFilters & { limit?: number } = {}): Promise<InvoiceListRow[]> =>
    invoiceListRows(await createServerClient(), companyId, opts, 0, (opts.limit ?? 100) - 1),

  /** The list whole, for the Excel export: read in pages of 1000 (PostgREST's max_rows) up to SALES_DOCS_EXPORT_CAP; `cut` = there were more. */
  invoicesAll: async (companyId: string, opts: InvoiceListFilters = {}): Promise<{ rows: InvoiceListRow[]; cut: boolean }> => {
    const db = await createServerClient();
    return allPages((from, to) => invoiceListRows(db, companyId, opts, from, to));
  },

  async invoice(companyId: string, id: string): Promise<InvoiceDetail | null> {
    const db = await createServerClient();
    const [inv, lines, pays] = await Promise.all([
      db.from("sales_invoices")
        .select("id,number,invoice_date,due_date,status,branch_id,warehouse_id,customer_id,currency,total,paid_amount,balance_due,origin,notes,customer_po_number,created_by,posted_at,cancel_reason,cancelled_at,cancelled_by,reversal_entry_id,party_snapshot,delivery_mode,customers(name,name_en,phone,whatsapp,is_cash_customer,tax_number,commercial_registration),sales_invoice_deliveries(status,sold_qty,delivered_qty,cancelled_qty),warehouses(id,name_ar,name_en)")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_invoice_lines").select("id,line_no,qty,factor,unit_price,line_total,item_id,items(name_ar,track_batches,kind),warehouses(id,name_ar,name_en)")
        .eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("document_payments").select("line_no,method,currency,amount,reference,attachment_path")
        .eq("company_id", companyId).eq("document_type", "sales_invoice").eq("document_id", id).order("line_no"),
    ]);
    if (inv.error) readFailed("invoice", inv.error);
    if (lines.error) readFailed("invoice lines", lines.error);
    if (pays.error) readFailed("invoice payments", pays.error);
    const i = inv.data;
    if (!i) return null;
    const later = i.delivery_mode === "later";
    // an invoice delivered later was sold from no batch: its notes took them
    const [open, sold, delivered, me, zone, canceller] = await Promise.all([openAmounts(db, companyId, [i.id]), later ? null : lineBatches(db, companyId, i.id),
      later && i.status !== "draft" ? lineDeliveries(db, companyId, i.id) : null, salesRepo.currentUserId(),
      i.cancelled_at ? companyZone(db, companyId) : null, i.cancelled_by ? memberOf(db, companyId, i.cancelled_by) : null]);
    const batches = sold ?? delivered?.batches;
    type Wh = { id: string; name_ar: string; name_en: string | null } | null;
    const place = (l: Wh, kind: string | undefined) => { const w = l ?? (i.warehouses as Wh); return w && kind !== "service" ? { id: w.id, nameAr: w.name_ar, nameEn: w.name_en } : null; };
    const o = open.get(i.id);
    const cust = i.customers as { name: string; name_en: string | null; phone: string | null; whatsapp: string | null; is_cash_customer: boolean; tax_number: string | null; commercial_registration: string | null } | null;
    return {
      id: i.id, number: i.number, date: i.invoice_date, dueDate: i.due_date, status: i.status as InvoiceDetail["status"], branchId: i.branch_id,
      customerId: i.customer_id, ...docCustomer(i.party_snapshot, cust), ...sendsTo(cust), customerIsCash: cust?.is_cash_customer ?? false, currency: i.currency as InvoiceDetail["currency"],
      warehouseId: i.warehouse_id, total: String(i.total), paidAmount: String(i.paid_amount), balanceDue: String(i.balance_due),
      allocated: o?.allocated ?? null, openAmount: o?.open ?? null, origin: i.origin as InvoiceDetail["origin"], notes: i.notes, customerPoNumber: i.customer_po_number, mine: me !== null && i.created_by === me,
      deliveryMode: later ? "later" : "immediate", delivery: deliveryState(i.sales_invoice_deliveries), postedAt: i.posted_at,
      cancelled: i.status !== "cancelled" ? null : { reason: i.cancel_reason, by: canceller, reversalId: i.reversal_entry_id,
        at: i.cancelled_at && zone ? minuteIn(i.cancelled_at, zone) : null },
      lines: (lines.data ?? []).map((l) => ({ id: l.id, lineNo: l.line_no, itemName: (l.items as { name_ar: string } | null)?.name_ar ?? "",
        qty: String(l.qty), unitPrice: String(l.unit_price), lineTotal: String(l.line_total), factor: String(l.factor),
        batches: batches?.get(l.id) ?? [], warehouse: place(l.warehouses as Wh, (l.items as { kind?: string } | null)?.kind),
        ...((d) => (d ? { delivery: { delivered: inLineUnit(d.delivered, String(l.factor)), cancelled: inLineUnit(d.cancelled, String(l.factor)), remaining: inLineUnit(d.remaining, String(l.factor)) } } : {}))(delivered?.lines.get(l.id)) })),
      payments: (pays.data ?? []).map((p) => ({ lineNo: p.line_no, method: p.method as PaymentMethod, currency: p.currency as InvoiceDetail["currency"], amount: String(p.amount),
        reference: p.reference, hasAttachment: !!p.attachment_path })),
    };
  },

  // ------------------------------------------------------------ quotes (T004 follow-ups Task 9)
  /** sales_quote_save (migration 20270112000002): a create (no id) or a replace (id); {id, status, valid_until} alone changes the status or the date. */
  saveQuote: (companyId: string, payload: Json) =>
    call((db) => db.rpc("sales_quote_save", { p_company_id: companyId, p_quote: payload })),
  /** sales_quote_to_invoice: a DRAFT invoice in the branch's default sales warehouse; the quote becomes converted. Returns the invoice id. */
  quoteToInvoice: (companyId: string, quoteId: string) =>
    call((db) => db.rpc("sales_quote_to_invoice", { p_company_id: companyId, p_quote_id: quoteId })),

  /** Today in the COMPANY's zone (Review Focus 1): what a quote's validity is judged against, as sales_quote_to_invoice judges it. */
  async companyToday(companyId: string): Promise<string> {
    const db = await createServerClient();
    return todayIso(await companyZone(db, companyId));
  },

  /**
   * The quotes list under RLS (sales_quotes_select: the member's branches), newest first: quote_date desc, number desc (number is unique in
   * the company, so the order is total), at most 100. `before` = the keyset of the last row shown ("<quote_date>|<number>"): the rows after it.
   * `expired` = valid_until before the company's today, for a quote that can still be converted.
   * Of a search: one row more than the page shows, so that it can say there are more.
   */
  async quotes(companyId: string, f: QuoteListFilters & { before?: string | null } = {}): Promise<QuoteRow[]> {
    const [db, today] = await Promise.all([createServerClient(), salesRepo.companyToday(companyId)]);
    return (await quoteListRows(db, companyId, f, 0, documentTerms(f.q) ? 100 : 99)).map((r) => quoteRow(r, today));
  },

  /** The quotes list whole, for the Excel export, as invoicesAll. */
  async quotesAll(companyId: string, f: QuoteListFilters = {}): Promise<{ rows: QuoteRow[]; cut: boolean }> {
    const [db, today] = await Promise.all([createServerClient(), salesRepo.companyToday(companyId)]);
    const { rows, cut } = await allPages((from, to) => quoteListRows(db, companyId, f, from, to));
    return { rows: rows.map((r) => quoteRow(r, today)), cut };
  },

  /** One quote with its lines, and the invoice it became when the reader may see it (sales_invoices.quote_id). null = absent or not readable. */
  async quote(companyId: string, id: string): Promise<QuoteDetail | null> {
    const db = await createServerClient();
    const [head, lines, inv, today] = await Promise.all([
      db.from("sales_quotes")
        .select("id,number,quote_date,valid_until,status,branch_id,customer_id,currency,total,subtotal,discount_total,tax_total,invoice_discount,price_list_id,notes,customer_po_number,created_by,party_snapshot,customers(name,name_en,phone,whatsapp,is_cash_customer,is_active,tax_number,commercial_registration)")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_quote_lines").select("line_no,item_id,item_unit_id,qty,unit_price,list_price,tax_id,line_total,warehouse_id,items(code,name_ar),item_units(units(name_ar))")
        .eq("company_id", companyId).eq("quote_id", id).order("line_no"),
      db.from("sales_invoices").select("id,number,status").eq("company_id", companyId).eq("quote_id", id).maybeSingle(),
      salesRepo.companyToday(companyId),
    ]);
    if (head.error) readFailed("quote", head.error);
    if (lines.error) readFailed("quote lines", lines.error);
    if (inv.error) readFailed("quote invoice", inv.error);
    const q = head.data;
    if (!q) return null;
    const cust = q.customers as { name: string; name_en: string | null; phone: string | null; whatsapp: string | null; is_cash_customer: boolean; is_active: boolean; tax_number: string | null; commercial_registration: string | null } | null;
    return {
      ...quoteRow(q, today), ...docCustomer(q.party_snapshot, cust), branchId: q.branch_id, ...sendsTo(cust), customerIsCash: cust?.is_cash_customer ?? false,
      customerActive: cust?.is_active ?? true, priceListId: q.price_list_id, discount: String(q.invoice_discount), subtotal: String(q.subtotal), discountTotal: String(q.discount_total),
      taxTotal: String(q.tax_total), notes: q.notes, createdBy: q.created_by,
      lines: (lines.data ?? []).map((l) => {
        const item = l.items as { code: string; name_ar: string } | null;
        const unit = (l.item_units as { units: { name_ar: string } | null } | null)?.units;
        return { lineNo: l.line_no, itemId: l.item_id, itemUnitId: l.item_unit_id, code: item?.code ?? "", name: item?.name_ar ?? "", unitName: unit?.name_ar ?? "",
          qty: String(l.qty), price: String(l.unit_price), listPrice: l.list_price === null ? null : String(l.list_price), taxId: l.tax_id, lineTotal: String(l.line_total), warehouseId: l.warehouse_id };
      }),
      invoice: inv.data ? { id: inv.data.id, number: inv.data.number, status: inv.data.status as "draft" | "posted" | "cancelled" } : null,
    };
  },

  // ------------------------------------------------------------ return and receipt documents (nav round N4 item 3)
  /** Posted and cancelled returns, newest first (RLS: sales_returns_select). */
  async returns(companyId: string, opts: { customerId?: string; branchId?: string | null; limit?: number } = {}): Promise<ReturnListRow[]> {
    const db = await createServerClient();
    let q = db.from("sales_returns").select("id,number,return_date,status,customer_id,currency,total,original_invoice_id,undelivered,customers(name)").eq("company_id", companyId);
    if (opts.customerId) q = q.eq("customer_id", opts.customerId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    const { data, error } = await q.order("return_date", { ascending: false }).order("created_at", { ascending: false }).limit(opts.limit ?? 100);
    if (error) readFailed("returns", error);
    const invIds = [...new Set((data ?? []).map((r) => r.original_invoice_id).filter((x): x is string => !!x))];
    const numbers = await invoiceNumbers(db, companyId, invIds);
    return (data ?? []).map((r) => ({ id: r.id, number: r.number, date: r.return_date, status: r.status as ReturnListRow["status"], customerId: r.customer_id,
      customerName: (r.customers as { name: string } | null)?.name ?? "", currency: r.currency as ReturnListRow["currency"], total: String(r.total),
      invoiceId: r.original_invoice_id, invoiceNumber: r.original_invoice_id ? numbers.get(r.original_invoice_id) ?? null : null, undelivered: r.undelivered }));
  },

  async returnDoc(companyId: string, id: string): Promise<ReturnDetail | null> {
    const db = await createServerClient();
    const [ret, lines, pays] = await Promise.all([
      db.from("sales_returns").select("id,number,return_date,status,customer_id,currency,total,subtotal,discount_total,tax_total,cash_refund,balance_credit,notes,original_invoice_id,undelivered,party_snapshot,customers(name,name_en,phone,whatsapp,is_cash_customer,tax_number,commercial_registration)")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_return_lines").select("line_no,qty,unit_price,line_total,items(name_ar)").eq("company_id", companyId).eq("return_id", id).order("line_no"),
      db.from("document_payments").select("line_no,method,currency,amount").eq("company_id", companyId).eq("document_type", "sales_return").eq("document_id", id).order("line_no"),
    ]);
    if (ret.error) readFailed("return", ret.error);
    if (lines.error) readFailed("return lines", lines.error);
    if (pays.error) readFailed("return refunds", pays.error);
    const r = ret.data;
    if (!r) return null;
    const numbers = await invoiceNumbers(db, companyId, r.original_invoice_id ? [r.original_invoice_id] : []);
    const cust = r.customers as { name: string; name_en: string | null; phone: string | null; whatsapp: string | null; is_cash_customer: boolean; tax_number: string | null; commercial_registration: string | null } | null;
    return { id: r.id, number: r.number, date: r.return_date, status: r.status as ReturnDetail["status"], customerId: r.customer_id, ...docCustomer(r.party_snapshot, cust),
      ...sendsTo(cust), customerIsCash: cust?.is_cash_customer ?? false, currency: r.currency as ReturnDetail["currency"], total: String(r.total),
      subtotal: String(r.subtotal), discountTotal: String(r.discount_total), taxTotal: String(r.tax_total), cashRefund: String(r.cash_refund), balanceCredit: String(r.balance_credit),
      notes: r.notes, undelivered: r.undelivered, invoiceId: r.original_invoice_id, invoiceNumber: r.original_invoice_id ? numbers.get(r.original_invoice_id) ?? null : null,
      lines: (lines.data ?? []).map((l) => ({ lineNo: l.line_no, itemName: (l.items as { name_ar: string } | null)?.name_ar ?? "", qty: String(l.qty), unitPrice: String(l.unit_price), lineTotal: String(l.line_total) })),
      refunds: (pays.data ?? []).map((p) => ({ method: p.method as PaymentMethod, currency: p.currency as ReturnDetail["currency"], amount: String(p.amount) })) };
  },

  /** Customer receipts (receipt vouchers with a customer party), newest first (RLS: vouchers_select). A receipt is of its cash box's branch, whatever invoices it settles. */
  async receipts(companyId: string, opts: { customerId?: string; branchId?: string | null; limit?: number } = {}): Promise<ReceiptListRow[]> {
    const db = await createServerClient();
    let q = db.from("vouchers").select("id,number,voucher_date,status,party_id,currency,amount,cash_account_id")
      .eq("company_id", companyId).eq("type", "receipt").eq("party_type", "customer").in("status", ["posted", "cancelled"]);
    if (opts.customerId) q = q.eq("party_id", opts.customerId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    const { data, error } = await q.order("voucher_date", { ascending: false }).order("posted_at", { ascending: false, nullsFirst: false }).limit(opts.limit ?? 100);
    if (error) readFailed("receipts", error);
    const rows = data ?? [];
    const [names, boxes] = await Promise.all([
      customerNames(db, companyId, [...new Set(rows.map((r) => r.party_id).filter((x): x is string => !!x))]),
      boxNames(db, companyId, [...new Set(rows.map((r) => r.cash_account_id))]),
    ]);
    return rows.map((r) => ({ id: r.id, number: r.number, date: r.voucher_date, status: r.status as ReceiptListRow["status"], customerId: r.party_id ?? "",
      customerName: names.get(r.party_id ?? "")?.name ?? "", currency: r.currency as ReceiptListRow["currency"], amount: String(r.amount), boxName: boxes.get(r.cash_account_id) ?? "" }));
  },

  async receipt(companyId: string, id: string): Promise<ReceiptDetail | null> {
    const db = await createServerClient();
    const [v, al] = await Promise.all([
      db.from("vouchers").select("id,number,voucher_date,status,type,party_type,party_id,currency,amount,exchange_rate,cash_account_id,reference,notes,cancel_reason,attachment_path,party_snapshot")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("voucher_allocations").select("document_type,document_id,currency,amount,rate_pay").eq("company_id", companyId).eq("voucher_id", id),
    ]);
    if (v.error) readFailed("receipt", v.error);
    if (al.error) readFailed("receipt allocations", al.error);
    const r = v.data;
    if (!r || r.type !== "receipt" || r.party_type !== "customer" || !r.party_id || (r.status !== "posted" && r.status !== "cancelled")) return null;
    const allocs = al.data ?? [];
    const invIds = allocs.filter((a) => a.document_type === "sales_invoice").map((a) => a.document_id);
    const debitIds = allocs.filter((a) => a.document_type === "customer_debit").map((a) => a.document_id);
    const [names, boxes, numbers, debits] = await Promise.all([
      customerNames(db, companyId, [r.party_id]), boxNames(db, companyId, [r.cash_account_id]), invoiceNumbers(db, companyId, invIds), debitDetails(db, companyId, debitIds),
    ]);
    const cust = names.get(r.party_id);
    return { id: r.id, number: r.number, date: r.voucher_date, status: r.status as ReceiptDetail["status"], customerId: r.party_id, ...docCustomer(r.party_snapshot, cust),
      ...sendsTo(cust), currency: r.currency as ReceiptDetail["currency"], amount: String(r.amount), boxName: boxes.get(r.cash_account_id) ?? "",
      reference: r.reference, hasAttachment: !!r.attachment_path, notes: r.notes, exchangeRate: r.exchange_rate === null ? null : String(r.exchange_rate), cancelReason: r.cancel_reason,
      invoices: allocs.filter((a) => a.document_type === "sales_invoice").map((a) => ({ invoiceId: a.document_id, number: numbers.get(a.document_id) ?? null,
        currency: a.currency as ReceiptDetail["currency"], amount: String(a.amount), ratePay: String(a.rate_pay) })),
      debits: allocs.filter((a) => a.document_type === "customer_debit").map((a) => {
        const d = debits.get(a.document_id);
        return { debitId: a.document_id, sourceType: d?.sourceType ?? null, date: d?.date ?? null, entryNumber: d?.entryNumber ?? null, reference: d?.reference ?? null,
          currency: a.currency as ReceiptDetail["currency"], amount: String(a.amount), ratePay: String(a.rate_pay) };
      }) };
  },

  /**
   * The oldest posted invoice of the customer with something still owed on it (a reminder links to it). The open amount is the one client
   * read path, public.sales_invoice_open (balance_due minus the posted receipts' allocations), never the frozen balance_due. A reader who
   * cannot read the allocations gets null open amounts there: no invoice is linked rather than a settled one.
   */
  async oldestOpenInvoice(companyId: string, customerId: string): Promise<{ id: string; number: string } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("sales_invoice_open").select("invoice_id,number")
      .eq("company_id", companyId).eq("customer_id", customerId).eq("status", "posted").gt("open_amount", 0)
      .order("invoice_date").order("number").limit(1);
    if (error) readFailed("open invoice", error);
    const row = data?.[0];
    return row?.number ? { id: row.invoice_id, number: row.number } : null;
  },
};

export type SalesRepo = typeof salesRepo;
