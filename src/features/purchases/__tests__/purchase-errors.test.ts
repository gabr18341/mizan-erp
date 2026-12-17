import { describe, expect, it } from "vitest";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import { purchaseErrorsOf, recordFix } from "../components/purchase-errors";

// The purchase forms' error mapping, now apart from the sales one (fix round 1, M-10): the same routing, the purchases sentences.
const tr = (namespace: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) as unknown as Parameters<typeof purchaseErrorsOf>[0];
const tp = tr("purchases.errors");
const te = tr("errors");
const vf = (errors: Record<string, unknown>[]) => ({ ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors } });

describe("purchaseErrorsOf", () => {
  it("a line's error goes to its line, a shown field to its field, the rest to the banner; figures formatted", () => {
    const r = purchaseErrorsOf(tp, te, vf([
      { line: 2, field: "discount", code: "invalid" },
      { field: "supplier_invoice_no", code: "duplicate", number: "PUR-MAIN-7" },
      { field: "total", code: "exceeds_invoice", max: 1500 },
    ]), { shown: ["supplier_invoice_no"] });
    expect(r.lines[2]).toBe(ar.purchases.errors.discount.invalid);
    expect(r.fields.supplier_invoice_no).toContain("PUR-MAIN-7");
    expect(r.form).toContain("1,500");
  });
  it("the purchase-only codes, and a draft posted or cancelled meanwhile", () => {
    expect(purchaseErrorsOf(tp, te, { ok: false, code: "INSUFFICIENT_PERMISSION", detail: { permission: "inventory.cost.view" } }).form).toBe(ar.purchases.errors.code.costView);
    expect(purchaseErrorsOf(tp, te, { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } }).form).toBe(ar.purchases.errors.code.draftCancelled);
    expect(purchaseErrorsOf(tp, te, { ok: false, code: "INSUFFICIENT_BATCH_QTY", detail: { available: 6, requested: 10 } }, { itemName: () => "حليب" }).form).toContain("بيع جزء منها");
  });
  it("the record fixes: a stopped supplier, a return brought to zero, a batch partly sold", () => {
    expect(recordFix(vf([{ field: "supplier_id", code: "inactive" }]), { supplierId: "s1" })).toEqual({ id: "supplier", recordId: "s1" });
    expect(recordFix(vf([{ field: "total", code: "not_positive" }]), {})).toEqual({ id: "writeOffs" });
    expect(recordFix({ ok: false, code: "INSUFFICIENT_BATCH_QTY", detail: { item_id: "i1" } }, {})).toEqual({ id: "item", recordId: "i1" });
  });
});
