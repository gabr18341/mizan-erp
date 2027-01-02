// The Excel (CSV) tables of the sales screens (T007 Task 14): each one is the table its page shows, from the same answer the page reads,
// with the page's own header words. Pure: the route reads, this shapes. Numbers are numbers, codes and phones are {text}.
import { deliveredOf } from "@/lib/inventory/deliveries";
import type { CsvCell } from "@/lib/export/csv";
import type { Tr } from "@/lib/export/route";
import type { ArAging, CustomerListRow, CustomerStatement, InvoiceListRow, ItemProfitability, QuoteRow, SalesSummary, SummaryGroup } from "@/types/sales";

/** The most customers the Excel export holds (the repository never pages past 10,000 rows): past it the file says so. */
export const CUSTOMERS_EXPORT_CAP = 10_000;
/** The most invoices or quotes one file holds. */
export const SALES_DOCS_EXPORT_CAP = 5_000;

export const SALES_EXPORTS = ["summary", "ar-aging", "statement", "customers", "invoices", "quotes"] as const;
export type SalesExport = (typeof SALES_EXPORTS)[number];
export const isSalesExport = (v: string): v is SalesExport => (SALES_EXPORTS as readonly string[]).includes(v);

/** The report tabs of the sales reports page (SalesReports.REPORT_TABS), kept here so the route does not import a component. */
export const SALES_REPORT_GROUPS: readonly (SummaryGroup | "profit")[] = ["day", "branch", "cashier", "item", "category", "customer", "payment_method", "profit"];

export type ExportTable = { header: string[]; rows: CsvCell[][] };

/** An ISO day from a date or a timestamp; the text itself when it is neither. */
const isoDay = (v: string | null | undefined) => (v ? (/^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : v) : "");
/** A debit or credit column: the amount, or an empty cell when there is none (as the page). */
const side = (n: number) => (n > 0 ? n : null);

/** The invoices list, or its drafts (T009): the page's columns, with the customer's order number and the currency. No open figure: an empty cell, as the page's «—». */
export function invoicesTable(rows: InvoiceListRow[], w: { invoices: Tr; status: Tr; sale: Tr; exports: Tr; /** the words of the delivery column (T012) */ state?: Tr }): ExportTable {
  // T012: a column only when one of them is delivered later, as on the page
  const later = !!w.state && rows.some((r) => r.delivery);
  const state = (d: InvoiceListRow["delivery"]) => (d ? w.state!(d.status === "done" && Number(d.delivered) === 0 ? "over" : d.status, deliveredOf(d)) : "");
  const header = [w.invoices("number"), w.invoices("date"), w.invoices("customer"), w.sale("customerPo"), w.exports("currency"), w.invoices("total"), w.invoices("due"), ...(later ? [w.invoices("delivery")] : []), w.invoices("status")];
  return { header, rows: rows.map((r): CsvCell[] => [{ text: r.number ?? "" }, isoDay(r.date), r.customerName, { text: r.customerPoNumber ?? "" }, r.currency, r.total, r.status === "draft" ? null : r.openAmount, ...(later ? [state(r.status === "posted" ? r.delivery : null)] : []),
    `${w.status(r.status)}${r.origin === "pos" ? ` · ${w.invoices("pos")}` : ""}`]) };
}

/** The quotes list (T009), as invoicesTable. */
export function quotesTable(rows: QuoteRow[], w: { quotes: Tr; sale: Tr; exports: Tr }): ExportTable {
  const header = [w.quotes("number"), w.quotes("date"), w.quotes("validUntil"), w.quotes("customer"), w.sale("customerPo"), w.exports("currency"), w.quotes("total"), w.quotes("statusLabel")];
  return { header, rows: rows.map((r): CsvCell[] => [{ text: r.number }, isoDay(r.date), isoDay(r.validUntil), r.customerName, { text: r.customerPoNumber ?? "" }, r.currency, r.total,
    `${w.quotes(`status.${r.status}`)}${r.expired ? ` · ${w.quotes("expired")}` : ""}`]) };
}

/** Sales by day, branch, cashier, item, category, customer or payment method (SalesReports): the rows and the page's totals line. */
export function summaryTable(group: SummaryGroup, s: SalesSummary, w: { reports: Tr; methods: Tr }): ExportTable {
  const withQty = group === "item" || group === "category";
  const label = (r: SalesSummary["rows"][number]) =>
    group === "payment_method" ? w.methods(r.key) : group === "category" && r.key === "none" ? w.reports("noCategory") : r.code ? `${r.label} (${r.code})` : r.label;
  const header = [w.reports(`group.${group}`), ...(withQty ? [w.reports("qty")] : []), w.reports("invoices"), w.reports("sales"), w.reports("returns"), w.reports("net")];
  const rows: CsvCell[][] = s.rows.map((r) => [label(r), ...(withQty ? [r.qty ?? 0] : []), r.invoices, r.sales, r.returns, r.net]);
  rows.push([w.reports("total"), ...(withQty ? [null] : []), s.totals.invoices, s.totals.sales, s.totals.returns, s.totals.net]);
  return { header, rows };
}

