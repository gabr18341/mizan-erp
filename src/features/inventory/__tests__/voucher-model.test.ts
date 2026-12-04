import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail } from "@/lib/actions/result";
import {
  costColumnShown, dialogRefusals, entryCost, GENERIC_BANNERS, HEADER_ERRORS, LINE_ERRORS, mulRound, planMessages, VOUCHER_MESSAGE_KEYS, voucherErrorPlan, voucherLinePayloads, voucherSignature,
} from "../components/stock/voucher-model";
import type { PlanCtx, VoucherLineDraft } from "../components/stock/voucher-model";

const line = (o: Partial<VoucherLineDraft> = {}): VoucherLineDraft => ({ key: "k1", itemId: "i1", unitId: "u1", qty: "5", batchId: "", trackBatches: false, decimals: 0, note: "", ...o });
const get = (root: unknown, path: string): unknown => path.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), root);

import realStock from "./fixtures/ci21-insufficient-stock.json";

describe("the cost column model (O27: cost only for a cost holder, only on a receipt)", () => {
  it("is shown for a receipt with inventory.cost.view and nowhere else", () => {
    expect(costColumnShown("receipt", true)).toBe(true);
    expect(costColumnShown("receipt", false)).toBe(false);
    expect(costColumnShown("issue", true)).toBe(false);
    expect(costColumnShown("issue", false)).toBe(false);
  });
  it("never sends a cost key without the permission, even if a cost was typed", () => {
    const r = voucherLinePayloads([line({ unitCost: "100", costTouched: true })], { direction: "receipt", costVisible: false });
    expect(r).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5" }] });
  });
  it("never sends a cost on an issue", () => {
    const r = voucherLinePayloads([line({ unitCost: "100", costTouched: true })], { direction: "issue", costVisible: true });
    expect(JSON.stringify(r)).not.toContain("unitCost");
  });
  it("sends a typed cost, but not an untouched prefill (the server reads the average itself)", () => {
    const o = { direction: "receipt" as const, costVisible: true };
    expect(voucherLinePayloads([line({ unitCost: "26.5", costTouched: true })], o)).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5", unitCost: "26.5" }] });
    expect(voucherLinePayloads([line({ unitCost: "26.5", costTouched: false })], o)).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5" }] });
    expect(voucherLinePayloads([line({ unitCost: "", costTouched: true })], o)).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5" }] });
  });
  it("a cost with a comma or too many decimals is refused on the line, before sending", () => {
    const r = voucherLinePayloads([line({ unitCost: "26,5", costTouched: true })], { direction: "receipt", costVisible: true });
    expect(r.ok).toBe(false);
  });
});

describe("voucherLinePayloads", () => {
  it("an issue sends the batch it names, none means the oldest first", () => {
    expect(voucherLinePayloads([line({ batchId: "b1" }), line({ key: "k2" })], { direction: "issue", costVisible: false })).toEqual({
      ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5", batchId: "b1" }, { itemId: "i1", unitId: "u1", qty: "5" }],
    });
  });
  it("a receipt never sends a batch id; a tracked item needs a batch number and an expiry", () => {
    const o = { direction: "receipt" as const, costVisible: false };
    expect(voucherLinePayloads([line({ batchId: "b1" })], o)).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5" }] });
    expect(voucherLinePayloads([line({ trackBatches: true })], o)).toEqual({ ok: false, problems: { k1: "batch" } });
    expect(voucherLinePayloads([line({ trackBatches: true, batchNo: "LB1" })], o)).toEqual({ ok: false, problems: { k1: "expiry" } });
    expect(voucherLinePayloads([line({ trackBatches: true, batchNo: " LB1 ", expiryDate: "2027-01-31" })], o)).toEqual({
      ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "5", batchNo: "LB1", expiryDate: "2027-01-31" }],
    });
  });
  it("a quantity with a comma, a fraction on a whole unit, zero or nothing is a problem on its line (R41a)", () => {
    const o = { direction: "issue" as const, costVisible: false };
    expect(voucherLinePayloads([line({ qty: "" })], o)).toMatchObject({ ok: false, problems: { k1: "qty" } });
    expect(voucherLinePayloads([line({ qty: "0" })], o)).toMatchObject({ ok: false, problems: { k1: "qty" } });
    expect(voucherLinePayloads([line({ qty: "1,5", decimals: 3 })], o)).toMatchObject({ ok: false });
    expect(voucherLinePayloads([line({ qty: "2.5", decimals: 0 })], o)).toMatchObject({ ok: false });
    expect(voucherLinePayloads([line({ qty: "2.5", decimals: 3 })], o)).toMatchObject({ ok: true });
  });
});

