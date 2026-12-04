import { createTranslator } from "next-intl";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";

const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from }) }));

import { inventoryRepo, reportRepo, settingsRepo, stockRepo } from "../repository";
import { makeInventoryService, makeStockService } from "../service";
import type { InventoryRepo, StockRepo } from "../repository";
import { outgoingBranches, qtyDecimalsFor } from "../components/stock/stock-model";
import type { DocNames } from "@/types/stock";

const C = "11111111-1111-4111-8111-111111111111";
beforeEach(() => vi.resetAllMocks());

function query(result: unknown, calls: [string, ...unknown[]][]) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "in", "order", "limit"]) b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
  b.then = (res: (v: unknown) => void) => res(result);
  return b;
}
const errs = (m: typeof ar) => createTranslator({ locale: "ar", messages: m as never, namespace: "errors" } as never) as unknown as ErrorsTranslator;

describe("O21 transfer destinations (migration 12)", () => {
  const RAW = { warehouses: [
    { id: "w1", code: "MAIN", name_ar: "الرئيسي", name_en: null, branch_id: "b1", branch_name: "الخرطوم", branch_name_en: "Khartoum" },
    { id: "w2", code: "OMD", name_ar: "مخزن أمدرمان", name_en: "Omdurman", branch_id: "b2", branch_name: "أمدرمان", branch_name_en: null },
  ] };
  it("stockRepo.transferDestinations calls stock_transfer_destinations(p_company_id) and maps names only", async () => {
    db.rpc.mockResolvedValue({ data: RAW, error: null });
    const r = await stockRepo.transferDestinations(C);
    expect(db.rpc).toHaveBeenCalledWith("stock_transfer_destinations", { p_company_id: C });
    expect(r).toEqual({ ok: true, warnings: [], data: [
      { id: "w1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, branchId: "b1", branchName: "الخرطوم", branchNameEn: "Khartoum" },
      { id: "w2", code: "OMD", nameAr: "مخزن أمدرمان", nameEn: "Omdurman", branchId: "b2", branchName: "أمدرمان", branchNameEn: null },
    ] });
  });
  it("the service's one integration point uses it; a refused read falls back to the warehouses the member can see", async () => {
    const dest = [{ id: "w2", code: "OMD", nameAr: "مخزن أمدرمان", nameEn: null, branchId: "b2", branchName: "أمدرمان", branchNameEn: null }];
    const own = [{ id: "w1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, branchId: "b1" }];
    const repo = { transferDestinations: vi.fn().mockResolvedValue({ ok: true, data: dest, warnings: [] }), warehouses: vi.fn().mockResolvedValue(own) } as unknown as StockRepo;
    const svc = makeStockService(repo, {} as InventoryRepo);
    expect(await svc.transferDestinations(C)).toEqual(dest);
    (repo.transferDestinations as ReturnType<typeof vi.fn>).mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(await svc.transferDestinations(C)).toEqual(own);
  });
  it("a transfer's names learn the other branch's destination (the sent list shows its name, not «—»)", async () => {
    const dest = [{ id: "w2", code: "OMD", nameAr: "مخزن أمدرمان", nameEn: null, branchId: "b2", branchName: "أمدرمان", branchNameEn: null }];
    const repo = { transferDestinations: vi.fn().mockResolvedValue({ ok: true, data: dest, warnings: [] }) } as unknown as StockRepo;
    const svc = makeStockService(repo, {} as InventoryRepo);
    const names = { items: {}, units: {}, batches: {}, people: {}, warehouses: { w1: { id: "w1", code: "MAIN", nameAr: "الرئيسي", nameEn: null, branchId: "b1" } } } as DocNames;
    // R53/I3: one read per page — the page reads the destinations once and the names take them from that list (no second call)
    const out = svc.withDestinationNames(names, await svc.transferDestinations(C));
    expect(repo.transferDestinations).toHaveBeenCalledTimes(1);
    expect(Object.keys(out.warehouses).sort()).toEqual(["w1", "w2"]);
    expect(out.warehouses.w2.nameAr).toBe("مخزن أمدرمان");
    // a name the page already has wins
    expect(svc.withDestinationNames(names, [{ ...dest[0], id: "w1", nameAr: "غيره" }]).warehouses.w1.nameAr).toBe("الرئيسي");
    expect(svc.withDestinationNames(names, [])).toEqual(names);
  });
});

describe("O22 units allow fractions", () => {
  it("listUnits reads allows_fractions", async () => {
    const calls: [string, ...unknown[]][] = [];
    db.from.mockReturnValue(query({ data: [{ id: "u1", name_ar: "كيلو", name_en: "Kilogram", is_active: true, allows_fractions: true }], error: null }, calls));
    expect(await inventoryRepo.listUnits(C)).toEqual([{ id: "u1", nameAr: "كيلو", nameEn: "Kilogram", isActive: true, allowsFractions: true }]);
    expect(calls[0]).toEqual(["select", "id,name_ar,name_en,is_active,allows_fractions"]);
  });
  it("saveUnit sends allows_fractions only when the form gives it", async () => {
    const repo = { unitUpsert: vi.fn().mockResolvedValue({ ok: true, data: {}, warnings: [] }) } as unknown as InventoryRepo;
    const svc = makeInventoryService(repo);
    await svc.saveUnit({ companyId: C, nameAr: "متر", nameEn: null, allowsFractions: true });
    expect(repo.unitUpsert).toHaveBeenLastCalledWith(C, { name_ar: "متر", name_en: null, allows_fractions: true });
    await svc.saveUnit({ companyId: C, id: "u1", nameAr: "متر", nameEn: null, isActive: false });
    expect(repo.unitUpsert).toHaveBeenLastCalledWith(C, { id: "u1", name_ar: "متر", name_en: null, is_active: false });
  });
  it("a quantity box takes its decimals from the unit: 0 without fractions, 3 with; a weighed item 3 in its base unit", () => {
    const fr = { piece: false, kg: true, carton: false };
    expect(qtyDecimalsFor({ isWeighed: false, baseUnitId: "piece" }, "piece", fr)).toBe(0);
    expect(qtyDecimalsFor({ isWeighed: false, baseUnitId: "piece" }, "carton", fr)).toBe(0);
    expect(qtyDecimalsFor({ isWeighed: false, baseUnitId: "kg" }, "kg", fr)).toBe(3);
    expect(qtyDecimalsFor({ isWeighed: true, baseUnitId: "piece" }, "piece", fr)).toBe(3);
    expect(qtyDecimalsFor({ isWeighed: true, baseUnitId: "piece" }, "carton", fr)).toBe(0);
    // a unit the page does not know: the old cap, the server decides
    expect(qtyDecimalsFor({ isWeighed: false, baseUnitId: "x" }, "x", fr)).toBe(3);
  });
  it("the server's fraction_not_allowed is a field message in both languages (qty, qty_received, counted_qty)", () => {
    for (const field of ["qty", "qty_received", "counted_qty"]) {
      expect(fieldMessage(errs(ar), field, "fraction_not_allowed")).toBe("هذه الوحدة لا تقبل الكسور — اكتب عدداً صحيحاً");
      expect(fieldMessage(errs(en as never), field, "fraction_not_allowed")).toBe("This unit does not take fractions — enter a whole number");
    }
  });
  it("turning fractions off while they are open says where: the documents and the balances", () => {
    const res = (documents: string[], balances: number) => ({ ok: false as const, code: "IN_USE" as const,
      detail: { field: "allows_fractions", reason: "fractions_in_use", documents, balances } });
    const a = errorMessage(errs(ar), res(["TRF-MAIN-14", "ADJ-MAIN-3"], 1))!;
    expect(a).toContain("TRF-MAIN-14, ADJ-MAIN-3");
    expect(a).toContain("رصيد صنف واحد");
    const b = errorMessage(errs(ar), res([], 3))!;
    expect(b).not.toContain("المستندات");
    expect(b).toContain("أرصدة 3 أصناف");
    expect(errorMessage(errs(ar), res(["TRF-MAIN-14"], 0))).not.toContain("رصيد");
    expect(errorMessage(errs(en as never), res(["TRF-MAIN-14"], 2))).toContain("TRF-MAIN-14");
  });
});

describe("m-k: a member covering several branches sees all of them in the outgoing list when no branch is chosen", () => {
  const branches = [{ id: "b1", isActive: true }, { id: "b2", isActive: true }, { id: "b3", isActive: false }];
  it("the shell's branch wins; else every active branch the member covers; an all-branch member is not filtered", () => {
    expect(outgoingBranches("b2", false, branches)).toEqual(["b2"]);
    expect(outgoingBranches(null, false, branches)).toEqual(["b1", "b2"]);
    expect(outgoingBranches(null, true, branches)).toBeUndefined();
    expect(outgoingBranches("b1", true, branches)).toEqual(["b1"]);
  });
  it("stockRepo.transfers filters by a branch SET", async () => {
    const calls: [string, ...unknown[]][] = [];
    db.from.mockReturnValue(query({ data: [], error: null }, calls));
    await stockRepo.transfers(C, { sourceBranchIds: ["b1", "b2"], limit: 100 });
    expect(calls).toContainEqual(["in", "source_branch_id", ["b1", "b2"]]);
    await stockRepo.transfers(C, { destBranchIds: ["b2"], limit: 100 });
    expect(calls).toContainEqual(["in", "dest_branch_id", ["b2"]]);
  });
});

describe("year close: the unfinished-import sentence agrees in number (9c wording)", () => {
  const msg = (applied: number, count: number) => errorMessage(errs(ar), { ok: false, code: "VALIDATION_FAILED",
    detail: { errors: [{ field: "opening", code: "incomplete_import", applied, batch_count: count }] } })!;
  it("دفعة واحدة / دفعتين / 3 دفعات / 11 دفعة", () => {
    expect(msg(1, 2)).toContain("طُبّقت دفعة واحدة من أصل دفعتين");
    expect(msg(0, 1)).toContain("لم تُطبَّق أي دفعة من أصل دفعة واحدة");
    expect(msg(2, 3)).toContain("طُبّقت دفعتان من أصل 3 دفعات");
    expect(msg(5, 11)).toContain("طُبّقت 5 دفعات من أصل 11 دفعة");
    expect(msg(1, 2)).not.toContain("2 دفعات");
  });
});

describe("9c RPC arguments (signatures never change)", () => {
  it("reports, the override write and the negative-stock key", async () => {
    db.rpc.mockResolvedValue({ data: {}, error: null });
    await reportRepo.run("report_write_offs", C, { limit: 1 });
    expect(db.rpc).toHaveBeenLastCalledWith("report_write_offs", { p_company_id: C, p_filters: { limit: 1 } });
    await settingsRepo.roleOverrideSet(C, "storekeeper", "inventory.cost.view", true);
    expect(db.rpc).toHaveBeenLastCalledWith("role_override_set", { p_company_id: C, p_role: "storekeeper", p_permission: "inventory.cost.view", p_granted: true });
    await settingsRepo.setNegativeStock(C, false);
    expect(db.rpc).toHaveBeenLastCalledWith("company_update_settings", { p_company_id: C, p_settings: { allow_negative_stock: false } });
  });
  it("R54: fraction_base_qty says what a valid quantity is, at qty / qty_received, in both languages", () => {
    const v = { unit: "كيلو", qty: "0.5", base_unit: "حبة", base_qty: "0.5" };
    for (const field of ["qty", "qty_received", "lines[1].qty"]) {
      const a = fieldMessage(errs(ar), field, "fraction_base_qty", v);
      expect(a).toContain("0.5 كيلو = 0.5 حبة");
      expect(a).toContain("الوحدة الأساسية «حبة» لا تقبل الكسور");
      expect(fieldMessage(errs(en as never), field, "fraction_base_qty", { ...v, unit: "kilo", base_unit: "piece" })).toContain("0.5 kilo = 0.5 piece");
    }
  });
});
