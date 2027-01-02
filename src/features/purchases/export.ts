// The Excel (CSV) tables of the purchases screens (T007 Tasks 14 and 15): each one is the table its page shows, from the same answer the
// page reads, with the page's own header words. Every purchase figure is cost (owner q8): the route refuses a member without
// inventory.cost.view before it reads. Pure: the route reads, this shapes.
import type { CsvCell } from "@/lib/export/csv";
import type { Tr } from "@/lib/export/route";
import type { ApAging, PurchaseInvoiceRow, SupplierRow, SupplierStatement } from "@/types/purchases";
import type { ImportCosts, ImportExpensesReport, ImportGroup } from "@/types/import-costs";
import { footOf, importGroupLabel, kindLabel } from "./cost-sheet";
import { invoiceDueShown, receiptWord } from "./purchase-model";

/** The most suppliers the Excel export holds (the repository never pages past 10,000 rows): past it the file says so. */
export const SUPPLIERS_EXPORT_CAP = 10_000;
/** The most purchase invoices one file holds. */
export const PURCHASE_INVOICES_EXPORT_CAP = 5_000;

/** The most import expenses one file holds (T013 PR 5b). */
export const IMPORT_EXPENSES_EXPORT_CAP = 5_000;

export const PURCHASES_EXPORTS = ["ap-aging", "supplier-statement", "suppliers", "invoices", "import-costs", "import-expenses"] as const;
export type PurchasesExport = (typeof PURCHASES_EXPORTS)[number];
export const isPurchasesExport = (v: string): v is PurchasesExport => (PURCHASES_EXPORTS as readonly string[]).includes(v);

export type ExportTable = { header: string[]; rows: CsvCell[][] };

const isoDay = (v: string | null | undefined) => (v ? (/^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : v) : "");
const side = (n: number) => (n > 0 ? n : null);
const BUCKETS = ["not_due", "d0_30", "d31_60", "d61_90", "d90_plus"] as const;

/** «علينا للموردين»: the suppliers the page lists (something owed or an advance), each in his own currency, with the aging buckets. */
export function apAgingTable(a: ApAging, w: { payables: Tr; reports: Tr; exports: Tr }): ExportTable {
  const header = [w.exports("code"), w.payables("supplier"), w.reports("col.currency"), w.payables("balance"), ...BUCKETS.map((b) => w.reports(`col.${b}`)),
    w.payables("overdue"), w.payables("due7"), w.payables("advance")];
  const rows: CsvCell[][] = a.rows.filter((r) => r.balance > 0 || r.advance > 0)
    .map((r) => [{ text: r.code }, r.name, r.currency, r.balance, ...BUCKETS.map((b) => r[b]), r.overdue, r.due_7d, r.advance]);
  return { header, rows };
}

/** The purchase invoices list, or its drafts (T009): the columns of the page, the supplier's own invoice date and the currency beside them. */
export function purchaseInvoicesTable(rows: PurchaseInvoiceRow[], w: { invoices: Tr; status: Tr; exports: Tr; /** T013 */ receipt?: Tr }, today: string): ExportTable {
  // T013: how far those received later have come, only when there is one, as on the page
  const later = !!w.receipt && rows.some((r) => r.receipt);
  const said = (r: PurchaseInvoiceRow) => (r.receipt && w.receipt ? w.receipt(receiptWord(r.receipt), { received: r.receipt.received, ordered: r.receipt.ordered }) : "");
  const header = [w.invoices("number"), w.invoices("date"), w.invoices("supplierDate"), w.invoices("due"), w.invoices("supplier"), w.invoices("supplierNo"), w.exports("currency"), w.invoices("total"), w.invoices("status"), ...(later ? [w.invoices("receipt")] : [])];
  return { header, rows: rows.map((r): CsvCell[] => [{ text: r.number ?? "" }, isoDay(r.invoiceDate ?? r.createdAt), isoDay(r.supplierInvoiceDate), isoDay(invoiceDueShown(r, r.supplierTermsDays, today).date),
    r.supplierName, { text: r.supplierInvoiceNo ?? "" }, r.currency, r.total, w.status(r.status), ...(later ? [said(r)] : [])]) };
}

/** One supplier's statement as the page's table: the opening line (carrying his code and name), each movement, the closing line. */
export function supplierStatementTable(st: SupplierStatement, w: { statement: Tr }): ExportTable {
  const what = (r: { description: string | null; source_type: string }) =>
    r.description ?? w.statement(w.statement.has(`source.${r.source_type}`) ? `source.${r.source_type}` : "source.other");
  const header = [w.statement("date"), w.statement("what"), w.statement("credit"), w.statement("debit"), w.statement("balance")];
  const rows: CsvCell[][] = [
    [isoDay(st.from), `${st.supplier.name} (${st.supplier.code}) — ${w.statement("opening")}`, null, null, st.opening_balance],
    ...st.rows.map((r): CsvCell[] => [isoDay(r.entry_date), r.number ? `${what(r)} · ${r.number}` : what(r), side(r.credit), side(r.debit), r.balance]),
    [isoDay(st.to), w.statement("closing"), st.totals.credit, st.totals.debit, st.closing_balance],
  ];
  return { header, rows };
}

