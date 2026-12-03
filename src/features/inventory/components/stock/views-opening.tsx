// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { Link } from "@/components/ui/Link";
import { Restricted } from "@/components/ui/Restricted";
import { Stack } from "@/components/ui/layout";
import { EmptyState } from "@/components/ui/states";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { DocNames, OpeningDetail, OpeningRow, WarehouseOption } from "@/types/stock";
import { OpeningEntry } from "./OpeningEntry";
import type { OpeningCostLabels } from "./OpeningEntry";
import { OpeningUndo } from "./OpeningUndo";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { base, words, step } from "./views-common";
import type { StockCtx } from "./views-common";
import { OPENING_HISTORY_CAP, listIsCapped, statusTone } from "./stock-model";
import { fmtIsoDate, fmtNum, fmtWhen, itemLabel, nameOf, unitLabel, warehouseLabel } from "./stock-format";

// ====================================================================== opening stock
export async function OpeningRestrictedView() {
  const t = await getTranslations("inventory.stock.opening");
  return <Stack gap="lg"><PageHeader eyebrow={t("eyebrow")} title={t("title")} /><Restricted title={t("restrictedTitle")}>{t("restricted")}</Restricted></Stack>;
}

export async function OpeningListView({ ctx, rows, warehouses, cost, preview }: {
  ctx: StockCtx; rows: OpeningRow[]; warehouses: WarehouseOption[]; cost: OpeningCostLabels; preview?: Parameters<typeof OpeningEntry>[0]["preview"];
}) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.opening"), words()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <OpeningEntry companyId={ctx.companyId} cost={cost} preview={preview}
        warehouseCodes={warehouses.map((w) => ({ code: w.code, label: `${w.code} — ${nameOf(w, locale)}`, branchId: w.branchId }))} />
      <Card>
        <Stack>
          <Heading>{t("listTitle")}</Heading>
          {rows.length === 0 ? <EmptyState>{tc("empty")}</EmptyState> : (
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

export async function OpeningDocView({ ctx, doc, names, preview }: { ctx: StockCtx; doc: OpeningDetail; names: DocNames; preview?: Parameters<typeof OpeningUndo>[0]["preview"] }) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.opening"), words()]);
  const timeline: TimelineStep[] = [step("applied", t("steps.applied"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.undoneAt) timeline.push(step("undone", t("steps.undone"), names, doc.undoneBy, doc.undoneAt, ctx, who));
  const owner = ctx.me?.role === "owner";
  let actions: ReactNode = null;
  if (doc.status === "posted") actions = owner ? <OpeningUndo companyId={ctx.companyId} openingId={doc.id} entryDate={fmtIsoDate(doc.entryDate)} preview={preview} /> : <Text variant="meta">{t("ownerOnly")}</Text>;
  return (
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={`${t("title")} — ${fmtIsoDate(doc.entryDate)}`} status={{ tone: statusTone("opening", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: t("facts.date"), value: fmtIsoDate(doc.entryDate) },
          { term: t("facts.rows"), value: String(doc.rowCount) },
          ...(doc.undoneReason ? [{ term: t("facts.undoReason"), value: doc.undoneReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "opening") }]} actions={actions} />
      <Card>
        <Stack>
          <Heading>{t("moves")}</Heading>
          <DataTable label={t("moves")} rows={doc.moves} rowKey={(m) => m.id} columns={[
            { key: "item", header: tc("item"), kind: "name", cell: (m) => itemLabel(names, m.itemId, locale) },
            { key: "wh", header: tc("warehouse"), cell: (m) => warehouseLabel(names, m.warehouseId, locale) },
            { key: "batch", header: tc("batch"), cell: (m) => (m.batchId ? names.batches[m.batchId]?.batchNo ?? "—" : "—") },
            { key: "qty", header: tc("qty"), kind: "num", cell: (m) => `${fmtNum(m.qty)} ${unitLabel(names, names.items[m.itemId]?.baseUnitId, locale)}` },
          ]} />
        </Stack>
      </Card>
    </Stack>
  );
}
