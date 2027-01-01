// «سجل التدقيق» as operations (T014-5): what audit_log_list {"view": "operations"} gave, in words. Pure: it is told which records the reader can read and
// their names (AuditNames, read under his own rights), and says nothing else of a record he cannot: no name, no figure, no link, only the sentence and the
// number, exactly as for a record that never had a page.
import { formatMoneyText } from "@/lib/money/decimal-text";

type Row = Record<string, unknown>;
export type Operation = {
  id: number; occurredAt: string; userId: string | null; memberId: string | null; approvedBy: string | null;
  action: string; table: string; recordId: string | null; number: string | null;
  /** the event's own facts; the record before and after the whole call */
  data: Row; before: Row | null; after: Row | null;
  notes: { action: string; data: Row }[];
  also: { action: string; table: string; recordId: string | null; before: Row | null; after: Row | null }[];
  documents: { action: string; table: string; recordId: string | null; number: string | null }[]; documentsCount: number;
};
export type AuditRef = { table: string; id: string };
/** `labels`: the records the reader can read, by "table:id" (the name may be empty); `rates`: the dollar rate before each one. */
export type AuditNames = { labels: ReadonlyMap<string, string>; rates: ReadonlyMap<string, string>; /** a permission in words; null: no word for it */ permission?: (code: string) => string | null };
export type Part = { text: string; path?: string; ltr?: boolean };
export type Fact = { label: string; before?: string; value: string };
export type AuditLine = { id: number; title: Part[]; facts: Fact[]; more: number; notes: Part[][]; documents: Part[]; documentsMore: number };
export type Words = { (key: string, values?: Record<string, string | number>): string; has(key: string): boolean };

const row = (v: unknown): Row | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Row) : null);
const str = (v: unknown): string | null => (typeof v === "string" && v !== "" ? v : null);
const rows = (v: unknown): Row[] => (Array.isArray(v) ? v.map(row).filter((x): x is Row => x !== null) : []);
export const refKey = (table: string, id: string) => `${table}:${id}`;

/** An item of the answer. One of the old view (the new app on a database without the new one) reads as an operation of one row. */
export function operationOf(x: Row): Operation {
  const plain = PLAIN.has(String(x.action));
  return {
    id: Number(x.id), occurredAt: String(x.occurred_at), userId: str(x.user_id), memberId: str(x.member_id), approvedBy: str(x.approved_by),
    action: String(x.action ?? ""), table: str(x.table_name) ?? "", recordId: str(x.record_id), number: str(x.document_number),
    data: row(x.data) ?? (plain ? {} : row(x.new_data) ?? {}), before: row(x.old_data), after: plain || x.data !== undefined ? row(x.new_data) : null,
    notes: rows(x.notes).map((n) => ({ action: String(n.action), data: row(n.data) ?? {} })),
    also: rows(x.also).map((a) => ({ action: String(a.action), table: String(a.table_name), recordId: str(a.record_id), before: row(a.old_data), after: row(a.new_data) })),
    documents: rows(x.documents).map((d) => ({ action: String(d.action), table: String(d.table_name), recordId: str(d.record_id), number: str(d.document_number) })),
    documentsCount: Number(x.documents_count ?? 0),
  };
}
const PLAIN = new Set(["insert", "update", "delete"]);

/** The column that names a record, for the tables whose names are read; the reading itself is the proof that he may. */
export const LABEL_COLUMN: Record<string, string> = {
  customers: "name", suppliers: "name", employees: "full_name", items: "name_ar", warehouses: "name_ar", branches: "name_ar", price_lists: "name_ar", accounts: "name_ar",
  cash_accounts: "name", units: "name_ar", taxes: "name_ar", item_categories: "name_ar", party_categories: "name_ar", departments: "name_ar", pay_components: "name_ar",
  leave_types: "name_ar", pos_terminals: "name", stock_voucher_reasons: "name_ar", batches: "batch_no", companies: "name", company_members: "invited_email",
  sales_invoices: "number", sales_returns: "number", sales_quotes: "number", delivery_notes: "number", receipt_notes: "number", purchase_invoices: "number", purchase_orders: "number", purchase_returns: "number", purchase_claims: "number", purchase_expenses: "number",
  vouchers: "number", journal_entries: "number", stock_transfers: "number", stock_counts: "number", stock_adjustments: "number", stock_vouchers: "number",
  payroll_runs: "number", employee_advances: "number", subscription_requests: "number",
  customer_openings: "id", supplier_openings: "id", stock_openings: "id", item_prices: "id", branch_item_prices: "id", item_barcodes: "id", employee_salary: "id",
  exchange_rates: "id", fiscal_periods: "start_date", fiscal_years: "start_date", pos_shifts: "id", pos_cash_movements: "id", sync_issues: "id", import_jobs: "id",
};
/** ids that only gate or link: their label is not a name to print */
const NAMELESS = new Set(Object.entries(LABEL_COLUMN).filter(([, c]) => c === "id" || c === "start_date").map(([t]) => t));

