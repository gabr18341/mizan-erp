"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FactGrid } from "@/components/ui/FactGrid";
import { Text } from "@/components/ui/text";
import type { Surplus } from "../surplus";
import { money } from "./format";

/** «الزيادة دفعة مقدمة؟»: what we owe him, what is paid and what is above it; he goes back or records it as an advance on his account. */
export function SurplusDialog({ asked, again, onAnswer }: {
  asked: Surplus;
  /** he said yes to a smaller figure, and another payment came in between */
  again: boolean;
  onAnswer: (yes: boolean) => void;
}) {
  const t = useTranslations("purchases.pay.surplus");
  const text = (v: string) => <bdi dir="ltr">{money(v, asked.currency)}</bdi>;
  return (
    <ConfirmDialog open tone="warning" title={t("title")} confirmLabel={t("confirm")} cancelLabel={t("back")} onClose={() => onAnswer(false)} onConfirm={() => onAnswer(true)}
      notices={again ? <Alert tone="info">{t("again")}</Alert> : null}>
      <Text testId="surplus-question">{t("question", { surplus: money(asked.surplus, asked.currency) })}</Text>
      <FactGrid items={[
        { label: t("owed"), value: text(asked.owed) },
        { label: t("paid"), value: text(asked.paid) },
        { label: t("above"), value: text(asked.surplus), tone: "warn" },
      ]} />
      <Text variant="meta">{t("note")}</Text>
    </ConfirmDialog>
  );
}
