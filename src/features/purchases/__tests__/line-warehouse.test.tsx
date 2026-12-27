import { NextIntlClientProvider, createTranslator } from "next-intl";
import type { ComponentProps, ReactElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import { documentPlace } from "@/lib/branch/document-default";
import type { PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { WarehouseRef } from "@/types/sales";
import { PurchaseInvoiceForm } from "../components/PurchaseInvoiceForm";
import { ReturnForm } from "../components/ReturnForm";
import { purchaseErrorsOf } from "../components/purchase-errors";
import { lineWarehouse, returnWarehouses, warehouseNames, warehousesDiffer } from "../purchase-model";

vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({}));

// T013: a purchase line has a warehouse of its own; without one it goes into the invoice's.
const MAIN = "b-main", B2 = "b-2";
const branches = [{ id: MAIN, code: "MAIN", isActive: true, createdAt: "2026-12-01T09:00:00Z", nameAr: "الرئيسي" }, { id: B2, code: "B2", isActive: true, createdAt: "2026-12-02T10:00:00Z", nameAr: "الثاني" }];
const wh = (id: string, name: string, branchId = MAIN): WarehouseRef => ({ id, code: id, name, branchId, isDefaultSales: id === "w1" });
const warehouses = [wh("w1", "المعرض"), wh("w2", "المستودع"), wh("w3", "مخزن الثاني", B2)];
const suppliers = [{ id: "s1", code: "S1", name: "مورد", currency: "SDG", isActive: true, paymentTermsDays: null }] as unknown as SupplierRow[];
const line = (n: number, warehouseId: string, extra: object = {}) => ({ id: `l${n}`, lineNo: n, itemId: `i${n}`, itemCode: `C${n}`, itemName: `صنف ${n}`, unitId: "u", unitName: "حبة", qty: 10, factor: 1, baseQty: 10, unitCost: 5, discount: 0, taxId: null,
  batchNo: null, expiryDate: null, orderLineId: null, trackBatches: false, warehouseId, warehouseName: warehouses.find((w) => w.id === warehouseId)?.name ?? "قديم", ...extra });
const doc = (status: string, lines: object[]) => ({ id: "d", number: status === "posted" ? "PUR-1" : null, status, warehouseId: "w1", warehouseName: "المعرض", branchId: MAIN, supplierId: "s1", currency: "SDG", lines, extraCosts: [], draftPayments: [], returnedBase: {} }) as unknown as PurchaseInvoiceDetail;
const html = (el: ReactElement) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">{el}</NextIntlClientProvider>);
/** The selects of the page: the text of their label, what is chosen and what may be. */
const selects = (h: string) => [...h.matchAll(/<select([^>]*)>([\s\S]*?)<\/select>/g)].map(([, attrs, body]) => {
  const id = /id="([^"]*)"/.exec(attrs)?.[1] ?? "?";
  return { label: new RegExp(`<label[^>]*for="${id}"[^>]*>([\\s\\S]*?)</label>`).exec(h)?.[1].replace(/<[^>]*>/g, "") ?? "", value: /<option[^>]* selected=""[^>]*>/.exec(body)?.[0].match(/value="([^"]*)"/)?.[1], options: [...body.matchAll(/<option[^>]*value="([^"]*)"/g)].map((o) => o[1]) };
});

const form = (p: Partial<ComponentProps<typeof PurchaseInvoiceForm>>) => html(<PurchaseInvoiceForm companyId="c1" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w1" place={documentPlace(branches, null, "ar")} boxes={[]} taxes={[]}
  usdRate={null} today="2026-12-27" can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} {...p} />);
const lineSelects = (h: string) => selects(h).filter((s) => s.label.startsWith("مخزن "));

describe("the full form", () => {
  it("a line's warehouse is chosen among those of the invoice's branch; a reopened draft shows what was saved", () => {
    const s = lineSelects(form({ draft: doc("draft", [line(1, "w1"), line(2, "w2")]) }));
    expect(s.map((x) => x.value)).toEqual(["w1", "w2"]);
    expect(s[1].options).toEqual(["w1", "w2"]);
  });
  it("no such column in a branch of one warehouse, nor in the quick form", () => {
    expect(lineSelects(form({ warehouses: [warehouses[0], warehouses[2]], draft: doc("draft", [line(1, "w1")]) }))).toEqual([]);
    expect(lineSelects(form({ mode: "quick", draft: doc("draft", [line(1, "w1")]) }))).toEqual([]);
  });
  it("a line's warehouse stopped since: the column stays, empty, though one warehouse is left", () => {
    expect(lineSelects(form({ warehouses: [warehouses[0], warehouses[2]], draft: doc("draft", [line(1, "w1"), line(2, "gone")]) })).map((x) => x.value)).toEqual(["w1", ""]);
  });
});

describe("the warehouse a person chose on a line", () => {
  it("holds in its branch, wherever the invoice's own warehouse goes; a line without one says nothing and follows", () => {
    expect(lineWarehouse({ warehouseId: "w2" }, warehouses, MAIN)).toBe("w2");
    expect(lineWarehouse({ warehouseId: "w1" }, warehouses, MAIN)).toBe("w1");
    expect(lineWarehouse({}, warehouses, MAIN)).toBeUndefined();
  });
  it("does not hold while the invoice is in another branch, and holds again when it comes back", () => {
    const l = { warehouseId: "w2" };
    expect([lineWarehouse(l, warehouses, B2), lineWarehouse(l, warehouses, MAIN)]).toEqual([undefined, "w2"]);
  });
  it("one stopped since is still named, so the form asks for another; the same while the invoice has no warehouse yet", () => {
    expect(lineWarehouse({ warehouseId: "gone" }, warehouses, MAIN)).toBe("gone");
    expect(lineWarehouse({ warehouseId: "w2" }, warehouses, null)).toBe("w2");
  });
});

