import { createTranslator } from "next-intl";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { makePlatformService } from "../service";
import type { PlatformRepo } from "../repository";

const repo = vi.hoisted(() => ({
  currentUserId: vi.fn<() => Promise<string | null>>(),
  warehouseUpsert: vi.fn(),
}));
vi.mock("../repository", () => ({ platformRepo: repo }));
vi.mock("next/headers", () => ({ cookies: async () => ({ delete: vi.fn() }) }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));

import { upsertWarehouseAction } from "../actions";

const C = "22222222-2222-4222-8222-222222222222";
const B = "11111111-1111-4111-8111-111111111111";
const W = "33333333-3333-4333-8333-333333333333";
const create = { companyId: C, branchId: B, code: "KH2", nameAr: "مخزن الخرطوم الثاني" };

beforeEach(() => vi.resetAllMocks());

describe("upsertWarehouseAction (validation before session, one service call)", () => {
  it("refuses a code the RPC would refuse, before the session or the repository are touched", async () => {
    for (const code of ["has space", "عربي", "x".repeat(21), ""]) {
      const res = await upsertWarehouseAction({ ...create, code });
      expect(res).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "code" }] } });
    }
    expect(repo.currentUserId).not.toHaveBeenCalled();
    expect(repo.warehouseUpsert).not.toHaveBeenCalled();
  });

  it("a new warehouse needs a branch, a code and an Arabic name; each is reported on its own field", async () => {
    const res = await upsertWarehouseAction({ companyId: C } as never);
    const fields = ((res as { detail: { errors: { field: string }[] } }).detail.errors).map((e) => e.field).sort();
    expect(fields).toEqual(["branchId", "code", "nameAr"]);
    expect(repo.warehouseUpsert).not.toHaveBeenCalled();
  });

  it("an edit may send only what changes (no branch, code or name needed)", async () => {
    repo.currentUserId.mockResolvedValue("u1");
    repo.warehouseUpsert.mockResolvedValue(ok({ id: W }));
    expect(await upsertWarehouseAction({ companyId: C, id: W, isDefaultSales: true })).toMatchObject({ ok: true });
    expect(repo.warehouseUpsert).toHaveBeenCalledWith(C, { id: W, is_default_sales: true });
  });

  it("refuses a name over 120 characters and an English name over 120", async () => {
    expect(await upsertWarehouseAction({ ...create, nameAr: "ا".repeat(121) })).toMatchObject({ code: "VALIDATION_FAILED" });
    expect(await upsertWarehouseAction({ ...create, nameEn: "a".repeat(121) })).toMatchObject({ code: "VALIDATION_FAILED" });
  });

  it("returns NOT_AUTHENTICATED without a session", async () => {
    repo.currentUserId.mockResolvedValue(null);
    expect(await upsertWarehouseAction(create)).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(repo.warehouseUpsert).not.toHaveBeenCalled();
  });

  it("passes the RPC's refusals through unchanged (permission, duplicate code, inactive default, branch scope, transit)", async () => {
    repo.currentUserId.mockResolvedValue("u1");
    const refusals = [
      fail("INSUFFICIENT_PERMISSION"),
      fail("DUPLICATE", { field: "code" }),
      fail("VALIDATION_FAILED", { errors: [{ field: "is_default_sales", code: "inactive" }] }),
      fail("BRANCH_OUT_OF_SCOPE"),
      fail("VALIDATION_FAILED", { errors: [{ field: "kind", code: "transit" }] }),
    ];
    for (const r of refusals) {
      repo.warehouseUpsert.mockResolvedValueOnce(r);
      expect(await upsertWarehouseAction(create)).toEqual(r);
    }
  });
});

