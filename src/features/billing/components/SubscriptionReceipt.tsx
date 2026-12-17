import { getTranslations } from "next-intl/server";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FactGrid } from "@/components/ui/FactGrid";
import { Row, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PrintButton } from "@/features/accounting/components/PrintButton";
import { isoToDisplay } from "@/lib/date/dates";
import type { RequestRow } from "../types";

const money = (n: number) => n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const day = (iso: string | null) => (iso ? isoToDisplay(iso.slice(0, 10)) : "—");

/**
 * The printable subscription receipt (owner decision 5): issued when the platform approves a request. Arabic first, one column on a phone,
 * the browser prints it (the shell's print rules hide the navigation). The same document for the owner and the platform admin.
 */
export async function SubscriptionReceipt({ request, companyName, planName, back }: { request: RequestRow; companyName: string; planName: string; back: string }) {
  const t = await getTranslations("billing");
  return (
    <Stack gap="lg">
      <PageHeader title={t("doc.title")} actions={<Row noPrint><PrintButton label={t("doc.print")} /><Button href={back}>{t("doc.back")}</Button></Row>} />
      <Card>
        <FactGrid columns={2} items={[
          { label: t("doc.number"), value: <bdi dir="ltr" data-testid="receipt-number">{request.receiptNumber}</bdi> },
          { label: t("doc.issued"), value: day(request.decidedAt) },
          { label: t("doc.company"), value: companyName },
          { label: t("doc.request"), value: <bdi dir="ltr">{request.number}</bdi> },
          { label: t("doc.plan"), value: `${planName} · ${t(request.period)}` },
          { label: t("doc.period"), value: `${t("doc.from")} ${day(request.periodStart)} ${t("doc.to")} ${day(request.periodEnd)}` },
          { label: t("doc.addOns"), value: t("doc.addOnsText", { branches: request.extraBranches, users: request.extraUsers }) },
          { label: t("doc.amount"), value: <Amount value={money(request.amountPaid)} currency={request.currency} large /> },
          { label: t("doc.method"), value: request.methodName },
          { label: t("doc.transactionNo"), value: <bdi dir="ltr">{request.transactionNo}</bdi> },
        ]} />
      </Card>
    </Stack>
  );
}
