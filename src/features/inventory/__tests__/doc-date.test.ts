import { describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from, auth: { getClaims: async () => ({ data: { claims: { sub: "u1" } }, error: null }) } }) }));

import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { docDatePayload, docDateSignature, DOC_DATE_ERRORS, followCompanyDay, initialDocDate, isPastDay, LINE_DATE_ERRORS, nextDay, receiveMin, rowAtPosition, storedDateChanged, withoutDateError } from "../components/stock/doc-date";
import { docErrorsOf } from "../components/stock/doc-errors";
import { docSignature, transferHead, writeOffHead } from "../components/stock/stock-model";
import { dialogRefusals, HEADER_ERRORS, planMessages, voucherErrorPlan, voucherSignature } from "../components/stock/voucher-model";
import type { PlanCtx } from "../components/stock/voucher-model";
import { readVoucherDetail, readVoucherList } from "../voucher-read";
import { adjustmentSaveSchema, transferReceiveSchema, transferSaveSchema, voucherSaveSchema } from "../schemas";
import { makeStockService } from "../service";
import type { InventoryRepo, StockRepo } from "../repository";

const TODAY = "2026-12-04";
const C = "11111111-1111-4111-8111-111111111111";
const W = "22222222-2222-4222-8222-222222222222";
const R = "33333333-3333-4333-8333-333333333333";
const I = "44444444-4444-4444-8444-444444444444";
const U = "55555555-5555-4555-8555-555555555555";
const get = (root: unknown, path: string): unknown => path.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), root);

describe("which date is sent (the decision: every date but today; today is left out so the draft posts on the day it is posted)", () => {
  it("a past day is sent as it is", () => {
    expect(docDatePayload("2026-11-26", TODAY)).toBe("2026-11-26");
    expect(docDatePayload("2026-12-03", TODAY)).toBe("2026-12-03");
  });
  it("today, empty and unfinished entries are never sent", () => {
    for (const d of [TODAY, "", "26/11/2026", "2026-1-1"]) expect(docDatePayload(d, TODAY)).toBeUndefined();
    expect(docDatePayload(TODAY, "")).toBeUndefined();
  });
  it("a day after the server's today is SENT, never turned into «today»: the database answers `future` itself", () => {
    expect(docDatePayload("2026-12-05", TODAY)).toBe("2026-12-05");
    expect(docDatePayload("2027-01-01", TODAY)).toBe("2027-01-01");
  });
  it("isPastDay compares whole days (the company's today is given, never read here)", () => {
    expect(isPastDay("2026-12-03", TODAY)).toBe(true);
    expect(isPastDay(TODAY, TODAY)).toBe(false);
    expect(isPastDay("2026-12-03", "")).toBe(false);
  });
  it("the field starts from the stored date; a draft without one starts empty (then fills itself with today)", () => {
    expect(initialDocDate("2026-11-26")).toBe("2026-11-26");
    expect(initialDocDate(null)).toBe("");
    expect(initialDocDate(undefined)).toBe("");
    expect(initialDocDate("garbage")).toBe("");
  });
  it("a receipt is never dated before its send", () => {
    expect(receiveMin("2026-12-01")).toBe("2026-12-01");
    expect(receiveMin(null)).toBeUndefined();
  });
});

describe("the device's clock never decides (today is the server's day, passed in)", () => {
  // the server says today is 2026-12-04; the phone thinks it is another day. The field fills itself with the SERVER day, whatever the phone says.
  const SERVER = "2026-12-04";
  it("a phone one day AHEAD (its «today» is 12-05): the filled day is the server's, nothing is sent; a typed 12-05 is sent, so the server refuses it as future", () => {
    expect(docDatePayload(SERVER, SERVER)).toBeUndefined();
    expect(docDatePayload("2026-12-05", SERVER)).toBe("2026-12-05");
    expect(isPastDay("2026-12-05", SERVER)).toBe(false);
  });
  it("a phone one day BEHIND (its «today» is 12-03): the real today can be chosen and is not sent; the phone's 12-03 is a past day and is sent", () => {
    expect(docDatePayload(SERVER, SERVER)).toBeUndefined();
    expect(docDatePayload("2026-12-03", SERVER)).toBe("2026-12-03");
    expect(isPastDay("2026-12-03", SERVER)).toBe(true);
  });
  it("a tab left open across midnight: the day is the server's of the last render, so the filled day stays «today» (no flip to unsaved) until a re-read brings the new day", () => {
    const head = { warehouseId: "w", reasonId: "r", note: "", docDate: SERVER };
    const o = { direction: "issue" as const, costVisible: false, today: SERVER };
    expect(voucherSignature(head, [], o)).toBe(voucherSignature({ ...head, docDate: "" }, [], o));
    // after the re-read the server day is 12-05: the same stored (undated) draft is still the same content
    expect(voucherSignature({ ...head, docDate: "" }, [], { ...o, today: "2026-12-05" })).toBe(voucherSignature({ ...head, docDate: "" }, [], o));
  });
  it("the company day is computed on the server from companies.timezone, not from a constant (two zones a day apart give two days)", async () => {
    const repo = (tz: string) => ({ companyTimezone: vi.fn(async () => tz) }) as unknown as StockRepo;
    const now = new Date("2026-12-04T23:30:00Z");
    vi.useFakeTimers(); vi.setSystemTime(now);
    try {
      const ahead = await makeStockService(repo("Pacific/Kiritimati"), {} as InventoryRepo).companyDay(C);
      const behind = await makeStockService(repo("Pacific/Pago_Pago"), {} as InventoryRepo).companyDay(C);
      expect(ahead).toEqual({ timezone: "Pacific/Kiritimati", today: "2026-12-05" });
      expect(behind).toEqual({ timezone: "Pacific/Pago_Pago", today: "2026-12-04" });
    } finally { vi.useRealTimers(); }
  });
});

