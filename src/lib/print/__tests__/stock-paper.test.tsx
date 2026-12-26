import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import CountPage from "@/app/(app)/[companyId]/inventory/counts/[id]/page";
import IssuePage from "@/app/(app)/[companyId]/inventory/issue-vouchers/[id]/page";
import OpeningPage from "@/app/(app)/[companyId]/inventory/opening/[id]/page";
import ReceiptPage from "@/app/(app)/[companyId]/inventory/receipt-vouchers/[id]/page";
import TransferPage from "@/app/(app)/[companyId]/inventory/transfers/[id]/page";
import WriteOffPage from "@/app/(app)/[companyId]/inventory/write-offs/[id]/page";
import { sampleShell } from "@/app/design/sample";
import { SLIP_DOCS, documentSlips } from "@/app/design/slips-sample";
import { ownerCtx, sampleNames } from "@/app/design/stock-sample";
import { sampleVoucher } from "@/app/design/voucher-sample";
import { VoucherDocView } from "@/features/inventory/components/stock/views-voucher-doc";
import { at, db, draw, paperOf, reads, reset, route, text } from "./paper";

// The stock papers, from the rows of the database through the page to the sheet: transfer, count, write-off, opening stock, issue and receipt
// vouchers. A storekeeper's paper never holds a cost, and a count in progress never holds the book quantity.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d", R = "aaaaaaaa-0000-4000-8000-00000000000e";
const [B1, B2] = sampleShell.branches.map((b) => b.id);
const open = (Page: unknown) => route(Page, { companyId: C, id: D });
const paper = async (Page: unknown) => paperOf(await open(Page));
const first = (table: string) => db.tables[table][0];
const when = (d: string) => `${d}T08:00:00Z`;
const voucher = (direction: string, over = {}, lineCost = {}) => ({
  voucher: { id: D, number: "VCH-9", direction, status: "posted", warehouse_id: "w1", warehouse_code: "W", warehouse_name_ar: "المخزن الكبير", branch_id: B1, branch_name_ar: "الفرع الرئيسي", reason_id: "r", reason_name_ar: "عينات", reason_name_en: null,
    note: "ملاحظة الإذن", doc_date: "2026-12-07", created_at: when("2026-12-06"), created_by: "u1", updated_at: null, updated_by: null, posted_at: when("2026-12-08"), posted_by: "u2", cancelled_at: null, cancelled_by: null, cancel_reason: null, entry_id: null, ...over },
  lines: [{ line_id: "1", line_no: 1, item_id: "i1", item_code: "CEM", item_name_ar: "أسمنت", unit_id: "u1", unit_name_ar: "كيس", factor: 1, qty: 12, base_qty: 12, batch_id: "b1", batch_no: "B-6", expiry_date: "2028-02-03", note: null,
    batches: [{ batch_id: "b1", batch_no: "B-6", expiry_date: "2028-02-03", base_qty: 12 }], cost_known: true, ...lineCost }],
});
const COST = { unit_cost: 41.15, cost_amount: 493.8 };

