import { getTranslations } from "next-intl/server";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState } from "@/components/ui/states";
import type { InvoiceListRow } from "@/types/sales";
import { day, money } from "./format";

export async function InvoiceList({ companyId, rows }: { companyId: string; rows: InvoiceListRow[] }) {
  const [t, ts] = await Promise.all([getTranslations("sales.invoices"), getTranslations("sales.status")]);
  if (rows.length === 0) return <EmptyState>{t("empty")}</EmptyState>;
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `invoice-${r.number ?? r.id}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={`/${companyId}/sales/invoices/${r.id}`}><bdi dir="ltr">{r.number ?? "—"}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "due", header: t("due"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.balanceDue, r.currency)}</bdi> },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={r.status === "posted" ? "posted" : r.status === "cancelled" ? "cancelled" : "draft"}>{ts(r.status)}{r.origin === "pos" ? ` · ${t("pos")}` : ""}</StatusBadge> },
    ]} />
  );
}
