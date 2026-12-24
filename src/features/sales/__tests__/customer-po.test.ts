import { beforeEach, describe, expect, it, vi } from "vitest";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import { loose } from "@/lib/export/route";
import type { InvoiceListRow, PostedSale, QuoteInput, QuoteRow, SaleInput } from "@/types/sales";

// T009 C: the number of the customer's own purchase order: what the forms send, the search of the two lists, the files, a lost answer.
type Call = [string, ...unknown[]];
const db = vi.hoisted(() => ({ rows: {} as Record<string, Record<string, unknown>[][]>, queries: [] as { table: string; calls: Call[] }[] }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => {
  const read = (table: string, first: Call[] = []) => {
  const q = { table, calls: first };
  db.queries.push(q);
  const answer = () => ({ data: (db.rows[table] ?? []).shift() ?? [], error: null });
  const b: unknown = new Proxy({}, { get: (_, k: string) => k === "then" ? (ok: (v: unknown) => unknown) => Promise.resolve(answer()).then(ok)
    : k === "maybeSingle" ? () => Promise.resolve({ data: null, error: null }) : (...a: unknown[]) => { q.calls.push([k, ...a]); return b; } });
  return b;
  };
  // a function that returns a table's rows is filtered and paged as the table
  return { from: (table: string) => read(table), rpc: (name: string, args: unknown) => read(name.replace(/_by_po$/, ""), [["rpc", name, args]]) };
} }));
import { invoicesTable, quotesTable, SALES_DOCS_EXPORT_CAP } from "../export";
import { documentTerms, salesRepo } from "../repository";
import { quoteSchema, saleSchema } from "../schemas";
import { quotePayload, salePayload, sameSale } from "../service";
import { keepSale, parseSale, stashKey } from "../components/sale-stash";

const U = (n: number) => `0b0e7a10-0000-4000-8000-${String(n).padStart(12, "0")}`;
const sale = { companyId: U(1), requestId: U(2), warehouseId: U(3), lines: [{ itemId: U(4), itemUnitId: U(5), qty: "1", unitPrice: "25" }], payments: [{ method: "cash", amount: "25" }] } satisfies SaleInput;
const quote = { requestId: U(2), branchId: U(3), lines: sale.lines } satisfies QuoteInput;
beforeEach(() => { db.rows = {}; db.queries = []; });

