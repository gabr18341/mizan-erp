"use client";

import { useLocale, useTranslations } from "next-intl";
import { CountRows } from "@/components/ui/CountRows";
import { Text } from "@/components/ui/text";
import type { AlertItem } from "../alerts-model";

/** alerts_counts stops counting stock rows at 1000 (decision E of 20270122000006): 1000 reads «1000+». */
const STOCK_CAP = 1000;

/**
 * The bell's panel (loaded when the bell is first needed): one row per alert, each the way to the page it counts (with the current
 * branch), or, for the dollar rate, the shell's rate dialog. Counts only: no amount and no name.
 */
export function AlertsPanel({ items, onClose, onRate }: { items: AlertItem[]; onClose: () => void; onRate: () => void }) {
  const t = useTranslations("alerts");
  const locale = useLocale();
  if (!items.length) return <Text testId="alerts-none">{t("none")}</Text>;
  const fmt = new Intl.NumberFormat(locale === "en" ? "en" : "ar-SD-u-nu-latn");
  const countOf = (i: AlertItem) => {
    if (i.count === null) return null;
    if (i.kind === "subscription_ending") return i.count > 0 ? t("daysLeft", { days: fmt.format(i.count) }) : t("ended");
    if ((i.kind === "low_stock" || i.kind === "expiry") && i.count >= STOCK_CAP) return t("manyCount", { count: fmt.format(STOCK_CAP) });
    return fmt.format(i.count);
  };
  return (
    <CountRows
      testId="alerts-panel"
      rows={items.map((i) => ({
        key: i.kind,
        label: t(`kind.${i.kind}`),
        count: countOf(i),
        ...(i.href ? { href: i.href, onSelect: onClose } : { onSelect: () => { onClose(); onRate(); } }),
      }))}
    />
  );
}
