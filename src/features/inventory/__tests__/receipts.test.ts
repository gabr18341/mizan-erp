import { createTranslator } from "next-intl";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { firstPart, receiptParts, restIn, unreceivedQuery } from "@/lib/inventory/receipts";
import { canReadGoodsReceipts, inventorySections } from "@/lib/nav/sections";
import type { ShellPermissions } from "@/types/platform";
import type { ReceiptLine } from "@/types/receipt";
import { receiptErrorsOf } from "../components/receipts/receipt-errors";
import { unreceivedTable } from "../export";
import { readReceiptLoad, readUnreceived, unreceivedRpcFilters } from "../receipt-read";
import type { InventoryRepo, StockRepo } from "../repository";
import { receiptNoteSchema } from "../schemas";
import { makeStockService } from "../service";

vi.mock("../repository", () => ({ inventoryRepo: {}, reportRepo: {}, settingsRepo: {}, stockRepo: {}, OVERRIDABLE_PERMISSIONS: [] }));

const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const PC = U(7), CTN = U(8);
const line = (x: Partial<ReceiptLine> = {}): ReceiptLine => ({ invoiceLineId: U(5), lineNo: 1, itemId: "i", code: "S1", nameAr: "سكر", nameEn: null, unitId: CTN,
  units: [{ unitId: CTN, nameAr: "كرتونة", nameEn: null, factor: "24", allowsFractions: false }, { unitId: PC, nameAr: "حبة", nameEn: null, factor: "1", allowsFractions: false }],
  ordered: "100", received: "0", short: "0", remaining: "100", remainingBase: "2400", trackBatches: false, ...x });
const part = (unitId: string, qty: string, batchNo = "", expiryDate = "") => ({ key: `${unitId}${qty}`, unitId, qty, batchNo, expiryDate });

describe("the receiving form's arithmetic", () => {
  it("«98 cartons and 7 pieces» is two parts of one line; the rest in another unit when it is whole there", () => {
    expect(receiptParts(line(), [part(CTN, "98"), part(PC, "٧")])).toEqual([{ invoiceLineId: U(5), unitId: CTN, qty: "98" }, { invoiceLineId: U(5), unitId: PC, qty: "7" }]);
    expect([restIn(line(), PC), restIn(line({ remainingBase: "7" }), CTN)]).toEqual(["2400", ""]);
  });
  it("a line starts at all that is left; 7 pieces of a carton of 24 start as pieces, so what is offered is never refused", () => {
    expect(firstPart(line())).toMatchObject({ unitId: CTN, qty: "100" });
    const odd = line({ remaining: "0.291667", remainingBase: "7" });
    expect(firstPart(odd)).toMatchObject({ unitId: PC, qty: "7" });
    expect(receiptParts(odd, [firstPart(odd)])).toEqual([{ invoiceLineId: U(5), unitId: PC, qty: "7" }]);
  });
  it("never above what is left, all the parts together, to the last piece", () => {
    expect(receiptParts(line(), [part(CTN, "99"), part(PC, "24")])).toHaveLength(2);
    expect(receiptParts(line(), [part(CTN, "99"), part(PC, "25")])).toBe("over");
    expect(receiptParts(line(), [part(CTN, "100.000001")])).toBe("over");
  });
  it("an empty or zero part does not go; a word is not a quantity; the same unit twice is one line", () => {
    expect(receiptParts(line(), [part(CTN, ""), part(PC, "0")])).toEqual([]);
    expect([receiptParts(line(), [part(CTN, "-1")]), receiptParts(line(), [part(CTN, "abc")]), receiptParts(line(), [part(CTN, "1.1234567")])]).toEqual(["invalid", "invalid", "invalid"]);
    expect(receiptParts(line(), [part(PC, "1"), { ...part(PC, "2") }])).toBe("twice");
  });
  it("an item with batches: each part names its batch and its date; the same unit in two batches is two parts", () => {
    const b = line({ trackBatches: true });
    expect(receiptParts(b, [part(CTN, "1")])).toBe("batch");
    expect(receiptParts(b, [part(CTN, "1", "B1", "")])).toBe("batch");
    expect(receiptParts(b, [part(CTN, "1", " B1 ", "2027-06-01"), part(CTN, "2", "B2", "2027-07-01")])).toEqual([
      { invoiceLineId: U(5), unitId: CTN, qty: "1", batchNo: "B1", expiryDate: "2027-06-01" }, { invoiceLineId: U(5), unitId: CTN, qty: "2", batchNo: "B2", expiryDate: "2027-07-01" }]);
    expect(receiptParts(b, [part(CTN, "1", "B1", "2027-06-01"), part(CTN, "2", "B1", "2027-06-01")])).toBe("twice");
  });
});

