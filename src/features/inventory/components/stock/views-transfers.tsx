// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { PageHeader, Text } from "@/components/ui/text";
import type { DocNames, TransferRow } from "@/types/stock";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { base, words } from "./views-common";
import type { StockCtx } from "./views-common";
import { STOCK_LIST_CAP, listIsCapped, statusTone } from "./stock-model";
import { fmtDay, fmtIsoDate, warehouseLabel } from "./stock-format";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";

// ====================================================================== transfers
export async function TransferListView({ ctx, rows, names, tab }: { ctx: StockCtx; rows: TransferRow[]; names: DocNames; tab: "outgoing" | "incoming" | "all" }) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.transfers"), words()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")}
        actions={ctx.can.transfer ? <Button variant="primary" href={base(ctx, "transfers/new")}>{t("new")}</Button> : undefined} />
      <BranchNote scope={ctx.scope ?? null} />
      <Tabs label={t("tabs.label")} active={tab} items={(["outgoing", "incoming", "all"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/transfers?tab=${id}`, ctx.branch) }))} />
      <Card>
        {rows.length === 0 ? <BranchEmpty scope={ctx.scope}>{tc("empty")}</BranchEmpty> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `transfer-${r.number}` })} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `transfers/${r.id}`)}>{r.number}</Link> },
            { key: "from", header: t("columns.from"), cell: (r) => warehouseLabel(names, r.sourceWarehouseId, locale, tc("otherBranchWarehouse")) },
            { key: "to", header: t("columns.to"), cell: (r) => warehouseLabel(names, r.destWarehouseId, locale, tc("otherBranchWarehouse")) },
            { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={statusTone("transfer", r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
            // the send date first (a draft without one shows «—»: it takes the day it is sent); the day it was made stays beside it
            { key: "date", header: t("columns.docDate"), cell: (r) => fmtIsoDate(r.docDate) || "—", cellTestId: (r) => `transfer-date-${r.number}` },
            { key: "created", header: t("columns.created"), cell: (r) => fmtDay(r.createdAt) },
          ]} />
        )}
        {listIsCapped(rows.length) ? <Text variant="meta" testId="list-capped">{tc("latestOnly", { count: STOCK_LIST_CAP })}</Text> : null}
      </Card>
    </Stack>
  );
}