describe("where an invoice's goods went", () => {
  it("differ: some line is not of the invoice's warehouse, also when all are of one other", () => {
    expect(warehousesDiffer(doc("posted", [line(1, "w1"), line(2, "w1")]))).toBe(false);
    expect(warehousesDiffer(doc("posted", [line(1, "w1"), line(2, "w2")]))).toBe(true);
    expect(warehousesDiffer(doc("posted", [line(1, "w2")]))).toBe(true);
  });
  it("are named, each once, in the order of the lines", () => {
    expect(warehouseNames(doc("posted", [line(1, "w2"), line(2, "w1"), line(3, "w2")]))).toEqual(["المستودع", "المعرض"]);
    expect(warehouseNames(doc("draft", []))).toEqual(["المعرض"]);
  });
});

describe("a return is of one warehouse", () => {
  const two = [line(1, "w1"), line(2, "w2"), line(3, "w2")];
  it("offers the warehouses of the invoice's lines, first those with something left", () => {
    expect(returnWarehouses(doc("posted", two)).map((w) => w.id)).toEqual(["w1", "w2"]);
    expect(returnWarehouses({ ...doc("posted", two), returnedBase: { l1: 10 } }).map((w) => w.id)).toEqual(["w2", "w1"]);
  });
  const ret = (lines: object[]) => html(<ReturnForm companyId="c1" invoice={doc("posted", lines)} kind="goods" suppliers={suppliers} taxes={[]} warehouses={warehouses} defaultWarehouseId="w1" place={documentPlace(branches, null, "ar")} defaultBranchId={MAIN} branches={[]} />);
  it("two: the person says which, and sees its lines alone", () => {
    const h = ret(two);
    expect(h).toContain(ar.purchases.returns.fromWarehouse);
    expect(h).toContain("rline-C1"); expect(h).not.toContain("rline-C2");
  });
  it("one: nothing is asked", () => { const h = ret([line(1, "w2"), line(2, "w2")]); expect(h).not.toContain(ar.purchases.returns.fromWarehouse); expect(h).toContain("rline-C2"); });
});

describe.each([["ar", ar], ["en", en]] as const)("the refusals of T013, part 1 (%s)", (locale, messages) => {
  const of = (namespace: string) => createTranslator({ locale, messages: messages as typeof ar, namespace: namespace as never }) as unknown as Parameters<typeof purchaseErrorsOf>[0];
  const vf = (errors: object[]) => ({ ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors } });
  const e = messages.purchases.errors;
  it("7 and 43: at the line", () => {
    for (const code of ["not_found", "transit", "inactive", "branch_mismatch", "invalid"] as const) {
      const r = purchaseErrorsOf(of("purchases.errors"), of("errors"), vf([{ line: 2, field: "warehouse_id", code }]), { shown: ["warehouse_id"] });
      expect(r.lines[2], code).toBe(e.line_warehouse[code]); expect(r.fields).toEqual({});
    }
    expect(purchaseErrorsOf(of("purchases.errors"), of("errors"), vf([{ line: 1, field: "warehouse_id", code: "unknown" }])).lines[1]).toBe(e.line_warehouse.unknown);
  });
  it("44: a page older than the system", () => expect(purchaseErrorsOf(of("purchases.errors"), of("errors"), vf([{ field: "lines", code: "stale" }])).form).toBe(e.lines.stale));
  it("44 and 45 on a page from before T013, which has no sentence for them: the shared one of the code `stale`, and it says to refresh", () => {
    // without `purchases.errors.lines.stale` the mapping of 6d35decb ends here (run against that build too: pr1-fix1-report.md)
    expect(fieldMessage(of("errors"), "lines", "stale")).toBe(locale === "ar" ? "تغيّرت المسودة — حدّث الصفحة وراجعها" : "The draft changed — refresh and check it");
  });
  it("50: a warehouse named by a saved purchase", () => {
    const m = errorMessage(of("errors"), { ok: false, code: "IN_USE", detail: { field: "is_active", reason: "open_documents", kind: "purchase_draft", documents: ["DRAFT-1a2b3c4d"] } });
    expect(m).toContain("DRAFT-1a2b3c4d");
    expect(m).toBe(messages.errors.inUse.is_active.open_documents_purchase_draft.replace("{documents}", "DRAFT-1a2b3c4d"));
  });
});
it("the sentences are the design's", () => {
  const e = ar.purchases.errors;
  expect(new Set([e.line_warehouse.not_found, e.line_warehouse.transit, e.line_warehouse.inactive, e.line_warehouse.branch_mismatch])).toEqual(new Set(["هذا المخزن لا يصلح للاستلام في فرع الفاتورة: اختر غيره."]));
  expect(e.lines.stale).toBe("هذه الصفحة أقدم من النظام، والحفظ منها يضيّع مخازن الأصناف أو أوزانها. حدّث الصفحة ثم احفظ.");
  expect(e.line_warehouse.unknown).toBe("هذه الميزة لم تكتمل بعد على الخادم. حاول بعد قليل.");
  expect(ar.purchases.returns.oneWarehouse).toBe("أصناف هذا المرتجع من مخزنين: سجّل مرتجعًا لكل مخزن.");
  expect(ar.errors.inUse.is_active.open_documents_purchase_draft).toBe("مخزن مستعمل في فاتورة شراء محفوظة ({documents}): رحّلها أو غيّر مخزنها أولاً.");
});
