import { createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactNode } from "react";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { restDouble } from "@/lib/branch/__tests__/rest-double";
import type { ClaimableLine, ClaimDetail } from "@/types/claims";
import type { ReturnDetail } from "@/types/purchases";

const at = vi.hoisted(() => ({ locale: "ar", client: null as unknown }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => at.client }));
vi.mock("../actions", () => ({}));
vi.mock("next-intl/server", () => ({ getTranslations: async (namespace: string) => createTranslator({ locale: at.locale, messages: (at.locale === "ar" ? ar : en) as typeof ar, namespace: namespace as never }), getLocale: async () => at.locale }));
const { claimAsks } = await import("../components/claim-freight");
const { ClaimView } = await import("../components/ClaimsView");
const { ReturnView } = await import("../components/ReturnView");
const { purchasesService } = await import("../service");

/** Every word a component would show, in its order: the children are read, tables drawn, nothing else run. */
function words(n: ReactNode | object): string[] {
  if (Array.isArray(n)) return n.flatMap(words);
  if (typeof n === "string" || typeof n === "number") return [String(n).replace(/[\u2066-\u2069]/g, "")];
  if (!isValidElement(n)) return [];
  const p = n.props as Record<string, unknown>;
  const rows = (p.rows ?? []) as unknown[], columns = (Array.isArray(p.columns) ? p.columns : []) as { header: ReactNode; hidden?: boolean; cell: (r: unknown) => ReactNode }[];
  const shown = columns.filter((c) => !c.hidden);
  return [...shown.flatMap((c) => words(c.header)), ...rows.flatMap((r) => shown.flatMap((c) => words(c.cell(r)))),
    ...((p.items ?? []) as { label: ReactNode; value: ReactNode; hint?: ReactNode }[]).flatMap((i) => [...words(i.label), ...words(i.value), ...words(i.hint ?? null)]),
    ...((p.totals ?? []) as { term: ReactNode; value: ReactNode }[]).flatMap((i) => [...words(i.term), ...words(i.value)]),
    ...words(typeof p.children === "function" ? (p.children as (c: null) => ReactNode)(null) : (p.children as ReactNode) ?? null)];
}
const find = (n: ReactNode | object, has: string): Record<string, unknown> | null => {
  if (Array.isArray(n)) { for (const c of n) { const x = find(c, has); if (x) return x; } return null; }
  if (!isValidElement(n)) return null;
  const p = n.props as Record<string, unknown>;
  return has in p ? p : find((typeof p.children === "function" ? null : p.children) as ReactNode, has);
};

describe("what a claim with its freight asks, to the cent of the database (the worked examples of pgTAP t13_claim_freight)", () => {
  const line = (over: Partial<ClaimableLine>): ClaimableLine => ({ lineId: "A", itemName: "A", unitId: "u", unitName: "u", open: 1, factor: "1", ...over });
  const rate = { rate: "2500", cif: true, credit: null, kept: true };
  it("example 2: two of B, 80.00 and 74,720 pounds", () => {
    expect(claimAsks([line({ open: 2, baseOpen: "2", ordered: "50", taken: "0", net: "2000.00", expenseTransit: "74720.00" })], { A: "2" }, rate)).toEqual({ freight: "29.89", total: "109.89", carries: true, spreads: true });
  });
  it("2c: everything", () => {
    const l = (lineId: string, n: string, net: string, e: string) => line({ lineId, open: Number(n), baseOpen: n, ordered: n, taken: "0", net, expenseTransit: e });
    expect(claimAsks([l("A", "100", "1000.00", "893333.33"), l("B", "50", "2000.00", "1786666.67")], { A: "100", B: "50" }, rate)).toEqual({ freight: "1072.00", total: "4072.00", carries: true, spreads: true });
  });
  it("after a price credit of 7.77 at 2,500.55", () => {
    expect(claimAsks([line({ open: 10, baseOpen: "10", ordered: "10", taken: "0", net: "100.00", expenseTransit: "100000.01" })], { A: "3" }, { rate: "2500.55", cif: true, credit: { left: "7.77", held: "100.00" }, kept: true })).toEqual({ freight: "12.00", total: "39.67", carries: true, spreads: true });
  });
  it("the second of three that cost 90.80", () => {
    expect(claimAsks([line({ open: 2, baseOpen: "2", ordered: "3", taken: "1", net: "90.80", expenseTransit: "1274.97" })], { A: "1" }, rate)).toEqual({ freight: "0.25", total: "30.51", carries: true, spreads: true });
  });
  it("cartons of twelve: by the pieces, not by the carton's rounded part", () => {
    expect(claimAsks([line({ open: 0.583333, baseOpen: "7", factor: "12", ordered: "12", taken: "5", net: "120.00", expenseTransit: "70000.00" })], { A: "0.5" }, rate)).toEqual({ freight: "24.00", total: "84.00", carries: true, spreads: true });
  });
  it("freight alone, and four pounds of it that are no cent; a line without its costs counts 0; nothing typed asks nothing", () => {
    const free = (e: string) => [line({ open: 10, baseOpen: "10", ordered: "10", taken: "0", net: "0.00", expenseTransit: e }), line({ lineId: "B", open: 3 })];
    expect(claimAsks(free("25000.00"), { A: "4", B: "1" }, rate)).toEqual({ freight: "4.00", total: "4.00", carries: true, spreads: true });
    expect(claimAsks(free("10.00"), { A: "4" }, rate)).toEqual({ freight: "0.00", total: "0.00", carries: true, spreads: true });
    expect(claimAsks(free("10.00"), { B: "1" }, rate)).toEqual({ freight: "0.00", total: "0.00", carries: false, spreads: true });
    expect(claimAsks(free("10.00"), { A: "x" }, rate)).toEqual({ freight: "0.00", total: "0.00", carries: true, spreads: true });
  });
});

