// The list: server view of the manual stock vouchers (إذن صرف / إذن إضافة): one implementation for both directions. The pages read data (service),
// the design previews pass samples; both render these. Cost appears only when the RPC gave it (cost_visible).
import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { WarehouseOption } from "@/types/stock";
import type { VoucherDirection, VoucherList } from "@/types/voucher";
import { VoucherWarehouseFilter } from "./VoucherWarehouseFilter";
import { STOCK_LIST_CAP, listIsCapped } from "./stock-model";
import { fmtDay, fmtIsoDate, fmtNum, nameOf } from "./stock-format";
import { base, words } from "./views-common";
import type { StockCtx } from "./views-common";
import { voucherPath } from "./voucher-model";

import { TONE, introOf } from "./views-vouchers-common";
import type { VoucherTab } from "./views-vouchers-common";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";

// ====================================================================== list
export async function VoucherListView({ ctx, direction, list, tab, warehouses = [], warehouseId = "" }: {
  ctx: StockCtx; direction: VoucherDirection; list: VoucherList; tab: VoucherTab; warehouses?: WarehouseOption[]; warehouseId?: string;
}) {
  const [t, { locale, tc }, intro] = await Promise.all([getTranslations("inventory.stock.vouchers"), words(), introOf(direction, list.costVisible)]);
  const path = voucherPath(direction);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t(`${direction}.title`)} intro={intro}
        actions={ctx.can.voucher ? <Button variant="primary" href={base(ctx, `${path}/new`)}>{t(`${direction}.new`)}</Button> : undefined} />
      <BranchNote scope={ctx.scope ?? null} />
      <Tabs label={t("tabs.label")} active={tab} items={(["drafts", "posted", "all"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/${path}?tab=${id}${warehouseId ? `&warehouse=${warehouseId}` : ""}`, ctx.branch) }))} />
      {warehouses.length > 1 ? (
        <VoucherWarehouseFilter label={t("filter.warehouse")} allLabel={t("filter.allWarehouses")} companyId={ctx.companyId} path={path} tab={tab} branch={ctx.branch} value={warehouseId}
          options={warehouses.map((w) => ({ value: w.id, label: nameOf(w, locale) }))} />
      ) : null}
      <Card>
        {list.rows.length === 0 ? <BranchEmpty scope={ctx.scope} filtered={!!warehouseId}>{tc("empty")}</BranchEmpty> : (
          <DataTable label={t(`${direction}.title`)} rows={list.rows} rowKey={(r) => r.id} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `${path}/${r.id}`)}>{r.number}</Link>, cellTestId: (r) => `voucher-${r.number}` },
            // the document date first (a draft without one shows «—»: it takes the day it is posted); when it was made and posted stay beside it
            { key: "docDate", header: t("columns.docDate"), cell: (r) => fmtIsoDate(r.docDate) || "—", cellTestId: (r) => `voucher-date-${r.number}` },
            { key: "created", header: t("columns.created"), cell: (r) => fmtDay(r.createdAt) },
            { key: "posted", header: t("columns.posted"), cell: (r) => (r.postedAt ? fmtDay(r.postedAt) : "—") },
            { key: "warehouse", header: t("columns.warehouse"), cell: (r) => r.warehouseNameAr },
            { key: "reason", header: t("columns.reason"), cell: (r) => (locale === "en" && r.reasonNameEn ? r.reasonNameEn : r.reasonNameAr) },
            { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={TONE[r.status]}>{t(`status.${r.status}`)}</StatusBadge> },
            // the column exists only when the RPC returned costs (inventory.cost.view): its data never reaches the page otherwise
            { key: "cost", header: t("columns.totalCost"), kind: "num", hidden: !list.costVisible, cell: (r) => (r.totalCost ? <bdi dir="ltr">{fmtNum(r.totalCost)}</bdi> : "—") },
          ]} />
        )}
        {list.hasMore || listIsCapped(list.rows.length) ? <Text variant="meta" testId="list-capped">{tc("latestOnly", { count: STOCK_LIST_CAP })}</Text> : null}
      </Card>
    </Stack>
  );
}