const note = { companyId: U(1), requestId: U(2), invoiceId: U(3), warehouseId: U(4), deliveredBy: "عثمان", lines: [{ invoiceLineId: U(5), unitId: PC, qty: "5", batchNo: "B1", expiryDate: "2027-06-01" }] };
describe("posting and cancelling a note", () => {
  const service = (over: Partial<StockRepo>) => makeStockService(over as StockRepo, {} as InventoryRepo);
  it("sends the RPC's own keys, and what is not said is not sent; the new prices only when the server gives them", async () => {
    const receiptNotePost = vi.fn().mockResolvedValue(ok({ id: "n", number: "GRN-1" }, [{ code: "EXPIRED_ON_ARRIVAL" }]));
    expect(await service({ receiptNotePost }).postReceipt(note)).toEqual(ok({ id: "n", number: "GRN-1", suggestions: [] }, [{ code: "EXPIRED_ON_ARRIVAL" }]));
    expect(receiptNotePost).toHaveBeenCalledWith(U(1), { request_id: U(2), invoice_id: U(3), warehouse_id: U(4), delivered_by: "عثمان", lines: [{ invoice_line_id: U(5), unit_id: PC, qty: "5", batch_no: "B1", expiry_date: "2027-06-01" }] });
    const s = [{ item_id: "i", unit_id: "u", old_cost: 1, new_cost: 2, current_price: 3, price_currency: "SDG", margin_pct: 1 }];
    expect(await service({ receiptNotePost: vi.fn().mockResolvedValue(ok({ id: "n", number: "GRN-1", price_suggestions: s })) }).postReceipt(note)).toMatchObject({ data: { suggestions: s } });
  });
  // P2-20: a kept request may be dropped only when the server proves that no note was made under it
  describe("what became of a request", () => {
    const GOODS = { nameAr: "سكر", nameEn: null, unitAr: "حبة", unitEn: null };
    const seen = (id: string, requestId: string | null) => ({ id, label: `GRN-${id}`, status: "posted", requestId });
    const under = (rows: ReturnType<typeof seen>[], notes: { id: string }[] | undefined, more: Partial<StockRepo> = {}) =>
      service({ receiptRequests: vi.fn().mockResolvedValue(rows), receiptLoad: vi.fn().mockResolvedValue(ok({ invoice: { id: U(3) }, notes })), receiptGoods: vi.fn(async (_: string, id: string) => [{ ...GOODS, qty: id }]), ...more }).receiptUnder(U(1), U(3), U(2));
    it("its note, by its number, where it stands and what is in it (another tab may have sent other quantities)", async () => {
      expect(await under([seen("a", U(9)), { ...seen("b", U(2)), status: "reversed" }], [{ id: "a" }, { id: "b" }])).toEqual(ok({ recorded: { id: "b", label: "GRN-b", status: "reversed", goods: [{ ...GOODS, qty: "b" }] } }));
    });
    it("none: every note of the purchase was seen, and none is of this request", async () => {
      expect(await under([], [])).toEqual(ok({ recorded: null }));
      expect(await under([seen("a", U(9)), seen("p", null)], [{ id: "a" }, { id: "p" }])).toEqual(ok({ recorded: null }));
    });
    it("not proven: a note this member could not look into, a purchase that was not read, a right that is missing", async () => {
      expect(await under([seen("a", U(9))], [{ id: "a" }, { id: "hidden" }])).toEqual(fail("UNKNOWN", { reason: "unproven" }));
      expect(await under([], undefined)).toEqual(fail("UNKNOWN", { reason: "unproven" }));
      expect(await under([], [], { receiptLoad: vi.fn().mockResolvedValue(fail("INSUFFICIENT_PERMISSION")) })).toEqual(fail("INSUFFICIENT_PERMISSION"));
    });
  });
  it("a note already cancelled is done, any other refusal is said", async () => {
    const i = { companyId: U(1), noteId: "n", reason: "r", requestId: U(2) };
    expect(await service({ receiptNoteReverse: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "reversed" })) }).reverseReceipt(i)).toMatchObject({ ok: true, data: { alreadyDone: true } });
    expect(await service({ receiptNoteReverse: vi.fn().mockResolvedValue(fail("IN_USE", { reason: "consumed" })) }).reverseReceipt(i)).toMatchObject({ ok: false, code: "IN_USE" });
  });
  it("the form's input is checked: ids, plain decimals, a line at least", () => {
    expect(receiptNoteSchema.safeParse(note).success).toBe(true);
    for (const bad of [{ lines: [] }, { warehouseId: "x" }, { lines: [{ invoiceLineId: U(5), unitId: PC, qty: "-1" }] }, { noteDate: "25/12/2026" }]) expect(receiptNoteSchema.safeParse({ ...note, ...bad }).success).toBe(false);
    expect(receiptNoteSchema.parse({ ...note, deliveredBy: "  " }).deliveredBy).toBeUndefined();
  });
});

