import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import ListPage from "@/app/(app)/[companyId]/inventory/slips/page";
import SlipPage from "@/app/(app)/[companyId]/inventory/slips/[slip]/page";
import SlipPrintPage from "@/app/(app)/[companyId]/inventory/slips/[slip]/print/page";
import { WithSlips } from "@/app/(app)/[companyId]/with-slips";
import { sampleShell } from "@/app/design/sample";
import { SLIP_DOCS, documentSlips, noSlips, sampleSlip, sampleSlips, shiftSales } from "@/app/design/slips-sample";
import { sampleNames, sampleTransferReceived, W } from "@/app/design/stock-sample";
import { readSlips } from "@/features/inventory/slip-read";
import { transferShortages } from "@/lib/inventory/slips";
import type { Json } from "@/types/database";
import { at, db, draw, paperOf, reset, route, text } from "./paper";

// The stock slips (T011) from the answer of report_stock_slips through the real pages to the screen and the sheet. The sheet carries no price, cost or
// total, whoever prints it; the screen carries a value only when the answer does.
const C = sampleShell.company.id;
const slipOf = (doc: string, over = {}) => ({ companyId: C, slip: readSlips(sampleSlip(doc, true)).rows[0].id, ...over });
const VALUES = ["611900", "611,900", "433400", "433,400", "123000", "123,000", "44,400", "11,100", "418,350", "153,500"];
let answer: (f: Record<string, unknown>) => Json;
const cannot = (...off: string[]) => { at.shell = { ...sampleShell, can: { ...sampleShell.can, ...Object.fromEntries(off.map((k) => [k, false])) } }; };

beforeEach(() => {
  reset();
  at.shell = sampleShell;
  db.tables = {
    companies: [{ id: C, name: "بقالة الأمل", legal_name: null, name_en: "Al-Amal Grocery", tax_number: "TAX-1", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null, logo_path: null, timezone: "Africa/Khartoum" }],
    company_members: Object.values(sampleNames.people).map((p) => ({ id: p.memberId, user_id: p.userId, invited_email: p.email, role: p.role, status: "active" })),
    warehouses: Object.values(sampleNames.warehouses).map((w) => ({ id: w.id, code: w.code, name_ar: w.nameAr, name_en: w.nameEn, branch_id: w.branchId, is_active: true })),
    items: [{ id: "i1", code: "SUG1", name_ar: "سكر", name_en: null }],
  };
  answer = (f) => (f.lines ? sampleSlip(String(f.source_id), true) : f.shift_id ? shiftSales(true) : f.source_id ? documentSlips(String(f.source_id), true) : sampleSlips(true));
  db.rpc.report_stock_slips = (a: Record<string, unknown>) => answer(a.p_filters as Record<string, unknown>);
});
const askedSlips = () => db.asked.filter((a) => a.name === "report_stock_slips").map((a) => a.args.p_filters);