/**
 * The suppliers screen's list: code, name, phone, tax number, commercial registration, currency and state. Never bank data (it is not a
 * field of the row, and lives in its own table). Codes, phones and legal numbers are {text} (their zeros stay).
 */
export function suppliersTable(rows: SupplierRow[], w: { suppliers: Tr }, of: { category: (id: string) => string | null; country: (code: string) => string } = { category: () => null, country: (c) => c }): ExportTable {
  const header = [w.suppliers("code"), w.suppliers("name"), w.suppliers("phone"), w.suppliers("taxNumber"), w.suppliers("commercialRegistration"), w.suppliers("currency"), w.suppliers("state"),
    // T009; the credit limit with them: it is no cost, and every reader of the list reads it
    w.suppliers("kind"), w.suppliers("country"), w.suppliers("category"), w.suppliers("creditLimit")];
  const out: CsvCell[][] = rows.map((r) => [
    { text: r.code }, r.name, { text: r.phone ?? "" }, { text: r.taxNumber ?? "" }, { text: r.commercialRegistration ?? "" }, r.currency, w.suppliers(r.isActive ? "active" : "inactive"),
    r.supplierKind ? w.suppliers(r.supplierKind === "local" ? "kindLocal" : "kindImported") : null, r.country ? of.country(r.country) : null, r.categoryId ? of.category(r.categoryId) : null, r.creditLimit ?? null,
  ]);
  return { header, rows: out };
}

/**
 * The cost sheet of a shipment (T013 PR 5b): a row an item with a column a kind, the totals, then «أين ذهبت» as rows; the last line says that the file is internal. `w` of inventoryCost.shipment.
 * A line adds up: goods, the invoice's own costs, the kinds and what moved or left = the cost.
 */
export function importCostsTable(c: ImportCosts, w: Tr, en: boolean): ExportTable {
  const moved = (["fromLost", "claimed", "credit", "left"] as const).filter((k) => c.lines.some((l) => l[k] !== 0)), extra = c.sums.extra !== 0;
  const header = [w("item"), w("qty"), w("unit"), w("buy"), ...(extra ? [w("extra")] : []), ...c.kinds.map((k) => (k.name ? kindLabel(k.name, en) : w("otherBranch"))), ...moved.map((k) => w(k)), w("cost"), w("unitCost")];
  const gap = Array<null>(header.length - 2).fill(null);
  return { header, rows: [
    ...c.lines.map((l): CsvCell[] => [`${en && l.nameEn ? l.nameEn : l.nameAr} (${l.code})`, l.kept, l.unit, l.goods, ...(extra ? [l.extra] : []), ...c.kinds.map((k) => l.shares.find((s) => s.accountId === k.accountId)?.amount ?? 0), ...moved.map((k) => l[k]), l.total, l.unitCost]),
    [], [w("where")], ...footOf(c.sums).map((r): CsvCell[] => [w(`sum.${r.key}`), r.amount, ...gap]), [w("all"), c.sums.all, ...gap], [], [w("internal")],
  ] };
}

/** The report of import expenses (T013 PR 5b): the groups, then the expenses under their own headings; the last line says that the file is internal. `w` of inventoryCost.imports. */
export function importExpensesTable(r: ImportExpensesReport, by: ImportGroup, w: Tr, en: boolean): ExportTable {
  const t = r.totals;
  return { header: [w(`bys.${by}`), w("expenses"), w("distributed"), w("remaining")], rows: [
    ...r.groups.map((g): CsvCell[] => [importGroupLabel(g, by, en, w), g.amount, g.distributed, g.remaining]), [w("total"), t.amount, t.distributed, t.remaining], [],
    [w("number"), w("entry"), w("date"), w("kind"), w("supplier"), w("currency"), w("amountCurrency"), w("amount"), w("distributed"), w("remaining"), w("shipments")],
    ...r.rows.map((x): CsvCell[] => [{ text: x.documentNumber ?? "" }, { text: x.number }, isoDay(x.date), kindLabel(x.kind, en), x.supplier?.name ?? null, x.currency, x.amountCurrency, x.amount, x.distributed, x.remaining,
      x.invoices.map((i) => `${i.number ?? w("hidden")}: ${i.amount}`).join(" · ")]), [], [w("internal")],
  ] };
}
