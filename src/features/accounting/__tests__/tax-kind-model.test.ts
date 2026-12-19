import { createTranslator } from "next-intl";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { kindLocksRate, kindRateAgree, rateForKind, supplyLines, TAX_KINDS, toTaxKind } from "../components/tax-kind-model";
import { taxSchema } from "../schemas";

const C = "11111111-1111-4111-8111-111111111111";
const base = { companyId: C, nameAr: "ق.م", isInclusive: false, accountOut: null, accountIn: null };

describe("tax kind model (T006 M1)", () => {
  it("has the three kinds of the table check, standard first", () => {
    expect(TAX_KINDS).toEqual(["standard", "zero", "exempt"]);
  });

  it("zero-rated and exempt lock the rate at 0; standard does not", () => {
    expect(kindLocksRate("standard")).toBe(false);
    expect(kindLocksRate("zero")).toBe(true);
    expect(kindLocksRate("exempt")).toBe(true);
    expect(rateForKind("zero", "15")).toBe("0");
    expect(rateForKind("exempt", "")).toBe("0");
    expect(rateForKind("standard", "15")).toBe("15");
    expect(rateForKind("standard", "")).toBe("");
  });

  it("reads an unknown or missing stored kind as standard", () => {
    expect(toTaxKind("zero")).toBe("zero");
    expect(toTaxKind("exempt")).toBe("exempt");
    expect(toTaxKind("standard")).toBe("standard");
    for (const v of [undefined, null, "", "Zero", "other", 1]) expect(toTaxKind(v)).toBe("standard");
  });

  it("agrees with the server on rate and kind", () => {
    expect(kindRateAgree("standard", "15")).toBe(true);
    expect(kindRateAgree("standard", "0")).toBe(true);
    expect(kindRateAgree("zero", "0")).toBe(true);
    expect(kindRateAgree("exempt", "0.0")).toBe(true);
    expect(kindRateAgree("zero", "5")).toBe(false);
    expect(kindRateAgree("exempt", "0.0001")).toBe(false);
  });

  it("lists the supplies sales first, then purchases, in kind order", () => {
    const lines = supplyLines({ sales: { standard: 100, zero: 50, exempt: 40 }, purchases: { standard: 100, zero: 5327, exempt: 8 } });
    expect(lines.map((l) => `${l.side}:${l.kind}:${l.amount}`)).toEqual([
      "sales:standard:100", "sales:zero:50", "sales:exempt:40",
      "purchases:standard:100", "purchases:zero:5327", "purchases:exempt:8",
    ]);
  });

  it("gives purchases without amounts for a caller without the cost view, and nothing for an old result", () => {
    const lines = supplyLines({ sales: { standard: 1, zero: 2, exempt: 3 }, purchases: null });
    expect(lines.filter((l) => l.side === "purchases").map((l) => l.amount)).toEqual([null, null, null]);
    expect(lines.filter((l) => l.side === "sales").map((l) => l.amount)).toEqual([1, 2, 3]);
    expect(supplyLines(undefined)).toEqual([]);
  });
});

describe("taxSchema kind (T006 M1)", () => {
  it("keeps working without a kind (callers before M1)", () => {
    const r = taxSchema.parse({ ...base, rate: "15" });
    expect(r.kind).toBeUndefined();
  });

  it("takes each kind and refuses another", () => {
    expect(taxSchema.parse({ ...base, rate: "0", kind: "zero" }).kind).toBe("zero");
    expect(taxSchema.parse({ ...base, rate: "٠", kind: "exempt" }).kind).toBe("exempt");
    expect(taxSchema.parse({ ...base, rate: "15", kind: "standard" }).kind).toBe("standard");
    expect(taxSchema.safeParse({ ...base, rate: "0", kind: "other" }).success).toBe(false);
  });

  it("refuses a zero-rated or exempt tax with a rate, on the rate field", () => {
    for (const kind of ["zero", "exempt"]) {
      const r = taxSchema.safeParse({ ...base, rate: "5", kind });
      expect(r.success).toBe(false);
      expect(r.error?.issues.map((i) => i.path.join("."))).toEqual(["rate"]);
    }
  });
});

/** A translator over the real "errors" namespace of a language. */
const translator = (locale: "ar" | "en"): ErrorsTranslator =>
  createTranslator({ locale, messages: { errors: locale === "ar" ? ar.errors : en.errors }, namespace: "errors" }) as unknown as ErrorsTranslator;

describe("the kind of a used tax (T006 M1 fix round 1: tax_upsert {field:'kind', code:'in_use'})", () => {
  const inUse = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "kind", code: "in_use" }] } };

  it("puts its own sentence on the kind selector in both languages, not the generic in_use one (which speaks of accounts)", () => {
    for (const [loc, msgs] of [["ar", ar], ["en", en]] as const) {
      const t = translator(loc);
      expect(fieldMessage(t, "kind", "in_use")).toBe(msgs.errors.fieldAt.kind.in_use);
      expect(fieldMessage(t, "kind", "in_use")).not.toBe(msgs.errors.field.in_use);
      expect(errorMessage(t, inUse)).toBe(msgs.errors.VALIDATION_FAILED);
    }
  });
});

describe("tax report supplies texts (T006 M1)", () => {
  it("says in both languages that lines without a tax are left out, and keeps no unused key", () => {
    expect(ar.accounting.reports.supplies.hint).toContain("بلا ضريبة");
    expect(en.accounting.reports.supplies.hint).toContain("Lines without a tax are not included");
    for (const s of [ar.accounting.reports.supplies, en.accounting.reports.supplies]) {
      expect(Object.keys(s)).not.toContain("side");
      expect(Object.keys(s)).not.toContain("amount");
      expect(s.hiddenCell).toBeTruthy();
    }
  });
});