describe("the printed slip", () => {
  it("field by field: the source and its number, the warehouse, the other side, items, units, quantities, batches, two signatures", async () => {
    for (const Page of [SlipPage, SlipPrintPage]) {
      const p = paperOf(await route(Page, slipOf(SLIP_DOCS.sale)));
      expect(p).toMatchObject({
        company: ["بقالة الأمل", "Al-Amal Grocery", "الرقم الضريبي: TAX-1"], title: "إذن صرف", status: null, totals: {}, words: [], amount: null,
        boxes: [["بيانات الإذن", "المصدر: فاتورة مبيعات", "رقم المستند: INV‑MAIN‑000150", "التاريخ: 24/12/2026"], ["بيانات المخزن", "المخزن: المخزن الرئيسي", "الفرع: الفرع الرئيسي", "العميل: مطعم النيل الأزرق"]],
        signs: ["أمين المخزن", "المستلم"],
      });
      expect(p.tables["الأصناف"][0]).toBe("# | الصنف | الوحدة | الكمية | التشغيلة | الانتهاء");
      expect(p.tables["الأصناف"]).toHaveLength(5);
      expect(p.tables["الأصناف"][4]).toMatch(/^4 \| سكر الأمل 1 كيلو SUG1 \| كرتونة \| 2 \| — \| —$/);
    }
  });
  it("no price, cost or total on it, though the one who prints sees the cost", async () => {
    for (const [Page, doc] of [[SlipPage, SLIP_DOCS.sale], [SlipPrintPage, SLIP_DOCS.sale], [SlipPage, SLIP_DOCS.shift]] as const) {
      const { html, errors } = await route(Page, slipOf(doc));
      expect(errors).toEqual([]);
      const sheet = /<article class="mz-pd .*?<\/article>/.exec(html)![0];
      for (const v of VALUES) expect(sheet).not.toContain(v);
      expect(text(sheet)).not.toMatch(/القيمة|التكلفة|السعر|الإجمالي|ج\.س/);
    }
    // the same page's screen does show it: the test above is not empty
    expect((await route(SlipPage, slipOf(SLIP_DOCS.sale))).html).toContain("611,900");
  });
  it("a receipt is signed by the storekeeper and who hands over, and names where the goods come from; each signature has its name and date", async () => {
    const r = await route(SlipPrintPage, slipOf(SLIP_DOCS.transfer));
    const p = paperOf(r);
    expect([p.title, p.signs]).toEqual(["إذن إضافة", ["أمين المخزن", "المسلِّم"]]);
    expect(p.boxes[1]).toContain("من مخزن: المخزن الرئيسي");
    expect([...r.html.matchAll(/mz-pd__sign-field">(.*?)<\/p>/g)].map((m) => m[1])).toEqual(["الاسم", "التاريخ", "الاسم", "التاريخ"]);
  });
  it.each([["ar", "ملغى", /أُلغي مستند هذا الإذن أو عُكس/], ["en", "Cancelled", /was cancelled or reversed/]] as const)("the issue slip of an invoice cancelled since is void on paper and said on screen (%s); the slip that brought the goods back is not", async (lang, word, notice) => {
    at.locale = lang;
    const of = (direction: "in" | "out") => { answer = () => sampleSlip(SLIP_DOCS.cancelled, true, direction); return { companyId: C, slip: readSlips(answer({})).rows[0].id }; };
    for (const Page of [SlipPage, SlipPrintPage]) {
      const p = paperOf(await route(Page, of("out")));
      expect([p.status, p.mark]).toEqual([word, word]);
      expect(p.notice).toMatch(notice);
      expect(paperOf(await route(Page, of("in"))).mark).toBeNull();
    }
    const { html } = await route(SlipPage, of("out"));
    expect(text(html.replace(/<article.*<\/article>/, ""))).toMatch(notice);
  });
  it("in English", async () => {
    at.locale = "en";
    const p = paperOf(await route(SlipPrintPage, slipOf(SLIP_DOCS.sale)));
    expect([p.title, p.signs]).toEqual(["Issue slip", ["Storekeeper", "Received by"]]);
    expect(p.boxes[1]).toContain("Customer: Blue Nile Restaurant");
    expect(p.tables.Items[4]).toContain("Al-Amal sugar 1 kg SUG1 | Carton | 2");
  });
});

describe("one slip's page", () => {
  it("asks for that slip alone, and says not found for an address that is none", async () => {
    await route(SlipPage, slipOf(SLIP_DOCS.sale));
    expect(askedSlips()).toEqual([{ source_id: SLIP_DOCS.sale, source_type: "sales_invoice", warehouse_ids: [W.main], direction: "out", lines: true, limit: 1 }]);
    db.asked = [];
    expect((await route(SlipPage, slipOf(SLIP_DOCS.sale, { slip: "x" }))).errors).toEqual(["not found"]);
    expect(askedSlips()).toEqual([]);
    answer = () => noSlips(true);
    expect((await route(SlipPage, slipOf(SLIP_DOCS.sale))).errors).toEqual(["not found"]);
  });
  it("a shift opens to its sales, each a slip", async () => {
    const { html, errors } = await route(SlipPage, slipOf(SLIP_DOCS.shift));
    expect(errors).toEqual([]);
    expect(askedSlips()[1]).toEqual({ shift_id: SLIP_DOCS.shift, warehouse_ids: [W.main], direction: "out", limit: 50 });
    expect([...html.matchAll(/data-testid="sale-(MAIN1-\d+)"/g)].map((m) => m[1])).toEqual(["MAIN1-000512", "MAIN1-000511", "MAIN1-000510", "MAIN1-000509"]);
    expect(html).toContain(`/${C}/inventory/reports/item-card?item=SUG1`);
  });
  it("no inventory area: refused before anything is read", async () => {
    cannot("inventory");
    for (const Page of [ListPage, SlipPage, SlipPrintPage]) await route(Page, slipOf(SLIP_DOCS.sale));
    expect(db.asked).toEqual([]);
  });
});

describe("the list", () => {
  const rows = (html: string) => [...html.matchAll(/<tr[^>]*data-testid="slip-([^"]+)"[^>]*>(.*?)<\/tr>/g)].map((m) => ({ id: m[1], html: m[2], text: text(m[2]) }));
  it("a row for each slip: its source leads to its document, its button to the slip; the two buttons create", async () => {
    const { html, errors } = await route(ListPage, { companyId: C });
    expect(errors).toEqual([]);
    const all = rows(html);
    expect(all).toHaveLength(16);
    const sale = all.find((r) => r.id.includes(SLIP_DOCS.sale))!;
    expect(sale.html).toContain(`href="/${C}/sales/invoices/${SLIP_DOCS.sale}"`);
    expect(sale.html).toContain(`href="/${C}/inventory/slips/${sale.id}"`);
    expect(sale.text).toContain("611,900");
    expect(all.find((r) => r.id.includes(SLIP_DOCS.other))!.text).toContain("مصدر آخر");
    expect(html).toContain(`/${C}/inventory/receipt-vouchers/new`);
    expect(html).toContain(`/${C}/inventory/issue-vouchers/new`);
  });
  it("without the cost the answer has no value, and the page neither a column nor a word of it", async () => {
    cannot("costView", "salesCreate", "salesPost", "salesCancel", "receiptPost", "returnPost", "reports");
    answer = () => sampleSlips(false);
    const { html } = await route(ListPage, { companyId: C });
    expect(text(html)).not.toMatch(/القيمة|التكلفة/);
    const sale = rows(html).find((r) => r.id.includes(SLIP_DOCS.sale))!;
    expect(sale.text).toContain("INV‑MAIN‑000150");
    expect(sale.html, "the number alone").not.toContain("/sales/invoices/");
  });
  it("a value that comes without the permission is not read either", () => {
    const leaked = { ...(sampleSlips(true) as Record<string, Json>), cost_visible: false } as Json;
    expect(JSON.stringify(readSlips(leaked))).not.toContain('"value"');
  });
  it("tags the slip of a cancelled document and its reversal", async () => {
    const both = rows((await route(ListPage, { companyId: C })).html).filter((r) => r.id.includes(SLIP_DOCS.cancelled));
    expect(both.map((r) => [r.id.split(".").at(-1), /mz-tag">([^<]+)</.exec(r.html)?.[1]])).toEqual([["in", "إلغاء"], ["out", "ملغى"]]);
  });
  it("a part of a number with more matches than are read: it says so, and never «nothing» alone", async () => {
    expect((await route(ListPage, { companyId: C }, { number: "INV" })).html).not.toContain("اكتب جزءاً أطول من الرقم");
    answer = () => sampleSlips(true, undefined, false, { number_cut: true });
    expect((await route(ListPage, { companyId: C }, { number: "INV" })).html).toContain("اكتب جزءاً أطول من الرقم");
  });
  it("offers the Excel file of what is shown: its filters and branch, not its place in the list; none when nothing was read", async () => {
    const B = sampleShell.branches[0].id;
    const { html } = await route(ListPage, { companyId: C }, { source: "pos", branch: B, after: "eyJhdCI6IngifQ" });
    expect(html).toContain(`href="/api/inventory/slips/export?source=pos&amp;branch=${B}&amp;company=${C}"`);
    expect((await route(ListPage, { companyId: C }, { source: "x" })).html).not.toContain("slips/export");
  });
  it("a shift for who may not know its times: the till alone", async () => {
    const all = sampleSlips(true) as { rows: { shift: object | null }[] };
    answer = () => ({ ...all, rows: all.rows.map((r) => ({ ...r, shift: r.shift ? { terminal_code: "MAIN1" } : null })) }) as Json;
    const { html, errors } = await route(ListPage, { companyId: C });
    expect(errors).toEqual([]);
    expect(rows(html)[0].text).toMatch(/نقطة البيع · وردية MAIN1 ?4 عمليات/);
  });
  it("sends the filters it was given, the item by its id", async () => {
    await route(ListPage, { companyId: C }, { source: "pos", direction: "out", item: "SUG1", from: "2026-12-01", number: "٠٠٠٥" });
    expect(askedSlips()).toEqual([{ source: "pos", direction: "out", item_id: "i1", from: "2026-12-01", number: "0005", limit: 50 }]);
  });
  it("a refused filter is said at its field and nothing is read", async () => {
    for (const q of [{ from: "31/02/2026" }, { item: "NOPE" }, { warehouse: "aaaaaaaa-0000-4000-8000-0000000000f1" }, { source: "x" }]) {
      if ("item" in q) db.tables.items = [];
      db.asked = [];
      const { html } = await route(ListPage, { companyId: C }, q as unknown as Record<string, string>);
      expect(askedSlips(), JSON.stringify(q)).toEqual([]);
      expect(html).toContain('aria-invalid="true"');
    }
  });
  it("empty: says so, with the two buttons", async () => {
    answer = () => noSlips(true);
    expect(text((await route(ListPage, { companyId: C })).html)).toMatch(/لا حركات في هذه الفترة\. إذن إضافة ?إذن صرف$/);
  });
});

describe("the slips inside a document", () => {
  const section = (moved = true) => draw(<WithSlips companyId={C} sp={{}} sourceId={SLIP_DOCS.transfer} moved={moved}>doc</WithSlips>);
  it("a line for each warehouse and direction, each with its slip and its paper; none on the document's own paper", async () => {
    const { html } = await section();
    expect(askedSlips()).toEqual([{ source_id: SLIP_DOCS.transfer, limit: 100 }]);
    expect([...html.matchAll(/<li>(.*?)<\/li>/g)].map((m) => text(m[1]))).toEqual([expect.stringMatching(/^إضافة ?مخزن الخرطوم ?صنفان ?اطبع$/), expect.stringMatching(/^صرف ?المخزن الرئيسي ?صنفان ?اطبع$/)]);
    expect([...html.matchAll(/href="([^"]+\/print)"/g)]).toHaveLength(2);
    expect(html).toContain("mz-no-print");
  });
  it("a draft asks nothing; a document that moved nothing, and a member without the area, show nothing", async () => {
    await section(false);
    expect(askedSlips()).toEqual([]);
    answer = () => noSlips(true);
    expect(text((await section()).html)).toBe("doc");
    cannot("inventory");
    db.asked = [];
    expect(text((await section()).html)).toBe("doc");
    expect(db.asked).toEqual([]);
  });
  it("a failed read says so and leaves the document standing", async () => {
    db.fail.add("report_stock_slips");
    const { html, errors } = await section();
    expect(errors).toEqual([]);
    expect(text(html), "under the section's heading, naming what failed").toMatch(/^doc ?الأذون المخزنية ?تعذّرت قراءة الأذون المخزنية لهذا المستند/);
  });
  it("a transfer that arrived short says sent, received and the difference in one line; a whole one says nothing", async () => {
    const short = transferShortages(sampleTransferReceived, sampleNames);
    expect(short.map((x) => [x.sent, x.received, x.missing])).toEqual([["40", "38", "2"]]);
    const { html } = await draw(<WithSlips companyId={C} sp={{}} sourceId={SLIP_DOCS.transfer} moved shortages={short}>doc</WithSlips>);
    expect(text(/data-testid="transfer-shortage"[^>]*>(.*?)<\/p>/.exec(html)![1])).toMatch(/^وصل أقل مما أُرسل، وشُطب الفرق في الطريق: .+: أُرسل 40 ووصل 38، والفرق 2 .+\.$/);
    expect(transferShortages({ ...sampleTransferReceived, lines: sampleTransferReceived.lines.map((l) => ({ ...l, qtyReceived: l.qty })) }, sampleNames)).toEqual([]);
    expect(transferShortages({ ...sampleTransferReceived, status: "sent" }, sampleNames)).toEqual([]);
    expect((await section()).html).not.toContain("transfer-shortage");
  });
});
