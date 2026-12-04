import { createTranslator } from "next-intl";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "../error-message";
import type { ErrorsTranslator } from "../error-message";

/** A translator over the real "errors" namespace (what next-intl gives client and server code). */
const translator = (messages: Record<string, unknown>): ErrorsTranslator => {
  const get = (key: string) => key.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], messages);
  const t = ((key: string, values?: Record<string, string | number>) => {
    const v = get(key);
    if (typeof v !== "string") throw new Error(`missing ${key}`);
    return v.replace(/\{(\w+)\}/g, (m, k: string) => (values && k in values ? String(values[k]) : m));
  }) as ErrorsTranslator;
  t.has = (key: string) => typeof get(key) === "string";
  return t;
};

describe("errorMessage", () => {
  it("a report's from.after_to gets its own sentence, not the generic VALIDATION_FAILED (final review)", () => {
    const res = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "from", code: "after_to" }] } };
    expect(errorMessage(translator(ar.errors), res)).toBe(ar.errors.form.from.after_to);
    expect(errorMessage(translator(en.errors), res)).toBe(en.errors.form.from.after_to);
  });

  it("a cost-restricted refusal gets its own sentence, plain INSUFFICIENT_PERMISSION keeps the generic one (Task CC)", () => {
    const res = { ok: false as const, code: "INSUFFICIENT_PERMISSION" as const, detail: { code: "cost_restricted" } };
    expect(errorMessage(translator(ar.errors), res)).toBe(ar.errors.costRestricted);
    expect(errorMessage(translator(en.errors), res)).toBe(en.errors.costRestricted);
    expect(errorMessage(translator(en.errors), { ok: false, code: "INSUFFICIENT_PERMISSION" })).toBe(en.errors.INSUFFICIENT_PERMISSION);
  });

  it("an approver who does not cover the branch gets its own sentence, a plain INVALID_APPROVER keeps the wrong-PIN one (Task AP, n-1)", () => {
    const res = { ok: false as const, code: "INVALID_APPROVER" as const, detail: { reason: "approver_branch" } };
    expect(errorMessage(translator(ar.errors), res)).toBe(ar.errors.approverBranch);
    expect(errorMessage(translator(en.errors), res)).toBe(en.errors.approverBranch);
    expect(en.errors.approverBranch).not.toBe(en.errors.INVALID_APPROVER);
    expect(errorMessage(translator(en.errors), { ok: false, code: "INVALID_APPROVER" })).toBe(en.errors.INVALID_APPROVER);
  });

  it("system_account (opening rows) and cost_account_type (cost-key mapping) have messages in both languages (Task CC fix round 1)", () => {
    for (const m of [ar.errors, en.errors]) {
      expect(translator(m).has("field.system_account")).toBe(true);
      expect(translator(m).has("field.cost_account_type")).toBe(true);
    }
  });

  it("falls back to the code's sentence, and is null for a success", () => {
    const t = translator(ar.errors);
    expect(errorMessage(t, { ok: false, code: "PERIOD_CLOSED" })).toBe(ar.errors.PERIOD_CLOSED);
    expect(errorMessage(t, { ok: true, data: null, warnings: [] })).toBeNull();
  });

  it("the new chart codes of the fix wave have messages in both languages", () => {
    for (const m of [ar.errors, en.errors]) {
      for (const code of ["parent_mismatch", "system", "cash_box_branch"]) expect(m.field).toHaveProperty(code);
      for (const k of ["type.parent_mismatch", "type.has_children", "type.system", "is_group.system", "currency.not_allowed"]) {
        expect(translator(m).has(`form.${k}`), k).toBe(true);
      }
    }
  });

  it("a manual journal line on a control account says so in accountant wording (T003 Task CA)", () => {
    expect(translator(ar.errors).has("field.control_account")).toBe(true);
    expect(ar.errors.field.control_account).toBe("حساب مراقبة: يتغذى من المستندات وحدها، فلا يقبل قيداً يدوياً ولا ربطاً بدور آخر");
    expect(en.errors.field.control_account).toMatch(/^Control account/);
    for (const m of [ar.errors, en.errors]) expect(m.field.control_account_required).toBeTruthy();
    expect(ar.accounting.opening.controlAccount).toBe("حساب مراقبة: رصيده الافتتاحي يدخل من شاشة العملاء/الموردين/المخزون");
    expect(en.accounting.opening.controlAccount).toMatch(/^Control account/);
    for (const m of [ar.accounting, en.accounting]) {
      expect(m.accounts.control).toBeTruthy();
      expect(m.accounts.controlHint).toBeTruthy();
      expect(m.journals.controlTag).toBeTruthy();
    }
  });

  it("closing a year that holds an unfinished opening import says what to do (T002C, periods screen)", () => {
    const res = { ok: false as const, code: "VALIDATION_FAILED" as const,
      detail: { errors: [{ field: "opening", code: "incomplete_import", applied: 1, batch_count: 2 }] } };
    // the sentence counts with ICU plurals (9c), so it is read through next-intl's own formatter
    const icu = (m: unknown) => createTranslator({ locale: "ar", messages: { errors: m } as never, namespace: "errors" } as never) as unknown as ErrorsTranslator;
    const ar1 = errorMessage(icu(ar.errors), res)!;
    // T002D: no "finish the import" (a past year's import cannot be finished): the counts, the owner's undo, then close
    // 9c: the counts agree in number («دفعة واحدة من أصل دفعتين», never «2 دفعات»)
    expect(ar1).toContain("طُبّقت دفعة واحدة من أصل دفعتين");
    expect(ar1).toContain("اطلب من المالك التراجع عنه من صفحة الأرصدة الافتتاحية");
    expect(ar1).toContain("ثم أقفل السنة");
    expect(ar1).not.toContain("أكمل");
    const en1 = errorMessage(icu(en.errors), res)!;
    expect(en1).toContain("1 of 2 batches applied");
    expect(en1).not.toMatch(/finish the import/i);
  });

  it("fractions in use and fractional factors (O22, R52): the counts agree in number in Arabic, and the items are named", () => {
    const icu = (m: unknown) => createTranslator({ locale: "ar", messages: { errors: m } as never, namespace: "errors" } as never) as unknown as ErrorsTranslator;
    const t = icu(ar.errors);
    const docs = (n: number) => errorMessage(t, { ok: false, code: "IN_USE",
      detail: { field: "allows_fractions", reason: "fractions_in_use", documents: Array.from({ length: n }, (_, i) => `TRF-${i + 1}`), balances: 0 } })!;
    expect(docs(1)).toContain("مستند مفتوح واحد TRF-1");
    expect(docs(2)).toContain("مستندان مفتوحان TRF-1, TRF-2");
    expect(docs(3)).toContain("3 مستندات مفتوحة");
    expect(docs(11)).toContain("11 مستنداً مفتوحاً");
    const f = errorMessage(t, { ok: false, code: "IN_USE", detail: { field: "allows_fractions", reason: "fractional_factors", items: ["BX1", "BX2"] } })!;
    expect(f).toContain("BX1, BX2");
    expect(f).not.toBe(t("IN_USE"));
    const fe = errorMessage(icu(en.errors), { ok: false, code: "IN_USE", detail: { field: "allows_fractions", reason: "fractional_factors", items: ["BX1"] } })!;
    expect(fe).toContain("BX1");
  });
  it("a non-integer factor on a whole-only base says to make the smallest unit the base (R52), at the factor and on an import row", () => {
    for (const m of [ar, en]) {
      const t = createTranslator({ locale: m === ar ? "ar" : "en", messages: { errors: m.errors } as never, namespace: "errors" } as never) as unknown as ErrorsTranslator;
      const atFactor = fieldMessage(t, "units[1].factor", "fraction_base");
      const atRow = fieldMessage(t, "units", "fraction_base");
      expect(atFactor).not.toBe(t("field.invalid"));
      expect(atRow).not.toBe(t("field.invalid"));
      expect(atFactor).toMatch(m === ar ? /أصغر وحدة/ : /smallest unit/);
      expect(atRow).toMatch(m === ar ? /أصغر وحدة/ : /smallest unit/);
    }
  });
});
