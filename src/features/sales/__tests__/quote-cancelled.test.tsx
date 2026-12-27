import { createTranslator } from "next-intl";
import type { ReactElement } from "react";
import { expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { walk } from "@/lib/__tests__/form-driver";

const at = vi.hoisted(() => ({ messages: null as unknown, locale: "ar" }));
vi.mock("next-intl/server", () => ({ getLocale: async () => at.locale, getTranslations: async (ns?: string) => createTranslator({ locale: at.locale, messages: at.messages as typeof ar, namespace: ns as never }) }));
vi.mock("../quote-actions", () => ({}));
vi.mock("../actions", () => ({}));

import { sampleQuote } from "@/app/design/deliveries-sample";
import type { QuoteDetail } from "@/types/sales";
import { QuoteView } from "../components/QuoteView";

/** What the quote's page says of the invoice it became. */
async function said(locale: "ar" | "en", invoice: QuoteDetail["invoice"]): Promise<string[]> {
  Object.assign(at, { locale, messages: locale === "ar" ? ar : en });
  const page = await QuoteView({ companyId: "c", branch: null, today: "2026-12-27", canOverridePrice: true, quote: { ...sampleQuote, status: "converted", invoice }, canChange: true, can: { salesCreate: true, salesPost: true } });
  return [...walk(page as ReactElement)].filter((e) => e.props.tone === "warning" && typeof e.props.children === "string").map((e) => e.props.children as string);
}

it("the quote's invoice cancelled: after its posting, or while it was a draft, each in its words and in both languages", async () => {
  const posted = { id: "i", number: "INV-1", status: "cancelled" as const }, draft = { ...posted, number: null };
  expect(await said("ar", posted)).toEqual(["حُوّل هذا العرض إلى فاتورة، ثم أُلغيت الفاتورة، فلا يتحوّل مرة أخرى — اكتب عرض سعر جديداً للعميل."]);
  expect(await said("ar", draft)).toEqual([ar.sales.quotes.view.convertedCancelled]);
  expect(await said("en", posted)).toEqual(["This quote became an invoice that was then cancelled, so it does not convert again — write a new quote for the customer."]);
  expect(await said("en", draft)).toEqual([en.sales.quotes.view.convertedCancelled]);
});
