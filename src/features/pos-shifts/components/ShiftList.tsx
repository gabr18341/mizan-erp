import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState } from "@/components/ui/states";
import { Stack } from "@/components/ui/layout";
import { fmtWhen } from "@/features/inventory/components/stock/stock-format";
import { personText } from "@/features/pos-review/components/review-messages";
import { money } from "@/features/sales/components/format";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { IssuePerson } from "@/types/pos-review";
import type { ShiftRow } from "../model";
import { overShort, SHIFT_LIST_CAP } from "../model";

/** «ورديات نقطة البيع»: each shift's till, cashier, times, who closed it and its over / short; a row opens its Z (or X) report. */
export async function ShiftList({ companyId, rows, people, branchId, branchNames, posHref }: {
  companyId: string; rows: ShiftRow[]; people: Record<string, IssuePerson>;
  /** the shell's current branch (carried on the links); null = all the member's branches: a branch column is shown */
  branchId: string | null; branchNames: Record<string, string>;
  /** «نقطة البيع» for a member who sells (shifts are opened on the till) */
  posHref: string | null;
}) {
  const [t, roles] = await Promise.all([getTranslations("sales.posShifts"), getTranslations("roles")]);
  if (rows.length === 0) {
    return <EmptyState action={posHref ? <Button variant="primary" icon="terminal" href={posHref}>{t("openPos")}</Button> : undefined}>{t("empty")}</EmptyState>;
  }
  const who = (id: string | null) => personText(people, id, roles);
  return (
    <Stack>
      {rows.length >= SHIFT_LIST_CAP ? <Alert tone="info">{t("capped", { count: SHIFT_LIST_CAP })}</Alert> : null}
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
        { key: "diff", header: t("col.overShort"), kind: "num", cell: (r) => {
          const d = overShort(r);
          return d === null ? "—" : <bdi dir="ltr">{money(d, "SDG")}</bdi>;
        } },
      ]} />
    </Stack>
  );
}
