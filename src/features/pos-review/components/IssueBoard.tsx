import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { Pagination } from "@/components/ui/Pagination";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { ISSUE_LIST_CAP } from "@/lib/pos/sync-issues";
import type { IssuePerson, IssueRow, IssueTab } from "@/types/pos-review";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { DeviceAmount } from "./DeviceAmount";
import { codeText, outcomeKey, outcomeTone, personText } from "./review-messages";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

/** One view of the POS review board: each issue's time, till, cashier, uploader, document, amount and the server's reasons in words. */
export async function IssueBoard({ companyId, rows, tab, people, branchId, branchNames, paging, scope }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  companyId: string; rows: IssueRow[]; tab: IssueTab; people: Record<string, IssuePerson>;
  /** the shell's current branch, carried on the links; null = all the member's branches (a branch column is then shown) */
  branchId: string | null;
  branchNames: Record<string, string>;
  /** the closed view's keyset paging (round 1, m2): back to the newest, and on to older issues */
  paging?: { firstHref: string | null; nextHref: string | null };
}) {
  const [t, tc, roles] = await Promise.all([getTranslations("sales.posReview"), getTranslations("pos.sync.codes"), getTranslations("roles")]);
  if (rows.length === 0 && !paging?.firstHref) return <BranchEmpty scope={scope}>{t(`empty.${tab}`)}</BranchEmpty>;
  const docLabel = (r: IssueRow) => (r.number ? t("docNumber", { doc: t(`doc.${r.docType}`), number: r.number }) : t(`doc.${r.docType}`));
  return (
    <Stack>
      {rows.length >= ISSUE_LIST_CAP && tab !== "done" ? <Alert tone="info">{branchId ? t("cappedBranch", { count: ISSUE_LIST_CAP }) : t("capped", { count: ISSUE_LIST_CAP })}</Alert> : null}
      <DataTable label={t(`tab.${tab}`)} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `issue-${r.id}` })} columns={[
        { key: "time", header: t("col.time"), cell: (r) => <bdi dir="ltr">{fmtWhen(r.createdAt)}</bdi> },
        { key: "document", header: t("col.document"), kind: "name", cell: (r) => (
          <Link href={hrefWithBranch(`/${companyId}/sales/pos-review/${r.id}`, branchId)}><bdi>{docLabel(r)}</bdi></Link>
        ) },
        // with all branches, each row says whose it is (round 1, m3)
        { key: "branch", header: t("col.branch"), hidden: branchId !== null, cell: (r) => <bdi>{branchNames[r.branchId] ?? "—"}</bdi> },
        { key: "terminal", header: t("col.terminal"), cell: (r) => <bdi>{r.terminal ?? "—"}</bdi> },
        { key: "cashier", header: t("col.cashier"), cell: (r) => <bdi dir="ltr">{personText(people, r.cashierMemberId, roles)}</bdi> },
        { key: "uploader", header: t("col.uploader"), cell: (r) => <bdi dir="ltr">{personText(people, r.uploaderMemberId, roles)}</bdi> },
        { key: "amount", header: t("col.amount"), kind: "num", cell: (r) => <DeviceAmount value={r.amount} invalidLabel={t("detail.invalidAmount")} /> },
        { key: "reason", header: t("col.reason"), cell: (r) => r.codes.map((c) => codeText(tc, c, r.kind === "review")).join(" ") },
        { key: "outcome", header: t("col.outcome"), hidden: tab !== "done", cell: (r) => <StatusBadge tone={outcomeTone(r)}>{t(outcomeKey(r))}</StatusBadge> },
      ]} />
      {paging ? <Pagination firstHref={paging.firstHref} nextHref={paging.nextHref} firstLabel={t("newest")} nextLabel={t("older")} label={t(`tab.${tab}`)} /> : null}
    </Stack>
  );
}