describe("voucherSignature (an untouched prefill is not a change)", () => {
  const head = { warehouseId: "w", reasonId: "r", note: " a " };
  const o = { direction: "receipt" as const, costVisible: true };
  it("equal for equal content, whatever the typing", () => {
    expect(voucherSignature(head, [line({ qty: "5.0" })], o)).toBe(voucherSignature({ ...head, note: "a" }, [line({ qty: "5" })], o));
  });
  it("a prefilled (untouched) cost does not change it; a typed one does", () => {
    const base = voucherSignature(head, [line()], o);
    expect(voucherSignature(head, [line({ unitCost: "9", costTouched: false })], o)).toBe(base);
    expect(voucherSignature(head, [line({ unitCost: "9", costTouched: true })], o)).not.toBe(base);
  });
  it("without the cost permission a cost never counts", () => {
    const n = { direction: "receipt" as const, costVisible: false };
    expect(voucherSignature(head, [line({ unitCost: "9", costTouched: true })], n)).toBe(voucherSignature(head, [line()], n));
  });
});

describe("mulRound and entryCost (the cost per entered unit = average per base unit x factor)", () => {
  it("multiplies exactly, rounds half up to 6 decimals, drops trailing zeros", () => {
    expect(mulRound("2640", "24")).toBe("63360");
    expect(mulRound("1.5", "2")).toBe("3");
    expect(mulRound("0.1", "0.2")).toBe("0.02");
    expect(mulRound("1.0000005", "1")).toBe("1.000001");
    expect(mulRound("1.0000004", "1")).toBe("1");
  });
  it("refuses what is not a plain decimal", () => {
    expect(mulRound("1,5", "2")).toBe("");
    expect(mulRound("-1", "2")).toBe("");
    expect(mulRound("", "2")).toBe("");
  });
  it("no known average = no prefill", () => {
    expect(entryCost(null, "12")).toBe("");
    expect(entryCost(undefined, "12")).toBe("");
    expect(entryCost("1850", "12")).toBe("22200");
  });
});

