import path from "node:path";
import { NextIntlClientProvider, createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// The cost sheet of a shipment and the tab «الاستيراد» of the purchases reports (T013 PR 5b), their pages really run over the real client. The figures are those of the worked example; that the sheet is the
// ledger's is proved in the database (t13_import_cost). Here: who opens what, what the shell's branch does, the words of each figure, and that nobody without the cost view is sent an amount.
const at = vi.hoisted(() => ({ client: null as unknown, shell: null as unknown, en: false }));
const words = () => (at.en ? { locale: "en", messages: en } : { locale: "ar", messages: ar });
vi.mock("next-intl/server", () => ({ getLocale: async () => words().locale, getTranslations: async (ns?: string) => createTranslator({ ...words(), namespace: ns as never } as never) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); }, redirect: () => {}, useRouter: () => ({ refresh: () => {} }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => at.client }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));
import { sampleShell } from "@/app/design/sample";
import { BranchNote } from "@/components/BranchNote";
import { restDouble } from "@/lib/branch/__tests__/rest-double";

const C = sampleShell.company.id, [A, B] = sampleShell.branches.map((b) => b.id);
const ID = "aaaaaaaa-0000-4000-8000-000000000001", S = "aaaaaaaa-0000-4000-8000-000000000003", K = ["1", "2", "3", "4"].map((x) => `bbbbbbbb-0000-4000-8000-00000000000${x}`);
const kind = (i: number, code: string, name_ar: string, name_en: string, amount: number, pct: number) => ({ account_id: K[i], code, name_ar, name_en, amount, pct });
const line = (o: object) => ({ unit: "قطعة", returned: 0, open: 0, extra: 0, from_lost: 0, credit: 0, left: 0, on_the_way: 0, name_en: null, ...o });
/** example 2 of the spec at its end: one claim refused, one accepted */
const sheet = () => ({
  invoice: { id: ID, number: "PUR-MAIN-000001", date: "2026-12-27", currency: "USD", exchange_rate: 2500, total: 3000, is_import: true, incoterm: "CIF", branch_id: A, supplier: { id: S, name: "مورد الصين" }, receipt_status: "done" },
  kinds: [kind(0, "5121", "جمارك", "Customs Duties", 900000, 12), kind(1, "5122", "شحن دولي", "International Freight", 1530000, 20.4), { hidden: true, amount: 300000, pct: 4 }, kind(3, "5125", "نقل داخلي", "Haulage", 250000, 3.33)],
  lines: [line({ line_id: "l1", line_no: 1, item_id: "i1", code: "FRA", name_ar: "صنف أ", ordered: 100, received: 95, short: 5, kept: 95, goods: 2500000, claimed: -125000, total: 3487000, unit_cost: 36705.2632,
    shares: [{ account_id: K[0], amount: 300000 }, { account_id: K[1], amount: 612000 }, { hidden: true, amount: 100000 }, { account_id: K[3], amount: 100000 }] }),
  line({ line_id: "l2", line_no: 2, item_id: "i2", code: "FRB", name_ar: "صنف ب", ordered: 50, received: 48, short: 2, kept: 48, goods: 5000000, claimed: -274720, total: 6593280, unit_cost: 137360,
    shares: [{ account_id: K[0], amount: 600000 }, { account_id: K[1], amount: 918000 }, { hidden: true, amount: 200000 }, { account_id: K[3], amount: 150000 }] })] as Record<string, unknown>[],
  sums: { goods: 7500000, extra: 0, distributed: 2980000, all: 10480000, kept: 10080280, on_the_way: 0, claims_open: 0, claims_accepted: 274725, claims_refused: 125000, lost: 125000, credit: 0, returned: 0, cents: -5 },
});
const expenses = () => ({
  totals: { count: 2, amount: 1530070, distributed: 1000070, remaining: 530000 },
  groups: [{ key: ID, number: "PUR-MAIN-000001", date: "2026-12-27", count: 1, amount: 1000000, distributed: 1000000, remaining: 0 }, { key: "hidden", hidden: true, count: 1, amount: 70, distributed: 70, remaining: 0 }, { key: "none", count: 1, amount: 530000, distributed: 0, remaining: 530000 }],
  rows: [{ journal_line_id: "j1", entry_id: "e1", number: "JV-9", document_number: "IEX-MAIN-000001", source_type: "purchase_expense", source_id: "x1", date: "2026-12-28", account_id: K[1], code: "5122", name_ar: "شحن دولي", name_en: "International Freight", supplier: { id: S, name: "شركة الشحن" },
    currency: "USD", amount_currency: 600, amount: 1530000, distributed: 1000000, remaining: 530000, invoices: [{ id: ID, number: "PUR-MAIN-000001", amount: 1000000 }] },
  { journal_line_id: "j2", entry_id: "e2", number: "JV-10", document_number: null, source_type: "manual", source_id: "e2", date: "2026-12-28", account_id: K[0], code: "5121", name_ar: "جمارك", name_en: "Customs Duties", supplier: null, currency: "SDG", amount_currency: 70, amount: 70, distributed: 70,
    remaining: 0, invoices: [{ hidden: true, amount: 70 }] }],
});

