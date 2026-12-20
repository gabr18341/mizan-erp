import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({}) }));
import { makeReportService, makeSettingsService, OVERRIDE_ROLES } from "../service";
import type { ReportRepo, SettingsRepo } from "../repository";
import { OVERRIDABLE_PERMISSIONS } from "../repository";
import { OVERRIDABLE } from "../schemas";

const C = "11111111-1111-4111-8111-111111111111";
const ok = (data: unknown) => ({ ok: true as const, data, warnings: [] });

function repo(answers: unknown[] = []) {
  const run = vi.fn();
  for (const a of answers) run.mockResolvedValueOnce(a);
  const r = { run, itemByCode: vi.fn().mockResolvedValue({ id: "i1", code: "SUG1", nameAr: "سكر", nameEn: null }), negativeStockAllowed: vi.fn() };
  return r as unknown as ReportRepo & { run: typeof run; itemByCode: ReturnType<typeof vi.fn> };
}
beforeEach(() => vi.resetAllMocks());

describe("report service", () => {
  it("the valuation is not asked for a member without inventory.cost.view (hide by not fetching)", async () => {
    const r = repo();
    expect(await makeReportService(r).read("valuation", C, {}, { branchId: null, costView: false })).toEqual({ status: "restricted" });
    expect(r.run).not.toHaveBeenCalled();
  });
  it("the RPC's cost_restricted is the restricted state too", async () => {
    const r = repo([{ ok: false, code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } }]);
    expect((await makeReportService(r).read("valuation", C, {}, { branchId: null, costView: true })).status).toBe("restricted");
  });
  it("the item card needs an item; an unknown code is said; a known one is sent as item_id with the shell's branch", async () => {
    const r = repo([ok({ rows: [], totals: {}, item: {}, opening: {} })]);
    const s = makeReportService(r);
    expect(await s.read("item-card", C, {}, { branchId: null, costView: true })).toEqual({ status: "needItem" });
    r.itemByCode.mockResolvedValueOnce(null);
    expect(await s.read("item-card", C, { itemCode: "ZZ" }, { branchId: null, costView: true })).toEqual({ status: "itemNotFound", code: "ZZ" });
    await s.read("item-card", C, { itemCode: "sug1" }, { branchId: "b1", costView: true });
    expect(r.run).toHaveBeenLastCalledWith("report_item_card", C, { limit: 500, branch_ids: ["b1"], item_id: "i1" });
  });
  it("the item code is looked up as given first, then in its Latin-digit form; the typed-by-hand Arabic digits still find the item", async () => {
    const card = ok({ rows: [], totals: {}, item: {}, opening: {} });
    // a code stored with Arabic-Indic digits (the item page's link): found as given, the Latin form is not asked
    let r = repo([card]);
    r.itemByCode.mockResolvedValueOnce({ id: "i9", code: "٠٠١٢٣", nameAr: "شاي", nameEn: null });
    await makeReportService(r).read("item-card", C, { itemCode: "٠٠١٢٣", itemCodeLatin: "00123" }, { branchId: null, costView: false });
    expect(r.itemByCode.mock.calls).toEqual([[C, "٠٠١٢٣"]]);
    expect(r.run).toHaveBeenLastCalledWith("report_item_card", C, { limit: 500, item_id: "i9" });
    // a code stored with Latin digits and typed on an Arabic keypad: the given form finds nothing, the Latin form finds it
    r = repo([card]);
    r.itemByCode.mockResolvedValueOnce(null).mockResolvedValueOnce({ id: "i8", code: "00123", nameAr: "شاي", nameEn: null });
    const res = await makeReportService(r).read("item-card", C, { itemCode: "٠٠١٢٣", itemCodeLatin: "00123" }, { branchId: null, costView: false });
    expect(r.itemByCode.mock.calls).toEqual([[C, "٠٠١٢٣"], [C, "00123"]]);
    expect(res).toMatchObject({ status: "ok", item: { code: "00123" } });
    // neither: not found, said with the code as typed
    r = repo();
    r.itemByCode.mockResolvedValue(null);
    expect(await makeReportService(r).read("item-card", C, { itemCode: "٠٩", itemCodeLatin: "09" }, { branchId: null, costView: false }))
      .toEqual({ status: "itemNotFound", code: "٠٩" });
  });
  it("an exception list reads 1000 rows on screen and 5000 for the file", async () => {
    const r = repo([ok({ rows: [] }), ok({ rows: [] })]);
    const s = makeReportService(r);
    await s.read("expiry", C, { days: 30 }, { branchId: null, costView: false });
    expect(r.run).toHaveBeenLastCalledWith("report_expiry", C, { limit: 1000, days: 30 });
    await s.csv("expiry", C, {}, { branchId: null, costView: false });
    expect(r.run).toHaveBeenLastCalledWith("report_expiry", C, { limit: 5000 });
  });
  it("the export of a paged report follows `next` from the first page (the page's own `after` is ignored)", async () => {
    const page = (code: string, next: unknown) => ok({ rows: [{ item_id: code, code, name_ar: code, warehouse_id: "w", warehouse_code: "W", qty: 1, base_unit: "حبة", display_unit: "حبة", display_qty: 1 }], truncated: !!next, next });
    const r = repo([page("A", { code: "A", warehouse_code: "W", batch_no: "" }), page("B", null)]);
    const res = await makeReportService(r).csv("balances", C, { after: { code: "Z" } }, { branchId: null, costView: false });
    expect(r.run.mock.calls.map((c) => (c[2] as { after?: unknown }).after)).toEqual([undefined, { code: "A", warehouse_code: "W", batch_no: "" }]);
    expect(res.status === "ok" && res.view.rows.map((x) => (x as { code: string }).code)).toEqual(["A", "B"]);
    expect(res.status === "ok" && res.capped).toBe(false);
  });
});

