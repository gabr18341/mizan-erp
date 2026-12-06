import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type { CashBoxRef, CustomerRow, InvoiceDetail, InvoiceListRow, PaymentMethod, WarehouseRef } from "@/types/sales";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One sales RPC with the user's session client (RLS and the RPC's own authorization apply). Payload warnings become ActionResult warnings. */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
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

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

const PAYMENT_BUCKET = "payment-attachments";

export const salesRepo = {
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
  postInvoice: (companyId: string, invoiceId: string, approval: Json | null) =>
    call((db) => db.rpc("sales_invoice_post", { p_company_id: companyId, p_invoice_id: invoiceId, p_approval: approval ?? undefined })),
  postReturn: (companyId: string, payload: Json) =>
    call((db) => db.rpc("sales_return_post", { p_company_id: companyId, p_return: payload })),
  postReceipt: (companyId: string, payload: Json) =>
    call((db) => db.rpc("customer_receipt_post", { p_company_id: companyId, p_receipt: payload })),
  shareLink: (companyId: string, docType: "sales_invoice" | "sales_return" | "customer_receipt", docId: string) =>
    call((db) => db.rpc("share_link_create", { p_company_id: companyId, p_doc_type: docType, p_doc_id: docId })),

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

  // ------------------------------------------------------------ reads (RLS decides what is visible)
  async customers(companyId: string): Promise<CustomerRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("customers")
      .select("id,code,name,phone,currency,is_cash_customer,price_list_id")
      .eq("company_id", companyId).eq("is_active", true).order("is_cash_customer", { ascending: false }).order("name").limit(2000);
    if (error) readFailed("customers", error);
    return (data ?? []).map((c) => ({ id: c.id, code: c.code, name: c.name, phone: c.phone, currency: c.currency as CustomerRow["currency"],
      isCash: c.is_cash_customer, priceListId: c.price_list_id }));
  },

  async customer(companyId: string, id: string): Promise<CustomerRow | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("customers")
      .select("id,code,name,phone,currency,is_cash_customer,price_list_id").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("customer", error);
    return data ? { id: data.id, code: data.code, name: data.name, phone: data.phone, currency: data.currency as CustomerRow["currency"],
      isCash: data.is_cash_customer, priceListId: data.price_list_id } : null;
  },

  async warehouses(companyId: string): Promise<WarehouseRef[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("warehouses").select("id,code,name_ar,branch_id,is_active,kind")
      .eq("company_id", companyId).eq("is_active", true).order("code");
    if (error) readFailed("warehouses", error);
    return (data ?? []).filter((w) => w.kind !== "transit" && w.branch_id).map((w) => ({ id: w.id, code: w.code, name: w.name_ar, branchId: w.branch_id as string }));
  },

  async cashBoxes(companyId: string): Promise<CashBoxRef[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("cash_accounts").select("id,name,kind,currency,branch_id")
      .eq("company_id", companyId).eq("is_active", true).order("name");
    if (error) readFailed("cash boxes", error);
    return (data ?? []).map((b) => ({ id: b.id, name: b.name, kind: b.kind as CashBoxRef["kind"], currency: b.currency as CashBoxRef["currency"], branchId: b.branch_id }));
  },

  async invoices(companyId: string, opts: { status?: string; customerId?: string; limit?: number } = {}): Promise<InvoiceListRow[]> {
    const db = await createServerClient();
    let q = db.from("sales_invoices")
      .select("id,number,invoice_date,status,customer_id,currency,total,balance_due,origin,posted_at,created_at,customers(name)")
      .eq("company_id", companyId).neq("status", "draft");
    if (opts.status) q = q.eq("status", opts.status);
    if (opts.customerId) q = q.eq("customer_id", opts.customerId);
    const { data, error } = await q.order("posted_at", { ascending: false, nullsFirst: false }).limit(opts.limit ?? 100);
    if (error) readFailed("invoices", error);
    return (data ?? []).map((i) => ({
      id: i.id, number: i.number, date: i.invoice_date, status: i.status as InvoiceListRow["status"], customerId: i.customer_id,
      customerName: (i.customers as { name: string } | null)?.name ?? "", currency: i.currency as InvoiceListRow["currency"],
      total: String(i.total), balanceDue: String(i.balance_due), origin: i.origin as InvoiceListRow["origin"],
    }));
  },

  async invoice(companyId: string, id: string): Promise<InvoiceDetail | null> {
    const db = await createServerClient();
    const [inv, lines, pays] = await Promise.all([
      db.from("sales_invoices")
        .select("id,number,invoice_date,due_date,status,branch_id,customer_id,currency,total,paid_amount,balance_due,origin,notes,customers(name,phone)")
        .eq("company_id", companyId).eq("id", id).maybeSingle(),
      db.from("sales_invoice_lines").select("id,line_no,qty,unit_price,line_total,items(name_ar)")
        .eq("company_id", companyId).eq("invoice_id", id).order("line_no"),
      db.from("document_payments").select("line_no,method,currency,amount,reference,attachment_path")
        .eq("company_id", companyId).eq("document_type", "sales_invoice").eq("document_id", id).order("line_no"),
    ]);
    if (inv.error) readFailed("invoice", inv.error);
    if (lines.error) readFailed("invoice lines", lines.error);
    if (pays.error) readFailed("invoice payments", pays.error);
    const i = inv.data;
    if (!i) return null;
    const cust = i.customers as { name: string; phone: string | null } | null;
    return {
      id: i.id, number: i.number, date: i.invoice_date, dueDate: i.due_date, status: i.status as InvoiceDetail["status"], branchId: i.branch_id,
      customerId: i.customer_id, customerName: cust?.name ?? "", customerPhone: cust?.phone ?? null, currency: i.currency as InvoiceDetail["currency"],
      total: String(i.total), paidAmount: String(i.paid_amount), balanceDue: String(i.balance_due), origin: i.origin as InvoiceDetail["origin"], notes: i.notes,
      lines: (lines.data ?? []).map((l) => ({ id: l.id, lineNo: l.line_no, itemName: (l.items as { name_ar: string } | null)?.name_ar ?? "",
        qty: String(l.qty), unitPrice: String(l.unit_price), lineTotal: String(l.line_total) })),
      payments: (pays.data ?? []).map((p) => ({ method: p.method as PaymentMethod, currency: p.currency as InvoiceDetail["currency"], amount: String(p.amount),
        reference: p.reference, hasAttachment: !!p.attachment_path })),
    };
  },

  /** The oldest posted invoice of the customer with something still owed on it (a reminder links to it). */
  async oldestOpenInvoice(companyId: string, customerId: string): Promise<{ id: string; number: string } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("sales_invoices").select("id,number")
      .eq("company_id", companyId).eq("customer_id", customerId).eq("status", "posted").gt("balance_due", 0)
      .order("invoice_date").order("posted_at").limit(1);
    if (error) readFailed("open invoice", error);
    const row = data?.[0];
    return row?.number ? { id: row.id, number: row.number } : null;
  },
};

export type SalesRepo = typeof salesRepo;