/** The page of a record; null: it has none of its own. */
export function recordPath(table: string, id: string, r: Row = {}): string | null {
  switch (table) {
    case "vouchers":
      if (r.party_type === "customer" && r.type === "receipt") return `sales/receipts/${id}`;
      if (r.party_type === "supplier" && r.type === "payment") return `purchases/payments/${id}`;
      return r.type && !r.party_type ? `accounting/vouchers/${id}` : null;
    case "stock_vouchers": return r.direction === "issue" ? `inventory/issue-vouchers/${id}` : r.direction === "receipt" ? `inventory/receipt-vouchers/${id}` : null;
  }
  const base = PAGES[table];
  return base ? `${base}/${id}` : null;
}
const PAGES: Record<string, string> = {
  sales_invoices: "sales/invoices", sales_returns: "sales/returns", sales_quotes: "sales/quotes", delivery_notes: "inventory/deliveries", receipt_notes: "inventory/receipts", customers: "sales/customers",
  purchase_invoices: "purchases/invoices", purchase_orders: "purchases/orders", purchase_returns: "purchases/returns", purchase_claims: "purchases/claims", purchase_expenses: "purchases/expenses", suppliers: "purchases/suppliers",
  journal_entries: "accounting/journals", items: "inventory/items", stock_transfers: "inventory/transfers", stock_counts: "inventory/counts", stock_adjustments: "inventory/write-offs",
  stock_openings: "inventory/opening", pos_shifts: "sales/pos-shifts", sync_issues: "sales/pos-review", employees: "hr/employees", employee_advances: "hr/advances", payroll_runs: "hr/payroll",
};

type Kind = "money" | "num" | "text" | "ltr" | "date" | "month" | "state" | "active" | "percent" | "role" | { ref: string };
/** the fields of a plain change worth a word; any other change only adds to «وتغييرات أخرى» */
const FIELDS: Record<string, Record<string, Kind>> = {
  customers: { name: "text", phone: "ltr", credit_limit: "money", payment_terms_days: "num", category_id: { ref: "party_categories" }, price_list_id: { ref: "price_lists" }, address: "text", city: "text", is_active: "active" },
  suppliers: { name: "text", phone: "ltr", credit_limit: "money", payment_terms_days: "num", category_id: { ref: "party_categories" }, address: "text", is_active: "active" },
  items: { name_ar: "text", code: "ltr", category_id: { ref: "item_categories" }, price_currency: "state", min_stock: "num", is_active: "active" },
  item_prices: { price: "money", price_list_id: { ref: "price_lists" } },
  branch_item_prices: { price: "money", branch_id: { ref: "branches" } },
  item_barcodes: { barcode: "ltr" },
  employees: { full_name: "text", job_title: "text", phone: "ltr", branch_id: { ref: "branches" }, department_id: { ref: "departments" }, status: "state" },
  employee_salary: { basic: "money", effective_from: "date" },
  supplier_bank: { bank_name: "text", bank_account_no: "ltr", iban: "ltr" },
  company_members: { role: "role", status: "state" },
  company_role_overrides: { granted: "state" },
  companies: { name: "text", phone: "ltr", address: "text", city: "text", status: "state" },
  branches: { name_ar: "text", city: "text", address: "text", phone: "ltr", is_active: "active" },
  warehouses: { name_ar: "text", address: "text", is_active: "active" },
  pos_terminals: { name: "text", status: "state" },
  accounts: { name_ar: "text", code: "ltr", is_active: "active" },
  account_mappings: { account_id: { ref: "accounts" } },
  cash_accounts: { name: "text", is_active: "active" },
  taxes: { name_ar: "text", rate: "percent", is_active: "active" },
  fiscal_periods: { status: "state", start_date: "date" }, fiscal_years: { status: "state", start_date: "date" },
  exchange_rates: { rate: "num" },
  vouchers: { amount: "money", voucher_date: "date" }, journal_entries: { entry_date: "date", description: "text" },
  price_lists: { name_ar: "text", is_active: "active" }, units: { name_ar: "text", is_active: "active" }, item_categories: { name_ar: "text", is_active: "active" },
  party_categories: { name_ar: "text", is_active: "active" }, departments: { name_ar: "text", is_active: "active" }, stock_voucher_reasons: { name_ar: "text", is_active: "active" },
  pay_components: { name_ar: "text", is_active: "active" }, leave_types: { name_ar: "text", annual_days: "num" }, batches: { expiry_date: "date" }, sales_invoices: { total: "money", notes: "text" },
};
/** the word of a field whose own name is not one */
const WORD: Record<string, string> = { name_ar: "name", full_name: "name", category_id: "category", price_list_id: "price_list", branch_id: "branch", department_id: "department", account_id: "account",
  voucher_date: "date", entry_date: "date", start_date: "date" };
