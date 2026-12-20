import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { NextIntlClientProvider } from "next-intl";
import { createTranslator } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import type { TaxRow } from "@/types/accounting";
import { taxKindCorrectSchema } from "../schemas";
import { makeAccountingService } from "../service";
import type { AccountingRepo } from "../repository";
import { TaxKindCorrectView } from "../components/TaxKindCorrect";
import { TaxesManager } from "../components/TaxesManager";
import { canCorrectTaxKind, correctionErrors, correctionInput } from "../components/tax-kind-correct-model";

// TaxesManager reads the router (refresh after a save); a static render has none
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: () => {}, push: () => {}, replace: () => {} }) }));

// T007 Task 4 (T7-A2): the one correction of a legacy 0% tax's kind (tax_kind_correct, migration 20270122000003).
const C = "11111111-1111-4111-8111-111111111111";
const T = "55555555-5555-4555-8555-555555555555";

const tax = (over: Partial<TaxRow> = {}): TaxRow => ({
  id: T, nameAr: "معفاة قديمة", rate: "0", isInclusive: false, accountOut: null, accountIn: null, isActive: true, kind: "standard",
  kindCorrectedAt: null, ...over,
});

const tr = (locale: "ar" | "en", messages: unknown, namespace: string) =>
  createTranslator({ locale, messages: messages as never, namespace } as never) as unknown as ErrorsTranslator;

const ALL_CODES = [
  { field: "kind", code: "invalid" },
  { field: "kind", code: "not_standard" },
  { field: "kind", code: "rate_not_zero" },
  { field: "kind", code: "already_corrected" },
  { field: "reason", code: "invalid" },
];

function render(locale: "ar" | "en", refusal: ReturnType<typeof fail> | null = null) {
  return renderToStaticMarkup(
    <NextIntlClientProvider locale={locale} messages={locale === "ar" ? ar : en} timeZone="Africa/Khartoum">
      <TaxKindCorrectView tax={tax()} open onClose={() => {}} kind={null} onKind={() => {}} reason="" onReason={() => {}} onConfirm={() => {}}
        pending={false} result={refusal} error={refusal ? "خطأ" : null} />
    </NextIntlClientProvider>,
  );
}

describe("canCorrectTaxKind", () => {
  it("only a standard tax at 0% that was never corrected offers the correction", () => {
    expect(canCorrectTaxKind(tax())).toBe(true);
    expect(canCorrectTaxKind(tax({ rate: "0.0000" }))).toBe(true);
    expect(canCorrectTaxKind(tax({ rate: "15" }))).toBe(false);
    expect(canCorrectTaxKind(tax({ rate: "0.0001" }))).toBe(false);
    expect(canCorrectTaxKind(tax({ kind: "zero" }))).toBe(false);
    expect(canCorrectTaxKind(tax({ kind: "exempt" }))).toBe(false);
    expect(canCorrectTaxKind(tax({ kindCorrectedAt: "2026-12-20T10:00:00Z" }))).toBe(false);
  });
});

describe("the request", () => {
  it("the dialog sends the company, the tax, the chosen kind and the reason as typed", () => {
    expect(correctionInput(C, T, "exempt", "  كانت تعني معفاة  ")).toEqual({ companyId: C, taxId: T, kind: "exempt", reason: "  كانت تعني معفاة  " });
    expect(correctionInput(C, T, "zero", "تصدير")).toEqual({ companyId: C, taxId: T, kind: "zero", reason: "تصدير" });
  });

  it("the schema: zero or exempt only, a reason of 1..400 characters after trimming", () => {
    const base = { companyId: C, taxId: T, kind: "exempt", reason: "سبب" };
    expect(taxKindCorrectSchema.safeParse(base).success).toBe(true);
    expect(taxKindCorrectSchema.safeParse({ ...base, kind: "zero" }).success).toBe(true);
    expect(taxKindCorrectSchema.safeParse({ ...base, kind: "standard" }).success).toBe(false);
    expect(taxKindCorrectSchema.safeParse({ ...base, reason: "   " }).success).toBe(false);
    expect(taxKindCorrectSchema.safeParse({ ...base, reason: "س".repeat(401) }).success).toBe(false);
    const p = taxKindCorrectSchema.safeParse({ ...base, reason: `  ${"س".repeat(400)}  ` });
    expect(p.success && p.data.reason.length).toBe(400);
  });

  it("the service calls tax_kind_correct with exactly the four arguments", async () => {
    const taxKindCorrect = vi.fn(async () => ok({ id: T, kind: "exempt", kind_corrected_at: "2026-12-20T10:00:00Z" }));
    const svc = makeAccountingService({ taxKindCorrect } as unknown as AccountingRepo);
    await svc.correctTaxKind({ companyId: C, taxId: T, kind: "exempt", reason: "سبب" });
    expect(taxKindCorrect).toHaveBeenCalledWith(C, T, "exempt", "سبب");
  });
});

