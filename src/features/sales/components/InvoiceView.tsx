import { getLocale, getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { deliverHref } from "@/lib/inventory/deliveries";
import { DeliveryBadge } from "./DeliveryBadge";
import { DocumentAttachments } from "@/features/attachments/components/DocumentAttachments";
import type { DocumentAttachment } from "@/types/attachments";
import type { InvoiceDetail } from "@/types/sales";
import { day, money, qty } from "./format";
import { openFigure } from "./open-amount";
import { RevokeShareLink } from "./RevokeShareLink";
import { AttachmentLink } from "./AttachmentLink";
import { InvoiceCancel } from "./InvoiceCancel";
import { ShareActions } from "./ShareActions";
import { Link } from "@/components/ui/Link";
import type { PhoneFix } from "./customer-links";
import type { ReactNode } from "react";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/** One sales invoice after «اعتمد البيع»: figures, items, payments, and the WhatsApp / print / return actions. */
export async function InvoiceView({ companyId, branch, inv, canReturn, canDeliver = false, reviewHref, phoneFix, customerHref, template, attachments, cancel, journalHref }: { /** the shell's current branch, kept by the links (R42) */ branch: string | null;
  companyId: string; inv: InvoiceDetail;
  /** the company's own WhatsApp text (whatsapp_template.invoice, nav round N4) */
  template?: string | null;
  canReturn: boolean;
  /** T012, inventory.delivery.post: «سلِّم» on an invoice with something left */
  canDeliver?: boolean;
  /** T009: the files attached to it, and whether this member may add and remove */
  attachments?: { files: DocumentAttachment[] | null; add: boolean; remove: boolean };
  /** T014-4, sales.invoice.cancel: «ألغِ الفاتورة» on a posted office sale, and a line on a till's. `warning`: what to know before it */
  cancel?: { returned: string | null; canCancelReceipt: boolean; warning?: ReactNode };
  /** the page of a journal entry, for who may open one */
  journalHref?: (id: string) => string;
  /** a till sale's open review on the POS review board (fix wave 6) */
  reviewHref?: string;
  /** how the user adds or corrects the customer's phone and comes back (nav round N1) */
  phoneFix?: PhoneFix;
  /** the customer's page, for a member who may open it (nav round N1, B2) */
  customerHref?: string;
}) {
  const [t, ts, tm, te, roles] = await Promise.all([getTranslations("sales.invoice"), getTranslations("sales.status"), getTranslations("sales.methods"), getTranslations("sales"), getTranslations("roles")]);
  const cur = inv.currency;
  const open = openFigure(inv.openAmount);
  const locale = await getLocale();
  const later = inv.deliveryMode === "later" && inv.status !== "draft";
  const left = later && inv.status === "posted" && inv.lines.some((l) => l.delivery && l.delivery.remaining !== "0");
  const back = canReturn && (!later || inv.lines.some((l) => !l.delivery || l.delivery.delivered !== "0"));
  const till = inv.origin === "pos";
  const gone = inv.cancelled;
  const who = gone?.by ? gone.by.email ?? (roles.has(gone.by.role) ? roles(gone.by.role) : gone.by.role) : null;
  // where each line was sold from, when it is not one place for all of them
  const places = new Set(inv.lines.flatMap((l) => (l.warehouse ? [l.warehouse.id] : [])));
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={te("eyebrow")} title={t("title", { number: inv.number ?? "—" })}
        actions={<StatusBadge tone={inv.status === "posted" ? "posted" : inv.status === "cancelled" ? "cancelled" : "draft"}>{ts(inv.status)}</StatusBadge>} />
      {gone ? (
        <Alert tone="warning" action={gone.reversalId && journalHref ? <Button href={journalHref(gone.reversalId)}>{t("cancel.reversal")}</Button> : undefined}>
          <span data-testid="invoice-cancelled">{gone.reason ? t("cancel.because", { reason: gone.reason }) : t("cancel.plain")}</span>
          {gone.at ? <Text variant="meta">{who ? t.rich("cancel.by", { who: () => <bdi>{who}</bdi> }) : t("cancel.at")} <bdi dir="ltr">{`${day(gone.at)} ${gone.at.slice(11)}`}</bdi></Text> : null}
        </Alert>
      ) : null}
      {reviewHref ? <Alert tone="warning" action={<Button href={reviewHref}>{t("openReview")}</Button>}>{t("review")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(inv.date)}</bdi> },
        { label: t("customer"), icon: "user", value: customerHref ? <Link href={customerHref}><bdi>{inv.customerName}</bdi></Link> : <bdi>{inv.customerName}</bdi>,
          hint: hasPartyIdentity(inv.partyIdentity) ? <PartyIdentityHint identity={inv.partyIdentity} /> : undefined },
        ...(inv.customerPoNumber ? [{ label: te("sale.customerPo"), icon: "clipboard" as const, value: <bdi data-testid="invoice-po">{inv.customerPoNumber}</bdi> }] : []),
        ...(later && inv.delivery && inv.status === "posted" ? [{ label: t("delivery"), icon: "truck" as const, value: <span data-testid="invoice-delivery"><DeliveryBadge state={inv.delivery} /></span> }] : []),
        { label: t("total"), icon: "receipt", value: <bdi dir="ltr" data-testid="invoice-total">{money(inv.total, cur)}</bdi> },
        { label: t("paid"), icon: "check", value: <bdi dir="ltr">{money(inv.paidAmount, cur)}</bdi>, tone: "good" },
        ...(inv.allocated !== null && Number(inv.allocated) !== 0
          ? [{ label: t("collected"), icon: "check" as const, value: <bdi dir="ltr">{money(inv.allocated, cur)}</bdi>, tone: "good" as const }] : []),
        open.kind === "amount"
          ? { label: t("due"), icon: "wallet", value: <bdi dir="ltr" data-testid="invoice-open">{money(open.value, cur)}</bdi>, tone: open.owed ? "warn" : undefined }
          : { label: t("due"), icon: "wallet", value: <span data-testid="invoice-open">—</span>, hint: t("openUnknown") },
      ]} />
      <Stack>
        <Heading>{t("linesLabel")}</Heading>
        <DataTable label={t("linesLabel")} rows={inv.lines} rowKey={(l) => l.id} columns={[
          { key: "item", header: te("sale.item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
          { key: "qty", header: te("sale.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
          { key: "warehouse", header: t("warehouseColumn"), hidden: places.size < 2, cell: (l) => (l.warehouse ? <bdi>{locale === "en" && l.warehouse.nameEn ? l.warehouse.nameEn : l.warehouse.nameAr}</bdi> : "—") },
          { key: "delivered", header: t("deliveredColumn"), kind: "num", hidden: !later, cell: (l) => (l.delivery ? <Text as="span"><bdi dir="ltr">{qty(l.delivery.delivered)}</bdi>{l.delivery.cancelled !== "0" ? <> <Text as="span" variant="meta">{t("cancelledPart", { qty: qty(l.delivery.cancelled) })}</Text></> : null}</Text> : "—") },
          { key: "remaining", header: t("remainingColumn"), kind: "num", hidden: !later, cell: (l) => (l.delivery ? <bdi dir="ltr">{qty(l.delivery.remaining)}</bdi> : "—") },
          { key: "price", header: te("sale.price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitPrice, cur)}</bdi> },
          { key: "total", header: te("sale.lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
        ]} />
      </Stack>
      <Stack>
        <Heading>{t("paymentsLabel")}</Heading>
        <DataTable label={t("paymentsLabel")} rows={inv.payments.map((p, i) => ({ ...p, i }))} rowKey={(p) => String(p.i)} columns={[
          { key: "method", header: te("sale.method"), kind: "name", cell: (p) => tm(p.method) },
          { key: "amount", header: te("sale.amount"), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount, p.currency)}</bdi> },
          { key: "ref", header: te("sale.reference"), cell: (p) => <>{p.reference ? <bdi dir="ltr">{p.reference}</bdi> : ""}</> },
          { key: "image", header: t("attachment"), cell: (p) => (p.hasAttachment
            ? <AttachmentLink companyId={companyId} attachment={{ kind: "payment", documentId: inv.id, lineNo: p.lineNo }} /> : "") },
        ]} />
      </Stack>
      {attachments ? <DocumentAttachments companyId={companyId} docType="sales_invoice" docId={inv.id} files={attachments.files} canAdd={attachments.add} canRemove={attachments.remove} /> : null}
      {inv.status === "posted" && inv.number ? (
        <Card>
          <ShareActions template={template} companyId={companyId} docType="sales_invoice" docId={inv.id} phone={inv.customerPhone}
            vars={{ customer_name: inv.customerName, number: inv.number, total: money(inv.total, cur) }} phoneFix={phoneFix} />
        </Card>
      ) : null}
      {/* a link already sent stops working (nav N4b item 9); a cancelled invoice's links too */}
      {inv.status !== "draft" && inv.number ? <Card><RevokeShareLink companyId={companyId} docType="sales_invoice" docId={inv.id} /></Card> : null}
      {inv.status === "posted" && (back || left || (cancel && !till)) ? (
        <Actions>
          {left && canDeliver ? <Button variant="primary" icon="truck" href={hrefWithBranch(deliverHref(companyId, inv.id), branch)}>{t("deliver")}</Button> : null}
          {back ? <Button icon="swap" href={hrefWithBranch(`/${companyId}/sales/invoices/${inv.id}/return`, branch)}>{t("return")}</Button> : null}
          {left && canReturn ? <Button href={hrefWithBranch(`/${companyId}/sales/invoices/${inv.id}/cancel-rest`, branch)}>{t("cancelRest")}</Button> : null}
          {cancel && !till ? <InvoiceCancel companyId={companyId} inv={{ id: inv.id, number: inv.number, deliveryMode: inv.deliveryMode, allocated: inv.allocated, total: inv.total, lines: inv.lines }} {...cancel} /> : null}
        </Actions>
      ) : null}
      {inv.status === "posted" && cancel && till ? <Text variant="meta"><span data-testid="invoice-till">{t("cancel.till")}</span></Text> : null}
    </Stack>
  );
}