describe("nextDay (the first day a document may take after a count)", () => {
  it("steps over month and year ends", () => {
    expect(nextDay("2026-12-01")).toBe("2026-12-02");
    expect(nextDay("2026-11-30")).toBe("2026-12-01");
    expect(nextDay("2026-12-31")).toBe("2027-01-01");
    expect(nextDay("2028-02-28")).toBe("2028-02-29");
    expect(nextDay("garbage")).toBe("");
  });
});

describe("the date in a draft's signature: the default fill is not an unsaved change", () => {
  const head = { warehouseId: "w", reasonId: "r", note: "" };
  const o = { direction: "issue" as const, costVisible: false, today: TODAY };
  it("a draft saved without a date and the same screen after the field filled itself with today are the same", () => {
    expect(docDateSignature(TODAY, TODAY)).toBe(docDateSignature("", TODAY));
    expect(voucherSignature({ ...head, docDate: TODAY }, [], o)).toBe(voucherSignature({ ...head, docDate: "" }, [], o));
    expect(docSignature(writeOffHead({ warehouseId: "w", reason: "damaged", note: "", docDate: TODAY }, TODAY), [])).toBe(docSignature(writeOffHead({ warehouseId: "w", reason: "damaged", note: "", docDate: "" }, TODAY), []));
    const b = () => "b";
    expect(docSignature(transferHead({ sourceWarehouseId: "a", destWarehouseId: "c", staged: false, note: "", docDate: TODAY }, b, TODAY), []))
      .toBe(docSignature(transferHead({ sourceWarehouseId: "a", destWarehouseId: "c", staged: false, note: "", docDate: "" }, b, TODAY), []));
  });
  it("choosing a past day, or changing a stored one, is a change", () => {
    expect(voucherSignature({ ...head, docDate: "2026-11-26" }, [], o)).not.toBe(voucherSignature({ ...head, docDate: "" }, [], o));
    expect(voucherSignature({ ...head, docDate: "2026-11-26" }, [], o)).not.toBe(voucherSignature({ ...head, docDate: "2026-11-27" }, [], o));
    expect(docSignature(writeOffHead({ warehouseId: "w", reason: "damaged", note: "", docDate: "2026-11-26" }, TODAY), [])).not.toBe(docSignature(writeOffHead({ warehouseId: "w", reason: "damaged", note: "" }, TODAY), []));
  });
});

describe("the schemas carry an optional document date", () => {
  const lines = [{ itemId: I, unitId: U, qty: "3" }];
  const cases: [string, { safeParse: (v: unknown) => { success: boolean; data?: unknown } }, Record<string, unknown>][] = [
    ["voucher", voucherSaveSchema, { companyId: C, direction: "issue", warehouseId: W, reasonId: R, lines }],
    ["write-off", adjustmentSaveSchema, { companyId: C, warehouseId: W, reason: "damaged", lines }],
    ["transfer", transferSaveSchema, { companyId: C, sourceWarehouseId: W, destWarehouseId: R, lines }],
    ["receipt", transferReceiveSchema, { companyId: C, transferId: W, requestId: R, lines: [{ lineId: I, qtyReceived: "1" }] }],
  ];
  for (const [name, schema, base] of cases) {
    it(`${name}: without a date nothing changes; with one it comes through; empty means none`, () => {
      expect((schema.safeParse(base).data as { docDate?: string }).docDate).toBeUndefined();
      expect((schema.safeParse({ ...base, docDate: "2026-11-26" }).data as { docDate?: string }).docDate).toBe("2026-11-26");
      expect((schema.safeParse({ ...base, docDate: "" }).data as { docDate?: string }).docDate).toBeUndefined();
    });
    it(`${name}: an impossible date is left to the database's own «invalid» (shown under the field), only an absurd size is refused here`, () => {
      expect(schema.safeParse({ ...base, docDate: "2026-02-31" }).success).toBe(true);
      expect(schema.safeParse({ ...base, docDate: "x".repeat(41) }).success).toBe(false);
    });
  }
});