describe("the readers", () => {
  it("an answer that is no invoice is none; quantities are plain", () => {
    expect(readReceiptLoad(null)).toBeNull();
    const d = readReceiptLoad({ invoice: { id: "i", number: "PUR-1", receipt_mode: "later", status: "posted" }, warehouses: [{ id: "w", name: "م", earliest_date: "2027-01-03", lines: [{ invoice_line_id: "l", ordered: "20.000000", remaining: 8, remaining_base: 8, units: null }] }] })!;
    expect(d.warehouses[0]).toMatchObject({ earliestDate: "2027-01-03", lines: [{ ordered: "20", remaining: "8", units: [], trackBatches: false }] });
  });
  const answer = (cost: boolean) => ({ rows: [{ invoice_number: "PUR-1", supplier: "م", code: "007", name_ar: "سكر", ordered: 3, received: 1, remaining: 2, value: 13000 }], totals: { lines: 1, invoices: 1, value: 13000 }, cost_visible: cost });
  it("a value only when the answer says costs are visible; the next page only when there is one; only the filters asked for", () => {
    expect(JSON.stringify(readUnreceived(answer(false)))).not.toContain("13000");
    expect(readUnreceived(answer(true))).toMatchObject({ value: "13000", rows: [{ value: "13000" }], next: null });
    expect(unreceivedRpcFilters({ branchId: "b", minDays: 0, supplierId: "s", limit: 5 })).toEqual({ branch_ids: ["b"], supplier_id: "s", limit: 5 });
    expect(unreceivedQuery({ warehouse: "x", days: "7" })).toMatchObject({ errors: { warehouse: "invalid" }, query: { minDays: 7 }, filtered: true });
  });
  it("the Excel file has a header for every cell in both languages, and no money whoever asks", () => {
    for (const messages of [ar, en]) {
      const t = createTranslator({ locale: "ar", messages: messages as typeof ar, namespace: "inventory.receipts" }) as never;
      const table = unreceivedTable(readUnreceived(answer(true)).rows, { locale: "en", t });
      expect(table.header.length).toBe(table.rows[0].length);
      expect(table.rows[0]).toContainEqual({ text: "007" });
      expect(JSON.stringify(table)).not.toContain("13000");
    }
  });
});