describe("inventory settings", () => {
  it("the five overridable permissions are role_override_set's whitelist, in the schema and the repository alike", () => {
    expect([...OVERRIDABLE].sort()).toEqual([...OVERRIDABLE_PERMISSIONS].sort());
    expect(OVERRIDE_ROLES["inventory.items.manage"]).toEqual(["branch_manager"]);
    expect(OVERRIDE_ROLES["inventory.cost.view"]).not.toContain("owner");
  });
  it("a cell is the override when there is one, else the role's default; overridden only when it differs", async () => {
    const r = { permissionMatrix: vi.fn().mockResolvedValue({
      roles: [{ code: "owner", nameAr: "المالك", nameEn: null }, { code: "branch_manager", nameAr: "مدير فرع", nameEn: null }],
      defaults: [{ role: "branch_manager", permission: "inventory.cost.view" }],
      overrides: [{ role: "branch_manager", permission: "inventory.cost.view", granted: false }, { role: "cashier", permission: "pos.price.override", granted: false }],
    }) } as unknown as SettingsRepo;
    const m = await makeSettingsService(r).permissionMatrix(C);
    expect(m.roles.map((x) => x.code)).toEqual(["branch_manager"]);
    expect(m.cells.find((c) => c.role === "branch_manager" && c.permission === "inventory.cost.view")).toEqual({ role: "branch_manager", permission: "inventory.cost.view", byDefault: true, granted: false, overridden: true });
    expect(m.cells.find((c) => c.role === "cashier" && c.permission === "pos.price.override")).toMatchObject({ granted: false, overridden: false });
    expect(m.cells.some((c) => c.role === "cashier" && c.permission === "inventory.items.manage")).toBe(false);
  });
  it("the negative-stock switch writes the one validated key through company_update_settings", async () => {
    const r = { setNegativeStock: vi.fn().mockResolvedValue(ok({})) } as unknown as SettingsRepo;
    await makeSettingsService(r).setNegativeStock({ companyId: C, allowed: false });
    expect(r.setNegativeStock).toHaveBeenCalledWith(C, false);
  });
});
