import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { InvoiceListRow } from "@/types/sales";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { DeliveryBadge } from "./DeliveryBadge";
import { DraftActions } from "./DraftActions";
import { canContinueDraft } from "./draft-owner";
import { day, money } from "./format";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

export async function InvoiceList({ companyId, rows, branch, scope, drafts, canSell = false, searched = false, undelivered = false }: {
  companyId: string; rows: InvoiceListRow[];
  /** the rows are those of a search (T009): its own empty sentence */
  searched?: boolean;
  /** T012: the list of those still to deliver */
  undelivered?: boolean;
  /** the shell's current branch: the empty list's «new» opens its form in it (R42) */
  branch: string | null;
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  /** «فاتورة جديدة» in the empty state (nav N3, D5) */
  canSell?: boolean;
  /** the drafts tab (review I-2): each draft can be continued or cancelled */
  drafts?: { canContinue: boolean; canCancel: boolean; me: string | null };
}) {
  const [t, ts, tsale] = await Promise.all([getTranslations("sales.invoices"), getTranslations("sales.status"), getTranslations("sales.sale")]);
  if (rows.length === 0 && searched) return <BranchEmpty scope={scope} filtered>{t("emptySearch")}</BranchEmpty>;
  if (rows.length === 0 && undelivered) return <BranchEmpty scope={scope}>{t("emptyUndelivered")}</BranchEmpty>;
  if (rows.length === 0) {
    return (
      <BranchEmpty scope={scope} action={canSell ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/new`, branch)}>{t("new")}</Button> : undefined}>
        {drafts ? t("noDrafts") : t("empty")}
      </BranchEmpty>
    );
  }
  if (drafts) {
    return (
      <DataTable label={t("drafts")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `draft-${r.id}` })} columns={[
        { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
        { key: "customer", header: t("customer"), kind: "name", cell: (r) => <bdi>{r.customerName}</bdi> },
        { key: "po", header: tsale("customerPo"), hidden: !rows.some((r) => r.customerPoNumber), cell: (r) => (r.customerPoNumber ? <bdi>{r.customerPoNumber}</bdi> : "—") },
        { key: "creator", header: t("creator"), cell: (r) => <bdi dir="ltr">{r.creatorName ?? "—"}</bdi> },
        { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
        // «أكمل» on one's OWN draft only; a holder of sales.invoice.cancel may cancel any (R1-I-1)
        { key: "actions", header: t("status"), kind: "actions", cell: (r) => <DraftActions companyId={companyId} branch={branch} id={r.id}
          canContinue={drafts.canContinue && canContinueDraft({ createdBy: r.createdBy ?? null }, drafts.me, drafts.canCancel)} canCancel={drafts.canCancel} /> },
      ]} />
    );
  }
  // the open amount comes from sales_invoice_open; null = the reader may not read the receipts, so «—» and one hint, never the frozen figure
  const unknown = rows.some((r) => r.status === "posted" && r.openAmount === null);
  return (
    <Stack>
    {unknown ? <Alert tone="info">{t("openUnknown")}</Alert> : null}
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `invoice-${r.number ?? r.id}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/sales/invoices/${r.id}`, branch)}><bdi dir="ltr">{r.number ?? "—"}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "customer", header: t("customer"), cell: (r) => <bdi>{r.customerName}</bdi> },
      { key: "po", header: tsale("customerPo"), hidden: !rows.some((r) => r.customerPoNumber), cell: (r) => (r.customerPoNumber ? <bdi>{r.customerPoNumber}</bdi> : "—") },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "due", header: t("due"), kind: "num", cell: (r) => (r.openAmount === null ? "—" : <bdi dir="ltr">{money(r.openAmount, r.currency)}</bdi>) },
      // T012: only when one of the invoices is delivered later
      { key: "delivery", header: t("delivery"), hidden: !rows.some((r) => r.delivery), cell: (r) => (r.delivery && r.status === "posted" ? <DeliveryBadge state={r.delivery} /> : "—") },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={r.status === "posted" ? "posted" : r.status === "cancelled" ? "cancelled" : "draft"}>{ts(r.status)}{r.origin === "pos" ? ` · ${t("pos")}` : ""}</StatusBadge> },
    ]} />
    </Stack>
  );
}
