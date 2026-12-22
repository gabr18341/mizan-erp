// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
// The document page (OpeningDocView) is in views-opening-doc.tsx: one module per page, so each route ships only its own client parts
// (the list page no OpeningUndo, the document page no OpeningEntry; review C1, bundle budget).
import { getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { Restricted } from "@/components/ui/Restricted";
import { Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { OpeningRow, WarehouseOption } from "@/types/stock";
import { OpeningEntry } from "./OpeningEntry";
import type { OpeningCostLabels } from "./OpeningEntry";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { base, placeOf, words } from "./views-common";
import type { StockCtx } from "./views-common";
import { OPENING_HISTORY_CAP, listIsCapped, statusTone } from "./stock-model";
import { fmtIsoDate, fmtWhen, nameOf } from "./stock-format";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";

// ====================================================================== opening stock
export async function OpeningRestrictedView() {
  const t = await getTranslations("inventory.stock.opening");
  return <Stack gap="lg"><PageHeader eyebrow={t("eyebrow")} title={t("title")} /><Restricted title={t("restrictedTitle")}>{t("restricted")}</Restricted></Stack>;
}

export async function OpeningListView({ ctx, rows, warehouses, defaultWarehouseId, cost, preview }: {
  ctx: StockCtx; rows: OpeningRow[]; warehouses: WarehouseOption[]; defaultWarehouseId: string; cost: OpeningCostLabels; preview?: Parameters<typeof OpeningEntry>[0]["preview"];
}) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.opening"), words()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <OpeningEntry companyId={ctx.companyId} defaultWarehouseCode={warehouses.find((w) => w.id === defaultWarehouseId)?.code ?? ""} place={placeOf(ctx)} cost={cost} preview={preview}
        warehouseCodes={warehouses.map((w) => ({ code: w.code, label: `${w.code} — ${nameOf(w, locale)}`, branchId: w.branchId }))} />
      <Card>
        <Stack>
          <Heading>{t("listTitle")}</Heading>
          <BranchNote scope={ctx.scope ?? null} />
          {rows.length === 0 ? <BranchEmpty scope={ctx.scope}>{tc("empty")}</BranchEmpty> : (
            <DataTable label={t("listTitle")} rows={rows} rowKey={(r) => r.id} columns={[
              { key: "date", header: t("columns.date"), kind: "name", cell: (r) => <Link href={base(ctx, `opening/${r.id}`)}>{fmtIsoDate(r.entryDate)}</Link> },
              { key: "rows", header: t("columns.rows"), kind: "num", cell: (r) => String(r.rowCount) },
              { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={statusTone("opening", r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
              { key: "created", header: t("columns.created"), cell: (r) => fmtWhen(r.createdAt) ?? "" },
            ]} />
          )}
          {listIsCapped(rows.length, OPENING_HISTORY_CAP) ? <Text variant="meta" testId="list-capped">{tc("latestOnly", { count: OPENING_HISTORY_CAP })}</Text> : null}
        </Stack>
      </Card>
    </Stack>
  );
}