describe("the payloads sent to the RPCs", () => {
  const ok = <T,>(data: T) => ({ ok: true as const, data, warnings: [] });
  const repo = () => {
    const r = {
      voucherSaveDraft: vi.fn(async () => ok({ id: "v" })), adjustmentSaveDraft: vi.fn(async () => ok({ id: "a" })), transferSaveDraft: vi.fn(async () => ok({ id: "t" })),
      transferReceive: vi.fn(async () => ok({ status: "received" })),
    };
    return r as unknown as StockRepo & typeof r;
  };
  const svc = (r: StockRepo) => makeStockService(r, {} as InventoryRepo);
  const lines = [{ itemId: I, unitId: U, qty: "3" }];
  const sent = (m: { mock: { calls: unknown[][] } }) => m.mock.calls.at(-1)?.[1] as Record<string, unknown>;

  it("a voucher, write-off and transfer draft carry doc_date when given, and no key at all when not", async () => {
    const r = repo();
    await svc(r).saveVoucher({ companyId: C, requestId: R, direction: "receipt", warehouseId: W, reasonId: R, docDate: "2026-11-26", lines } as never);
    expect(sent(r.voucherSaveDraft).doc_date).toBe("2026-11-26");
    await svc(r).saveAdjustment({ companyId: C, requestId: R, warehouseId: W, reason: "damaged", docDate: "2026-11-26", lines } as never);
    expect(sent(r.adjustmentSaveDraft).doc_date).toBe("2026-11-26");
    await svc(r).saveTransfer({ companyId: C, requestId: R, sourceWarehouseId: W, destWarehouseId: R, docDate: "2026-11-26", lines } as never);
    expect(sent(r.transferSaveDraft).doc_date).toBe("2026-11-26");
    // an untouched default (today) reaches the service as undefined: the key is not there
    await svc(r).saveVoucher({ companyId: C, requestId: R, direction: "receipt", warehouseId: W, reasonId: R, docDate: docDatePayload(TODAY, TODAY), lines } as never);
    expect(sent(r.voucherSaveDraft)).not.toHaveProperty("doc_date");
    await svc(r).saveAdjustment({ companyId: C, requestId: R, warehouseId: W, reason: "damaged", lines } as never);
    expect(sent(r.adjustmentSaveDraft)).not.toHaveProperty("doc_date");
    await svc(r).saveTransfer({ companyId: C, requestId: R, sourceWarehouseId: W, destWarehouseId: R, lines } as never);
    expect(sent(r.transferSaveDraft)).not.toHaveProperty("doc_date");
  });
  it("an edit of a draft whose stored past date is untouched sends it again (an edit without it clears it)", async () => {
    const r = repo();
    await svc(r).saveVoucher({ companyId: C, id: W, direction: "issue", warehouseId: W, reasonId: R, docDate: docDatePayload(initialDocDate("2026-11-26"), TODAY), lines } as never);
    expect(sent(r.voucherSaveDraft)).toMatchObject({ id: W, doc_date: "2026-11-26" });
  });
  it("the receipt sends doc_date in the object form of p_lines, only for a past day", async () => {
    const r = repo();
    const body = { companyId: C, transferId: W, requestId: R, lines: [{ lineId: I, qtyReceived: "1" }] };
    await svc(r).receiveTransfer({ ...body, docDate: "2026-12-02" } as never);
    expect(r.transferReceive).toHaveBeenLastCalledWith(C, W, { request_id: R, doc_date: "2026-12-02", lines: [{ line_id: I, qty_received: "1" }] }, null);
    await svc(r).receiveTransfer(body as never);
    expect(r.transferReceive).toHaveBeenLastCalledWith(C, W, { request_id: R, lines: [{ line_id: I, qty_received: "1" }] }, null);
    expect(sent(r.transferReceive as never)).not.toHaveProperty("doc_date");
  });
});

describe("the readers keep the document date beside the real timestamps", () => {
  it("a voucher row and detail read doc_date (null on a draft without one)", () => {
    const row = { id: "1", number: "ISS-1", direction: "issue", status: "posted", created_at: "2026-11-28T08:00:00Z", posted_at: "2026-11-28T08:20:00Z", doc_date: "2026-11-26" };
    const list = readVoucherList({ rows: [row, { ...row, id: "2", status: "draft", posted_at: null, doc_date: null }], has_more: false, cost_visible: false });
    expect(list.rows.map((r) => [r.docDate, r.createdAt, r.postedAt])).toEqual([["2026-11-26", "2026-11-28T08:00:00Z", "2026-11-28T08:20:00Z"], [null, "2026-11-28T08:00:00Z", null]]);
    expect(readVoucherDetail({ voucher: row, lines: [], cost_visible: false })?.docDate).toBe("2026-11-26");
    expect(readVoucherDetail({ voucher: { ...row, doc_date: null }, lines: [], cost_visible: false })?.docDate).toBeNull();
  });
});