describe("whether the freight of what is lost has goods to go to, as purchase_claim_post decides it", () => {
  const line = (lineId: string, open: string, ordered: string, taken: string, factor = "1"): ClaimableLine => ({ lineId, itemName: lineId, unitId: "u", unitName: "u", open: Number(open) / Number(factor), factor, baseOpen: open, ordered, taken, net: "100.00", expenseTransit: "50000.00" });
  const spreads = (lines: ClaimableLine[], asked: Record<string, string>, kept = false) => claimAsks(lines, asked, { rate: "2500", cif: false, credit: null, kept }).spreads;
  it("nothing arrived and all of it claimed: a loss; also what was returned or claimed before counts for nothing", () => {
    expect(spreads([line("A", "10", "10", "0")], { A: "10" })).toBe(false);
    expect(spreads([line("A", "4", "10", "6")], { A: "4" })).toBe(false);
    expect(spreads([line("A", "24", "24", "0", "12"), line("B", "3", "3", "0")], { A: "2", B: "3" })).toBe(false);
  });
  it("some arrived, some is awaited still, another line is kept, or nothing is typed: it is spread", () => {
    expect(spreads([line("A", "4", "10", "0")], { A: "4" })).toBe(true);
    expect(spreads([line("A", "10", "10", "0")], { A: "9" })).toBe(true);
    expect(spreads([line("A", "10", "10", "0"), line("B", "3", "3", "0")], { A: "10" })).toBe(true);
    expect(spreads([line("A", "10", "10", "0")], { A: "10" }, true)).toBe(true);
    expect(spreads([line("A", "10", "10", "0")], { A: "" })).toBe(true);
    expect(spreads([{ lineId: "A", itemName: "A", unitId: "u", unitName: "u", open: 10 }], { A: "10" })).toBe(true); // its figures are not known: no word of a loss
  });
});

describe("the page reads what the claim is reckoned from", () => {
  it("what was returned and claimed, and the credits not taken off yet", async () => {
    at.client = restDouble({
      purchase_line_costs: [{ company_id: "c", line_id: "l1", expense_transit: "55600.00" }], purchase_line_receipts: [{ company_id: "c", invoice_id: "i", line_id: "l1", open_qty: "3", short_qty: 2 }],
      purchase_returns: [{ company_id: "c", original_invoice_id: "i", kind: "price_credit", subtotal: 10, tax_total: 0 }, { company_id: "c", original_invoice_id: "i", kind: "goods", subtotal: 9, tax_total: 0 }],
      purchase_return_lines: [{ company_id: "c", original_line_id: "l1", base_qty: 1, net: 9 }], purchase_claims: [{ company_id: "c", invoice_id: "i", status: "open", goods_amount: 18 }, { company_id: "c", invoice_id: "i", status: "cancelled", goods_amount: 50 }],
    }).client;
    // ten for 100.00: three taken, worth 30.00 at first and 27.00 as they were netted: 3 of the 10 are off already, on 70.00 still held
    expect(await purchasesService.claimBasis("c", { id: "i", lines: [{ id: "l1", factor: 1, baseQty: 10, net: 100 }] }))
      .toEqual({ lines: { l1: { expenseTransit: "55600.00", factor: "1", baseOpen: "3", ordered: "10", taken: "3.000000", net: "100" } }, credit: { left: "7.00", held: "70.00" }, kept: false });
  });
  it("and whether a line with nothing left to come is still ours: that line is not among the dialog's", async () => {
    const read = async (short: number, back: number) => {
      at.client = restDouble({ purchase_line_costs: [], purchase_returns: [], purchase_claims: [], purchase_return_lines: back ? [{ company_id: "c", original_line_id: "l2", base_qty: back, net: 1 }] : [],
        purchase_line_receipts: [{ company_id: "c", invoice_id: "i", line_id: "l1", open_qty: "3", short_qty: 0 }, { company_id: "c", invoice_id: "i", line_id: "l2", open_qty: "0", short_qty: short }] }).client;
      return (await purchasesService.claimBasis("c", { id: "i", lines: [{ id: "l1", factor: 1, baseQty: 10, net: 100 }, { id: "l2", factor: 1, baseQty: 5, net: 100 }] })).kept;
    };
    expect([await read(0, 0), await read(2, 2), await read(5, 0), await read(2, 3)]).toEqual([true, true, false, false]); // arrived whole; one of it left; all claimed; the rest returned
  });
});