describe("the refusals", () => {
  const say = (l: "ar" | "en", res: ReturnType<typeof fail>) => {
    const tr = (namespace: "inventory.receipts.errors" | "errors") => createTranslator({ locale: l, messages: (l === "ar" ? ar : en) as typeof ar, namespace }) as unknown as ErrorsTranslator;
    return receiptErrorsOf(tr("inventory.receipts.errors"), tr("errors"), res, { today: "2027-01-05", item: () => "سكر", line: () => "سكر" });
  };
  const bad = (e: object) => fail("VALIDATION_FAILED", { errors: [e] });
  it("more than is left says the figures on its line and where the excess goes", () => {
    expect(say("ar", bad({ line: 2, field: "qty", code: "exceeds_remaining", ordered: 100, received: 40, short: 0, remaining: 60 })).lines[2]).toBe("أكثر من الباقي: في الفاتورة 100، ووصل 40، وأُغلق 0، فبقي 60. ما زاد يُسجَّل بإذن إضافة يدوي.");
  });
  it("a date before a cancelled receipt names that day, on the date", () => {
    expect(say("ar", bad({ field: "note_date", code: "before_cost_change", date: "2027-01-03", what: "reversal" })).fields.doc_date).toBe("أُلغي استلام في 03/01/2027: اجعل التاريخ ذلك اليوم أو بعده.");
    expect(say("ar", bad({ field: "note_date", code: "before_invoice", invoice_date: "2027-01-03" })).fields.doc_date).toContain("03/01/2027");
  });
  it("a count or an opening balance after the date is said as every stock document says it", () => {
    expect(say("ar", bad({ line: 1, field: "note_date", code: "before_count", count_number: "CNT-1", count_date: "2027-01-04" })).fields.doc_date).toContain("سكر");
  });
  it("a batch left out is said on its line; sold goods name the item and what is left of it", () => {
    expect(say("ar", fail("BATCH_REQUIRED", { line: 3, item_id: "i", field: "expiry_date" })).lines[3]).toBe("اكتب رقم التشغيلة وتاريخ انتهائها.");
    expect(say("ar", fail("IN_USE", { reason: "consumed", item_id: "i", received: 40, available: 15 })).form).toBe("استُلم من «سكر» 40 والمتاح منه الآن 15: بيع أو نُقل بعضه، فلا يُلغى الإذن. ما بقي منها يُرجع بمرتجع.");
  });
  // every code receipt_note_post and receipt_note_reverse answer (20270131000003)
  it.each([["invoice_id", "not_posted"], ["invoice_id", "not_later"], ["warehouse_id", "not_in_invoice"], ["note_date", "invalid"], ["note_date", "future"], ["invoice_line_id", "not_found"], ["invoice_line_id", "other_warehouse"], ["invoice_line_id", "duplicate"],
    ["unit_id", "not_found"], ["unit_id", "invalid"], ["qty", "invalid"], ["expiry_date", "batch_expiry_mismatch"], ["batch_no", "not_tracked"], ["lines", "required"], ["lines", "too_many_lines"], ["delivered_by", "too_long"], ["notes", "too_long"], ["note_id", "immediate"], ["reason", "required"], ["reason", "too_long"]])("%s/%s has a sentence in both languages", (field, code) => {
    for (const l of ["ar", "en"] as const) {
      const out = say(l, bad({ field, code, existing: "2027-01-01" }));
      const text = out.form ?? Object.values(out.fields).join();
      expect(text).toBeTruthy();
      expect(text).not.toMatch(/[{}]|inventory\.receipts/);
      expect(text).not.toBe((l === "ar" ? ar : en).errors.field.invalid);
    }
  });
});

describe("who reads the receipts of purchases (P1-1)", () => {
  const can = (x: Partial<ShellPermissions>) => canReadGoodsReceipts(x as ShellPermissions);
  it("who receives goods; else a purchases right WITH the cost view, as the table's policy", () => {
    expect(can({ goodsReceiptPost: true })).toBe(true);
    for (const right of ["purchaseInvoice", "purchaseOrder", "purchaseReturn"] as const) expect([can({ [right]: true }), can({ [right]: true, costView: true })]).toEqual([false, true]);
    expect([can({ costView: true }), can({ purchasePayment: true, costView: true }), can({ deliveryPost: true, stockCount: true }), can({})]).toEqual([false, false, false, false]);
  });
  it("«المشتريات المنتظرة» is in the menu for them alone", () => {
    const keys = (x: Partial<ShellPermissions>) => inventorySections("c", { inventory: true, ...x } as ShellPermissions).map((s) => s.key);
    expect(keys({ goodsReceiptPost: true })).toContain("receipts");
    expect(keys({ purchaseInvoice: true })).not.toContain("receipts");
  });
});
