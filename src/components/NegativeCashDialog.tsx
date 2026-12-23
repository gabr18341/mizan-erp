"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FactGrid } from "@/components/ui/FactGrid";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import type { NegativeCash } from "@/lib/actions/negative-cash";
import { formatMoneyText } from "@/lib/money/decimal-text";

/** «الرصيد لا يكفي»: the balance now, the amount and what is left, for each box or bank account; he goes back or records it all the same. */
export function NegativeCashDialog({ accounts, again, onAnswer }: {
  accounts: NegativeCash[];
  /** he said yes to an earlier figure, and another payment came in between */
  again: boolean;
  onAnswer: (yes: boolean) => void;
}) {
  const t = useTranslations("negativeCash");
  const money = (v: number, c: NegativeCash["currency"]) => <bdi dir="ltr">{formatMoneyText(String(v), c, { audience: "merchant" })}</bdi>;
  return (
    <ConfirmDialog open tone="warning" title={t("title")} confirmLabel={t("confirm")} cancelLabel={t("back")} onClose={() => onAnswer(false)} onConfirm={() => onAnswer(true)}
      notices={again ? <Alert tone="info">{t("again")}</Alert> : null}>
      {accounts.map((a) => (
        <Stack key={a.cashAccountId}>
          <Text testId="negative-cash">{t(a.kind, { name: a.name })}</Text>
          {a.figures ? (
            <FactGrid items={[
              { label: t("before"), value: money(a.figures.before, a.currency) },
              { label: t("amount"), value: money(a.figures.amount, a.currency) },
              { label: t("after"), value: money(a.figures.after, a.currency), tone: "warn" },
            ]} />
          ) : null}
        </Stack>
      ))}
      <Text variant="meta">{t("audited")}</Text>
    </ConfirmDialog>
  );
}