const BOOKKEEPING = new Set(["id", "company_id", "created_at", "created_by", "updated_at", "updated_by"]);

type Tail = readonly [word: "customer" | "customerFrom" | "supplier" | "supplierFrom" | "employee" | "warehouse", field: string];
type EventRule = {
  /** the key of its sentence when it is not its name; the word that chooses inside it */
  key?: string; kind?: string; tail?: Tail;
  /** [word, key in the event's facts or, failing them, in the record after, how] */
  facts?: readonly (readonly [string, string, Kind])[];
  /** the fields compared before and after; the two keys of the facts that hold a before and an after */
  diff?: readonly string[]; change?: readonly [string, string, string, Kind];
};
const REASON = ["reason", "reason", "text"] as const;
const COUNT = ["count", "rows", "num"] as const;
const RULES: Record<string, EventRule> = {
  sales_invoice_save_draft: { tail: ["customer", "customer_id"], diff: ["total"] },
  sales_invoice_post: { tail: ["customer", "customer_id"], facts: [["total", "total", "money"], ["balance_due", "balance_due", "money"]] },
  sales_invoice_cancel: { facts: [REASON] },
  sales_quote_save: { tail: ["customer", "customer_id"], diff: ["total", "status"] },
  sales_return_post: { tail: ["customerFrom", "customer_id"], facts: [["total", "total", "money"], ["cash_refund", "cash_refund", "money"]] },
  delivery_note_post: { facts: [["invoice_number", "invoice_number", "ltr"]] },
  delivery_note_reverse: { facts: [REASON] },
  receipt_note_post: { tail: ["warehouse", "warehouse_id"], facts: [["invoice_number", "invoice_number", "ltr"]] },
  receipt_note_reverse: { tail: ["warehouse", "warehouse_id"], facts: [["invoice_number", "invoice_number", "ltr"], REASON] },
  customer_opening_set: { tail: ["customer", "customer_id"], facts: [["amount", "amount", "money"]] },
  customer_opening_undo: { tail: ["customer", "customer_id"], facts: [REASON] },
  purchase_order_save: { tail: ["supplier", "supplier_id"], diff: ["status"] },
  purchase_order_close: { facts: [REASON] },
  purchase_order_from_shortages: { facts: [["count", "orders", "num"]] },
  purchase_invoice_save_draft: { tail: ["supplierFrom", "supplier_id"], diff: ["total"] },
  purchase_invoice_post: { tail: ["supplierFrom", "supplier_id"], facts: [["total", "total", "money"], ["balance_due", "balance_due", "money"]] },
  purchase_invoice_cancel: { facts: [REASON] },
  purchase_return_post: { tail: ["supplier", "supplier_id"], facts: [["total", "total", "money"]] },
  purchase_claim_post: { facts: [["invoice_number", "invoice_number", "ltr"], ["amount_before_tax", "amount", "money"], ["freight", "freight_amount", "money"]] },
  purchase_claim_settle: { facts: [["invoice_number", "invoice_number", "ltr"], ["outcome", "outcome", "state"], ["amount_before_tax", "amount", "money"], ["credit_note", "credit_note", "ltr"]] },
  purchase_claim_cancel: { facts: [["invoice_number", "invoice_number", "ltr"], REASON] },
  purchase_claim_settlement_cancel: { facts: [["invoice_number", "invoice_number", "ltr"], ["outcome", "outcome", "state"], ["amount_before_tax", "amount", "money"], REASON] },
  expense_distribution_post: { facts: [["invoice_number", "invoice_number", "ltr"], ["amount", "amount", "money"], ["date", "date", "date"], ["expenses", "expenses", "ltr"], ["replaces", "replaces", "ltr"], REASON] },
  expense_distribution_cancel: { facts: [["invoice_number", "invoice_number", "ltr"], ["amount", "amount", "money"], REASON] },
  import_expense_post: { tail: ["supplier", "supplier_id"], facts: [["amount", "amount_base", "money"], ["tax", "tax_base", "money"], ["date", "date", "date"]] },
  import_expense_cancel: { facts: [["amount", "amount_base", "money"], REASON] },
  supplier_payment_post: { tail: ["supplier", "supplier_id"], facts: [["amount", "amount", "money"], ["discount", "discount_earned", "money"]] },
  supplier_opening_set: { tail: ["supplier", "supplier_id"], facts: [["amount", "amount", "money"]] },
  supplier_opening_undo: { tail: ["supplier", "supplier_id"], facts: [REASON] },
  "post@vouchers": { key: "voucher_post", kind: "type", facts: [["amount", "amount", "money"]] },
  "cancel@vouchers": { key: "voucher_cancel", kind: "type", facts: [["amount", "amount", "money"], REASON] },
  "post@journal_entries": { key: "entry_post", facts: [["amount", "total", "money"]] },
  "reverse@journal_entries": { key: "entry_reverse", facts: [REASON] },
  opening_apply: { facts: [COUNT] }, opening_undo: { facts: [REASON] }, period_reopen: { facts: [["date", "start_date", "date"], REASON] },
  tax_kind_correct: { change: ["kind", "from", "to", "state"], facts: [REASON] },
  price_currency_change: { change: ["price_currency", "from", "to", "state"] },
  bulk_price_update: { facts: [["percent", "percent", "percent"], ["updated", "updated", "num"]] },
  opening_stock_apply: { facts: [["items", "items", "num"]] }, opening_stock_undo: { facts: [REASON] },
  stock_transfer_cancel: { facts: [REASON] }, stock_count_start: { tail: ["warehouse", "warehouse_id"], facts: [["items", "lines", "num"]] },
  stock_count_record: { facts: [["count", "recorded", "num"]] }, stock_count_submit: { facts: [["counted", "counted", "num"]] },
  stock_count_post: { facts: [["counted", "counted", "num"], ["adjusted", "adjusted", "num"]] }, stock_count_cancel: { facts: [REASON] },
  stock_adjustment_cancel: { facts: [REASON] },
  stock_voucher_save_draft: { kind: "direction" }, stock_voucher_post: { kind: "direction" }, stock_voucher_cancel: { kind: "direction", facts: [REASON] },
  pos_shift_open: { facts: [["opening_cash", "opening_cash", "money"]] },
  pos_shift_close: { facts: [["expected", "expected_cash", "money"], ["countedCash", "counted_cash", "money"]] },
  pos_cash_movement: { kind: "kind", facts: [["amount", "amount", "money"]] },
  pos_sync_after_expiry: { facts: [["documents", "documents", "num"]] }, sync_issue_resolve: { kind: "action", facts: [REASON] },
  support_pin_clear: { facts: [REASON] },
  import_customers_apply: { facts: [["count", "customers", "num"]] }, import_suppliers_apply: { facts: [["count", "suppliers", "num"]] },
  import_items_apply: { facts: [["count", "items", "num"]] }, import_employees_apply: { facts: [["count", "employees", "num"]] },
  employee_end: { facts: [["ended_on", "ended_on", "date"]] }, attendance_record: { facts: [COUNT] }, attendance_import: { facts: [COUNT] },
  advance_create: { tail: ["employee", "employee_id"], facts: [["amount", "amount", "money"], ["installments", "installments", "num"]] },
  advance_cancel: { tail: ["employee", "employee_id"], facts: [["amount", "amount", "money"], REASON] },
  advance_installment_postpone: { change: ["month", "month", "new_month", "month"], facts: [["amount", "amount", "money"], REASON] },
  payroll_run_create: { facts: [["month", "month", "month"], ["employees", "employees", "num"]] }, payroll_run_recalculate: { facts: [["employees", "employees", "num"]] },
  payroll_line_adjust: { tail: ["employee", "employee_id"], facts: [["amount", "amount", "money"], REASON] },
  payroll_run_approve: { facts: [["net", "net", "money"], ["employees", "employees", "num"]] }, payroll_run_pay: { facts: [["amount", "amount", "money"], ["employees", "employees", "num"]] },
  payroll_run_cancel: { facts: [REASON] }, payroll_run_correct: { facts: [REASON] },
  subscription_request_submit: { facts: [["amount", "total", "money"]] }, subscription_request_reject: { facts: [REASON] },
};
const ruleOf = (o: Operation): EventRule => RULES[`${o.action}@${o.table}`] ?? RULES[o.action] ?? {};
/** counts say nothing of money or persons: they stand though the record cannot be read (an upload, attendance: it has none) */
const HARMLESS = new Set(["count", "rows", "items", "counted", "adjusted", "updated", "documents", "employees"]);
const PARTY: Record<string, readonly [Tail[0], string]> = { customer: ["customer", "customers"], supplier: ["supplier", "suppliers"], employee: ["employee", "employees"] };
const TAIL_TABLE: Record<Tail[0], string> = { customer: "customers", customerFrom: "customers", supplier: "suppliers", supplierFrom: "suppliers", employee: "employees", warehouse: "warehouses" };
/** whose record a plain change belongs to, when it is not the changed one */
const OWNER: Record<string, readonly [word: string, field: string, table: string]> = {
  item_prices: ["item", "item_id", "items"], item_units: ["item", "item_id", "items"], item_barcodes: ["item", "item_id", "items"], item_warehouse_settings: ["item", "item_id", "items"],
  supplier_bank: ["supplier", "supplier_id", "suppliers"], customer_branches: ["customer", "customer_id", "customers"], employee_salary: ["employee", "employee_id", "employees"],
  employee_components: ["employee", "employee_id", "employees"], employee_identity: ["employee", "employee_id", "employees"], employee_contact: ["employee", "employee_id", "employees"],
  leave_balances: ["employee", "employee_id", "employees"], employee_advances: ["employee", "employee_id", "employees"],
};
/** changed, and never with its values */
const UNSAID = new Set(["employee_identity", "employee_contact"]);