// ---------------------------------------------------------------- the error mapping, table-driven in both languages
/** a translator over the `errors` namespace of one language (what the app's useTranslations("errors") gives) */
const translator = (loc: { errors: unknown }): ErrorsTranslator => {
  // the real ICU formatter of the app (the sentences use {x, select, ...}), with a visible marker for a missing key
  const t = createTranslator({ locale: loc === ar ? "ar" : "en", messages: loc, namespace: "errors", onError: () => undefined, getMessageFallback: ({ key }: { key: string }) => `MISSING:${key}` } as never) as unknown as ErrorsTranslator;
  t.has = (key: string) => typeof get(loc.errors, key) === "string";
  return t;
};
const LANGS = [["ar", ar], ["en", en]] as const;

describe("every date refusal is a plain sentence on the date field (transfer, write-off and receive dialogs)", () => {
  const detailOf = (code: string) => ({ errors: [{ field: "doc_date", code }] });
  for (const code of DOC_DATE_ERRORS) {
    for (const [lang, loc] of LANGS) {
      it(`doc_date/${code} (${lang}): its own sentence on the field, not the generic one`, () => {
        const te = translator(loc);
        const e = docErrorsOf(te, fail("VALIDATION_FAILED", detailOf(code)), false, { dateEditable: true });
        expect(e.fields.doc_date).not.toBe(te("dateClock"));
        expect(e.fields.doc_date).toBeTruthy();
        expect(e.fields.doc_date).not.toContain("MISSING:");
        expect(e.fields.doc_date).not.toBe(te("field.invalid"));
        expect(e.fields.doc_date).not.toMatch(/doc_date|before_send|before_original/);
        // the banner never stays «check the fields»: the same sentence is said at the form level when nothing else is marked
        expect(e.form).toBe(e.fields.doc_date);
      });
    }
  }
  for (const [lang, loc] of LANGS) {
    it(`PERIOD_CLOSED (${lang}) names the document's date as dd/mm/yyyy, on the field and as the banner, where the date can be changed`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("PERIOD_CLOSED", { date: "2026-11-26" }), false, { dateEditable: true });
      expect(e.form).toContain("26/11/2026");
      expect(e.fields.doc_date).toBe(e.form);
      expect(e.form).not.toBe(te("PERIOD_CLOSED"));
      expect(e.form).not.toContain("MISSING:");
      expect(e.form).toBe(te("periodClosedOn", { date: "26/11/2026" }));
    });
    it(`PERIOD_CLOSED (${lang}) where there is no date to change (counts, opening, cancel, reversal) names the date and offers no other date`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("PERIOD_CLOSED", { date: "2026-11-26" }));
      expect(e.form).toBe(te("periodClosedDate", { date: "26/11/2026" }));
      expect(e.fields).toEqual({});
      expect(te("periodClosedDate")).not.toMatch(/اختر|pick|choose/i);
    });
    it(`before_send / before_original (${lang}) on a screen with no date (cancel, reversal) is a clock problem, never «receive before send»`, () => {
      const te = translator(loc);
      for (const code of ["before_send", "before_original"]) {
        const e = docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [{ field: "doc_date", code }] }));
        expect(e.form).toBe(te("dateClock"));
      }
    });
    it(`PERIOD_CLOSED without a date (${lang}) keeps the general sentence and marks no field`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("PERIOD_CLOSED"));
      expect(e).toMatchObject({ form: te("PERIOD_CLOSED"), fields: {} });
    });
  }
  it("the Arabic sentences tell the person what to do", () => {
    const te = translator(ar);
    expect(te("fieldAt.doc_date.future")).toMatch(/اختر/);
    expect(te("fieldAt.doc_date.before_send")).toMatch(/الإرسال/);
    expect(te("periodClosedOn", { date: "26/11/2026" })).toMatch(/المحاسب/);
  });
});

describe("the voucher plan maps the date refusals (save and post dialogs)", () => {
  const ctx: PlanCtx = { costVisible: true, itemNames: {}, lines: [], day: (d) => d.split("-").reverse().join("/") };
  const say = (loc: { errors: unknown }, m: { key: string; values?: Record<string, string | number> }) => {
    const raw = get(loc.errors, m.key);
    return typeof raw === "string" ? raw.replace(/\{(\w+)\}/g, (_, k: string) => String(m.values?.[k] ?? "")) : `MISSING:${m.key}`;
  };
  it("the voucher date has its refusals under the header list (both languages are tested through VOUCHER_MESSAGE_KEYS)", () => {
    expect(HEADER_ERRORS.doc_date).toEqual(["future", "invalid", "no_fiscal_period", "before_count", "before_opening"]);
  });
  for (const code of ["future", "invalid", "no_fiscal_period"]) {
    for (const [lang, loc] of LANGS) {
      it(`doc_date/${code} (${lang}) sits on the date field`, () => {
        const view = planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [{ field: "doc_date", code }] }), ctx), (m) => say(loc, m));
        expect(Object.keys(view.fields)).toEqual(["doc_date"]);
        expect(view.fields.doc_date).not.toContain("MISSING:");
        expect(view.fields.doc_date.length).toBeGreaterThan(10);
      });
    }
  }
  for (const [lang, loc] of LANGS) {
    it(`PERIOD_CLOSED (${lang}) names the date on the field and leaves no banner beside it`, () => {
      const view = planMessages(voucherErrorPlan(fail("PERIOD_CLOSED", { date: "2026-11-26" }), ctx), (m) => say(loc, m));
      expect(view.fields.doc_date).toContain("26/11/2026");
      expect(view.form).toBeNull();
    });
  }
  it("an unknown date code is never shown raw", () => {
    const view = planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [{ field: "doc_date", code: "zzz" }] }), ctx), (m) => say(ar, m));
    expect(JSON.stringify(view)).not.toContain("zzz");
  });
});