describe("voucherErrorPlan (B: every server error in plain Arabic, on its field or line)", () => {
  const ctx: PlanCtx = { costVisible: true, itemNames: { i1: "سكر", i2: "لبن" }, lines: [{ itemId: "i1", batchId: "" }, { itemId: "i2", batchId: "b1" }], day: (d) => d.split("-").reverse().join("/") };
  const plan = (code: Parameters<typeof fail>[0], detail?: unknown, c: PlanCtx = ctx) => voucherErrorPlan(fail(code, detail), c);

  it("DOCUMENT_NOT_DRAFT is quiet: no message at all", () => {
    expect(plan("DOCUMENT_NOT_DRAFT", { status: "posted" })).toEqual({ form: null, fields: {}, lines: {}, quiet: "notDraft" });
  });
  it("INSUFFICIENT_STOCK marks the line of the item and its batch with the quantities", () => {
    expect(plan("INSUFFICIENT_STOCK", { item_id: "i1", available: "5.000", requested: "12" })).toMatchObject({
      form: { key: "voucher.fixLines" }, lines: { 1: [{ key: "voucher.insufficientStock", values: { available: "5", requested: "12" } }] },
    });
    expect(plan("INSUFFICIENT_STOCK", { item_id: "i2", batch_id: "b1", available: "0", requested: "3" }).lines).toHaveProperty("2");
  });
  it("INSUFFICIENT_STOCK as the REAL RPC answered it in CI (numbers, an extra warehouse_id) reads «السطر 1: الرصيد لا يكفي: المتاح 0 والمطلوب 500»", () => {
    const { _source, ...real } = realStock as { _source: string; ok: false; code: "INSUFFICIENT_STOCK"; detail: { item_id: string } };
    void _source;
    const v = voucherErrorPlan(real, { ...ctx, itemNames: { [real.detail.item_id]: "سكر" }, lines: [{ itemId: real.detail.item_id, batchId: "" }] });
    expect(v.lines[1]).toEqual([{ key: "voucher.insufficientStock", values: { available: "0", requested: "500" } }]);
    expect(v.form).toEqual({ key: "voucher.fixLines" });
  });
  it("INSUFFICIENT_STOCK for an item on no line names the item in the banner", () => {
    expect(plan("INSUFFICIENT_STOCK", { item_id: "zz", available: "1", requested: "2" }).form).toEqual({ key: "voucher.insufficientStockItem", values: { available: "1", requested: "2", item: "" } });
  });
  it("EXPIRED_BATCH marks the line of the batch, with the date as dd/mm/yyyy", () => {
    expect(plan("EXPIRED_BATCH", { batch_id: "b1", expiry_date: "2026-10-01" }).lines[2]).toEqual([{ key: "voucher.expiredBatch", values: { date: "01/10/2026" } }]);
  });
  it("PERIOD_CLOSED names the document's date, on the date field (no banner beside it)", () => {
    expect(plan("PERIOD_CLOSED", { date: "2026-11-30" })).toEqual({ form: null, fields: { doc_date: { key: "voucher.periodClosed", values: { date: "30/11/2026" } } }, lines: {} });
    // an answer that carries no date keeps the plain banner
    expect(plan("PERIOD_CLOSED").form).toEqual({ key: "PERIOD_CLOSED" });
  });
  it("a refused post names the missing permission; cost_restricted has its own sentence", () => {
    expect(plan("INSUFFICIENT_PERMISSION", { permission: "inventory.voucher.post" }).form).toEqual({ key: "voucher.noPost" });
    expect(plan("INSUFFICIENT_PERMISSION", { permission: "inventory.cost.view" }).form).toEqual({ key: "voucher.costEdit" });
    expect(plan("INSUFFICIENT_PERMISSION", { code: "cost_restricted" }).form).toEqual({ key: "costRestricted" });
    expect(plan("INSUFFICIENT_PERMISSION").form).toEqual({ key: "INSUFFICIENT_PERMISSION" });
  });
  it("header errors go to the warehouse, reason and note fields", () => {
    const p = plan("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }, { field: "warehouse_id", code: "inactive" }] });
    expect(p.fields).toEqual({ reason_id: { key: "voucher.header.reason_id.account_not_mapped", values: {} }, warehouse_id: { key: "voucher.header.warehouse_id.inactive", values: {} } });
  });
  it("line errors go to their line; fraction errors reuse the shared sentences and carry the server's numbers", () => {
    const p = plan("VALIDATION_FAILED", { errors: [
      { line: 1, field: "qty", code: "fraction_not_allowed", unit: "حبة" }, { line: 2, field: "batch_no", code: "BATCH_REQUIRED" }, { line: 2, field: "weird", code: "x" },
    ] });
    expect(p.lines[1]).toMatchObject([{ key: "field.fraction_not_allowed", values: { unit: "حبة" } }]);
    expect(p.lines[2]).toEqual([{ key: "voucher.line.batch_no.BATCH_REQUIRED" }, { key: "field.invalid" }]);
  });
  it("a missing cost tells a cost holder to type it and anyone else to ask for it", () => {
    const e = { errors: [{ line: 1, field: "unit_cost", code: "cost_required", item_id: "i1" }] };
    expect(plan("VALIDATION_FAILED", e).lines[1][0].key).toBe("voucher.line.cost.cost_required");
    expect(plan("VALIDATION_FAILED", e, { ...ctx, costVisible: false }).lines[1][0].key).toBe("voucher.line.cost.cost_required_nocost");
  });
  it("an unknown error becomes a generic sentence, never the raw code or message", () => {
    const p = plan("VALIDATION_FAILED", { errors: [{ field: "mystery", code: "boom" }] });
    expect(p.form).toEqual({ key: "voucher.internal" });
    expect(voucherErrorPlan(undefined, ctx).form).toEqual({ key: "network" });
    expect(plan("UNKNOWN").form).toEqual({ key: "UNKNOWN" });
    expect(plan("DUPLICATE", { field: "request_id" }).form).toEqual({ key: "voucher.requestConflict" });
  });
  it("planMessages turns the plan into the sentences of the screen", () => {
    const view = planMessages(plan("INSUFFICIENT_STOCK", { item_id: "i1", available: "5", requested: "12" }), (m) => `${m.key}|${JSON.stringify(m.values ?? {})}`);
    expect(view.form).toBe("voucher.fixLines|{}");
    expect(view.lines[1]).toContain("voucher.insufficientStock");
    expect(view.quiet).toBeUndefined();
  });
});

describe("every message the plan can produce exists, in Arabic and in English", () => {
  for (const [loc, msgs] of [["ar", ar], ["en", en]] as const) {
    it(`errors.* keys (${loc})`, () => {
      const errors = msgs.errors as unknown;
      const missing = VOUCHER_MESSAGE_KEYS.filter((k) => typeof get(errors, k) !== "string" || get(errors, k) === "");
      expect(missing).toEqual([]);
    });
  }
  it("the tables behind the keys cover each field the schema can name", () => {
    expect(Object.keys(HEADER_ERRORS)).toEqual(expect.arrayContaining(["warehouse_id", "reason_id", "note"]));
    expect(Object.keys(LINE_ERRORS)).toEqual(expect.arrayContaining(["item_id", "qty", "batch_no", "expiry_date", "unit_cost"]));
  });
  it("the Arabic sentences are not codes: no latin snake_case words leak into them", () => {
    const arErrors = ar.errors as unknown;
    for (const k of VOUCHER_MESSAGE_KEYS) expect(String(get(arErrors, k))).not.toMatch(/[a-z]+_[a-z_]+/);
  });
});

describe("every refusal of posting (sv-a-report §4) reaches the dialog as its own plain sentence", () => {
  const ctx: PlanCtx = { costVisible: true, itemNames: { i1: "سكر" }, lines: [{ itemId: "i1", batchId: "" }], day: (d) => d };
  const say = (loc: { errors: unknown }, m: { key: string; values?: Record<string, string | number> }) => String(get(loc.errors, m.key) ?? `MISSING:${m.key}`);
  const GENERIC = new Set(["VALIDATION_FAILED", "voucher.internal", "voucher.fixLines"]);
  // [name, result]: each post-time code of the contract
  const CASES: [string, Parameters<typeof fail>[0], unknown][] = [
    ["reason_id/account_not_mapped", "VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }] }],
    ["reason_id/account_invalid", "VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_invalid" }] }],
    ["reason_id/inactive", "VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "inactive" }] }],
    ["warehouse_id/inactive", "VALIDATION_FAILED", { errors: [{ field: "warehouse_id", code: "inactive" }] }],
    ["warehouse_id/inactive (engine shape)", "VALIDATION_FAILED", { errors: [{ field: "warehouse_id", code: "inactive", warehouse_id: "w1" }] }],
    ["warehouse_id/transit", "VALIDATION_FAILED", { errors: [{ field: "warehouse_id", code: "transit", warehouse_id: "w1" }] }],
    ["request_id/conflict", "VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] }],
    ["unit_cost/cost_required", "VALIDATION_FAILED", { errors: [{ line: 1, field: "unit_cost", code: "cost_required", item_id: "i1" }] }],
    ["expiry_date/conflict", "VALIDATION_FAILED", { errors: [{ line: 1, field: "expiry_date", code: "conflict" }] }],
    ["INSUFFICIENT_STOCK", "INSUFFICIENT_STOCK", { item_id: "i1", available: "1", requested: "2" }],
    ["EXPIRED_BATCH", "EXPIRED_BATCH", { batch_id: "b", expiry_date: "2026-10-01" }],
    ["PERIOD_CLOSED", "PERIOD_CLOSED", { date: "2026-11-30" }],
    ["INSUFFICIENT_PERMISSION post", "INSUFFICIENT_PERMISSION", { permission: "inventory.voucher.post" }],
    ["BRANCH_OUT_OF_SCOPE", "BRANCH_OUT_OF_SCOPE", undefined],
    ["NOT_FOUND", "NOT_FOUND", undefined],
    ["DUPLICATE request_id", "DUPLICATE", { field: "request_id" }],
  ];
  for (const [name, code, detail] of CASES) {
    for (const [lang, loc] of [["ar", ar], ["en", en]] as const) {
      it(`${name} (${lang}): a specific sentence, never blank, never generic alone`, () => {
        const plan = voucherErrorPlan(fail(code, detail), ctx);
        const view = planMessages(plan, (m) => say(loc, m));
        const shown = [view.form ?? "", ...dialogRefusals(view, (n) => `#${n}`)].filter(Boolean);
        expect(shown.length).toBeGreaterThan(0);
        expect(shown.join(" ")).not.toContain("MISSING:");
        // the specific sentence: either a field/line message, or a banner that is not one of the generic ones
        const specific = Object.keys(plan.fields).length > 0 || Object.keys(plan.lines).length > 0 || (plan.form !== null && !GENERIC.has(plan.form.key));
        expect(specific).toBe(true);
      });
    }
  }
  it("a refused reason or warehouse is listed in the dialog even when it is the only refusal", () => {
    const view = planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }] }), ctx), (m) => say(ar, m));
    expect(dialogRefusals(view, (n) => `السطر ${n}`)).toEqual([ar.errors.voucher.header.reason_id.account_not_mapped]);
  });
});

describe("the generic banner is not shown above a specific refusal", () => {
  it("only the «check the marked fields» banners are generic", () => {
    expect([...GENERIC_BANNERS].sort()).toEqual(["VALIDATION_FAILED", "voucher.fixLines"]);
  });
});

describe("planMessages marks a banner that is only generic", () => {
  const ctx: PlanCtx = { costVisible: true, itemNames: {}, lines: [], day: (d) => d };
  it("a header refusal alone has a generic banner; a specific one has none", () => {
    const hdr = planMessages(voucherErrorPlan(fail("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }] }), ctx), (m) => m.key);
    expect(hdr.genericForm).toBe(true);
    expect(Object.keys(hdr.fields)).toEqual(["reason_id"]);
    const period = planMessages(voucherErrorPlan(fail("PERIOD_CLOSED", { date: "2026-11-30" }), ctx), (m) => m.key);
    expect(period.genericForm).toBeUndefined();
  });
});
