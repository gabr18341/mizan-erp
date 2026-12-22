import "server-only";
import type { Earlier, Recorded } from "@/lib/actions/recorded";
import { createServerClient } from "./server";

/** The request id's column and the document's number, per table whose RPC keeps a request id. */
const BY_REQUEST = {
  vouchers: ["client_request_id", "number"], journal_entries: ["client_request_id", "number"], sales_returns: ["client_request_id", "number"],
  purchase_returns: ["request_id", "number"], purchase_invoices: ["request_id", "number"], purchase_orders: ["client_request_id", "number"],
  sales_quotes: ["client_request_id", "number"], employee_advances: ["request_id", "number"], stock_openings: ["client_request_id", null],
  customer_openings: ["client_request_id", null], supplier_openings: ["client_request_id", null], stock_vouchers: ["client_request_id", "number"],
  stock_transfers: ["client_request_id", "number"], stock_adjustments: ["client_request_id", "number"], stock_counts: ["client_request_id", "number"],
  import_jobs: ["client_request_id", "file_name"],
} as const;
/** What the form names a record by, and the label it is shown by, per table whose RPC takes no request id. */
const BY_NAME = {
  customers: ["name", "name"], suppliers: ["name", "name"], employees: ["full_name", "full_name"], items: ["code", "code"], units: ["name_ar", "name_ar"],
  item_categories: ["name_ar", "name_ar"], price_lists: ["name_ar", "name_ar"], accounts: ["code", "code"], cash_accounts: ["name", "name"],
  taxes: ["name_ar", "name_ar"], warehouses: ["code", "code"], branches: ["code", "code"], departments: ["name_ar", "name_ar"],
  leave_types: ["name_ar", "name_ar"], stock_voucher_reasons: ["name_ar", "name_ar"], company_members: ["invited_email", "invited_email"],
  payroll_adjustments: ["reason", "reason"], employee_salary: ["effective_from", "effective_from"], employee_components: ["effective_from", "effective_from"],
  item_barcodes: ["item_unit_id", "barcode"],
} as const;
export type RequestTable = keyof typeof BY_REQUEST;
export type NamedTable = keyof typeof BY_NAME;
/** Kept one per day: a save on a day that has one changes that row, so what was changed since is looked for, not what was created. */
const BY_DAY: readonly NamedTable[] = ["employee_salary", "employee_components"];
/** The server that answers is not the one whose clock wrote created_at; no person adds two records of one name in this time. */
const CLOCK_SLACK_MS = 5_000;

type Row = Record<string, string | null>;
type Query = { eq(c: string, v: string): Query; in(c: string, v: string[]): Query; gte(c: string, v: string): Query; order(c: string, o: { ascending: boolean }): Query; limit(n: number): PromiseLike<{ data: Row[] | null; error: { code?: string } | null }> };

async function first(table: string, columns: string[], filter: (q: Query) => Query): Promise<Row | null> {
  const db = await createServerClient();
  const q = db.from(table as "vouchers").select(columns.join(",")) as unknown as Query;
  const { data, error } = await filter(q).limit(1);
  if (error) {
    console.error("read failed", { what: `recorded ${table}`, code: error.code });
    throw new Error(`read failed: recorded ${table}`);
  }
  return data?.[0] ?? null;
}

/** The document a request id made, read with the member's own session (RLS, company scope): null = none, or not his to see. */
export async function recordedUnder(table: RequestTable, companyId: string, requestId: string): Promise<Recorded | null> {
  const [column, label] = BY_REQUEST[table];
  const row = await first(table, ["id", "status", ...(label ? [label] : [])], (q) => q.eq("company_id", companyId).eq(column, requestId));
  return row && { id: row.id!, label: label ? row[label] : null, status: row.status! };
}

/** The record this member created under one of these names since the first of the lost presses; `within`: of one employee, of one payroll line. */
export async function madeSince(table: NamedTable, companyId: string, earlier: Earlier, within?: { column: "employee_id" | "line_id"; id: string }): Promise<Recorded | null> {
  const db = await createServerClient();
  const { data } = await db.auth.getClaims();
  const me = data?.claims.sub;
  if (!me) throw new Error("no session");
  const [column, label] = BY_NAME[table];
  const since = new Date(Date.now() - earlier.agoMs - CLOCK_SLACK_MS).toISOString();
  const did = BY_DAY.includes(table) ? "updated" : "created";
  const row = await first(table, ["id", label], (q) => {
    const mine = q.eq("company_id", companyId).eq(`${did}_by`, me).in(column, earlier.names).gte(`${did}_at`, since);
    return (within ? mine.eq(within.column, within.id) : mine).order(`${did}_at`, { ascending: false });
  });
  return row && { id: row.id!, label: row[label], status: "made" };
}
