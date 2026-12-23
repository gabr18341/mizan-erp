import { beforeEach, describe, expect, it, vi } from "vitest";

const repo = vi.hoisted(() => ({ currentUserId: vi.fn(), categories: vi.fn(), upsertCategory: vi.fn(), recordedAs: vi.fn() }));
vi.mock("../repository", () => ({ partiesRepo: repo }));
import { savePartyCategoryAction } from "../actions";

const C = "11111111-1111-4111-8111-111111111111", G = "22222222-2222-4222-8222-222222222222";
beforeEach(() => { vi.resetAllMocks(); repo.currentUserId.mockResolvedValue("u"); repo.upsertCategory.mockResolvedValue({ ok: true, data: { id: G } }); });

describe("a party category is saved (T009)", () => {
  it("a new one with its kind and names; an edit sends only what changed, a cleared English name as null", async () => {
    expect((await savePartyCategoryAction({ companyId: C, kind: "supplier", nameAr: " نقل ", nameEn: "" })).ok).toBe(true);
    expect(repo.upsertCategory).toHaveBeenLastCalledWith(C, { kind: "supplier", name_ar: "نقل", name_en: null });
    await savePartyCategoryAction({ companyId: C, id: G, isActive: false });
    expect(repo.upsertCategory).toHaveBeenLastCalledWith(C, { id: G, is_active: false });
  });
  it("a new one without a name or a kind, and a signed-out caller, are refused before any write", async () => {
    expect(await savePartyCategoryAction({ companyId: C, kind: "customer" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await savePartyCategoryAction({ companyId: C, nameAr: "أ" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    repo.currentUserId.mockResolvedValue(null);
    expect(await savePartyCategoryAction({ companyId: C, kind: "customer", nameAr: "أ" })).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(repo.upsertCategory).not.toHaveBeenCalled();
  });
});
