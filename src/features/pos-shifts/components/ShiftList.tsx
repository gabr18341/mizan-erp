import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Stack } from "@/components/ui/layout";
import { Pagination } from "@/components/ui/Pagination";
import { Text } from "@/components/ui/text";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { personText } from "@/features/pos-review/components/review-messages";
import { money } from "@/features/sales/components/format";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { IssuePerson } from "@/types/pos-review";
import type { ShiftRow } from "../model";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

/** «ورديات نقطة البيع»: each shift's till, cashier, times, who closed it and its over / short; a row opens its Z (or X) report. */
export async function ShiftList({ companyId, rows, people, branchId, branchNames, posHref, paging, scope }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  companyId: string; rows: ShiftRow[]; people: Record<string, IssuePerson>;
  /** the shell's current branch (carried on the links); null = all the member's branches: a branch column is shown */
  branchId: string | null; branchNames: Record<string, string>;
  /** «نقطة البيع» for a member who sells (shifts are opened on the till) */
  posHref: string | null;
  /** keyset paging by the opening time (round 1): back to the newest, on to older shifts */
  paging: { firstHref: string | null; nextHref: string | null; here: string };
}) {
  const [t, roles] = await Promise.all([getTranslations("sales.posShifts"), getTranslations("roles")]);
  if (rows.length === 0 && !paging.firstHref) {
    return <BranchEmpty scope={scope} action={posHref ? <Button variant="primary" icon="terminal" href={posHref}>{t("openPos")}</Button> : undefined}>{t("empty")}</BranchEmpty>;
  }
  const who = (id: string | null) => personText(people, id, roles);
  return (
    <Stack>
      <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `shift-${r.id}` })} columns={[
        { key: "opened", header: t("col.opened"), kind: "name", cell: (r) => (
          <Link href={hrefWithBranch(`/${companyId}/sales/pos-shifts/${r.id}`, branchId)}><bdi dir="ltr">{fmtWhen(r.openedAt)}</bdi></Link>
        ) },
        ...(branchId ? [] : [{ key: "branch", header: t("col.branch"), cell: (r: ShiftRow) => <bdi>{branchNames[r.branchId] ?? "—"}</bdi> }]),
        { key: "terminal", header: t("col.terminal"), cell: (r) => <bdi>{r.terminal ?? "—"}</bdi> },
        { key: "cashier", header: t("col.cashier"), cell: (r) => <bdi dir="ltr">{who(r.cashierMemberId)}</bdi> },
        { key: "status", header: t("col.status"), cell: (r) => <StatusBadge tone={r.status === "open" ? "draft" : "posted"}>{t(`status.${r.status}`)}</StatusBadge> },
        { key: "closed", header: t("col.closed"), cell: (r) => (r.closedAt ? <bdi dir="ltr">{fmtWhen(r.closedAt)}</bdi> : "—") },
        { key: "closedBy", header: t("col.closedBy"), cell: (r) => (r.closedByMemberId ? <bdi dir="ltr">{who(r.closedByMemberId)}</bdi> : "—") },
        // the server's over / short (report_shift_z net_difference, late cash counted), with the late cash beside it (round 1, I5)
        { key: "diff", header: t("col.overShort"), kind: "num", cell: (r) => (r.figuresFailed ? (
          // round 2: a failed read says so, with a retry (the page is read again), never a silent «—»
          <Stack><Text variant="meta" as="span">{t("figuresFailed")}</Text><Link href={paging.here}>{t("retry")}</Link></Stack>
        ) : r.netDifference === null ? "—" : (
          <Stack>
            <bdi dir="ltr">{money(r.netDifference, "SDG")}</bdi>
            {Number(r.lateCash) !== 0 ? <Text variant="meta" as="span">{t("lateShort", { amount: money(r.lateCash, "SDG") })}</Text> : null}
          </Stack>
        )) },
      ]} />
      <Pagination label={t("pages")} firstHref={paging.firstHref} nextHref={paging.nextHref} firstLabel={t("newest")} nextLabel={t("older")} />
    </Stack>
  );
}
