import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { FactGrid } from "@/components/ui/FactGrid";
import { Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader } from "@/components/ui/text";
import { PaymentCancel } from "@/features/purchases/components/PaymentCancel";
import { sampleShell } from "../sample";

async function Payment() {
  const [t, ts] = await Promise.all([getTranslations("purchases.payments"), getTranslations("purchases.status")]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("titleOf", { number: "PAY-MAIN-000041" })} actions={<StatusBadge tone="posted">{ts("posted")}</StatusBadge>} />
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <bdi>مورد تجريبي</bdi> },
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">26/12/2026</bdi> },
        { label: t("amount"), icon: "cash", value: <bdi dir="ltr">45,000 ج.س</bdi> },
      ]} />
      <PaymentCancel companyId={sampleShell.company.id} number="PAY-MAIN-000041" voucherId="d1111111-1111-4111-8111-111111111111" />
    </Stack>
  );
}

/** A posted supplier payment with «ألغِ السداد» (the real page: purchases/payments/[id]). */
export default function PaymentCancelPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell}><Payment /></AppShell>
      </DesignGate>
    </Suspense>
  );
}