function tailOf(o: Operation): { word: string; table: string; id: string } | null {
  const pick = (field: string) => str(o.data[field]) ?? str(o.after?.[field]) ?? str(o.before?.[field]);
  if (PLAIN.has(o.action)) {
    const own = OWNER[o.table], id = own && pick(own[1]);
    return own && id ? { word: own[0], table: own[2], id } : null;
  }
  const tail = ruleOf(o).tail, id = tail && pick(tail[1]);
  if (tail && id) return { word: tail[0], table: TAIL_TABLE[tail[0]], id };
  const party = o.table === "vouchers" ? PARTY[String(o.after?.party_type)] : undefined, partyId = str(o.after?.party_id);
  const received = o.after?.type === "receipt" && (party?.[0] === "customer" || party?.[0] === "supplier");
  return party && partyId ? { word: received ? `${party[0]}From` : party[0], table: party[1], id: partyId } : null;
}

/** Every record a line may name, open or compare: what is read under the reader's rights before a word is said. */
export function auditRefs(ops: readonly Operation[]): AuditRef[] {
  const out = new Map<string, AuditRef>();
  const add = (table: string, id: string | null) => { if (id && LABEL_COLUMN[table]) out.set(refKey(table, id), { table, id }); };
  for (const o of ops) {
    add(o.table, o.recordId);
    const tail = tailOf(o);
    if (tail) add(tail.table, tail.id);
    for (const d of o.documents) add(d.table, d.recordId);
    for (const c of [{ table: o.table, before: o.before, after: o.after }, ...o.also]) {
      for (const [f, kind] of Object.entries(FIELDS[c.table] ?? {})) if (typeof kind === "object") { add(kind.ref, str(c.before?.[f])); add(kind.ref, str(c.after?.[f])); }
    }
    for (const a of o.also) add(a.table, a.recordId);
  }
  return [...out.values()];
}

