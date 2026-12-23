import { describe, expect, it } from "vitest";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { purchaseErrorsOf, purchaseWarning, recordFix } from "../components/purchase-errors";

// The purchase forms' error mapping, now apart from the sales one (fix round 1, M-10): the same routing, the purchases sentences.
const tr = (namespace: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) as unknown as Parameters<typeof purchaseErrorsOf>[0];
const tp = tr("purchases.errors");
const te = tr("errors");
const vf = (errors: Record<string, unknown>[]) => ({ ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors } });

describe("purchaseErrorsOf", () => {
  it("T009: more of an item that is not bought than its order awaits: at its line, with its name, what is awaited, and the way to take more", () => {
    const line = purchaseErrorsOf(tp, te, vf([{ line: 2, field: "qty", code: "order_awaits", item_id: "i", item: "زيت قديم", awaited: 1500, unit: "حبة" }])).lines[2];
    expect(line).toContain("«زيت قديم»");
    expect(line).toContain("1,500 حبة");
    expect(line).toContain("قابل للشراء» في صفحة الصنف");
  });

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
  it("the due date's refusals (M2) go to the due date field with their own sentences", () => {
    const r = purchaseErrorsOf(tp, te, vf([{ field: "due_date", code: "before_invoice_date", invoice_date: "2026-12-14" }]), { shown: ["due_date"] });
    expect(r.fields.due_date).toContain("2026-12-14");
    expect(r.fields.due_date).toContain("تاريخ الاستحقاق");
    expect(purchaseErrorsOf(tp, te, vf([{ field: "due_date", code: "too_far", max: 3650 }]), { shown: ["due_date"] }).fields.due_date)
      .toBe(ar.purchases.errors.due_date.too_far);
    expect(purchaseErrorsOf(tp, te, vf([{ field: "due_date", code: "invalid" }]), { shown: ["due_date"] }).fields.due_date).toBe(ar.purchases.errors.due_date.invalid);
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

// final fix wave: the purchase price's sentences live under `price`, never under a cost field name, because the "purchases" namespace is
// in every page's client payload (src/components/IntlProviders.tsx) and e2e/vouchers-db.spec.ts refuses cost field names in a storekeeper's page.
describe("purchase price sentences (no cost field name in the client messages)", () => {
  it("unit_cost errors read the `price` sentences", () => {
    const r = purchaseErrorsOf(tp, te, vf([{ line: 1, field: "unit_cost", code: "required" }, { line: 2, field: "unit_cost", code: "invalid" }]));
    expect(r.lines[1]).toBe(ar.purchases.errors.price.required);
    expect(r.lines[2]).toBe(ar.purchases.errors.price.invalid);
  });
  it("the client-shipped messages carry no cost field name (the e2e COST_LEAK words)", async () => {
    const en = (await import("@/i18n/en.json")).default as Record<string, unknown>;
    const leak = /cost_amount|avg_cost|last_cost|stock_value|cost_base|unit_cost|avgCost|lastCost|unitCost|تكلفة الوحدة|متوسط التكلفة/;
    for (const all of [ar as Record<string, unknown>, en]) {
      const client = Object.fromEntries(Object.entries(all).filter(([k]) => k !== "inventoryCost" && k !== "inventoryReports"));
      expect(JSON.stringify(client)).not.toMatch(leak);
    }
  });
});

describe("purchaseWarning: the duplicate-number warnings (final fix round: one shape with the customers')", () => {
  it("names the holder from party_name / party_code, in Arabic and English", () => {
    for (const [locale, messages] of [["ar", ar], ["en", en]] as const) {
      const t = createTranslator({ locale, messages, namespace: "purchases.errors" as never }) as unknown as Parameters<typeof purchaseWarning>[0];
      for (const code of ["TAX_NUMBER_IN_USE", "COMMERCIAL_REGISTRATION_IN_USE"]) {
        const text = purchaseWarning(t, { code, detail: { code, field: "x", party_id: "s", party_code: "S00001", party_name: "النيل", count: 1 } });
        expect(text).toContain("النيل");
        expect(text).toContain("S00001");
        expect(text).not.toContain("{");
      }
    }
  });
});