/**
 * Item profitability: the cost, the margin and its percentage only for a member holding inventory.cost.view AND only when the answer
 * carried them. A caller without the right never reaches here (the route refuses first); this is the second lock.
 */
export function profitTable(p: ItemProfitability, w: { reports: Tr }, costView: boolean): ExportTable {
  const cost = costView && p.rows.every((r) => r.cost !== undefined && r.cost !== null);
  const late = cost && p.rows.some((r) => r.late_cost !== undefined), of = (v: number | undefined) => (late ? [v ?? null] : []); // T013 PR 5c: the column only when some item has it
  const header = [w.reports("key"), w.reports("qty"), w.reports("sales"), ...(cost ? [w.reports("cost"), ...(late ? [w.reports("late")] : []), w.reports("margin"), w.reports("marginPct")] : [])];
  const rows: CsvCell[][] = p.rows.map((r) => [`${r.label} (${r.code})`, r.qty, r.sales, ...(cost ? [r.cost, ...of(r.late_cost), r.margin, r.margin_pct] : [])]);
  rows.push([w.reports("total"), null, p.totals.sales, ...(cost ? [p.totals.cost, ...of(p.totals.late_cost), p.totals.margin, p.totals.margin_pct] : [])]);
  return { header, rows };
}

/** «الديون»: the debtors the page lists (balance above zero), each in his own currency, with the aging buckets by days past due. */
export const AR_BUCKETS = ["not_due", "d0_30", "d31_60", "d61_90", "d90_plus"] as const;
export function arAgingTable(a: ArAging, w: { debts: Tr; exports: Tr }): ExportTable {
  const header = [w.exports("code"), w.debts("customer"), w.exports("currency"), w.debts("balance"), ...AR_BUCKETS.map((b) => w.debts(`age.${b}`)), w.debts("overdue")];
  const rows: CsvCell[][] = a.rows.filter((r) => r.balance > 0)
    .map((r) => [{ text: r.code }, r.name, r.currency, r.balance, ...AR_BUCKETS.map((b) => r[b]), r.overdue]);
  return { header, rows };
}

/**
 * One customer's statement as the page's ledger: the opening line (carrying the customer's code and name), each movement, and the closing
 * line with the period's totals. The debit and credit cells are empty when there is no amount.
 */
export function statementTable(st: CustomerStatement, w: { statement: Tr }): ExportTable {
  const src = (s: string) => w.statement(w.statement.has(`source.${s}`) ? `source.${s}` : "source.other");
  const header = [w.statement("date"), w.statement("reference"), w.statement("description"), w.statement("debit"), w.statement("credit"), w.statement("balance")];
  const rows: CsvCell[][] = [
    [isoDay(st.from), { text: st.customer.code }, `${st.customer.name} — ${w.statement("opening")}`, null, null, st.opening_balance],
    ...st.rows.map((r): CsvCell[] => [isoDay(r.entry_date), `${src(r.source_type)} ${r.number}`.trim(), r.memo ?? r.description ?? "", side(r.debit), side(r.credit), r.balance]),
    [isoDay(st.to), null, w.statement("closing"), st.totals.debit, st.totals.credit, st.closing_balance],
  ];
  return { header, rows };
}

/**
 * The customers screen's list (CustomersList): code, name, type, phone, tax number, commercial registration, currency, credit limit,
 * and what each owes when the member may read balances (`balances` given: sales.customers.view; a customer with none shows an empty cell).
 * Never the national ID: it is not a field of the row. Codes, phones and legal numbers are {text} (their zeros stay).
 */
export function customersTable(rows: CustomerListRow[], balances: Map<string, number> | undefined, w: { customers: Tr }, categories: Map<string, string> = new Map()): ExportTable {
  const header = [w.customers("code"), w.customers("name"), w.customers("typeColumn"), w.customers("phone"), w.customers("taxNumber"), w.customers("commercialRegistration"),
    w.customers("currency"), w.customers("creditLimit"), ...(balances ? [w.customers("balance")] : []), w.customers("state"),
    // T009; never the passport number, as never the national ID
    w.customers("city"), w.customers("category"), w.customers("phone2"), w.customers("whatsapp"), w.customers("nameEn")];
  const out: CsvCell[][] = rows.map((r) => [
    { text: r.code }, r.isCash ? `${r.name} · ${w.customers("cash")}` : r.name, w.customers(r.customerType === "company" ? "typeCompany" : "typeIndividual"),
    { text: r.phone ?? "" }, { text: r.taxNumber ?? "" }, { text: r.commercialRegistration ?? "" }, r.currency,
    r.isCash || r.creditLimit === null ? null : r.creditLimit, // no limit = an empty cell, never a word in a number column
    ...(balances ? [balances.get(r.id) || null] : []),
    w.customers(r.isActive ? "active" : "inactive"),
    r.city, r.categoryId ? categories.get(r.categoryId) ?? null : null, { text: r.phone2 ?? "" }, { text: r.whatsapp ?? "" }, r.nameEn,
  ]);
  return { header, rows: out };
}