const dayText = (v: string) => (/^\d{4}-\d{2}-\d{2}/.test(v) ? `${v.slice(8, 10)}/${v.slice(5, 7)}/${v.slice(0, 4)}` : null);
const grouped = (v: unknown) => { const n = Number(v); return Number.isFinite(n) ? new Intl.NumberFormat("en-US", { maximumFractionDigits: 6 }).format(n) : null; };

/** A stored value in words; null: nothing to print (never a raw code or an id). */
function shown(v: unknown, kind: Kind, r: { t: Words; roles: Words; names: AuditNames; currency: "SDG" | "USD" }): string | null {
  if (typeof kind === "object") { const id = str(v); return id && !NAMELESS.has(kind.ref) ? r.names.labels.get(refKey(kind.ref, id)) || null : null; }
  if (kind === "active") return typeof v === "boolean" ? r.t(`status.${v ? "active" : "inactive"}`) : null;
  if (typeof v === "boolean") return r.t(`status.${v ? "granted" : "denied"}`);
  if (typeof v !== "string" && typeof v !== "number") return null;
  const s = String(v).trim();
  if (s === "") return null;
  switch (kind) {
    case "money": return Number.isFinite(Number(s)) ? formatMoneyText(s, r.currency, { audience: "merchant" }) : null;
    case "num": return grouped(s);
    case "percent": { const n = grouped(s); return n && `${n}%`; }
    case "date": return dayText(s);
    case "month": return /^\d{4}-\d{2}/.test(s) ? `${s.slice(5, 7)}/${s.slice(0, 4)}` : null;
    case "state": return r.t.has(`status.${s}`) ? r.t(`status.${s}`) : null;
    case "role": return r.roles.has(s) ? r.roles(s) : null;
    default: return s.length > 120 ? `${s.slice(0, 119)}…` : s;
  }
}

