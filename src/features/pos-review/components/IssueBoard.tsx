import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { EmptyState } from "@/components/ui/states";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { ISSUE_LIST_CAP } from "@/lib/pos/sync-issues";
import type { IssuePerson, IssueRow, IssueTab } from "@/types/pos-review";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { money } from "@/features/sales/components/format";
import { codeText, personText } from "./review-messages";

/** One view of the POS review board: each issue's time, till, cashier, uploader, document, amount and the server's reasons in words. */
export async function IssueBoard({ companyId, rows, tab, people, branchId }: {
  companyId: string; rows: IssueRow[]; tab: IssueTab; people: Record<string, IssuePerson>;
  /** the shell's current branch, carried on the links */
  branchId: string | null;
}) {
  const [t, tc, roles] = await Promise.all([getTranslations("sales.posReview"), getTranslations("pos.sync.codes"), getTranslations("roles")]);
  if (rows.length === 0) return <EmptyState>{t(`empty.${tab}`)}</EmptyState>;
  const docLabel = (r: IssueRow) => (r.number ? t("docNumber", { doc: t(`doc.${r.docType}`), number: r.number }) : t(`doc.${r.docType}`));
  const outcome = (r: IssueRow) => (r.resolution === "discard" && r.kind === "review" ? t("resolution.discardReview") : r.resolution ? t(`resolution.${r.resolution}`) : t(`status.${r.status}`));
  return (
    <Stack>
      {rows.length >= ISSUE_LIST_CAP ? <Alert tone="info">{t("capped", { count: ISSUE_LIST_CAP })}</Alert> : null}
      <DataTable label={t(`tab.${tab}`)} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `issue-${r.id}` })} columns={[
        { key: "time", header: t("col.time"), cell: (r) => <bdi dir="ltr">{fmtWhen(r.createdAt)}</bdi> },
        { key: "document", header: t("col.document"), kind: "name", cell: (r) => (
          <Link href={hrefWithBranch(`/${companyId}/sales/pos-review/${r.id}`, branchId)}><bdi>{docLabel(r)}</bdi></Link>
        ) },
        { key: "terminal", header: t("col.terminal"), cell: (r) => <bdi>{r.terminal ?? "—"}</bdi> },
        { key: "cashier", header: t("col.cashier"), cell: (r) => <bdi dir="ltr">{personText(people, r.cashierMemberId, roles)}</bdi> },
        { key: "uploader", header: t("col.uploader"), cell: (r) => <bdi dir="ltr">{personText(people, r.uploaderMemberId, roles)}</bdi> },
        { key: "amount", header: t("col.amount"), kind: "num", cell: (r) => (r.amount === null ? "—" : <bdi dir="ltr">{money(r.amount, "SDG")}</bdi>) },
        { key: "reason", header: t("col.reason"), cell: (r) => r.codes.map((c) => codeText(tc, c, r.kind === "review")).join(" ") },
        { key: "outcome", header: t("col.outcome"), hidden: tab !== "done", cell: (r) => (
          <StatusBadge tone={r.status === "resolved" ? "posted" : "cancelled"}>{outcome(r)}</StatusBadge>
        ) },
      ]} />
    </Stack>
  );
}