const notes: boolean[] = [];
async function draw(node: ReactNode | Promise<ReactNode>): Promise<ReactNode> {
  const n = await node;
  if (Array.isArray(n)) return Promise.all(n.map((c) => draw(c as ReactNode))) as never;
  if (!isValidElement(n)) return n;
  const { type, props } = n as ReactElement<{ children?: ReactNode; scope?: unknown }>;
  if (type === BranchNote) notes.push(!!props.scope);
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return draw((type as (p: unknown) => Promise<ReactNode>)(props));
  return props.children === undefined || typeof props.children === "function" ? n : { ...n, props: { ...props, children: await draw(props.children) } } as never;
}
let urls: string[] = [], answer: unknown, error: { message: string; details?: string } | null = null;
async function open(page: string, sp: Record<string, string> = {}) {
  const d = restDouble({ companies: [{ id: C, timezone: "Africa/Khartoum" }] }, () => answer);
  at.client = { from: (t: string) => d.client.from(t), rpc: async (...a: Parameters<typeof d.client.rpc>) => { const r = await d.client.rpc(...a); return error && a[0].startsWith("report_import") ? { data: null, error: { code: "P0001", ...error }, status: 400 } : r; },
    auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } };
  urls = d.urls; notes.length = 0;
  const { default: Page } = (await import(/* @vite-ignore */ path.resolve("src/app/(app)/[companyId]", page, "page.tsx"))) as { default: (p: unknown) => ReactNode };
  const tree = await draw(Page({ params: Promise.resolve({ companyId: C, id: ID }), searchParams: Promise.resolve(sp) }));
  return renderToStaticMarkup(<NextIntlClientProvider locale={words().locale} messages={words().messages as never} timeZone="UTC">{tree}</NextIntlClientProvider>);
}
const SHEET = "purchases/invoices/[id]/cost", REPORTS = "purchases/reports";
const member = (can: Record<string, boolean>, o: object = {}) => { at.shell = { ...sampleShell, ...o, can }; };
const text = (html: string) => html.replace(/<[^>]*>/g, " ").replace(/\s+/g, " ");
const asked = (name: string) => urls.filter((u) => u.startsWith(`rpc/${name} `));
beforeEach(() => { vi.spyOn(console, "error").mockImplementation(() => {}); at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) }; at.en = false; error = null; answer = sheet(); });

