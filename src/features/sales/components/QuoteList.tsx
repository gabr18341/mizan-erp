import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { EmptyState } from "@/components/ui/states";
import type { QuoteRow } from "@/types/sales";
import { day, money } from "./format";
import { quoteTone } from "./QuoteView";

/** The quotes of one status tab (or all), newest first; a quote whose date has passed is marked (judged in the company's zone). */
export async function QuoteList({ companyId, rows, canCreate, filtered }: {
  companyId: string; rows: QuoteRow[];
  /** sales.invoice.create: «عرض سعر جديد» in the empty state */
  canCreate: boolean;
  /** a status tab is open: its own empty sentence */
  filtered: boolean;
}) {
  const [t, ts] = await Promise.all([getTranslations("sales.quotes"), getTranslations("sales.quotes.status")]);
  if (rows.length === 0) {
    return (
      <EmptyState action={canCreate ? <Button variant="primary" icon="plus" href={`/${companyId}/sales/quotes/new`}>{t("new")}</Button> : undefined}>
        {filtered ? t("emptyStatus") : t("empty")}
      </EmptyState>
    );
  }
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `quote-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={`/${companyId}/sales/quotes/${r.id}`}><bdi dir="ltr">{r.number}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "until", header: t("validUntil"), cell: (r) => (r.validUntil
        ? <><bdi dir="ltr">{day(r.validUntil)}</bdi>{r.expired ? <> <Tag>{t("expired")}</Tag></> : null}</>
        : "—") },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "status", header: t("statusLabel"), cell: (r) => <StatusBadge tone={quoteTone(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}
