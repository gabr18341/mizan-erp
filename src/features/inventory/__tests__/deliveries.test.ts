import { createTranslator } from "next-intl";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { canReadDeliveries } from "@/lib/nav/sections";
import type { ShellPermissions } from "@/types/platform";
import { deliveryErrorsOf } from "../components/deliveries/delivery-errors";
import { readDeliveryLoad, readUndelivered, undeliveredRpcFilters } from "../delivery-read";
import { undeliveredTable } from "../export";
import type { InventoryRepo, StockRepo } from "../repository";
import { deliveryNoteSchema } from "../schemas";
import { makeStockService } from "../service";

vi.mock("../repository", () => ({ inventoryRepo: {}, reportRepo: {}, settingsRepo: {}, stockRepo: {}, OVERRIDABLE_PERMISSIONS: [] }));

const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const note = { companyId: U(1), requestId: U(2), invoiceId: U(3), warehouseId: U(4), receiverName: "عثمان", lines: [{ invoiceLineId: U(5), qty: "5", batches: [{ batchId: U(6), qty: "5" }] }] };

describe("posting and reversing a note", () => {
  const service = (over: Partial<StockRepo>) => makeStockService(over as StockRepo, {} as InventoryRepo);
  it("sends the RPC's own keys, and what is not said is not sent", async () => {
    const deliveryNotePost = vi.fn().mockResolvedValue(ok({ id: "n", number: "DN-1" }, [{ code: "INVOICE_UNPAID" }]));
    expect(await service({ deliveryNotePost }).postDelivery(note)).toEqual(ok({ id: "n", number: "DN-1" }, [{ code: "INVOICE_UNPAID" }]));
    expect(deliveryNotePost).toHaveBeenCalledWith(U(1), { request_id: U(2), invoice_id: U(3), warehouse_id: U(4), receiver_name: "عثمان", lines: [{ invoice_line_id: U(5), qty: "5", batches: [{ batch_id: U(6), qty: "5" }] }] });
  });
  it("a note already reversed is done, any other refusal is said", async () => {
    const i = { companyId: U(1), noteId: "n", reason: "r", requestId: U(2) };
    expect(await service({ deliveryNoteReverse: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "reversed" })) }).reverseDelivery(i)).toMatchObject({ ok: true, data: { alreadyDone: true } });
    expect(await service({ deliveryNoteReverse: vi.fn().mockResolvedValue(fail("IN_USE", { reason: "has_returns" })) }).reverseDelivery(i)).toMatchObject({ ok: false, code: "IN_USE" });
  });
  it("the form's input is checked: ids, plain decimals, a line at least", () => {
    expect(deliveryNoteSchema.safeParse(note).success).toBe(true);
    for (const bad of [{ lines: [] }, { warehouseId: "x" }, { lines: [{ invoiceLineId: U(5), qty: "-1" }] }, { noteDate: "25/12/2026" }]) expect(deliveryNoteSchema.safeParse({ ...note, ...bad }).success).toBe(false);
    expect(deliveryNoteSchema.parse({ ...note, receiverName: "  " }).receiverName).toBeUndefined();
  });
});

describe("the readers", () => {
  it("an answer that is no invoice is none; quantities are plain", () => {
    expect(readDeliveryLoad(null)).toBeNull();
    const d = readDeliveryLoad({ invoice_id: "i", unpaid: true, warehouses: [{ warehouse_id: "w", name_ar: "م", lines: [{ invoice_line_id: "l", sold: "20.000000", remaining: 8, batches: null }] }] })!;
    expect(d.warehouses[0].lines[0]).toMatchObject({ sold: "20", remaining: "8", batches: [], trackBatches: false });
  });
  it("the next page only when there is one; only the filters asked for", () => {
    expect(readUndelivered({ rows: [], totals: { lines: 2, invoices: 1 }, truncated: false, next: { date: "2026-01-01", line_id: "x" } }).next).toBeNull();
    expect(undeliveredRpcFilters({ branchId: "b", minDays: 0, limit: 5 })).toEqual({ branch_ids: ["b"], limit: 5 });
  });
  it("the Excel file has a header for every cell, in both languages", () => {
    const list = readUndelivered({ rows: [{ invoice_number: "INV-1", customer: "ع", code: "007", name_ar: "سكر", name_en: "Sugar", sold: 3, remaining: 3 }], totals: {} });
    for (const messages of [ar, en]) {
      const t = createTranslator({ locale: "ar", messages: messages as typeof ar, namespace: "inventory.deliveries" }) as never;
      const table = undeliveredTable(list.rows, { locale: "en", t });
      expect(table.header.length).toBe(table.rows[0].length);
      expect(table.rows[0]).toContainEqual({ text: "007" });
    }
  });
});

describe.each([["ar", ar], ["en", en]] as const)("the refusals (%s)", (locale, messages) => {
  const of = (namespace: string) => createTranslator({ locale, messages: messages as typeof ar, namespace: namespace as "errors" }) as unknown as ErrorsTranslator;
  const say = (r: Parameters<typeof deliveryErrorsOf>[2]) => deliveryErrorsOf(of("inventory.deliveries.errors"), of("errors"), r, { item: () => "ITEM", line: () => "ITEM", today: "2026-12-25" });
  it("on its line, on the date, or in the banner; never a code", () => {
    const e = say(fail("VALIDATION_FAILED", { errors: [{ line: 2, field: "qty", code: "exceeds_remaining", sold: 20, delivered: 15, cancelled: 0, remaining: 5 }, { field: "note_date", code: "before_invoice", invoice_date: "2026-12-20" }, { field: "invoice_id", code: "not_posted" }] }));
    expect(e.lines[2]).toMatch(/20.*15.*5/);
    expect(e.fields.doc_date).toContain("20/12/2026");
    expect(e.form).toBeTruthy();
    expect(JSON.stringify([e.form, ...Object.values(e.lines), ...Object.values(e.fields)])).not.toMatch(/_|errors\./);
  });
  it("names the item that is short, and a count that is later than the note", () => {
    expect(say(fail("INSUFFICIENT_STOCK", { item_id: "i", available: "3.000000", requested: "5.500000" })).form).toMatch(/ITEM.*3.*5\.5/);
    expect(say(fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "note_date", code: "before_count", count_number: "CNT-1", count_date: "2026-12-22" }] })).fields.doc_date).toContain("CNT-1");
    expect(say(fail("IN_USE", { reason: "has_returns" })).form).toBeTruthy();
    expect(say(fail("VALIDATION_FAILED", { errors: [{ field: "note_date", code: "before_reversal", reverse_date: "2026-12-23" }] })).fields.doc_date).toContain("23/12/2026");
  });
});

describe("who reads the deliveries", () => {
  const can = (...on: string[]) => new Proxy({}, { get: (_t, k) => on.includes(String(k)) }) as ShellPermissions;
  it("who delivers, or reads the branch's sales; not a member of the stock alone", () => {
    for (const p of ["deliveryPost", "salesCreate", "salesPost", "salesCancel", "receiptPost", "posUse", "reports"]) expect(canReadDeliveries(can(p)), p).toBe(true);
    expect(canReadDeliveries(can("inventory", "stockTransfer", "costView"))).toBe(false);
  });
});
