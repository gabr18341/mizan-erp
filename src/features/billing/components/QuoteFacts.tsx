"use client";

import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { FactGrid } from "@/components/ui/FactGrid";
import type { Quote } from "../proration";

const money = (n: number) => n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

/**
 * T005 Task 10c: the whole calculation before sending (owner decision 2026-12-17): for a change, the days left, the value of the
 * remainder at the current frozen price, the new value and the difference; then the credit used and the amount due, or the credit earned.
 */
export function QuoteFacts({ quote, currency }: { quote: Quote; currency: string }) {
  const t = useTranslations("billing");
  const m = (n: number | null) => <Amount value={money(n ?? 0)} currency={currency} />;
  const items: { label: ReactNode; value: ReactNode }[] = quote.mode === "change" ? [
    { label: t("calc.remaining"), value: t("calc.days", { remaining: quote.remainingDays ?? 0, days: quote.periodDays ?? 0 }) },
    { label: t("calc.currentValue"), value: m(quote.currentValue) },
    { label: t("calc.newValue"), value: m(quote.newValue) },
    { label: t("calc.difference"), value: m(quote.difference) },
  ] : [{ label: t("calc.mode"), value: t("calc.renew") }];
  items.push({ label: t("calc.creditUsed"), value: m(quote.creditUsed) });
  if (quote.creditEarned > 0) items.push({ label: t("calc.creditEarned"), value: <span data-testid="credit-earned">{m(quote.creditEarned)}</span> });
  items.push({ label: t("calc.amountDue"), value: <span data-testid="subscription-total"><Amount value={money(quote.amountDue)} currency={currency} large /></span> });
  return <FactGrid columns={3} items={items} />;
}
