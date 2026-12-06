import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, PageHeader } from "@/components/ui/text";
import type { InvoiceDetail } from "@/types/sales";
import { day, money, qty } from "./format";
import { ShareActions } from "./ShareActions";

/** One sales invoice after «اعتمد البيع»: figures, items, payments, and the WhatsApp / print / return actions. */
export async function InvoiceView({ companyId, inv, saved, canReturn }: { companyId: string; inv: InvoiceDetail; saved: boolean; canReturn: boolean }) {
  const [t, ts, tm, te] = await Promise.all([getTranslations("sales.invoice"), getTranslations("sales.status"), getTranslations("sales.methods"), getTranslations("sales")]);
  const cur = inv.currency;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={te("eyebrow")} title={t("title", { number: inv.number ?? "—" })}
        actions={<StatusBadge tone={inv.status === "posted" ? "posted" : inv.status === "cancelled" ? "cancelled" : "draft"}>{ts(inv.status)}</StatusBadge>} />
      {saved ? <Alert tone="success">{t("saved")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(inv.date)}</bdi> },
        { label: t("customer"), icon: "user", value: <bdi>{inv.customerName}</bdi> },
        { label: t("total"), icon: "receipt", value: <bdi dir="ltr" data-testid="invoice-total">{money(inv.total, cur)}</bdi> },
        { label: t("paid"), icon: "check", value: <bdi dir="ltr">{money(inv.paidAmount, cur)}</bdi>, tone: "good" },
        { label: t("due"), icon: "wallet", value: <bdi dir="ltr">{money(inv.balanceDue, cur)}</bdi>, tone: Number(inv.balanceDue) > 0 ? "warn" : undefined },
      ]} />
      <Stack>
        <Heading>{t("linesLabel")}</Heading>
        <DataTable label={t("linesLabel")} rows={inv.lines} rowKey={(l) => l.id} columns={[
          { key: "item", header: te("sale.item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
          { key: "qty", header: te("sale.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
          { key: "price", header: te("sale.price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitPrice, cur)}</bdi> },
          { key: "total", header: te("sale.lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.lineTotal, cur)}</bdi> },
        ]} />
      </Stack>
      <Stack>
        <Heading>{t("paymentsLabel")}</Heading>
        <DataTable label={t("paymentsLabel")} rows={inv.payments.map((p, i) => ({ ...p, i }))} rowKey={(p) => String(p.i)} columns={[
          { key: "method", header: te("sale.method"), kind: "name", cell: (p) => tm(p.method) },
          { key: "amount", header: te("sale.amount"), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount, p.currency)}</bdi> },
          { key: "ref", header: te("sale.reference"), cell: (p) => <>{p.reference ? <bdi dir="ltr">{p.reference}</bdi> : ""}{p.hasAttachment ? ` · ${t("attachment")}` : ""}</> },
        ]} />
      </Stack>
      {inv.status === "posted" && inv.number ? (
        <Card>
          <ShareActions companyId={companyId} docType="sales_invoice" docId={inv.id} phone={inv.customerPhone}
            vars={{ customer_name: inv.customerName, number: inv.number, total: money(inv.total, cur) }} />
        </Card>
      ) : null}
      {inv.status === "posted" && canReturn ? (
        <Actions><Button icon="swap" href={`/${companyId}/sales/invoices/${inv.id}/return`}>{t("return")}</Button></Actions>
      ) : null}
    </Stack>
  );
}