describe("platformService.upsertWarehouse payload", () => {
  const svc = (upsert = vi.fn<PlatformRepo["warehouseUpsert"]>(async () => ok({ id: W }))) => {
    const r = { warehouseUpsert: upsert } as unknown as PlatformRepo;
    return { service: makePlatformService(r), upsert };
  };
  const json = (v: unknown) => JSON.parse(JSON.stringify(v));

  it("create: snake_case fields, no id key, no empty optionals", async () => {
    const { service, upsert } = svc();
    await service.upsertWarehouse({ ...create, isDefaultSales: true, isActive: true });
    expect(upsert.mock.calls[0][0]).toBe(C);
    expect(json(upsert.mock.calls[0][1])).toEqual({ branch_id: B, code: "KH2", name_ar: "مخزن الخرطوم الثاني", is_default_sales: true, is_active: true });
  });

  it("edit: id is sent, null clears the English name, a stop sends only is_active", async () => {
    const { service, upsert } = svc();
    await service.upsertWarehouse({ companyId: C, id: W, nameEn: null });
    await service.upsertWarehouse({ companyId: C, id: W, isActive: false });
    expect(json(upsert.mock.calls[0][1])).toEqual({ id: W, name_en: null });
    expect(json(upsert.mock.calls[1][1])).toEqual({ id: W, is_active: false });
  });

  it("returns the repository's result untouched", async () => {
    const { service } = svc(vi.fn<PlatformRepo["warehouseUpsert"]>(async () => fail("DUPLICATE", { field: "code" })));
    expect(await service.upsertWarehouse(create)).toEqual({ ok: false, code: "DUPLICATE", detail: { field: "code" } });
  });
});

/** A translator over the real "errors" namespace of both languages. */
const translator = (locale: "ar" | "en"): ErrorsTranslator => {
  const messages = { errors: locale === "ar" ? ar.errors : en.errors };
  const t = createTranslator({ locale, messages, namespace: "errors" }) as unknown as ErrorsTranslator;
  return t;
};

describe("error sentences the warehouses screen shows", () => {
  const inactive = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "is_default_sales", code: "inactive" }] } };

  it("stopping the default warehouse of a branch explains what to do, in the banner and on the field", () => {
    for (const [loc, msgs] of [["ar", ar], ["en", en]] as const) {
      const t = translator(loc);
      expect(errorMessage(t, inactive)).toBe(msgs.errors.form.is_default_sales.inactive);
      expect(fieldMessage(t, "is_default_sales", "inactive")).toBe(msgs.errors.fieldAt.is_default_sales.inactive);
      expect(errorMessage(t, inactive)).not.toBe(msgs.errors.VALIDATION_FAILED);
    }
  });

  it("a branch cannot be changed after creation (immutable) gets the existing sentence", () => {
    const t = translator("ar");
    expect(fieldMessage(t, "branch_id", "immutable")).toBe(ar.errors.field.immutable);
  });

  it("the transit warehouse refusal and a plain permission refusal have sentences", () => {
    const t = translator("ar");
    expect(fieldMessage(t, "kind", "transit")).toBe(ar.errors.field.transit);
    expect(errorMessage(t, { ok: false, code: "INSUFFICIENT_PERMISSION" })).toBe(ar.errors.INSUFFICIENT_PERMISSION);
    expect(errorMessage(t, { ok: false, code: "BRANCH_OUT_OF_SCOPE" })).toBe(ar.errors.BRANCH_OUT_OF_SCOPE);
  });

  it("stopping a warehouse that holds stock or has open documents says why and what to do (the documents are listed)", () => {
    for (const [loc, msgs] of [["ar", ar], ["en", en]] as const) {
      const t = translator(loc);
      const stock = { ok: false as const, code: "IN_USE" as const, detail: { field: "is_active", reason: "has_stock" } };
      const docs = { ok: false as const, code: "IN_USE" as const, detail: { field: "is_active", reason: "open_documents", documents: ["TRF-1", "ADJ-2"] } };
      expect(errorMessage(t, stock)).toBe(msgs.errors.inUse.is_active.has_stock);
      expect(errorMessage(t, docs)).toContain("TRF-1, ADJ-2");
      expect(errorMessage(t, docs)).not.toContain("open_documents");
    }
  });

  it("un-ticking the default (is_default_sales required) has its own sentence in the banner and on the field", () => {
    const required = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "is_default_sales", code: "required" }] } };
    for (const [loc, msgs] of [["ar", ar], ["en", en]] as const) {
      const t = translator(loc);
      expect(errorMessage(t, required)).toBe(msgs.errors.form.is_default_sales.required);
      expect(fieldMessage(t, "is_default_sales", "required")).toBe(msgs.errors.fieldAt.is_default_sales.required);
    }
  });
});
