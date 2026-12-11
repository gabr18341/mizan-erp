import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { QuoteDetail, QuoteStatus } from "@/types/sales";
import type { PhoneFix } from "./customer-links";
import { day, money, qty } from "./format";
import { QuoteActions, QuoteShare } from "./QuoteActions";
import { canEditLines } from "./quote-model";
import { RevokeShareLink } from "./RevokeShareLink";

/** A quote's status as a badge: accepted and converted read as done, rejected as cancelled, a draft as a draft. */
export const quoteTone = (s: QuoteStatus): "posted" | "draft" | "cancelled" | "neutral" =>
  s === "draft" ? "draft" : s === "rejected" ? "cancelled" : s === "sent" ? "neutral" : "posted";

/**
 * One quote: its figures and lines, WhatsApp and print (any status may be shared), its status buttons, «عدّل العرض» while it is a draft or
 * sent, «حوّله إلى فاتورة», and once converted the invoice it became.
 */
export async function QuoteView({ companyId, quote: q, today, saved, canChange, can, phoneFix, customerHref }: {
  companyId: string; quote: QuoteDetail; today: string; saved: boolean;
  /** sales.invoice.create */
  canChange: boolean;
  can: { salesCreate: boolean; salesPost: boolean };
  phoneFix?: PhoneFix;
  customerHref?: string;
}) {
  const [t, ts, tsales] = await Promise.all([getTranslations("sales.quotes.view"), getTranslations("sales.quotes.status"), getTranslations("sales")]);
  const cur = q.currency;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={tsales("eyebrow")} title={t("title", { number: q.number })}
        actions={<StatusBadge tone={quoteTone(q.status)}>{ts(q.status)}</StatusBadge>} />
      {saved ? <Alert tone="success">{t("saved")}</Alert> : null}
      {q.expired ? <Alert tone="warning">{t("expiredNotice", { date: day(q.validUntil) })}</Alert> : null}
      {q.invoice ? (
        <Alert tone="info" action={<Button href={`/${companyId}/sales/invoices/${q.invoice.id}`}>{t("openInvoice")}</Button>}>
          {q.invoice.number ? t("convertedTo", { number: q.invoice.number }) : t("convertedToDraft")}
        </Alert>
      ) : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(q.date)}</bdi> },
        { label: t("validUntil"), icon: "clock", value: q.validUntil ? <bdi dir="ltr" data-testid="quote-valid-until">{day(q.validUntil)}</bdi> : t("noEnd"),
          tone: q.expired ? "warn" : undefined },
        { label: t("customer"), icon: "user", value: customerHref ? <Link href={customerHref}><bdi>{q.customerName}</bdi></Link> : <bdi>{q.customerName}</bdi> },
        { label: t("total"), icon: "receipt", value: <bdi dir="ltr" data-testid="quote-total">{money(q.total, cur)}</bdi> },
        ...(q.discountTotal !== "0" && Number(q.discountTotal) !== 0 ? [{ label: t("discount"), icon: "tag" as const, value: <bdi dir="ltr">{money(q.discountTotal, cur)}</bdi> }] : []),
        ...(Number(q.taxTotal) !== 0 ? [{ label: t("tax"), icon: "percent" as const, value: <bdi dir="ltr">{money(q.taxTotal, cur)}</bdi> }] : []),
      ]} />
      <Stack>
        <Heading>{t("linesLabel")}</Heading>
        <DataTable label={t("linesLabel")} rows={q.lines} rowKey={(l) => String(l.lineNo)} columns={[
          { key: "item", header: tsales("sale.item"), kind: "name", cell: (l) => <bdi>{l.name} — {l.unitName}</bdi> },
          { key: "qty", header: tsales("sale.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
          { key: "price", header: tsales("sale.price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.price, cur)}</bdi> },
          { key: "total", header: tsales("sale.lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
        ]} />
      </Stack>
      {q.notes ? <Text><bdi>{q.notes}</bdi></Text> : null}
      {canChange && canEditLines(q.status) ? (
        <Actions><Button href={`/${companyId}/sales/quotes/${q.id}/edit`}>{t("edit")}</Button></Actions>
      ) : null}
      {canChange ? (
        <Card>
          <QuoteActions companyId={companyId} id={q.id} status={q.status} expired={q.expired} today={today} canChange={canChange} can={can} />
        </Card>
      ) : null}
      <Card>
        <Stack>
          <Heading>{t("shareTitle")}</Heading>
          <QuoteShare status={q.status} companyId={companyId} docId={q.id} phone={q.customerPhone} phoneFix={phoneFix}
            vars={{ customer_name: q.customerName, number: q.number, total: money(q.total, cur) }} />
        </Stack>
      </Card>
      <Card><RevokeShareLink companyId={companyId} docType="sales_quote" docId={q.id} /></Card>
    </Stack>
  );
}