describe("what the forms send", () => {
  it("typed: its digits as the server keeps them; more than sixty characters is refused here too", () => {
    expect(saleSchema.parse({ ...sale, customerPoNumber: " PO-٤٥/۶ " }).customerPoNumber).toBe("PO-45/6");
    expect(quoteSchema.parse({ ...quote, companyId: U(1), customerPoNumber: "طلب ١٢" }).customerPoNumber).toBe("طلب 12");
    expect(saleSchema.safeParse({ ...sale, customerPoNumber: "x".repeat(61) }).success).toBe(false);
  });
  it("none on a new document: no key; emptied on one that is kept: null, so it is cleared", () => {
    expect(salePayload({ ...sale, customerPoNumber: "A-1" })).toMatchObject({ customer_po_number: "A-1" });
    expect(salePayload(sale)).not.toHaveProperty("customer_po_number");
    expect(salePayload({ ...sale, draftId: U(9) })).toMatchObject({ customer_po_number: null });
    expect(quotePayload({ ...quote, customerPoNumber: "A-1" })).toMatchObject({ customer_po_number: "A-1" });
    expect(quotePayload(quote)).not.toHaveProperty("customer_po_number");
    expect(quotePayload({ ...quote, id: U(9) })).toMatchObject({ customer_po_number: null });
  });
  it("a number copied from WhatsApp loses the marks nobody sees, in the form and in the search", () => {
    expect(quoteSchema.parse({ ...quote, companyId: U(1), customerPoNumber: "\u200e\u2066PO-\u0667\u0667\u2069 " }).customerPoNumber).toBe("PO-77");
    expect(documentTerms("\u2066PO-77\u2069")).toEqual({ po: "PO-77", numbers: ["PO-77"] });
  });
  it("a posted sale with another order number is not the sale on the screen", () => {
    const posted: PostedSale = { warehouseId: U(3), customerId: U(6), currency: "SDG", discount: "0", total: "25", notes: null, customerPoNumber: "A-1",
      lines: [{ itemId: U(4), itemUnitId: U(5), qty: "1", unitPrice: "25" }], payments: [{ method: "cash", currency: "SDG", amount: "25", cashAccountId: null, reference: null }] };
    expect(sameSale({ ...sale, customerPoNumber: "A-1" }, posted)).toBe(true);
    expect(sameSale({ ...sale, customerPoNumber: "A-2" }, posted)).toBe(false);
    expect(sameSale(sale, posted)).toBe(false);
    expect(sameSale(sale, { ...posted, customerPoNumber: null })).toBe(true);
  });
  it("a sale left on the way comes back with it; a copy of before has none", () => {
    const m = new Map<string, string>(), s = { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k) };
    const scope = { userId: "u", branch: "all" }, kept = { saleId: "s", requestId: null, warehouseId: "w", customerId: "c", draftId: null, discount: "", notes: "", payments: [],
      lines: [{ itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيس", qty: "1", price: "25", code: "", taxId: null, priceIssue: null }] } as never as Parameters<typeof keepSale>[3];
    keepSale(s, "co", scope, { ...kept, po: "A-1" }, 1000);
    expect(parseSale(s.getItem(stashKey("co", scope)), 1000, "u")?.po).toBe("A-1");
    keepSale(s, "co", scope, kept, 1000);
    expect(parseSale(s.getItem(stashKey("co", scope)), 1000, "u")?.po).toBe("");
  });
});

describe("the search of the lists", () => {
  it("a part of the order number whatever was typed, or the document's whole number", () => {
    expect(documentTerms("  ")).toBeNull();
    expect(documentTerms("po-٧٧")).toEqual({ po: "po-77", numbers: ["po-77", "PO-77"] });
    expect(documentTerms("50%_a\\b*c")!.po).toBe("50%_a\\b*c"); // as it is typed: the database makes nothing of it a wildcard
    expect(documentTerms('a"),(b')!.numbers).toEqual(["ab", "AB"]); // nothing that leaves the list of values
  });
  const row = (id: string, over: object = {}) => ({ id, number: `INV-${id}`, invoice_date: "2026-12-01", status: "posted", customer_id: "c", currency: "SDG", total: 5, origin: "backoffice", posted_at: `2026-12-0${id}T00:00:00Z`,
    created_at: "2026-12-01T00:00:00Z", created_by: "u", customer_po_number: `PO-${id}`, customers: { name: "عميل" }, ...over });
  it("invoices: two reads (those that have an order number, and the number itself), one list, the latest first, none twice", async () => {
    db.rows.sales_invoices = [[row("1"), row("3")], [row("3"), row("2", { customer_po_number: null })]];
    const found = await salesRepo.invoices("co", { q: "3", branchId: "b" });
    expect(found.map((r) => [r.id, r.customerPoNumber])).toEqual([["3", "PO-3"], ["2", null], ["1", "PO-1"]]);
    const [po, number] = db.queries.filter((q) => q.table === "sales_invoices").map((q) => q.calls);
    expect(po[0]).toEqual(["rpc", "sales_invoices_by_po", { p_company_id: "co", p_q: "3" }]);
    expect(number.some((c) => c[0] === "rpc")).toBe(false);
    expect(number).toContainEqual(["in", "number", ["3"]]);
    for (const q of [po, number]) { expect(q).toContainEqual(["eq", "company_id", "co"]); expect(q).toContainEqual(["eq", "branch_id", "b"]); expect(q).toContainEqual(["neq", "status", "draft"]); }
  });
  it("no search: one read, no condition on the order number", async () => {
    await salesRepo.invoices("co", { limit: 200 });
    const all = db.queries.filter((q) => q.table === "sales_invoices");
    expect(all).toHaveLength(1);
    expect(JSON.stringify(all[0].calls.filter((c) => c[0] !== "select"))).not.toContain("customer_po_number");
    expect(all[0].calls).toContainEqual(["range", 0, 199]);
  });
  it("quotes: the same, inside the open status tab", async () => {
    const q = (id: string) => ({ id, number: `QT-${id}`, quote_date: "2026-12-01", valid_until: null, status: "sent", customer_id: "c", currency: "SDG", total: 5, customer_po_number: "X", customers: null });
    db.rows.sales_quotes = [[q("1")], [q("2")]];
    expect((await salesRepo.quotes("co", { q: "x", status: "sent" })).map((r) => r.number)).toEqual(["QT-2", "QT-1"]);
    for (const x of db.queries.filter((y) => y.table === "sales_quotes")) expect(x.calls).toContainEqual(["eq", "status", "sent"]);
  });
  it("quotes: of a search one more than the page shows is read, so that it can say there are more", async () => {
    await salesRepo.quotes("co", { q: "x" });
    await salesRepo.quotes("co", {});
    expect(db.queries.filter((q) => q.table === "sales_quotes").map((q) => q.calls.find((c) => c[0] === "range"))).toEqual([["range", 0, 100], ["range", 0, 100], ["range", 0, 99]]);
  });
});

describe("the files", () => {
  const w = (ns: string) => loose(createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) as never);
  it("the invoices: the page's columns with the order number as text; an unknown open amount is an empty cell", () => {
    const r: InvoiceListRow = { id: "1", number: "INV-1", date: "2026-12-01", status: "posted", customerId: "c", customerName: "عميل", currency: "SDG", total: "25", openAmount: null, origin: "pos", customerPoNumber: "00123" };
    const t = invoicesTable([r], { invoices: w("sales.invoices"), status: w("sales.status"), sale: w("sales.sale"), exports: w("exports") });
    expect(t.header).toContain("رقم أمر شراء العميل");
    expect(Object.fromEntries(t.header.map((h, i) => [h, t.rows[0][i]]))).toMatchObject({ "الرقم": { text: "INV-1" }, "رقم أمر شراء العميل": { text: "00123" }, "المتبقي": null, "الإجمالي": "25" });
  });
  it("the quotes: the same, with the status and whether the date has passed", () => {
    const r: QuoteRow = { id: "1", number: "QT-1", date: "2026-12-01", validUntil: "2026-12-05", status: "sent", customerId: "c", customerName: "عميل", currency: "USD", total: "9", expired: true, customerPoNumber: null };
    const t = quotesTable([r], { quotes: w("sales.quotes"), sale: w("sales.sale"), exports: w("exports") });
    expect(t.rows[0]).toEqual([{ text: "QT-1" }, "2026-12-01", "2026-12-05", "عميل", { text: "" }, "USD", "9", "أُرسل · منتهي الصلاحية"]);
  });
  it("read page after page, and a list longer than the file says so", async () => {
    let id = 0;
    const page = (n: number) => Array.from({ length: n }, () => ({ id: `${++id}`, number: "Q", quote_date: "2026-12-01", valid_until: null, status: "sent", customer_id: "c", currency: "SDG", total: 1, customer_po_number: null, customers: null }));
    db.rows.sales_quotes = [page(1000), page(3)];
    expect(await salesRepo.quotesAll("co")).toMatchObject({ cut: false, rows: { length: 1003 } });
    db.rows.sales_quotes = Array.from({ length: SALES_DOCS_EXPORT_CAP / 1000 + 1 }, () => page(1000));
    expect(await salesRepo.quotesAll("co")).toMatchObject({ cut: true, rows: { length: SALES_DOCS_EXPORT_CAP } });
  });
  it("a search that finds a document by its order number on one page and by its own number on another lists it once", async () => {
    const at = (i: number) => ({ id: `${i}`, number: `INV-${i}`, invoice_date: "2026-12-01", status: "posted", customer_id: "c", currency: "SDG", total: 5, origin: "backoffice", posted_at: "2026-12-01T00:00:00Z", created_at: "2026-12-01T00:00:00Z", created_by: "u", customer_po_number: "INV-1005", customers: null });
    const all = Array.from({ length: 1010 }, (_, i) => at(i));
    db.rows.sales_invoices = [all.slice(0, 1000), [at(1005)], all.slice(1000), []];
    const { rows } = await salesRepo.invoicesAll("co", { q: "INV-1005" });
    expect(rows).toHaveLength(1010);
    expect(new Set(rows.map((r) => r.id)).size).toBe(1010);
  });
});
