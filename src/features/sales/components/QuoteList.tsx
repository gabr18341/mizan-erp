import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { QuoteRow } from "@/types/sales";
import { day, money } from "./format";
import { quoteTone } from "./QuoteView";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

/** The quotes of one status tab (or all), newest first; a quote whose date has passed is marked (judged in the company's zone). */
export async function QuoteList({ companyId, rows, branch, scope, canCreate, filtered, searched = false }: {
  companyId: string; rows: QuoteRow[];
  /** the shell's current branch: the empty list's «new» opens its form in it (R42) */
  branch: string | null;
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  /** sales.invoice.create: «عرض سعر جديد» in the empty state */
  canCreate: boolean;
  /** a status tab is open: its own empty sentence */
  filtered: boolean;
  /** the rows are those of a search (T009): its own empty sentence */
  searched?: boolean;
}) {
  const [t, ts, tsale] = await Promise.all([getTranslations("sales.quotes"), getTranslations("sales.quotes.status"), getTranslations("sales.sale")]);
  if (rows.length === 0 && searched) return <BranchEmpty scope={scope} filtered>{t("emptySearch")}</BranchEmpty>;
  if (rows.length === 0) {
    return (
      <BranchEmpty scope={scope} filtered={filtered} action={canCreate ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/quotes/new`, branch)}>{t("new")}</Button> : undefined}>
        {filtered ? t("emptyStatus") : t("empty")}
      </BranchEmpty>
    );
  }
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `quote-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/sales/quotes/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "until", header: t("validUntil"), cell: (r) => (r.validUntil
        ? <><bdi dir="ltr">{day(r.validUntil)}</bdi>{r.expired ? <> <Tag>{t("expired")}</Tag></> : null}</>
        : "—") },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "po", header: tsale("customerPo"), hidden: !rows.some((r) => r.customerPoNumber), cell: (r) => (r.customerPoNumber ? <bdi>{r.customerPoNumber}</bdi> : "—") },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "status", header: t("statusLabel"), cell: (r) => <StatusBadge tone={quoteTone(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}