beforeEach(() => {
  reset();
  at.shell = sampleShell;
  db.tables = {
    companies: [{ id: C, name: "الشركة اليوم", legal_name: null, name_en: null, tax_number: "TAX-NOW", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null, logo_path: null, timezone: "Africa/Khartoum" }],
    company_members: [{ id: "m1", user_id: "u1", invited_email: "maker@x.test", role: "storekeeper", status: "active" }, { id: "m2", user_id: "u2", invited_email: "poster@x.test", role: "owner", status: "active" }],
    items: [{ id: "i1", code: "CEM", name_ar: "أسمنت", name_en: null, base_unit_id: "u1", track_batches: true, is_weighed: false }, { id: "i2", code: "REB", name_ar: "حديد", name_en: null, base_unit_id: "u2", track_batches: false, is_weighed: false }],
    units: [{ id: "u1", name_ar: "كيس", name_en: null, allows_fractions: false }, { id: "u2", name_ar: "طن", name_en: null, allows_fractions: true }],
    batches: [{ id: "b1", batch_no: "B-6", expiry_date: "2028-02-03" }],
    warehouses: [{ id: "w1", code: "W1", name_ar: "المخزن الكبير", name_en: null, branch_id: B1, is_active: true }, { id: "w2", code: "W2", name_ar: "مخزن الخرطوم", name_en: null, branch_id: B2, is_active: true }],
    stock_transfers: [{ id: D, number: "TRF-9", status: "received", source_warehouse_id: "w1", dest_warehouse_id: "w2", source_branch_id: B1, dest_branch_id: B2, note: "ملاحظة التحويل", auto_receive: false, created_at: when("2026-12-01"), created_by: "u1", sent_at: when("2026-12-02"), sent_by: "u1",
      received_at: when("2026-12-04"), received_by: "u2", cancelled_at: null, cancelled_by: null, cancel_reason: null, shortage_approved_by: null, updated_at: null, doc_date: "2026-12-03", receive_date: "2026-12-05" }],
    stock_transfer_lines: [{ id: "1", transfer_id: D, line_no: 1, item_id: "i1", unit_id: "u1", factor: 1, qty: 40, base_qty: 40, batch_id: "b1", note: "بعناية", qty_received: 38, receive_note: "كيسان ممزقان" }],
    stock_counts: [{ id: D, number: "CNT-9", status: "posted", warehouse_id: "w1", branch_id: B1, scope: { kind: "all" }, note: "جرد آخر السنة", started_at: when("2026-12-01"), started_by: "u1", submitted_at: when("2026-12-02"), submitted_by: "u1", posted_at: when("2026-12-03"), posted_by: "u2", cancelled_at: null, cancelled_by: null, cancel_reason: null }],
    stock_count_lines: [{ id: "1", count_id: D, line_no: 1, item_id: "i1", batch_id: "b1", counted_qty: 236, moves_after_qty: -2, diff_qty: -7, book_qty_at_start: 245 }, { id: "2", count_id: D, line_no: 2, item_id: "i2", batch_id: null, counted_qty: null, moves_after_qty: 0, diff_qty: null, book_qty_at_start: 9.5 }],
    stock_adjustments: [{ id: D, number: "ADJ-9", kind: "write_off", status: "posted", warehouse_id: "w1", branch_id: B1, reason: "damaged", note: "ملاحظة الإتلاف", version: 1, makers: ["u1"], doc_date: "2026-12-07", created_at: when("2026-12-06"), created_by: "u1", updated_by: null, posted_at: when("2026-12-08"), posted_by: "u2",
      approved_by: "m2", self_approved: false, cancelled_at: null, cancelled_by: null, cancel_reason: null, reverses_id: null, reversed_by_id: null, stock_adjustment_lines: [{ id: "1", line_no: 1, item_id: "i2", unit_id: "u2", factor: 1, qty: 1.25, base_qty: 1.25, batch_id: null, reason: "expired", note: "تسرّب" }] },
      { id: R, number: "ADR-4", kind: "reversal", status: "posted", posted_at: when("2026-12-11"), posted_by: "u2", stock_adjustment_lines: [] }],
    stock_openings: [{ id: D, status: "posted", entry_date: "2026-01-01", row_count: 2, created_at: when("2026-12-01"), created_by: "u1", undone_at: null, undone_by: null, undone_reason: null, branch_ids: [B1] }],
    stock_moves: [{ id: "1", source_type: "opening_stock", source_id: D, move_type: "opening", warehouse_id: "w1", item_id: "i1", batch_id: "b1", qty: 240 }, { id: "2", source_type: "opening_stock", source_id: D, move_type: "opening", warehouse_id: "w2", item_id: "i2", batch_id: null, qty: 3.5 }],
    role_permissions: [], member_branches: [], item_categories: [], categories: [],
  };
  db.rpc.stock_voucher_get = { ...voucher("receipt", {}, COST), cost_visible: true, total_cost: 493.8 };
  db.rpc.stock_transfer_destinations = [];
});
describe("the whole paper, field by field", () => {
  it("a transfer", async () => {
    expect(await paper(TransferPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW"],
      title: "إذن تحويل مخزني TRF-9",
      boxes: [
        ["بيانات الإذن", "الرقم: TRF-9", "تاريخ الإرسال: 03/12/2026", "تاريخ الاستلام: 05/12/2026", "الحالة: مُستلم"],
        ["بيانات المخزنين", "من: المخزن الكبير — الفرع الرئيسي", "إلى: مخزن الخرطوم — فرع الخرطوم"],
      ],
      status: "مُستلم",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"السطور": ["# | الصنف | التشغيلة | الوحدة | المرسل | المستلم | ملاحظة", "1 | أسمنت CEM | B‑6 · 03/02/2028 | كيس | 40 | 38 | بعناية — كيسان ممزقان"]},
      totals: {},
      words: [],
      notes: ["ملاحظة على المستند ملاحظة التحويل"],
      trail: ["أُنشئ: maker@x.test 01/12/2026 10:00", "أُرسل: maker@x.test 02/12/2026 10:00", "استُلم: poster@x.test 04/12/2026 10:00"],
      signs: ["أمين مخزن المصدر — المخزن الكبير", "المسلِّم", "المستلم"],
    });
  });
  it("a count, once posted", async () => {
    expect(await paper(CountPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW"],
      title: "محضر جرد CNT-9",
      boxes: [
        ["بيانات الجرد", "الرقم: CNT-9", "بدأ: 01/12/2026", "اعتُمد: 03/12/2026", "النطاق: كل أصناف المخزن", "الحالة: معتمد"],
        ["بيانات المخزن", "المخزن: المخزن الكبير", "الفرع: الفرع الرئيسي"],
      ],
      status: "معتمد",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"السطور": ["# | الصنف | التشغيلة | الوحدة | الدفتري عند البدء | المعدود | حركات من البدء حتى العدّ | الفرق", "1 | أسمنت CEM | B‑6 · 03/02/2028 | كيس | 245 | 236 | -2 | -7", "2 | حديد REB | — | طن | 9.5 | لم يُعدّ | 0 | —"]},
      totals: {},
      words: [],
      notes: ["ملاحظة على المستند جرد آخر السنة"],
      trail: ["بدأ: maker@x.test 01/12/2026 10:00", "أُرسل للمراجعة: maker@x.test 02/12/2026 10:00", "اعتُمد: poster@x.test 03/12/2026 10:00"],
      signs: ["القائم بالجرد", "أمين المخزن", "اعتمده"],
    });
  });
  it("a write-off", async () => {
    expect(await paper(WriteOffPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW"],
      title: "إذن إتلاف ADJ-9",
      boxes: [
        ["بيانات الإذن", "الرقم: ADJ-9", "تاريخ المستند: 07/12/2026", "تاريخ التنفيذ: 08/12/2026", "السبب: تالف", "الحالة: منفّذ"],
        ["بيانات المخزن", "المخزن: المخزن الكبير", "الفرع: الفرع الرئيسي"],
      ],
      status: "منفّذ",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"السطور": ["# | الصنف | الوحدة | الكمية | السبب | ملاحظة", "1 | حديد REB | طن | 1.25 | منتهي الصلاحية | تسرّب"]},
      totals: {},
      words: [],
      notes: ["ملاحظات ملاحظة الإتلاف"],
      trail: ["أُنشئ: maker@x.test 06/12/2026 10:00", "نُفّذ: poster@x.test 08/12/2026 10:00", "وافق: poster@x.test"],
      signs: ["أعدّه", "أمين المخزن", "اعتمده"],
    });
  });
  it("opening stock", async () => {
    expect(await paper(OpeningPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW"],
      title: "المخزون الافتتاحي",
      boxes: [
        ["بيانات المخزون الافتتاحي", "تاريخ القيد: 01/01/2026", "عدد السطور: 2", "الحالة: مطبّق"],
      ],
      status: "مطبّق",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"الكميات (بالوحدة الأساسية)": ["# | الصنف | المخزن | التشغيلة | الوحدة | الكمية", "1 | أسمنت CEM | المخزن الكبير | B‑6 · 03/02/2028 | كيس | 240", "2 | حديد REB | مخزن الخرطوم | — | طن | 3.5"]},
      totals: {},
      words: [],
      notes: [],
      trail: ["طُبّق: maker@x.test 01/12/2026 10:00"],
      signs: ["أعدّه", "أمين المخزن", "اعتمده"],
    });
  });
  it("a receipt voucher, for who may see costs", async () => {
    expect(await paper(ReceiptPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW"],
      title: "إذن استلام مخزني VCH-9",
      boxes: [
        ["بيانات الإذن", "الرقم: VCH-9", "تاريخ الإذن: 07/12/2026", "تاريخ الترحيل: 08/12/2026", "السبب: عينات", "الحالة: مرحَّل"],
        ["بيانات المخزن", "المخزن: المخزن الكبير", "الفرع: الفرع الرئيسي"],
      ],
      status: "مرحَّل",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"السطور": ["# | الصنف | الوحدة | الكمية | التشغيلة | تكلفة الوحدة | تكلفة السطر", "1 | أسمنت CEM | كيس | 12 | B‑6 · تنتهي 03/02/2028 | 41.15 | 493.80 ج.س"]},
      totals: {"إجمالي التكلفة": "493.80 ج.س"},
      words: [],
      notes: ["ملاحظات ملاحظة الإذن"],
      trail: ["أُنشئ: maker@x.test 06/12/2026 10:00", "رُحِّل: poster@x.test 08/12/2026 10:00"],
      signs: ["المسلِّم", "أمين المخزن"],
    });
  });
  it("an issue voucher: its own title and signatures", async () => {
    db.rpc.stock_voucher_get = { ...voucher("issue", {}, COST), cost_visible: true, total_cost: 493.8 };
    expect(await paper(IssuePage)).toMatchObject({ title: "إذن صرف مخزني VCH-9", totals: { "إجمالي التكلفة": "493.80 ج.س" }, signs: ["أمين المخزن", "المستلم"] });
  });
});