describe("the new texts exist in both languages", () => {
  const KEYS = [
    "errors.periodClosedOn", "errors.periodClosedDate", "errors.dateClock", "errors.fieldAt.doc_date.no_fiscal_period", "errors.fieldAt.doc_date.before_count", "errors.fieldAt.doc_date.before_opening",
    "errors.voucher.header.doc_date.no_fiscal_period", "errors.voucher.header.doc_date.before_count", "errors.voucher.header.doc_date.before_opening", "errors.fieldAt.doc_date.future", "errors.fieldAt.doc_date.invalid", "errors.fieldAt.doc_date.before_send", "errors.fieldAt.doc_date.before_original",
    "errors.voucher.header.doc_date.future", "errors.voucher.header.doc_date.invalid", "errors.voucher.periodClosed",
    "inventory.stock.common.docDate", "inventory.stock.common.docDatePast", "inventory.stock.common.docDateUnset",
    "inventory.stock.vouchers.docDate", "inventory.stock.vouchers.columns.docDate", "inventory.stock.vouchers.facts.docDate", "inventory.stock.vouchers.facts.docDateUnset",
    "inventory.stock.writeOffs.docDate", "inventory.stock.writeOffs.columns.created", "inventory.stock.writeOffs.facts.created", "inventory.stock.writeOffs.facts.posted",
    "inventory.stock.transfers.sendDate", "inventory.stock.transfers.receiveDate", "inventory.stock.transfers.receiveDateHint", "inventory.stock.transfers.columns.docDate",
    "inventory.stock.transfers.columns.created", "inventory.stock.transfers.facts.sendDate", "inventory.stock.transfers.facts.sendDateUnset", "inventory.stock.transfers.facts.receiveDate",
    "inventory.stock.transfers.facts.created",
  ];
  for (const [lang, loc] of LANGS) {
    it(`${lang}: every key is a sentence`, () => {
      for (const k of KEYS) expect(typeof get(loc, k), k).toBe("string");
    });
  }
  it("the hint on a past date says what is judged on today's position, without cost words (the client namespaces carry none)", () => {
    for (const loc of [ar, en]) expect(String(get(loc, "inventory.stock.common.docDatePast"))).not.toMatch(/متوسط التكلفة|آخر تكلفة|تكلفة الوحدة|Average cost|Last cost|Unit cost/);
    expect(String(get(ar, "inventory.stock.common.docDatePast"))).toMatch(/اليوم/);
    expect(String(get(en, "inventory.stock.common.docDatePast"))).toMatch(/today/i);
  });
  it("the period sentences name the date placeholder", () => {
    for (const loc of [ar, en]) {
      expect(String(get(loc, "errors.periodClosedOn"))).toContain("{date}");
      expect(String(get(loc, "errors.voucher.periodClosed"))).toContain("{date}");
    }
  });
});

