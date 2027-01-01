import "server-only";
import type { DraftNow, Earlier, Recorded } from "@/lib/actions/recorded";
import { readFailed } from "./read-failed";
import { createServerClient } from "./server";

/** The request id's column and the document's number, per table whose RPC keeps a request id. */
const BY_REQUEST = {
  vouchers: ["client_request_id", "number"], journal_entries: ["client_request_id", "number"], sales_returns: ["client_request_id", "number"],
  purchase_returns: ["request_id", "number"], purchase_invoices: ["request_id", "number"], purchase_orders: ["client_request_id", "number"],
  sales_quotes: ["client_request_id", "number"], employee_advances: ["request_id", "number"], stock_openings: ["client_request_id", null],
  customer_openings: ["client_request_id", null], supplier_openings: ["client_request_id", null], stock_vouchers: ["client_request_id", "number"],
  stock_transfers: ["client_request_id", "number"], stock_adjustments: ["client_request_id", "number"], stock_counts: ["client_request_id", "number"],
  import_jobs: ["client_request_id", "file_name"], delivery_notes: ["client_request_id", "number"], receipt_notes: ["client_request_id", "number"],
  purchase_claims: ["client_request_id", "number"], purchase_expenses: ["client_request_id", "number"], purchase_claim_settlements: ["client_request_id", null],
} as const;
/** The records that are no documents: what the form names one by, its label, what tells it from another of that name, and what it is of. */
const BY_NAME = {
  customers: ["name", "name", "phone", null], suppliers: ["name", "name", "phone", null], employees: ["full_name", "full_name", "phone", null], items: ["code", "code", "name_ar", null],
  units: ["name_ar", "name_ar", null, null], item_categories: ["name_ar", "name_ar", null, "parent_id"], price_lists: ["name_ar", "name_ar", null, null], accounts: ["code", "code", "name_ar", null],
  cash_accounts: ["name", "name", null, "branch_id"], taxes: ["name_ar", "name_ar", null, null], warehouses: ["code", "code", "name_ar", null], branches: ["code", "code", "name_ar", null],
  departments: ["name_ar", "name_ar", null, null], leave_types: ["name_ar", "name_ar", null, null], stock_voucher_reasons: ["name_ar", "name_ar", null, null], party_categories: ["name_ar", "name_ar", null, null],
  company_members: ["invited_email", "invited_email", null, "role"], payroll_adjustments: ["reason", "reason", "amount", null], employee_salary: ["effective_from", "effective_from", "basic", null],
  employee_components: ["effective_from", "effective_from", null, "component_id"], payroll_runs: ["month", "number", "month", "branch_id"],
} as const;
export type RequestTable = keyof typeof BY_REQUEST;
export type NamedTable = keyof typeof BY_NAME;
/**
 * The first press may have reached the server much faster than this one (`agoMs` is measured in the browser, `created_at` is written on arrival).
 * A record this page made in this time is told apart by `known`, not by the clock.
 */
const SLACK_MS = 10 * 60_000;
/** One value of a PostgREST list: the client quotes a value with a comma or a bracket and leaves a quote or a backslash inside it as it is. */
const quoted = (v: string) => `"${v.replace(/[\\"]/g, "\\$&")}"`;

type Row = Record<string, string | null>;
type Query = { eq(c: string, v: string): Query; filter(c: string, o: "in", v: string): Query; gte(c: string, v: string): Query; order(c: string, o: { ascending: boolean }): Query; limit(n: number): PromiseLike<{ data: Row[] | null; error: { code?: string } | null }> };

async function rows(table: string, columns: string[], filter: (q: Query) => Query, limit = 1): Promise<Row[]> {
  const db = await createServerClient();
  const q = db.from(table as "vouchers").select(columns.join(",")) as unknown as Query;
  const { data, error } = await filter(q).limit(limit);
  if (error) readFailed(`recorded ${table}`, error);
  return data ?? [];
}
async function currentUser(): Promise<string> {
  const { data } = await (await createServerClient()).auth.getClaims();
  if (!data?.claims.sub) throw new Error("no session");
  return data.claims.sub;
}

/** The document a request id made, read with the member's own session (RLS, company scope): null = none, or not his to see. */
export async function recordedUnder(table: RequestTable, companyId: string, requestId: string): Promise<Recorded | null> {
  const [column, label] = BY_REQUEST[table];
  const [row] = await rows(table, ["id", "status", ...(label ? [label] : [])], (q) => q.eq("company_id", companyId).eq(column, requestId));
  return row ? { id: row.id!, label: label ? row[label] : null, status: row.status! } : null;
}

/** A draft as it stands (null = not his to see). `updated_at` is compared to the microsecond: passed on as the text it came in. */
export async function draftNow(table: "sales_invoices" | "purchase_invoices" | "vouchers" | "journal_entries", companyId: string, id: string): Promise<DraftNow | null> {
  const [me, [row]] = await Promise.all([currentUser(), rows(table, ["number", "updated_at", "updated_by"], (q) => q.eq("company_id", companyId).eq("id", id))]);
  return row ? { version: row.updated_at!, other: row.updated_by !== null && row.updated_by !== me, number: row.number } : null;
}

const columnsOf = (table: NamedTable) => { const [, label, about, of] = BY_NAME[table]; return [...new Set(["id", label, about, of, table === "payroll_runs" ? "status" : null])].filter((c) => c !== null); };
const text = (v: unknown) => (v === null || v === undefined ? null : String(v));
function named(table: NamedTable, row: Row): Recorded {
  const [, label, about, of] = BY_NAME[table];
  return { id: row.id!, label: row[label], status: "made", ...(about ? { about: text(row[about]) } : {}), ...(of ? { of: row[of] } : {}) };
}

/** The record a request id made, by the id its RPC kept: read with the member's own session (null = not his to see). */
export async function recordedAs(table: NamedTable, companyId: string, id: string): Promise<Recorded | null> {
  const [row] = await rows(table, columnsOf(table), (q) => q.eq("company_id", companyId).eq("id", id));
  return row ? named(table, row) : null;
}

/** The invite or payroll run this member created under one of these names since the first of the lost presses, leaving out those the form knows. */
export async function madeSince(table: "company_members" | "payroll_runs", companyId: string, earlier: Earlier, within: Record<string, string> = {}): Promise<Recorded | null> {
  const me = await currentUser();
  const since = new Date(Date.now() - earlier.agoMs - SLACK_MS).toISOString();
  const found = await rows(table, columnsOf(table), (q) => {
    const mine = q.eq("company_id", companyId).eq("created_by", me).filter(BY_NAME[table][0], "in", `(${earlier.names.map(quoted).join(",")})`).gte("created_at", since);
    return Object.entries(within).reduce((x, [c, v]) => x.eq(c, v), mine).order("created_at", { ascending: false });
  }, 100);
  const row = found.find((r) => r.status !== "cancelled" && !earlier.known?.includes(r.id!));
  return row ? named(table, row) : null;
}
