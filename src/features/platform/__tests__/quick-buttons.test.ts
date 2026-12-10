import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { moveButton, quickErrorsOf } from "../components/terminal-model";
import { makePlatformService } from "../service";
import type { PlatformRepo } from "../repository";

vi.mock("../repository", () => ({ platformRepo: {} }));

// nav round N4 item 6: the POS quick buttons editor (pos_quick_buttons_set, migration 20270113000006).

function tr(ns: Record<string, unknown>): ErrorsTranslator {
  const get = (k: string) => k.split(".").reduce<unknown>((o, p) => (o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined), ns);
  const t = ((k: string, v: Record<string, string | number> = {}) => {
    const s = get(k);
    if (typeof s !== "string") throw new Error(`missing ${k}`);
    return s.replace(/\{(\w+)\}/g, (_, n: string) => (n in v ? String(v[n]) : `{${n}}`));
  }) as ErrorsTranslator;
  t.has = (k: string) => typeof get(k) === "string";
  return t;
}
const tq = tr(ar.settings.quick.errors);
const te = tr(ar.errors);

describe("quick buttons", () => {
  it("sends the ordered list: unit and label only when set", async () => {
    const quickButtonsSet = vi.fn(async () => ok({}));
    const svc = makePlatformService({ quickButtonsSet } as unknown as PlatformRepo);
    await svc.setQuickButtons({ companyId: "c", branchId: "b", buttons: [{ itemId: "i1", itemUnitId: "u1", label: "خبز" }, { itemId: "i2" }] });
    expect(quickButtonsSet).toHaveBeenCalledWith("c", "b", [{ item_id: "i1", item_unit_id: "u1", label: "خبز" }, { item_id: "i2" }]);
  });
  it("moves a button up and down, never past an end", () => {
    expect(moveButton(["a", "b", "c"], 1, -1)).toEqual(["b", "a", "c"]);
    expect(moveButton(["a", "b", "c"], 1, 1)).toEqual(["a", "c", "b"]);
    expect(moveButton(["a", "b"], 0, -1)).toEqual(["a", "b"]);
  });
  it("says every refusal of the contract under its button or on the banner", () => {
    for (const [field, code] of [["item_id", "required"], ["item_id", "invalid"], ["item_id", "not_found"], ["item_id", "inactive"], ["item_id", "duplicate"],
      ["item_unit_id", "invalid"], ["item_unit_id", "not_found"], ["label", "invalid"]]) {
      const e = quickErrorsOf(tq, te, fail("VALIDATION_FAILED", { errors: [{ line: 3, field, code }] }));
      expect(e.lines[3]).toBe((ar.settings.quick.errors as unknown as Record<string, Record<string, string>>)[field][code]);
      expect(e.form).toBe(ar.settings.quick.errors.seeLines);
    }
    expect(quickErrorsOf(tq, te, fail("VALIDATION_FAILED", { errors: [{ field: "buttons", code: "too_many", max: 30 }] })).form).toBe("30 زراً على الأكثر.");
    expect(quickErrorsOf(tq, te, fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "colour", code: "unknown" }] })).lines[1]).toBe(ar.settings.quick.errors.invalid);
    expect(quickErrorsOf(tq, te, fail("INSUFFICIENT_PERMISSION", { permission: "terminals.manage" })).form).toBe(ar.settings.quick.errors.noPermission);
    expect(quickErrorsOf(tq, te, fail("BRANCH_OUT_OF_SCOPE")).form).toBe(ar.errors.BRANCH_OUT_OF_SCOPE);
  });
});