describe("the cost sheet is one record", () => {
  it("is the same whatever branch the shell stands on: its own, another, or all", async () => {
    const own = await open(SHEET, { branch: A }), reads = [...urls], other = await open(SHEET, { branch: B }), readsOther = [...urls], all = await open(SHEET);
    for (const html of [own, other, all]) expect(html).toContain("PUR-MAIN-000001");
    expect(readsOther).toEqual(reads);
    expect(readsOther.filter((u) => u.includes(B))).toEqual([]);
    const plain = (s: string) => s.replaceAll(/[?&](amp;)?branch=[0-9a-f-]{36}/g, "");
    expect(plain(other)).toBe(plain(own));
    expect(other).toContain(`branch=${B}`);
  });
  it("of another branch, or of no branch at all: the same «not found», and nothing else is asked", async () => {
    error = { message: "NOT_FOUND" };
    member({ costView: true, purchaseInvoice: true }, { allBranches: false, branches: sampleShell.branches.slice(1, 2) });
    await expect(open(SHEET, { branch: B })).rejects.toThrow("not found");
    expect(urls.every((u) => u.startsWith("rpc/report_import_costs "))).toBe(true);
  });
  it("without the cost view, or without a right that reads purchases: the ordinary refusal, no read and no amount", async () => {
    for (const can of [{ purchaseInvoice: true, purchaseOrder: true }, { costView: true, purchasePayment: true }, { costView: true, periods: true }, { inventory: true, goodsReceiptPost: true }, { posUse: true }] as Record<string, boolean>[]) {
      member(can); const html = await open(SHEET);
      expect(asked("report_import_costs")).toEqual([]);
      expect(html).not.toMatch(/36,705|3,487,000|PUR-MAIN/);
    }
  });
  it("one that is not posted, or came in with its goods: the claims' sentences", async () => {
    error = { message: "VALIDATION_FAILED", details: JSON.stringify({ errors: [{ field: "invoice_id", code: "not_later" }] }) };
    expect(await open(SHEET)).toContain(ar.purchases.claims.errors.invoice_id.not_later);
    error = { message: "VALIDATION_FAILED", details: JSON.stringify({ errors: [{ field: "invoice_id", code: "not_posted", status: "cancelled" }] }) };
    expect(await open(SHEET)).toContain(ar.purchases.claims.errors.invoice_id.not_posted);
  });
});

describe("the sheet says where the money is", () => {
  it("at the end of the example: accepted, and a loss that he refused; no open claim; a kind of another branch has no name", async () => {
    const html = text(await open(SHEET)), screen = html.slice(0, html.indexOf("تكلفة شحنة")), paper = html.slice(html.indexOf("تكلفة شحنة"));
    for (const part of [screen, paper]) {
      for (const x of ["تكلفة ما بقي لنا 10,080,280", "وافق عليها المورد 274,725", "خسارة 125,000", "منها ما رفضه المورد 125,000", "فرق تقريب -5", "تكلفة الشحنة كلها", "مصروف من فرع آخر 300,000", "20.40%", "3,487,000", "36,705.26", "137,360"]) expect(part).toContain(x);
      for (const x of ["مطالبات مفتوحة", "في الطريق", "أُرجع للمورد", "خصم", "دُفع"]) expect(part).not.toContain(x);
      expect(part).toContain("ورقة داخلية: فيها تكلفة البضاعة");
    }
    expect(screen).toContain("جمارك 300,000"); expect(screen).toContain("خرج بمطالبة -125,000");
    expect(paper).not.toMatch(/توقيع|المسلِّم|المستلم/); // no signature boxes
  });
  it("nothing kept: no cost of a unit", async () => {
    const d = sheet(); d.lines = d.lines.map((l) => ({ ...l, kept: 0, total: 0, unit_cost: null })); answer = d;
    expect(text(await open(SHEET))).toContain("لم يبقَ منه شيء");
  });
  it("in English too", async () => {
    at.en = true; const html = text(await open(SHEET));
    for (const x of ["Cost of shipment PUR-MAIN-000001", "Internal paper: it shows what the goods cost", "International Freight", "of it refused by the supplier", "An expense of another branch"]) expect(html).toContain(x);
  });
});

