import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { Tag } from "@/components/ui/Tag";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { ReceiptDetail, ReceiptListRow, ReturnDetail, ReturnListRow } from "@/types/sales";
import type { PhoneFix } from "./customer-links";
import { day, money, qty } from "./format";
import { AttachmentLink } from "./AttachmentLink";
import { onAccountPart } from "./receipt-model";
import { RevokeShareLink } from "./RevokeShareLink";
import { ShareActions } from "./ShareActions";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

// The return and receipt documents and their lists (nav round N4 item 3, audit A12 / B6): view a posted document, print it A4 and send it on
// WhatsApp (the server issues share links for both), and reach it from a list. Copies InvoiceView / InvoiceList.

const badge = (status: string) => (status === "posted" ? "posted" : "cancelled") as "posted" | "cancelled";

export async function ReturnList({ companyId, rows, canStart, branch, scope }: { branch: string | null; scope?: BranchScope | null; companyId: string; rows: ReturnListRow[]; canStart: boolean }) {
  const [t, ts] = await Promise.all([getTranslations("sales.returns"), getTranslations("sales.status")]);
  if (rows.length === 0) {
    return <BranchEmpty scope={scope} action={canStart ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/invoices`, branch)}>{t("new")}</Button> : undefined}>{t("empty")}</BranchEmpty>;
  }
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `return-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <><Link href={hrefWithBranch(`/${companyId}/sales/returns/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link>{r.undelivered ? <> <Tag>{t("undelivered")}</Tag></> : null}</> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "invoice", header: t("invoice"), cell: (r) => (r.invoiceId && r.invoiceNumber ? <Link href={hrefWithBranch(`/${companyId}/sales/invoices/${r.invoiceId}`, branch)}><bdi dir="ltr">{r.invoiceNumber}</bdi></Link> : "—") },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={badge(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}

export async function ReceiptList({ companyId, rows, canCollect, branch, scope }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  companyId: string; rows: ReceiptListRow[]; canCollect: boolean;
  /** the shell's current branch: the empty list's «new» opens its form in it (R42) */
  branch: string | null;
}) {
  const [t, ts] = await Promise.all([getTranslations("sales.receipts"), getTranslations("sales.status")]);
  if (rows.length === 0) {
    return <BranchEmpty scope={scope} action={canCollect ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/collect`, branch)}>{t("new")}</Button> : undefined}>{t("empty")}</BranchEmpty>;
  }
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `receipt-${r.number ?? r.id}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/sales/receipts/${r.id}`, branch)}><bdi dir="ltr">{r.number ?? "—"}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "box", header: t("box"), cell: (r) => <bdi>{r.boxName}</bdi> },
      { key: "amount", header: t("amount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount, r.currency)}</bdi> },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={badge(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}

export async function ReturnView({ companyId, branch, doc, saved, customerHref, phoneFix, template }: { /** the shell's current branch, kept by the links (R42) */ branch: string | null;
  companyId: string; doc: ReturnDetail; saved: boolean; customerHref?: string; phoneFix?: PhoneFix; template?: string | null;
}) {
  const [t, ts, tm, te] = await Promise.all([getTranslations("sales.returns"), getTranslations("sales.status"), getTranslations("sales.methods"), getTranslations("sales")]);
  const cur = doc.currency;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={te("eyebrow")} title={t(doc.undelivered ? "docTitleUndelivered" : "docTitle", { number: doc.number })}
        actions={<StatusBadge tone={badge(doc.status)}>{ts(doc.status)}</StatusBadge>} />
      {saved ? <Alert tone="success">{t(doc.undelivered ? "savedUndelivered" : "saved")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(doc.date)}</bdi> },
        { label: t("customer"), icon: "user", value: customerHref ? <Link href={customerHref}><bdi>{doc.customerName}</bdi></Link> : <bdi>{doc.customerName}</bdi>,
          hint: hasPartyIdentity(doc.partyIdentity) ? <PartyIdentityHint identity={doc.partyIdentity} /> : undefined },
        { label: t("invoice"), icon: "receipt", value: doc.invoiceId && doc.invoiceNumber
          ? <Link href={hrefWithBranch(`/${companyId}/sales/invoices/${doc.invoiceId}`, branch)}><bdi dir="ltr">{doc.invoiceNumber}</bdi></Link> : "—" },
        { label: t(doc.undelivered ? "totalUndelivered" : "total"), icon: "receipt", value: <bdi dir="ltr" data-testid="return-total">{money(doc.total, cur)}</bdi> },
        { label: t("cashRefund"), icon: "cash", value: <bdi dir="ltr">{money(doc.cashRefund, cur)}</bdi> },
        { label: t("balanceCredit"), icon: "wallet", value: <bdi dir="ltr">{money(doc.balanceCredit, cur)}</bdi> },
      ]} />
      <Stack>
        <Heading>{t(doc.undelivered ? "linesUndelivered" : "linesLabel")}</Heading>
        <DataTable label={t(doc.undelivered ? "linesUndelivered" : "linesLabel")} rows={doc.lines} rowKey={(l) => String(l.lineNo)} columns={[
          { key: "item", header: te("sale.item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
          { key: "qty", header: te("sale.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
          { key: "price", header: te("sale.price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitPrice, cur)}</bdi> },
          { key: "total", header: te("sale.lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
        ]} />
      </Stack>
      {doc.refunds.length > 0 ? (
        <Stack>
          <Heading>{t("refundsLabel")}</Heading>
          <DataTable label={t("refundsLabel")} rows={doc.refunds.map((p, i) => ({ ...p, i }))} rowKey={(p) => String(p.i)} columns={[
            { key: "method", header: te("sale.method"), kind: "name", cell: (p) => tm(p.method) },
            { key: "amount", header: te("sale.amount"), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount, p.currency)}</bdi> },
          ]} />
        </Stack>
      ) : null}
      {doc.notes ? <Text variant="meta">{doc.notes}</Text> : null}
      {/* a cancelled return is not sent or printed as a live document (review M6, as a cancelled invoice) */}
      {doc.status === "posted" ? (
      <Card>
        <ShareActions companyId={companyId} docType="sales_return" docId={doc.id} phone={doc.customerIsCash ? null : doc.customerPhone} phoneFix={phoneFix}
          template={template} vars={{ customer_name: doc.customerName, number: doc.number, total: money(doc.total, cur) }} />
      </Card>
      ) : null}
      {/* a link already sent stops working (nav N4b item 9), a cancelled return's too */}
      <Card><RevokeShareLink companyId={companyId} docType="sales_return" docId={doc.id} /></Card>
    </Stack>
  );
}

export async function ReceiptView({ companyId, branch, doc, saved, customerHref, phoneFix, template }: { /** the shell's current branch, kept by the links (R42) */ branch: string | null;
  companyId: string; doc: ReceiptDetail; saved: boolean; customerHref?: string; phoneFix?: PhoneFix; template?: string | null;
}) {
  const [t, ts, te] = await Promise.all([getTranslations("sales.receipts"), getTranslations("sales.status"), getTranslations("sales")]);
  const cur = doc.currency;
  const rest = onAccountPart(doc);
  const cancelled = doc.status === "cancelled";
  const debitName = (d: ReceiptDetail["debits"][number]) =>
    d.sourceType === "customer_opening" ? (d.reference ? t("debt.openingRef", { reference: d.reference }) : t("debt.opening"))
      : d.sourceType === "voucher" ? t("debt.voucher", { number: d.entryNumber ?? "—" })
      : d.entryNumber ? t("debt.entry", { number: d.entryNumber }) : t("debt.other");
  const settled = [
    ...doc.invoices.map((a) => ({ key: `i:${a.invoiceId}`, name: <Link href={hrefWithBranch(`/${companyId}/sales/invoices/${a.invoiceId}`, branch)}>{t("debt.invoice", { number: a.number ?? "—" })}</Link>,
      date: null as string | null, amount: money(a.amount, a.currency) })),
    ...doc.debits.map((d) => ({ key: `d:${d.debitId}`, name: <>{debitName(d)}</>, date: d.date, amount: money(d.amount, d.currency) })),
    // a cancelled receipt settles nothing now (review M6): its rows are what it HAD settled, and no part of it is on account
    ...(rest !== null && Number(rest) > 0 && !cancelled ? [{ key: "rest", name: <>{t("onAccount")}</>, date: null, amount: money(rest, cur) }] : []),
  ];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={te("eyebrow")} title={t("docTitle", { number: doc.number ?? "—" })}
        actions={<StatusBadge tone={badge(doc.status)}>{ts(doc.status)}</StatusBadge>} />
      {saved ? <Alert tone="success">{t("saved")}</Alert> : null}
      {doc.status === "cancelled" ? <Alert tone="warning">{doc.cancelReason ? t("cancelledWhy", { reason: doc.cancelReason }) : t("cancelled")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(doc.date)}</bdi> },
        { label: t("customer"), icon: "user", value: customerHref ? <Link href={customerHref}><bdi>{doc.customerName}</bdi></Link> : <bdi>{doc.customerName}</bdi>,
          hint: hasPartyIdentity(doc.partyIdentity) ? <PartyIdentityHint identity={doc.partyIdentity} /> : undefined },
        { label: t("amount"), icon: "cash", value: <bdi dir="ltr" data-testid="receipt-amount">{money(doc.amount, cur)}</bdi>, tone: "good" },
        { label: t("box"), icon: "bank", value: <bdi>{doc.boxName}</bdi> },
        ...(doc.reference ? [{ label: t("reference"), icon: "tag" as const, value: <bdi dir="ltr">{doc.reference}</bdi> }] : []),
      ]} />
      <Stack>
        <Heading>{cancelled ? t("hadSettledLabel") : t("settledLabel")}</Heading>
        {settled.length === 0 ? <Text variant="meta">{t("settledNone")}</Text> : (
        <DataTable label={cancelled ? t("hadSettledLabel") : t("settledLabel")} rows={settled} rowKey={(r) => r.key} rowAttrs={(r) => ({ "data-testid": `settled-${r.key}` })} columns={[
          { key: "debt", header: t("debtColumn"), kind: "name", cell: (r) => r.name },
          { key: "date", header: t("dateColumn"), cell: (r) => (r.date ? <bdi dir="ltr">{day(r.date)}</bdi> : "") },
          { key: "amount", header: t("amount"), kind: "num", cell: (r) => <bdi dir="ltr">{r.amount}</bdi> },
        ]} />
        )}
        {rest !== null && Number(rest) > 0 && !cancelled ? <Text variant="meta">{t("onAccountRule")}</Text> : null}
      </Stack>
      {doc.notes ? <Text variant="meta">{doc.notes}</Text> : null}
      {doc.hasAttachment ? <AttachmentLink companyId={companyId} attachment={{ kind: "receipt", voucherId: doc.id }} /> : null}
      {doc.number && !cancelled ? (
        <Card>
          <ShareActions companyId={companyId} docType="customer_receipt" docId={doc.id} phone={doc.customerPhone} phoneFix={phoneFix} template={template}
            vars={{ customer_name: doc.customerName, number: doc.number, total: money(doc.amount, cur) }} />
        </Card>
      ) : null}
      {/* a link already sent stops working (nav N4b item 9), a cancelled receipt's too */}
      <Card><RevokeShareLink companyId={companyId} docType="customer_receipt" docId={doc.id} /></Card>
    </Stack>
  );
}