describe("the messages", () => {
  it("each refusal code has its own sentence, in Arabic and in English (never the generic one, never a raw code)", () => {
    for (const [locale, messages] of [["ar", ar], ["en", en]] as const) {
      const t = tr(locale, messages, "accounting.taxes.correct");
      const te = tr(locale, messages, "errors");
      const generic = te("field.invalid");
      const seen = new Set<string>();
      for (const e of ALL_CODES) {
        const out = correctionErrors(t, te, fail("VALIDATION_FAILED", { errors: [e] }));
        const text = [...out.kind, ...out.reason];
        expect(text, `${locale} ${e.field}/${e.code}`).toHaveLength(1);
        expect(text[0]).not.toBe(generic);
        expect(text[0]).not.toContain(e.code);
        seen.add(text[0]);
      }
      expect(seen.size).toBe(ALL_CODES.length);
    }
  });

  it("every error of one answer is said (a second call gets already_corrected and not_standard)", () => {
    const t = tr("ar", ar, "accounting.taxes.correct");
    const te = tr("ar", ar, "errors");
    const out = correctionErrors(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "kind", code: "already_corrected" }, { field: "kind", code: "not_standard" }] }));
    expect(out.kind).toEqual([ar.accounting.taxes.correct.errors.kind.already_corrected, ar.accounting.taxes.correct.errors.kind.not_standard]);
    expect(correctionErrors(t, te, fail("INSUFFICIENT_PERMISSION"))).toEqual({ kind: [], reason: [] });
    expect(correctionErrors(t, te, ok({}))).toEqual({ kind: [], reason: [] });
  });
});

describe("TaxKindCorrectView", () => {
  it("says what the correction does and that it is done once, asks for the kind and the reason, in Arabic and English", () => {
    for (const locale of ["ar", "en"] as const) {
      const m = (locale === "ar" ? ar : en).accounting.taxes;
      const html = render(locale);
      expect(html).toContain(m.correct.explain);
      expect(html).toContain(m.correct.once);
      expect(html).toContain(m.correct.kind);
      expect(html).toContain(m.kinds.exempt);
      expect(html).toContain(m.kinds.zero);
      expect(html).not.toContain(m.kinds.standard);
      expect(html).toContain(m.correct.reason);
      expect(html).toContain(m.correct.confirm);
      expect(html).toContain("معفاة قديمة");
    }
  });

  it("the confirm button stays off until a kind is chosen and a reason written", () => {
    const view = (kind: "exempt" | null, reason: string) => renderToStaticMarkup(
      <NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">
        <TaxKindCorrectView tax={tax()} open onClose={() => {}} kind={kind} onKind={() => {}} reason={reason} onReason={() => {}}
          onConfirm={() => {}} pending={false} result={null} error={null} />
      </NextIntlClientProvider>,
    );
    // the opening tag of the button whose text is the confirm label
    const confirmTag = (html: string) => [...html.matchAll(/<button([^>]*)>((?:(?!<\/button>).)*)<\/button>/g)]
      .find((m) => m[2].includes(ar.accounting.taxes.correct.confirm))?.[1];
    expect(confirmTag(view(null, ""))).toMatch(/disabled/);
    expect(confirmTag(view(null, "سبب"))).toMatch(/disabled/);
    expect(confirmTag(view("exempt", "   "))).toMatch(/disabled/);
    expect(confirmTag(view("exempt", "سبب"))).not.toMatch(/disabled/);
  });

  it("a refusal shows each of its errors on the dialog", () => {
    const html = render("ar", fail("VALIDATION_FAILED", { errors: ALL_CODES }));
    const e = ar.accounting.taxes.correct.errors;
    for (const s of [e.kind.invalid, e.kind.not_standard, e.kind.rate_not_zero, e.kind.already_corrected, e.reason.invalid]) expect(html).toContain(s);
  });
});

// fix round 1 (review minors): the zod codes of the action say the field's own sentence; the reason field has maxLength 400; the «corrected»
// mark only on a tax that is not standard; the who-can line under a list for a member who reads only
describe("fix round 1", () => {
  it("the action's zod codes on the reason and the kind say the dialog's own sentences", () => {
    const t = tr("ar", ar, "accounting.taxes.correct");
    const te = tr("ar", ar, "errors");
    const e = ar.accounting.taxes.correct.errors;
    for (const code of ["too_big", "too_small"]) {
      expect(correctionErrors(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "reason", code }] })).reason).toEqual([e.reason.invalid]);
    }
    expect(correctionErrors(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "kind", code: "invalid_value" }] })).kind).toEqual([e.kind.invalid]);
  });

  it("the reason field is limited to 400 characters", () => {
    expect(render("ar")).toMatch(/<textarea[^>]*maxLength="400"/i);
  });
});

describe("TaxesManager marks and who-can (fix round 1)", () => {
  const manager = (taxes: TaxRow[], canManage: boolean) => renderToStaticMarkup(
    <NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">
      <QueryClientProvider client={new QueryClient()}>
        <TaxesManager companyId={C} taxes={taxes} accounts={[]} canManage={canManage} />
      </QueryClientProvider>
    </NextIntlClientProvider>,
  );
  const m = ar.accounting.taxes;

  it("the «corrected» mark only on a corrected tax whose kind is not standard; the button only on a correctable tax", () => {
    const at = "2026-12-20T10:00:00Z";
    expect(manager([tax({ kind: "exempt", kindCorrectedAt: at })], true)).toContain(m.correct.corrected);
    expect(manager([tax({ kind: "standard", kindCorrectedAt: at })], true)).not.toContain(m.correct.corrected);
    expect(manager([tax({ kind: "standard", kindCorrectedAt: at })], true)).not.toContain(m.correct.open);
    expect(manager([tax()], true)).toContain(m.correct.open);
  });

  it("a member who reads only sees who manages the taxes under the list, and no correction button", () => {
    const html = manager([tax()], false);
    expect(html).toContain(m.whoAdds);
    expect(html).not.toContain(m.correct.open);
    expect(manager([tax()], true)).not.toContain(m.whoAdds);
  });
});
