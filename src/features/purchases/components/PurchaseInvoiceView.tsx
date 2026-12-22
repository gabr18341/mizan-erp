import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { Actions, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { CashBoxRef } from "@/types/sales";
import type { PurchaseInvoiceDetail } from "@/types/purchases";
import { fractionToPercent, invoiceDueShown } from "../purchase-model";
import { InvoiceDocActions } from "./InvoiceDocActions";
import { day, money, qty } from "./format";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { AT_PARAM } from "@/lib/branch/document-default";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/** One purchase invoice: its figures in its currency (and pounds), the items with their discount as a percent, the extra costs, the payments. */
export async function PurchaseInvoiceView({ companyId, branch, inv, boxes, saved, can, usdRate, today }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  companyId: string; inv: PurchaseInvoiceDetail; boxes: CashBoxRef[]; saved: boolean; usdRate: string | null;
  /** today in the company's zone: an automatic draft without a date is due from the day of its post (with or without terms) */
  today: string;
  can: { post: boolean; cancel: boolean; prices: boolean; items: boolean; returns: boolean; pay: boolean };
}) {
  const [t, ts] = await Promise.all([getTranslations("purchases.invoice"), getTranslations("purchases.status")]);
  const cur = inv.currency;
  const box = (id: string | null) => boxes.find((b) => b.id === id)?.name ?? "—";
  const discounted = inv.lines.some((l) => l.discount > 0);
  const taxed = inv.lines.some((l) => l.taxAmount !== 0);
  const due = invoiceDueShown(inv, inv.supplierTermsDays, today);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={inv.number ? t("title", { number: inv.number }) : t("draftTitle")}
        actions={<StatusBadge tone={inv.status === "posted" ? "posted" : inv.status === "cancelled" ? "cancelled" : "draft"}>{ts(inv.status)}</StatusBadge>} />
      {saved ? <Alert tone="success">{t("draftSaved")}</Alert> : null}
      {inv.status === "cancelled" ? <Alert tone="warning">{t("cancelledNotice", { reason: inv.cancelReason ?? "" })}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${inv.supplierId}`, branch)}><bdi>{inv.supplierName}</bdi></Link>,
          hint: hasPartyIdentity(inv.partyIdentity) ? <PartyIdentityHint identity={inv.partyIdentity} /> : undefined },
        { label: t("invoiceDate"), icon: "calendar", value: <bdi dir="ltr">{day(inv.invoiceDate ?? inv.createdAt)}</bdi> },
        // M2: the stored due date; an automatic draft: the date its post would set (today + 0 days without a date or terms), marked automatic;
        // posted without one (a supplier without terms at its post): its invoice date + his terms now, as the aging counts it; a cancelled draft: none
        { label: t("dueDate"), icon: "calendar", value: due.date ? <bdi dir="ltr" data-testid="pinv-due">{day(due.date)}</bdi> : "—",
          hint: due.auto && due.date ? t("dueAutoTag") : undefined },
        { label: t("supplierInvoiceNo"), icon: "receipt", value: inv.supplierInvoiceNo ? <bdi dir="ltr">{inv.supplierInvoiceNo}</bdi> : "—" },
        { label: t("warehouse"), icon: "warehouse", value: <bdi>{inv.warehouseName}</bdi> },
        { label: t("total"), icon: "wallet", value: <bdi dir="ltr" data-testid="pinv-total">{money(inv.total, cur)}</bdi> },
        { label: t("owed"), icon: "bank", value: <bdi dir="ltr" data-testid="pinv-owed">{money(inv.balanceDue, cur)}</bdi>, tone: inv.balanceDue > 0 ? "warn" : undefined },
        ...(cur === "USD" && inv.exchangeRate ? [{ label: t("rateUsed"), icon: "swap" as const, value: <bdi dir="ltr">{String(inv.exchangeRate)}</bdi>,
          hint: inv.totalBase !== null ? money(inv.totalBase, "SDG") : undefined }] : []),
        ...(inv.orderId ? [{ label: t("order"), icon: "clipboard" as const, value: <Link href={hrefWithBranch(`/${companyId}/purchases/orders/${inv.orderId}`, branch)}><bdi dir="ltr">{inv.orderNumber ?? ""}</bdi></Link> }] : []),
      ]} />
      <Stack>
        <Heading>{t("items")}</Heading>
        <DataTable label={t("items")} rows={inv.lines} rowKey={(l) => l.id} columns={[
          { key: "item", header: t("item"), kind: "name", cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <Text variant="meta">{t("batchLine", { batch: l.batchNo, expiry: day(l.expiryDate) })}</Text> : null}</> },
          { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
          { key: "price", header: t("price", { currency: cur }), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitCost, cur)}</bdi> },
          { key: "discount", header: t("discount"), kind: "num", hidden: !discounted, cell: (l) => (l.discount > 0 ? <bdi dir="ltr">{`${fractionToPercent(l.discount)}%`}</bdi> : "—") },
          { key: "tax", header: t("tax"), kind: "num", hidden: !taxed, cell: (l) => <bdi dir="ltr">{money(l.taxAmount, cur)}</bdi> },
          { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
          { key: "landed", header: t("landed"), kind: "num", hidden: inv.status !== "posted", cell: (l) => (l.unitCostBase === null ? "—" : <bdi dir="ltr">{money(l.unitCostBase, "SDG")}</bdi>) },
        ]} />
      </Stack>
      {inv.extraCosts.length > 0 ? (
        <Stack>
          <Heading>{t("extras")}</Heading>
          <DataTable label={t("extras")} rows={inv.extraCosts} rowKey={(x) => String(x.lineNo)} columns={[
            { key: "d", header: t("extraDescription"), kind: "name", cell: (x) => x.description ?? "—" },
            { key: "a", header: t("extraAmount"), kind: "num", cell: (x) => <bdi dir="ltr">{money(x.amount, "SDG")}</bdi> },
            { key: "p", header: t("extraPaidBy"), cell: (x) => (x.paidBy === "cash" ? `${t("extraCash")} · ${box(x.cashAccountId)}` : t("extraSupplier")) },
          ]} />
        </Stack>
      ) : null}
      {inv.payments.length > 0 ? (
        <Stack>
          <Heading>{t("payment")}</Heading>
          <DataTable label={t("payment")} rows={inv.payments} rowKey={(p) => String(p.lineNo)} columns={[
            { key: "box", header: t("box"), kind: "name", cell: (p) => box(p.cashAccountId) },
            { key: "amount", header: t("payAmount", { currency: cur }), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount, p.currency)}</bdi> },
            { key: "ref", header: t("reference"), cell: (p) => (p.reference ? <bdi dir="ltr">{p.reference}</bdi> : "") },
          ]} />
        </Stack>
      ) : null}
      {inv.notes ? <Text variant="meta">{inv.notes}</Text> : null}
      <Actions>
        {inv.status === "draft" && can.post ? <Button icon="receipt" href={hrefWithBranch(`/${companyId}/purchases/invoices/new?draft=${inv.id}`, branch)}>{t("editDraft")}</Button> : null}
        {inv.status === "posted" && can.returns ? <Button icon="swap" href={hrefWithBranch(`/${companyId}/purchases/returns/new?invoice=${inv.id}`, branch)}>{t("returnGoods")}</Button> : null}
        {inv.status === "posted" && can.returns ? <Button icon="percent" href={hrefWithBranch(`/${companyId}/purchases/returns/new?invoice=${inv.id}&kind=price_credit`, branch)}>{t("creditNote")}</Button> : null}
        {/* paid from a box of the invoice's own branch; the shell stays where the person is */}
        {inv.status === "posted" && can.pay && inv.balanceDue > 0 ? <Button icon="cash" href={hrefWithBranch(`/${companyId}/purchases/payments/new?supplier=${inv.supplierId}&${AT_PARAM}=${inv.branchId}`, branch)}>{t("pay")}</Button> : null}
      </Actions>
      <InvoiceDocActions companyId={companyId} invoiceId={inv.id} status={inv.status} supplierId={inv.supplierId} canPost={can.post} canCancel={can.cancel}
        canPrices={can.prices} canItems={can.items} names={inv.lines.map((l) => [`${l.itemId}:${l.unitId}`, `${l.itemName} — ${l.unitName}`])} usdRate={usdRate} />
    </Stack>
  );
}

