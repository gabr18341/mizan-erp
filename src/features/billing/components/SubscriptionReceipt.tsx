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
  const q = request.approvedQuote ?? request.quote;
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
          { label: t("doc.mode"), value: request.mode === "change" ? t("calc.changeShort") : t("calc.renew") },
          // T005 Task 10c: a change applies from its approval day to the unchanged end of the paid period
          { label: t("doc.period"), value: request.mode === "change"
            ? t("doc.effective", { from: day(request.decidedAt), to: day(request.periodEnd) })
            : `${t("doc.from")} ${day(request.periodStart)} ${t("doc.to")} ${day(request.periodEnd)}` },
          { label: t("doc.addOns"), value: t("doc.addOnsText", { branches: request.extraBranches, users: request.extraUsers }) },
          ...(q ? [
            { label: t("calc.periodPrice"), value: <Amount value={money(q.periodPrice)} currency={request.currency} /> },
            ...(q.mode === "change" ? [
              { label: t("calc.remaining"), value: t("calc.days", { remaining: q.remainingDays ?? 0, days: q.periodDays ?? 0 }) },
              { label: t("calc.difference"), value: <Amount value={money(q.difference ?? 0)} currency={request.currency} /> },
            ] : []),
            { label: t("doc.creditUsed"), value: <span data-testid="receipt-credit-used"><Amount value={money(q.creditUsed)} currency={request.currency} /></span> },
            ...(q.creditEarned > 0 ? [{ label: t("doc.creditEarned"), value: <span data-testid="receipt-credit-earned"><Amount value={money(q.creditEarned)} currency={request.currency} /></span> }] : []),
            { label: t("doc.amountDue"), value: <Amount value={money(q.amountDue)} currency={request.currency} /> },
          ] : []),
          { label: t("doc.amount"), value: <Amount value={money(request.amountPaid)} currency={request.currency} large /> },
          { label: t("doc.method"), value: request.methodName ?? t("doc.noTransfer") },
          { label: t("doc.transactionNo"), value: <bdi dir="ltr">{request.transactionNo ?? "—"}</bdi> },
        ]} />
      </Card>
    </Stack>
  );
}