describe("the tab «الاستيراد»", () => {
  const imp = (o: Record<string, string> = {}) => open(REPORTS, { group: "import", ...o });
  beforeEach(() => { answer = expenses(); });
  it("is narrowed to the branch of the expense, and says so", async () => {
    await imp({ branch: B, by: "invoice", state: "open", from: "2026-12-01", to: "2026-12-31" });
    expect(asked("report_import_expenses")).toHaveLength(1);
    expect(asked("report_import_expenses")[0]).toContain(`"branch_ids":["${B}"]`);
    for (const x of ['"state":"open"', '"group_by":"invoice"', '"date_from":"2026-12-01"', '"date_to":"2026-12-31"']) expect(asked("report_import_expenses")[0]).toContain(x);
    expect(notes).toEqual([true]);
    await imp(); expect(asked("report_import_expenses")[0]).not.toContain("branch_ids"); expect(notes).toEqual([false]);
  });
  it("its paper says that it is internal, in both languages; the screen does not repeat it; a period that is not read has no paper", async () => {
    const html = text(await imp()); expect(html.match(/ورقة داخلية: فيها تكلفة البضاعة/g)).toHaveLength(1);
    at.en = true; expect(text(await imp())).toContain("Internal paper: it shows what the goods cost"); at.en = false;
    expect(text(await imp({ from: "2026-12-31", to: "2026-12-01" }))).not.toContain("ورقة داخلية");
  });
  it("who closes periods and sees costs, without a right of purchases: this tab alone, and the page opens on it; a shipment is a number without a link", async () => {
    member({ costView: true, periods: true });
    for (const sp of [{}, { group: "import" }, { group: "supplier" }] as Record<string, string>[]) {
      const html = await open(REPORTS, { by: "invoice", ...sp });
      expect(asked("report_import_expenses")).toHaveLength(1); expect(asked("report_purchases_summary")).toEqual([]); expect(asked("report_ap_aging")).toEqual([]);
      expect([...html.matchAll(/group=(\w+)/g)].map((m) => m[1]).filter((x) => x !== "import")).toEqual([]);
      expect(html).toContain("PUR-MAIN-000001"); expect(html).not.toContain(`purchases/invoices/${ID}`);
    }
  });
  it("who reads purchases: the shipment leads to its sheet; what he cannot reach is an amount", async () => {
    member({ costView: true, purchaseInvoice: true, journal: true }); const html = await imp({ by: "invoice" });
    expect(html).toContain(`purchases/invoices/${ID}/cost`);
    for (const x of ["شحنة في فرع لا تراه", "لم يُوزَّع بعد", "IEX-MAIN-000001", "JV-9", "600.00 $", "1,530,070"]) expect(text(html)).toContain(x);
    answer = { ...expenses(), groups: [{ key: "none", count: 1, amount: 70, distributed: 70, remaining: 0 }] };
    expect(text(await imp({ by: "supplier" }))).toContain("بلا مورد (دُفع نقدًا أو بقيد)");
  });
  it("without the cost view, or with a right that neither posts purchases nor closes periods: not read, no amount", async () => {
    for (const can of [{ purchaseInvoice: true, periods: true }, { costView: true, purchasePayment: true }, { periods: true }, { inventory: true }] as Record<string, boolean>[]) {
      member(can); const html = await imp();
      expect(asked("report_import_expenses")).toEqual([]); expect(html).not.toContain("1,530,0");
    }
    member({ costView: true, suppliersManage: true }); expect(await open(REPORTS, { group: "day" })).not.toContain("group=import"); // nor offered
  });
  it("a period back to front is not read; the database's own refusal is said", async () => {
    expect(await imp({ from: "2026-12-31", to: "2026-12-01" })).toContain(ar.errors.form.from.after_to); expect(asked("report_import_expenses")).toEqual([]);
    error = { message: "RATE_LIMITED" }; expect(await imp()).not.toContain("1,530,0");
  });
});
