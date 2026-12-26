"use client";

import { useLocale, useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { FixLink } from "@/components/ui/FixLink";
import type { CountTillWarning } from "@/types/stock";
import { fmtWhen, isolated } from "./stock-format";

/** Each warning in a sentence. */
export function useTillWarningText() {
  const t = useTranslations("inventory.stock.counts");
  const locale = useLocale();
  return (w: CountTillWarning): string => w.code === "TILL_NOT_SYNCED"
    ? `${w.tills.map((x) => x.lastSyncAt ? t("tills.notSynced", { till: `${x.name} (${x.code})`, time: fmtWhen(x.lastSyncAt) ?? "" }) : t("tills.neverSynced", { till: `${x.name} (${x.code})` })).join(" ")} ${t("tills.notSyncedDo")}`
    : `${t("tills.waiting", { count: w.count })}${w.numbers.length ? ` ${t("tills.waitingNumbers", { numbers: w.numbers.map(isolated).join(locale === "en" ? ", " : "، ") })}` : ""}`;
}

/** What to check before a count is posted (T014): the tills that may still hold sales of this warehouse. Never a refusal: he may post now. */
export function TillWarnings({ warnings }: { warnings: CountTillWarning[] }) {
  const text = useTillWarningText();
  return warnings.map((w) => <Alert key={w.code} tone="warning" action={w.code === "TILL_NOT_SYNCED" ? undefined : <FixLink fix={{ id: "posReview" }} />}>{text(w)}</Alert>);
}