describe("what a member may not know is nowhere on his paper", () => {
  // even if the database sent the figures: the paper takes them only with the answer's own word that he may see costs
  it.each([["receipt", ReceiptPage], ["issue", IssuePage]] as const)("a %s voucher without the cost permission: no total, no cost of a unit or a line", async (direction, Page) => {
    db.rpc.stock_voucher_get = { ...voucher(direction, {}, COST), cost_visible: false, total_cost: 493.8 };
    const r = await open(Page);
    const p = paperOf(r);
    expect(p.totals).toEqual({});
    expect(p.tables["السطور"]).toEqual(["# | الصنف | الوحدة | الكمية | التشغيلة", "1 | أسمنت CEM | كيس | 12 | B‑6 · تنتهي 03/02/2028"]);
    for (const figure of ["493.8", "41.15"]) expect(r.html).not.toContain(figure);
  });
  it.each(["receipt", "issue"] as const)("the view itself, given a %s voucher that still carries its costs: none of them on the paper", async (direction) => {
    const doc = { ...sampleVoucher(direction, "posted", true), costVisible: false };
    const letterhead = { company: { title: "x", nameEn: null, taxNumber: null, commercialRegistration: null, contact: [], branch: [] }, logo: null, labels: { taxNumber: "", commercialRegistration: "", number: "", branch: "", status: "", phone: "", address: "" }, footer: "" };
    const p = paperOf(await draw(VoucherDocView({ ctx: ownerCtx, doc, names: sampleNames, warehouses: [], reasons: [], averages: null, letterhead })));
    expect(p.totals).toEqual({});
    expect(JSON.stringify(p)).not.toMatch(/76,200|31,800|44,400|2,650/);
  });
  it("a count in progress is blind: no book quantity and no difference", async () => {
    first("stock_counts").status = "in_progress";
    const r = await open(CountPage);
    expect(paperOf(r).tables["السطور"]).toEqual(["# | الصنف | التشغيلة | الوحدة | المعدود", "1 | أسمنت CEM | B‑6 · 03/02/2028 | كيس | 236", "2 | حديد REB | — | طن | "]);
    expect(text(r.html)).not.toContain("245");
  });
});

