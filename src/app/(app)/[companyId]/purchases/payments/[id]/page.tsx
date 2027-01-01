import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { DataTable } from "@/components/ui/DataTable";
import { Alert } from "@/components/ui/Alert";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { PaymentCancel } from "@/features/purchases/components/PaymentCancel";
import { PaymentImageLink } from "@/features/purchases/components/PaymentImageLink";
import { PaymentPrint } from "@/features/purchases/components/PaymentPrint";
import { day, money } from "@/features/purchases/components/format";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../../purchases-ctx";
import { companyLetterhead } from "../../../print-letterhead";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function PaymentPage({ params, searchParams }: PageProps<"/[companyId]/purchases/payments/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Payment params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** One supplier payment: amount, earned discount, the box, the receipt image and what it settled. */
async function Payment({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchasePayment);
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, ts, p] = await Promise.all([getTranslations("purchases.payments"), getTranslations("purchases.status"),
    purchasesService.payment(companyId, id)]);
  if (!p) notFound();
  const letterhead = await companyLetterhead(companyId, { seller: p.sellerSnapshot, branchId: p.branchId });
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <PageHeader title={t("titleOf", { number: p.number ?? "" })}
        actions={<><StatusBadge tone={p.status === "posted" ? "posted" : "cancelled"}>{ts(p.status)}</StatusBadge><PrintAction label={t("print")} paper="a4" scope="document" running={[p.status === "posted" ? null : ts(p.status), p.number].filter(Boolean).join(" · ")} /></>} />
      {p.status === "cancelled" && p.cancelReason ? <Alert tone="warning"><span data-testid="payment-cancel-reason">{t("cancel.because", { reason: p.cancelReason })}</span></Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${p.supplierId}`, currentBranchId(sp, shell.branches))}><bdi>{p.supplierName}</bdi></Link>,
          hint: hasPartyIdentity(p.partyIdentity) ? <PartyIdentityHint identity={p.partyIdentity} /> : undefined },
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(p.date)}</bdi> },
        { label: t("box"), icon: "bank", value: <bdi>{p.boxName}</bdi> },
        { label: t("amount"), icon: "cash", value: <bdi dir="ltr" data-testid="payment-amount">{money(p.amount, p.currency)}</bdi> },
        ...(p.discount ? [{ label: t("discount"), icon: "percent" as const, value: <bdi dir="ltr">{money(p.discount, p.currency)}</bdi> }] : []),
        ...(p.reference ? [{ label: t("reference"), icon: "info" as const, value: <bdi dir="ltr">{p.reference}</bdi> }] : []),
      ]} />
      {p.hasAttachment ? <NoPrint><PaymentImageLink companyId={companyId} voucherId={p.id} /></NoPrint> : null}
      <Stack>
        <Heading>{t("settled")}</Heading>
        {p.allocations.length === 0 ? <Text>{t("onAccount")}</Text> : (
          <DataTable label={t("settled")} rows={p.allocations} rowKey={(a) => `${a.documentType}:${a.documentId}`} columns={[
            { key: "doc", header: t("document"), kind: "name", cell: (a) => (a.documentType === "purchase_invoice"
              ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${a.documentId}`, currentBranchId(sp, shell.branches))}>{a.number ? <bdi dir="ltr">{a.number}</bdi> : t("invoiceHidden")}</Link>
              : a.debt === "bill" && a.billId && a.number ? <>{t("bill")} {shell.can.purchaseInvoice || shell.can.purchaseOrder ? <Link href={hrefWithBranch(`/${companyId}/purchases/expenses/${a.billId}`, currentBranchId(sp, shell.branches))}><bdi dir="ltr">{a.number}</bdi></Link> : <bdi dir="ltr">{a.number}</bdi>}{a.ref ? <> · <bdi dir="ltr">{a.ref}</bdi></> : null}</>
              : t(a.debt === "bill" ? "billHidden" : a.debt === null ? "debtHidden" : "opening")) },
            { key: "amount", header: t("amount"), kind: "num", cell: (a) => <bdi dir="ltr">{money(a.amount, p.currency)}</bdi> },
          ]} />
        )}
      </Stack>
      {p.notes ? <Text variant="meta">{p.notes}</Text> : null}
      {p.status === "posted" && shell.can.vouchers ? <PaymentCancel companyId={companyId} voucherId={p.id} number={p.number ?? ""} /> : null}
    </Stack>
      </NoPrint>
      <PaymentPrint payment={p} letterhead={letterhead} />
    </Stack>
  );
}