// ---------------------------------------------------------------- the refusals of a date that clashes with a posted count or an opening balance
describe("before_count / before_opening: said on the date, naming the item, the count and the first allowed day", () => {
  const COUNT = { line: 1, field: "doc_date", code: "before_count", count_id: "c1", count_number: "CNT-MAIN-000007", count_date: "2026-12-01" };
  const OPENING = { line: 2, field: "doc_date", code: "before_opening", opening_date: "2026-01-01" };
  const items = ["سكر الأمل", "لبن بودرة"];
  const vctx: PlanCtx = { costVisible: true, itemNames: { i1: items[0], i2: items[1] }, lines: [{ itemId: "i1", batchId: "" }, { itemId: "i2", batchId: "" }], day: (d) => d.split("-").reverse().join("/") };
  const say = (loc: { errors: unknown }, m: { key: string; values?: Record<string, string | number> }) => translator(loc)(m.key, m.values);
  it("the line codes are the contract's two", () => {
    expect([...LINE_DATE_ERRORS]).toEqual(["before_count", "before_opening"]);
  });
  for (const [lang, loc] of LANGS) {
    it(`documents with the hook mapping (${lang}): before_count names the item, the count number, its date, and suggests the day after`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [COUNT] }), false, { dateEditable: true, lineItem: (n) => items[n - 1] });
      expect(e.fields.doc_date).toContain(items[0]);
      expect(e.fields.doc_date).toContain("CNT-MAIN-000007");
      expect(e.fields.doc_date).toContain("01/12/2026");
      expect(e.fields.doc_date).toContain("02/12/2026");
      expect(e.fields.doc_date).not.toMatch(/MISSING:|\{\w+\}|before_count/);
      // not a line error: the lines of the document stay clean, and the banner says the same thing (never «check the fields» alone)
      expect(e.lines).toEqual({});
      expect(e.form).toBe(e.fields.doc_date);
    });
    it(`documents with the hook mapping (${lang}): before_opening names the item and its opening date`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [OPENING] }), false, { dateEditable: true, lineItem: (n) => items[n - 1] });
      expect(e.fields.doc_date).toContain(items[1]);
      expect(e.fields.doc_date).toContain("01/01/2026");
      expect(e.fields.doc_date).not.toMatch(/MISSING:|\{\w+\}|before_opening/);
    });
    it(`documents (${lang}): several refused lines are said together on the one date; other line errors keep their lines`, () => {
      const te = translator(loc);
      const e = docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [COUNT, OPENING, { line: 1, field: "qty", code: "invalid" }] }), false, { dateEditable: true, lineItem: (n) => items[n - 1] });
      expect(e.fields.doc_date).toContain(items[0]);
      expect(e.fields.doc_date).toContain(items[1]);
      expect(Object.keys(e.lines)).toEqual(["1"]);
    });
    it(`voucher plan (${lang}): before_count / before_opening / no_fiscal_period reach the date field, never voucher.internal`, () => {
      const view = planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [COUNT, OPENING] }), vctx), (m) => say(loc, m));
      expect(view.fields.doc_date).toContain(items[0]);
      expect(view.fields.doc_date).toContain("CNT-MAIN-000007");
      expect(view.fields.doc_date).toContain("02/12/2026");
      expect(view.fields.doc_date).toContain(items[1]);
      expect(view.fields.doc_date).toContain("01/01/2026");
      expect(JSON.stringify(view)).not.toMatch(/MISSING:|\{\w+\}/);
      expect(view.lines).toEqual({});
      const shown = [view.form ?? "", ...dialogRefusals(view, (n) => `#${n}`)].filter(Boolean).join(" ");
      expect(shown).toContain("CNT-MAIN-000007");
      expect(planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [COUNT] }), vctx), (m) => m.key).form).not.toBe("voucher.internal");
    });
    it(`the first allowed day (${lang}) is in the Arabic / English sentence the person reads`, () => {
      const te = translator(loc);
      const v = { item: "X", count: "C1", date: "01/12/2026", next: "02/12/2026", today: "no", named: "no", warehouse: "" };
      expect(te("fieldAt.doc_date.before_count", v)).toContain("02/12/2026");
      expect(te("fieldAt.doc_date.before_opening", { ...v, date: "01/01/2026" })).toContain("01/01/2026");
    });
  }
});

describe("a stale date refusal is dropped when the date changes", () => {
  it("removes the date's own sentence from the fields and from the banner that only repeated it", () => {
    const e = { form: "S", fields: { doc_date: "S", note: "N" }, lines: {}, rows: {} };
    expect(withoutDateError(e)).toEqual({ form: null, fields: { note: "N" }, lines: {}, rows: {} });
  });
  it("keeps a banner about something else, and leaves errors with no date sentence alone", () => {
    expect(withoutDateError({ form: "OTHER", fields: { doc_date: "S" } })).toEqual({ form: "OTHER", fields: {} });
    const none = { form: "F", fields: { note: "N" } };
    expect(withoutDateError(none)).toBe(none);
  });
});

describe("splitting doc-errors out of the hook kept the routing of the existing documents", () => {
  const te = translator(ar);
  it("a line error goes to its line, joined with ' · ' when a line has several; a row error to its row and field; a field error to its field", () => {
    const e = docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [
      { line: 2, field: "qty", code: "invalid" }, { line: 2, field: "batch_id", code: "invalid" }, { row: 3, field: "qty", code: "invalid" }, { field: "note", code: "invalid" },
    ] }));
    expect(Object.keys(e.lines)).toEqual(["2"]);
    expect(e.lines[2].split(" · ")).toHaveLength(2);
    expect(Object.keys(e.rows)).toEqual(["3"]);
    expect(Object.keys(e.rows[3])).toEqual(["qty"]);
    expect(Object.keys(e.fields)).toEqual(["note"]);
  });
  it("network gives the network sentence only; ok and undefined give no errors", () => {
    expect(docErrorsOf(te, undefined, true)).toEqual({ form: te("network"), fields: {}, lines: {}, rows: {} });
    expect(docErrorsOf(te, { ok: true, data: null, warnings: [] })).toEqual({ form: null, fields: {}, lines: {}, rows: {} });
    expect(docErrorsOf(te, undefined)).toEqual({ form: null, fields: {}, lines: {}, rows: {} });
  });
  it("a validation error that only names a field becomes the banner; one with a line keeps the generic banner", () => {
    expect(docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [{ field: "note", code: "invalid" }] })).form).toBe(te("fieldAt.note.invalid") === "MISSING:fieldAt.note.invalid" ? te("field.invalid") : te("fieldAt.note.invalid"));
    expect(docErrorsOf(te, fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "qty", code: "invalid" }] })).form).toBe(te("VALIDATION_FAILED"));
  });
  it("a code with no field detail is its own sentence", () => {
    expect(docErrorsOf(te, fail("NOT_FOUND")).form).toBe(te("NOT_FOUND"));
    expect(docErrorsOf(te, fail("PERIOD_CLOSED")).form).toBe(te("PERIOD_CLOSED"));
  });
});