describe("a document that is not in force says so", () => {
  it.each([
    ["a draft transfer", TransferPage, "stock_transfers", { status: "draft" }, "مسودة", null],
    ["a cancelled transfer", TransferPage, "stock_transfers", { status: "cancelled", cancel_reason: "خطأ" }, "ملغى", "خطأ"],
    ["a cancelled count", CountPage, "stock_counts", { status: "cancelled", cancel_reason: "خطأ" }, "ملغى", "خطأ"],
    ["a draft write-off", WriteOffPage, "stock_adjustments", { status: "draft" }, "مسودة", null],
    ["a reversed write-off", WriteOffPage, "stock_adjustments", { status: "reversed", reversed_by_id: R }, "معكوس", "ADR-4"],
    ["undone opening stock", OpeningPage, "stock_openings", { status: "undone", undone_reason: "خطأ" }, "متراجَع عنه", "خطأ"],
  ] as const)("%s", async (_n, Page, table, over, word, notice) => {
    Object.assign(first(table), over);
    const p = await paper(Page);
    expect([p.status, p.mark]).toEqual([word, word]);
    if (notice) expect(p.notice).toContain(notice);
  });
  it.each([["draft", "مسودة"], ["cancelled", "ملغى"]])("a %s voucher", async (status, word) => {
    db.rpc.stock_voucher_get = { ...voucher("issue", { status, cancel_reason: "خطأ" }), cost_visible: false };
    db.rpc.stock_voucher_reason_list = { reasons: [] };
    expect(await paper(IssuePage)).toMatchObject({ status: word, mark: word });
  });
});