const claim: ClaimDetail = { id: "k", number: "CLM-1", status: "open", branchId: "b", supplierId: "s", supplierName: "مورد", invoiceId: "i", invoiceNumber: "PUR-1", date: "2027-01-02", currency: "USD", amount: 109.89, tax: 0, open: 0.59, openTax: 0, freight: 29.89, openFreight: 0.16,
  lastSettlement: null, requests: [], notes: null, cancelReason: null, cancelDate: null, lines: [{ lineNo: 1, itemId: "x", itemName: "سكر", unitName: "كيلو", qty: 2, reason: "damaged", net: 80, tax: 0 }],
  settlements: [{ id: "s1", lineNo: 1, outcome: "accepted", date: "2027-01-02", amount: 109.3, freight: 29.73, tax: 0, supplierRef: null, cancelled: false, returnId: "r", returnNumber: "PRT-1" }] };
describe.each(["ar", "en"] as const)("the claim's page (%s)", (l) => {
  const t = (l === "ar" ? ar : en).purchases.claims;
  const page = async (c: ClaimDetail) => { at.locale = l; return words(await ClaimView({ companyId: "c", userId: null, branch: null, claim: c, items: {}, canAct: false, today: "2027-01-02" }) as ReactNode); };
  it("says the freight of the claim, of its goods' table and of each answer", async () => {
    const w = await page(claim);
    expect(w.slice(w.indexOf(t.freightPart), w.indexOf(t.freightPart) + 3)).toEqual([t.freightPart, "29.89 $", t.freightRate]);
    expect(w.slice(w.indexOf(t.freightLine), w.indexOf(t.freightLine) + 4)).toEqual([t.freightLine, "—", "—", "29.89 $"]);
    expect(w).toContain(t.freightOf); expect(w).toContain("29.73 $");
  });
  it("and nothing of it on a claim without", async () => {
    const w = await page({ ...claim, freight: 0, openFreight: 0, settlements: [{ ...claim.settlements[0], freight: 0 }] });
    for (const x of [t.freightPart, t.freightRate, t.freightLine, t.freightOf]) expect(w).not.toContain(x);
  });
});

const note: ReturnDetail = { id: "r", number: "PRT-1", kind: "claim_credit", cancelled: false, claim: { id: "k", number: "CLM-1" }, supplierId: "s", supplierName: "مورد", originalInvoiceId: "i", originalNumber: "PUR-1", returnDate: "2027-01-02", currency: "USD", total: 109.89,
  freightAmount: 29.89, branchId: "b", subtotal: 109.89, discountTotal: 0, supplierRef: null, notes: null, warehouseName: null, taxTotal: 0, inventoryAmount: 0, cogsAmount: 0, lines: [] } as unknown as ReturnDetail;
describe.each(["ar", "en"] as const)("the supplier's paper (%s)", (l) => {
  const t = (l === "ar" ? ar : en).purchases.returns;
  const draw = async (doc: ReturnDetail) => { at.locale = l; return await ReturnView({ companyId: "c", branch: null, doc, letterhead: { labels: {} } as never }) as ReactNode; };
  const totals = (page: ReactNode) => (find(page, "totals")!.totals as { term: string; value: ReactNode }[]).map((x) => [x.term, words(x.value).join("")]);
  it("both parts above the total, in the invoice's currency alone, on the page and on the paper", async () => {
    const page = await draw(note), printed = totals(page);
    expect(printed.map((x) => x[0])).toEqual([t.goodsValue, t.freightValue, t.total]);
    expect(printed.map((x) => x[1].split(" ")[0])).toEqual(["80.00", "29.89", "109.89"]);
    expect(new Set(printed.map((x) => x[1].split(" ").slice(1).join(" "))).size).toBe(1);
    const facts = words(page);
    expect(facts.slice(facts.indexOf(t.goodsValue), facts.indexOf(t.goodsValue) + 4)).toEqual([t.goodsValue, "80.00 $", t.freightValue, "29.89 $"]);
    expect(facts.join(" ")).not.toMatch(/ج\.س|SDG|جنيه/);
  });
  it("a credit note without freight is the paper of before", async () => {
    expect(totals(await draw({ ...note, freightAmount: 0 })).map((x) => x[0])).toEqual([t.total]);
  });
});