describe("the suggested day is never after the company's day (the count may be today or yesterday)", () => {
  const TODAY_SAY = { ar: "أرّخ المستند باليوم", en: "date the document today" } as const;
  const OR_LATER = { ar: "أو ما بعده", en: "or later" } as const;
  const count = (count_date: string) => ({ line: 1, field: "doc_date", code: "before_count", count_id: "c1", count_number: "CNT-1", count_date });
  const said = (loc: typeof ar | typeof en, errors: unknown[], opts: Parameters<typeof docErrorsOf>[3]) =>
    docErrorsOf(translator(loc), fail("VALIDATION_FAILED", { errors }), false, { dateEditable: true, lineItem: () => "X", ...opts }).fields.doc_date ?? "";
  for (const [lang, loc] of LANGS) {
    it(`count posted TODAY (${lang}): the only valid day is today, said as «today» with its date, never tomorrow`, () => {
      const t = said(loc, [count("2026-12-04")], { today: "2026-12-04" });
      expect(t).toContain(TODAY_SAY[lang]);
      expect(t).toContain("04/12/2026");
      expect(t).not.toContain("05/12/2026");
      expect(t).not.toContain(OR_LATER[lang]);
    });
    it(`count posted YESTERDAY (${lang}): the day after is today, offered explicitly`, () => {
      const t = said(loc, [count("2026-12-03")], { today: "2026-12-04" });
      expect(t).toContain(TODAY_SAY[lang]);
      expect(t).toContain("04/12/2026");
    });
    it(`an older count (${lang}) keeps «the day after or later»`, () => {
      const t = said(loc, [count("2026-12-01")], { today: "2026-12-04" });
      expect(t).toContain("02/12/2026");
      expect(t).toContain(OR_LATER[lang]);
      expect(t).not.toContain(TODAY_SAY[lang]);
    });
    it(`month end and year end (${lang}): the day after rolls over and is still clamped`, () => {
      expect(said(loc, [count("2026-11-30")], { today: "2026-12-04" })).toContain("01/12/2026");
      expect(said(loc, [count("2025-12-31")], { today: "2026-01-05" })).toContain("01/01/2026");
      expect(said(loc, [count("2026-12-31")], { today: "2026-12-31" })).toContain("31/12/2026");
      expect(said(loc, [count("2026-02-28")], { today: "2026-03-01" })).toContain("01/03/2026");
    });
    it(`the voucher plan (${lang}) clamps the same way`, () => {
      const ctx: PlanCtx = { costVisible: true, itemNames: { i1: "X" }, lines: [{ itemId: "i1", batchId: "" }], day: (d) => d.split("-").reverse().join("/"), today: "2026-12-04" };
      const text = (d: string) => planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [count(d)] }), ctx), (m) => translator(loc)(m.key, m.values)).fields.doc_date;
      expect(text("2026-12-04")).toContain(TODAY_SAY[lang]);
      expect(text("2026-12-03")).toContain("04/12/2026");
      expect(text("2026-12-01")).toContain(OR_LATER[lang]);
    });
    it(`the opening balance sentence is not clamped (${lang}): its day is the earliest allowed`, () => {
      const t = said(loc, [{ line: 1, field: "doc_date", code: "before_opening", opening_date: "2026-12-04" }], { today: "2026-12-04" });
      expect(t).toContain("04/12/2026");
    });
  }
});