describe("a read that fails stops the page", () => {
  it.each([
    ["transfer", TransferPage, ["companies", "stock_transfers", "stock_transfer_lines", "items", "units", "batches", "warehouses", "company_members"]],
    ["count", CountPage, ["companies", "stock_counts", "stock_count_lines", "items", "units", "batches", "warehouses", "company_members"]],
    ["write-off", WriteOffPage, ["companies", "stock_adjustments", "items", "units", "warehouses", "company_members"]],
    ["opening stock", OpeningPage, ["companies", "stock_openings", "stock_moves", "items", "units", "batches", "warehouses", "company_members"]],
    ["voucher", ReceiptPage, ["companies", "stock_voucher_get", "company_members"]],
  ] as const)("%s: each of its reads", async (_n, Page, names) => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    for (const name of names) {
      db.fail = new Set([name]);
      reads.clear();
      const r = await open(Page);
      // a refused RPC is a sentence on the page, a broken table read an error: in both there is no paper
      expect({ name, drawn: r.html.includes('class="mz-pd ') }).toEqual({ name, drawn: false });
    }
  });
});

describe("a transfer's page and its slips (T011)", () => {
  it("received less than it sent: the page says so under its slips, not on the paper", async () => {
    db.rpc.report_stock_slips = documentSlips(SLIP_DOCS.transfer, true);
    const r = await open(TransferPage);
    expect(r.errors).toEqual([]);
    expect(text(/data-testid="transfer-shortage"[^>]*>(.*?)<\/p>/.exec(r.html)![1])).toBe("وصل أقل مما أُرسل، وشُطب الفرق في الطريق: أسمنت: أُرسل 40 ووصل 38، والفرق 2 كيس.");
    expect(/<article class="mz-pd .*?<\/article>/.exec(r.html)![0]).not.toContain("وشُطب الفرق");
  });
});