const MAX_FACTS = 3;

/** One operation in words. `t` = the "auditLog" words, `roles` = the roles' names, `person` = a member as the log names him (null: he cannot be named). */
export function auditLine(o: Operation, names: AuditNames, t: Words, roles: Words, person: (memberOrUserId: string) => string | null): AuditLine {
  const reads = (table: string, id: string | null) => id !== null && names.labels.has(refKey(table, id));
  const record = { ...(o.before ?? {}), ...(o.after ?? {}) };
  // a record without an id of its own (a role's permission) belongs to the company and every member reads it
  const readable = reads(o.table, o.recordId) || (o.recordId === null && o.table === "company_role_overrides");
  const currencyOf = (r: Row): "SDG" | "USD" => ((o.data.currency ?? r.currency) === "USD" ? "USD" : "SDG");
  const how = { t, roles, names, currency: currencyOf(record) };
  // the upload of a till that was offline: many documents in one call, and no one of them speaks for the others
  const upload = o.documentsCount > 0 && o.action === "sales_invoice_post";
  const plain = PLAIN.has(o.action), rule: EventRule = upload ? {} : ruleOf(o);

  // ------------------------------------------------------------ the sentence: words, the record and the party, with a mark where each stands
  const path = readable && o.recordId ? recordPath(o.table, o.recordId, record) : null;
  const label = o.table === "company_members" ? (o.recordId ? person(o.recordId) : null) : o.table === "company_role_overrides" ? shown(record.role_code, "role", how) : readable && o.recordId && !NAMELESS.has(o.table) ? names.labels.get(refKey(o.table, o.recordId)) || null : null;
  const doc: Part | null = o.number ? { text: o.number, ltr: true, ...(path ? { path } : {}) } : null;
  // a change of a name says the name it had
  const had = o.action === "update" && readable && label ? str(o.before?.[LABEL_COLUMN[o.table] ?? ""]) ?? label : label;
  const name: Part | null = had ? { text: had, ...(path ? { path } : {}) } : null;
  const say = (key: string, values: Record<string, Part | null>, words: Record<string, string> = {}): Part[] => {
    const marks = Object.keys(values), at = (i: number) => String.fromCharCode(0xe000 + i);
    const text = t(key, { ...Object.fromEntries(marks.map((m, i) => [m, at(i)])), ...words });
    return text.split(/([\ue000-\ue00f])/).flatMap((s): Part[] => {
      const i = s.length === 1 ? s.charCodeAt(0) - 0xe000 : -1;
      if (i >= 0 && i < marks.length) { const p = values[marks[i]!]; return p ? [p] : []; }
      return s ? [{ text: s }] : [];
    });
  };
  let title: Part[];
  if (plain) {
    const own = `event.${o.table}_${o.action}`; // «تحديث سعر الدولار», not «إضافة»
    const noun = t.has(`noun.${o.table}`) ? say(`noun.${o.table}`, { name: name ?? doc }) : null;
    const [open, close] = noun ? t(o.action, { what: "\ue000" }).split("\ue000") : [];
    title = t.has(own) ? [{ text: t(own) }] : noun ? [{ text: open ?? "" }, ...noun, { text: close ?? "" }] : [{ text: t("unknown") }];
  } else {
    const key = rule.key ?? o.action;
    const kind = rule.kind ? String(o.data[rule.kind] ?? record[rule.kind] ?? "other") : "other";
    title = upload ? [{ text: t("upload") }]
      : t.has(`event.${key}`) ? say(`event.${key}`, { doc, name }, { kind }) : [{ text: t("unknown") }];
  }
  // a document without a number yet (a draft): its sentence opens it
  if (path && !upload && title.length > 0 && !title.some((p) => p.path)) title = tidy(title).map((p, i) => (i === 0 ? { ...p, path } : p));
  const tail = upload ? null : tailOf(o);
  if (tail && reads(tail.table, tail.id)) {
    const text = names.labels.get(refKey(tail.table, tail.id));
    const to = recordPath(tail.table, tail.id);
    if (text && t.has(tail.word)) title = [...title, { text: " " }, ...say(tail.word, { name: { text, ...(to ? { path: to } : {}) } })];
  }

  // ------------------------------------------------------------ what it did: facts of the event, then what changed
  const facts: Fact[] = [];
  let others = 0;
  const word = (f: string) => { const w = WORD[f] ?? f; return t.has(`field.${w}`) ? t(`field.${w}`) : null; };
  const compare = (table: string, before: Row | null, after: Row | null, only?: readonly string[]) => {
    const kinds = FIELDS[table] ?? {}, r = { ...how, currency: currencyOf({ ...(before ?? {}), ...(after ?? {}) }) };
    for (const f of new Set([...(only ?? Object.keys(kinds)), ...(only ? [] : Object.keys(after ?? {}))])) {
      const was = before?.[f] ?? null, is = after?.[f] ?? null;
      if (BOOKKEEPING.has(f) || JSON.stringify(was) === JSON.stringify(is)) continue;
      const kind = kinds[f] ?? (only ? (f === "status" ? "state" : "money") : undefined);
      const label2 = f === "granted" ? names.permission?.(String((after ?? before)?.permission)) ?? word(f) : word(f);
      const a = kind && was !== null ? shown(was, kind, r) : null, b = kind && is !== null ? shown(is, kind, r) : null;
      if (!kind || !label2 || (a === null && b === null)) { if (before) others += 1; continue; }
      facts.push({ label: label2, ...(before ? { before: a ?? "—" } : {}), value: b ?? "—" });
    }
  };
  for (const [w, key, kind] of rule.facts ?? []) {
    const v = o.data[key] ?? record[key];
    if (!readable && !(HARMLESS.has(w) && kind === "num")) continue;
    const text = shown(v, kind, how);
    if (text === null || (kind === "money" && Number(v) === 0 && w !== "balance_due")) continue;
    facts.push({ label: t(`field.${w}`), value: text });
  }
  if (readable && o.action === "pos_shift_close" && Number.isFinite(Number(o.data.expected_cash)) && Number.isFinite(Number(o.data.counted_cash)) && o.data.expected_cash !== null && o.data.counted_cash !== null) {
    const gap = Math.round((Number(o.data.counted_cash) - Number(o.data.expected_cash)) * 100) / 100;
    if (gap !== 0) facts.push({ label: t("field.difference"), value: formatMoneyText(String(gap), how.currency, { audience: "merchant" }) });
  }
  if (readable && rule.change) {
    const [w, a, b, kind] = rule.change, was = shown(o.data[a], kind, how), is = shown(o.data[b], kind, how);
    if (was && is) facts.unshift({ label: t(`field.${w}`), before: was, value: is });
  }
  if (readable && rule.diff) compare(o.table, o.before, o.after, rule.diff);
  const rateBefore = o.table === "exchange_rates" && o.recordId ? names.rates.get(o.recordId) : undefined;
  if (UNSAID.has(o.table)) facts.push({ label: "", value: t("changedUnsaid") });
  else if (plain && o.action !== "delete" && (readable || o.table === "supplier_bank")) {
    if (rateBefore) compare(o.table, { ...o.after, rate: rateBefore }, o.after);
    else if (o.table === "company_role_overrides" && o.action === "insert") compare(o.table, null, o.after);
    else if (o.action === "update" || MONEY_INSERT.has(o.table)) compare(o.table, o.before, o.after);
  }
  // a price says whose list it is in
  const list = plain && readable && (o.table === "item_prices" || o.table === "branch_item_prices") ? shown(record.price_list_id, { ref: "price_lists" }, how) : null;
  if (list && facts.length > 0) facts.push({ label: t("field.price_list"), value: list });
  for (const a of o.also) if (a.action !== "delete" && reads(a.table, a.recordId) && o.action === "update") compare(a.table, a.before, a.after);

  // ------------------------------------------------------------ notes and the other documents of the call
  const notes: Part[][] = [];
  const approver = str(o.approvedBy);
  if (approver) { const p = person(approver); if (p) notes.push([{ text: t("approved", { name: p }) }]); }
  for (const n of o.notes) if (n.action === "negative_cash_confirmed") notes.push([{ text: t("negativeCash", { box: str(n.data.cash_account_name) ?? "" }) }]);
  // a yes to a surplus, never how much (T014-3); the database gives it only to who may know the debt
  if (readable && o.data.surplus_confirmed === true) notes.push([{ text: t("surplusConfirmed") }]);
  const documents = [...(o.documentsCount > 0 && o.number ? [{ table: o.table, recordId: o.recordId, number: o.number }] : []), ...o.documents]
    .flatMap((d): Part[] => (d.number ? [{ text: d.number, ltr: true, ...(d.recordId && reads(d.table, d.recordId) && recordPath(d.table, d.recordId) ? { path: recordPath(d.table, d.recordId)! } : {}) }] : []));
  const over = facts.length > MAX_FACTS + (plain ? 0 : 1) ? facts.splice(plain ? MAX_FACTS : MAX_FACTS + 1).length : 0;
  return { id: o.id, title: tidy(title), facts, more: over + (plain ? others : 0), notes, documents, documentsMore: Math.max(0, o.documentsCount - o.documents.length) };
}
/** what an addition says of itself (a customer added is his name; a salary added is its figure) */
const MONEY_INSERT = new Set(["employee_salary", "item_prices", "branch_item_prices", "exchange_rates"]);

/** No double space where a name or a number was left out. */
function tidy(parts: Part[]): Part[] {
  const out: Part[] = [];
  for (const p of parts) {
    const last = out.at(-1);
    if (!p.path && !p.ltr && last && !last.path && !last.ltr) last.text += p.text;
    else out.push({ ...p });
  }
  for (const [i, p] of out.entries()) if (!p.path && !p.ltr) { p.text = p.text.replace(/\s{2,}/g, " "); if (i === 0) p.text = p.text.trimStart(); if (i === out.length - 1) p.text = p.text.trimEnd(); }
  // the first letter of a Latin sentence; Arabic has no case
  if (out[0] && !out[0].ltr) out[0].text = out[0].text.charAt(0).toUpperCase() + out[0].text.slice(1);
  return out.filter((p) => p.text !== "");
}
/** The line as one text (tests, a screen reader's name). */
export const lineText = (l: AuditLine): string => l.title.map((p) => p.text).join("");
