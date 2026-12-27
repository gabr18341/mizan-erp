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
import { FixLink } from "@/components/ui/FixLink";
import { DocumentAttachments } from "@/features/attachments/components/DocumentAttachments";
import type { DocumentAttachment } from "@/types/attachments";
import type { QuoteDetail, QuoteStatus } from "@/types/sales";
import type { PhoneFix } from "./customer-links";
import { day, money, qty } from "./format";
import { QuoteActions, QuoteShare } from "./QuoteActions";
import { canConvert, canEditLines, convertedInvoice, offListLines } from "./quote-model";
import { RevokeShareLink } from "./RevokeShareLink";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/** A quote's status as a badge: accepted and converted read as done, rejected as cancelled, a draft as a draft. */
export const quoteTone = (s: QuoteStatus): "posted" | "draft" | "cancelled" | "neutral" =>
  s === "draft" ? "draft" : s === "rejected" ? "cancelled" : s === "sent" ? "neutral" : "posted";

/**
 * One quote: its figures and lines, WhatsApp and print (any status may be shared), its status buttons, «عدّل العرض» while it is a draft or
 * sent, «حوّله إلى فاتورة», and once converted the invoice it became.
 */
export async function QuoteView({ companyId, branch, quote: q, today, canChange, canOverridePrice, can, phoneFix, customerHref, attachments }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  companyId: string; quote: QuoteDetail; today: string;
  /** sales.invoice.create */
  canChange: boolean;
  /** pos.price.override: the quoted prices survive the conversion's save only for a holder (Task 9 fix round 1) */
  canOverridePrice: boolean;
  can: { salesCreate: boolean; salesPost: boolean };
  /** T009: the files attached to it, and whether this member may add and remove */
  attachments?: { files: DocumentAttachment[] | null; add: boolean; remove: boolean };
  phoneFix?: PhoneFix;
  customerHref?: string;
}) {
  const [t, ts, tsales] = await Promise.all([getTranslations("sales.quotes.view"), getTranslations("sales.quotes.status"), getTranslations("sales")]);
  const cur = q.currency;
  const inv = convertedInvoice(companyId, q.invoice, can, q.branchId);
  // before converting: the lines whose quoted price the sale form's save would put back to the list price for this member
  const offList = canChange && canConvert(q.status) && !canOverridePrice ? offListLines(q.lines) : [];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={tsales("eyebrow")} title={t("title", { number: q.number })}
        actions={<StatusBadge tone={quoteTone(q.status)}>{ts(q.status)}</StatusBadge>} />
      {q.expired ? <Alert tone="warning">{t("expiredNotice", { date: day(q.validUntil) })}</Alert> : null}
      {inv?.kind === "posted" ? (
        <Alert tone="info" action={<Button href={hrefWithBranch(inv.href, branch)}>{t("openInvoice")}</Button>}>{t("convertedTo", { number: q.invoice?.number ?? "" })}</Alert>
      ) : inv?.kind === "draft" ? (
        // the draft is continued where drafts are continued (the sale form, or «مسودات»), never on the read-only invoice page
        <Alert tone="info" action={<Button href={hrefWithBranch(inv.href, branch)}>{t("continueInvoice")}</Button>}>{t("convertedToDraft")}</Alert>
      ) : inv?.kind === "cancelled" || inv?.kind === "cancelledInvoice" ? (
        <Alert tone="warning" action={canChange ? <Button href={hrefWithBranch(`/${companyId}/sales/quotes/new`, branch)}>{t("newQuote")}</Button> : undefined}>{t(inv.kind === "cancelled" ? "convertedCancelled" : "convertedInvoiceCancelled")}</Alert>
      ) : null}
      {!q.customerActive && canConvert(q.status) ? (
        // the customer was stopped after the quote was written: it does not convert until he is active again (customer_id/inactive)
        <Alert tone="warning" action={<FixLink fix={{ id: "customer", recordId: q.customerId }} />}>{t("customerInactive", { name: q.customerName })}</Alert>
      ) : null}
      {offList.length > 0 ? (
        <Alert tone="warning">
          <span data-testid="quote-off-list">{t("offList", { count: offList.length, items: offList.map((l) => l.name).join("، ") })} {t("offListWho")}</span>
        </Alert>
      ) : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(q.date)}</bdi> },
        { label: t("validUntil"), icon: "clock", value: q.validUntil ? <bdi dir="ltr" data-testid="quote-valid-until">{day(q.validUntil)}</bdi> : t("noEnd"),
          tone: q.expired ? "warn" : undefined },
        { label: t("customer"), icon: "user", value: customerHref ? <Link href={customerHref}><bdi>{q.customerName}</bdi></Link> : <bdi>{q.customerName}</bdi>,
          hint: hasPartyIdentity(q.partyIdentity) ? <PartyIdentityHint identity={q.partyIdentity} /> : undefined },
        ...(q.customerPoNumber ? [{ label: tsales("sale.customerPo"), icon: "clipboard" as const, value: <bdi data-testid="quote-po">{q.customerPoNumber}</bdi> }] : []),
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
        <Actions><Button href={hrefWithBranch(`/${companyId}/sales/quotes/${q.id}/edit`, branch)}>{t("edit")}</Button></Actions>
      ) : null}
      {canChange ? (
        <Card>
          <QuoteActions companyId={companyId} id={q.id} branchId={q.branchId} status={q.status} expired={q.expired} today={today} canChange={canChange} can={can}
            customerId={q.customerId} lines={q.lines.map((l) => ({ lineNo: l.lineNo, itemId: l.itemId, name: l.name }))} />
        </Card>
      ) : null}
      {attachments ? <DocumentAttachments companyId={companyId} docType="sales_quote" docId={q.id} files={attachments.files} canAdd={attachments.add} canRemove={attachments.remove} /> : null}
      <Card>
        <Stack>
          <Heading>{t("shareTitle")}</Heading>
          <QuoteShare status={q.status} canChange={canChange} companyId={companyId} docId={q.id} phone={q.customerPhone} phoneFix={phoneFix}
            vars={{ customer_name: q.customerName, number: q.number, total: money(q.total, cur) }} />
        </Stack>
      </Card>
      <Card><RevokeShareLink companyId={companyId} docType="sales_quote" docId={q.id} /></Card>
    </Stack>
  );
}