describe("a refusal from the destination of an auto-received send names that warehouse", () => {
  const dest = { line: 1, field: "doc_date", code: "before_count", count_id: "c1", count_number: "CNT-9", count_date: "2026-12-01", warehouse_id: "wd" };
  const source = { ...dest, warehouse_id: undefined };
  const names = (id: string) => (id === "wd" ? "مخزن الخرطوم" : undefined);
  const say = (loc: typeof ar | typeof en, e: unknown, warehouse?: (id: string) => string | undefined) =>
    docErrorsOf(translator(loc), fail("VALIDATION_FAILED", { errors: [e] }), false, { dateEditable: true, lineItem: () => "X", today: "2026-12-04", warehouse }).fields.doc_date ?? "";
  it("ar: «في مخزن …» when warehouse_id is present, «في هذا المخزن» when it is not", () => {
    expect(say(ar, dest, names)).toContain("في مخزن مخزن الخرطوم");
    expect(say(ar, dest, names)).not.toContain("في هذا المخزن");
    expect(say(ar, source, names)).toContain("في هذا المخزن");
    expect(say(ar, source, names)).not.toContain("في مخزن");
  });
  it("en: «in warehouse …» when warehouse_id is present, «in this warehouse» when it is not", () => {
    expect(say(en, dest, names)).toContain("in warehouse مخزن الخرطوم");
    expect(say(en, source, names)).toContain("in this warehouse");
  });
  it("an id the screen cannot name keeps the plain wording (never an empty name)", () => {
    expect(say(ar, dest, () => undefined)).toContain("في هذا المخزن");
    expect(say(ar, dest)).toContain("في هذا المخزن");
  });
  it("the opening sentence names it too", () => {
    expect(say(ar, { line: 1, field: "doc_date", code: "before_opening", opening_date: "2026-01-01", warehouse_id: "wd" }, names)).toContain("في مخزن مخزن الخرطوم");
  });
  it("a receipt's line is the 1-based position in the lines it sent, not the transfer's line number", () => {
    const rows = [{ lineId: "a", lineNo: 1 }, { lineId: "b", lineNo: 2 }, { lineId: "c", lineNo: 3 }];
    const sent = [{ lineId: "c" }, { lineId: "a" }];
    expect(rowAtPosition(sent, rows, 1)?.lineNo).toBe(3);
    expect(rowAtPosition(sent, rows, 2)?.lineNo).toBe(1);
    expect(rowAtPosition(sent, rows, 3)).toBeUndefined();
  });
});

describe("a tab left open past midnight (a re-read with a new company day, the editor not remounted)", () => {
  it("a field that only holds the day it filled itself with moves on to the new day, so the draft is not «unsaved» and no past day is sent", () => {
    const next = followCompanyDay("2026-12-04", "2026-12-04", "2026-12-05");
    expect(next).toEqual({ docDate: "2026-12-05", filledOn: "2026-12-05" });
    expect(docDatePayload(next.docDate, "2026-12-05")).toBeUndefined();
    const head = { warehouseId: "w", reasonId: "r", note: "", docDate: next.docDate };
    const o = { direction: "issue" as const, costVisible: false, today: "2026-12-05" };
    expect(voucherSignature(head, [], o)).toBe(voucherSignature({ ...head, docDate: "" }, [], o));
  });
  it("a day the person chose (not the fill) stays, and is still sent as a past day", () => {
    expect(followCompanyDay("2026-12-04", null, "2026-12-05")).toEqual({ docDate: "2026-12-04", filledOn: null });
    expect(docDatePayload("2026-12-04", "2026-12-05")).toBe("2026-12-04");
  });
  it("another value than the filled one stays; the same company day changes nothing; a bad day is ignored", () => {
    expect(followCompanyDay("2026-12-01", "2026-12-04", "2026-12-05")).toEqual({ docDate: "2026-12-01", filledOn: "2026-12-04" });
    expect(followCompanyDay("2026-12-04", "2026-12-04", "2026-12-04")).toEqual({ docDate: "2026-12-04", filledOn: "2026-12-04" });
    expect(followCompanyDay("2026-12-04", "2026-12-04", "")).toEqual({ docDate: "2026-12-04", filledOn: "2026-12-04" });
  });
  it("it follows more than one midnight", () => {
    const one = followCompanyDay("2026-12-04", "2026-12-04", "2026-12-05");
    expect(followCompanyDay(one.docDate, one.filledOn, "2026-12-06").docDate).toBe("2026-12-06");
  });
});

describe("the stored date of a draft changing drops what was said about the old one (after a save)", () => {
  it("different date: stale; same date or both unset: not", () => {
    expect(storedDateChanged(null, "2026-12-01")).toBe(true);
    expect(storedDateChanged("2026-12-01", "2026-12-02")).toBe(true);
    expect(storedDateChanged("2026-12-01", null)).toBe(true);
    expect(storedDateChanged("2026-12-01", "2026-12-01")).toBe(false);
    expect(storedDateChanged(null, undefined)).toBe(false);
  });
});

describe("an invalid companies.timezone does not break the stock pages", () => {
  it("falls back to the default zone, logs on the server, and still gives a company day", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => undefined);
    try {
      const svc = makeStockService({ companyTimezone: vi.fn(async () => "Not/AZone") } as unknown as StockRepo, {} as InventoryRepo);
      const day = await svc.companyDay(C);
      expect(day.timezone).toBe("Africa/Khartoum");
      expect(day.today).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      expect(log).toHaveBeenCalledOnce();
      expect(String(log.mock.calls[0][0])).toContain("Not/AZone");
    } finally { log.mockRestore(); }
  });
});
