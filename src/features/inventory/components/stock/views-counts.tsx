// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { Link } from "@/components/ui/Link";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { EmptyState } from "@/components/ui/states";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { CategoryRow } from "@/types/inventory";
import { Heading, PageHeader } from "@/components/ui/text";
import type { CountDetail, CountRow, DocNames, WarehouseOption } from "@/types/stock";
import { CountSheet } from "./CountSheet";
import type { SheetLine } from "./CountSheet";
import { CountStart } from "./CountStart";
import { base, withBranch, covers, words, step } from "./views-common";
import type { StockCtx } from "./views-common";
import { qtyDecimals, statusTone } from "./stock-model";
import { fmtDay, fmtNum, itemLabel, nameOf, unitLabel, warehouseLabel } from "./stock-format";

// ====================================================================== counts
export async function CountListView({ ctx, rows, names, categories, tab }: { ctx: StockCtx; rows: CountRow[]; names: DocNames; categories: CategoryRow[]; tab: "open" | "done" }) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.counts"), words()]);
  const scopeText = (r: CountRow) => r.scope.kind === "all" ? t("scope.all") : r.scope.kind === "category"
    ? t("scope.categoryName", { name: (() => { const c = categories.find((x) => x.id === (r.scope as { categoryId: string }).categoryId); return c ? nameOf(c, locale) : "—"; })() })
    : t("scope.itemsCount", { count: r.scope.itemIds.length });
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")}
        actions={ctx.can.count ? <Button variant="primary" href={base(ctx, "counts/new")}>{t("new")}</Button> : undefined} />
      <Tabs label={t("tabs.label")} active={tab} items={(["open", "done"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/counts?tab=${id}`, ctx.branch) }))} />
      <Card>
        {rows.length === 0 ? <EmptyState>{tc("empty")}</EmptyState> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `counts/${r.id}`)}>{r.number}</Link> },
            { key: "warehouse", header: t("columns.warehouse"), cell: (r) => warehouseLabel(names, r.warehouseId, locale) },
            { key: "scope", header: t("columns.scope"), cell: scopeText },
            { key: "status", header: t("columns.status"), cell: (r) => t(`status.${r.status}`) },
            { key: "date", header: t("columns.date"), cell: (r) => fmtDay(r.startedAt) },
          ]} />
        )}
      </Card>
    </Stack>
  );
}

export async function CountNewView({ ctx, warehouses, categories, defaultWarehouseId, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; categories: CategoryRow[]; defaultWarehouseId: string; preview?: Parameters<typeof CountStart>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.counts");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} />
      <CountStart companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} categories={categories} defaultWarehouseId={defaultWarehouseId} preview={preview} />
    </Stack>
  );
}

export async function CountDocView({ ctx, doc, names, categories, preview }: {
  ctx: StockCtx; doc: CountDetail; names: DocNames; categories: CategoryRow[]; preview?: Parameters<typeof CountSheet>[0]["preview"];
}) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.counts"), words()]);
  const timeline: TimelineStep[] = [step("started", t("steps.started"), names, doc.startedBy, doc.startedAt, ctx, who)];
  if (doc.submittedAt) timeline.push(step("submitted", t("steps.submitted"), names, doc.submittedBy, doc.submittedAt, ctx, who));
  if (doc.postedAt) timeline.push(step("posted", t("steps.posted"), names, doc.postedBy, doc.postedAt, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const cat = doc.scope.kind === "category" ? categories.find((c) => c.id === (doc.scope as { categoryId: string }).categoryId) : undefined;
  const scope = doc.scope.kind === "all" ? t("scope.all") : doc.scope.kind === "category" ? t("scope.categoryName", { name: cat ? nameOf(cat, locale) : "—" }) : t("scope.itemsCount", { count: doc.scope.itemIds.length });
  const unit = (itemId: string) => unitLabel(names, names.items[itemId]?.baseUnitId, locale);
  const sheet: SheetLine[] = doc.lines.map((l) => ({
    key: `${l.itemId}:${l.batchId ?? ""}`, itemId: l.itemId, batchId: l.batchId, item: itemLabel(names, l.itemId, locale), code: names.items[l.itemId]?.code ?? "",
    batch: l.batchId ? names.batches[l.batchId]?.batchNo ?? null : null, unit: unit(l.itemId), decimals: qtyDecimals({ isWeighed: !!names.items[l.itemId]?.isWeighed }), counted: l.countedQty,
  }));
  const review = doc.status === "submitted" || doc.status === "posted";
  return (
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={doc.number} status={{ tone: statusTone("count", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: tc("warehouse"), value: withBranch(warehouseLabel(names, doc.warehouseId, locale), ctx, doc.branchId) },
          { term: t("facts.scope"), value: scope },
          ...(doc.note ? [{ term: tc("docNote"), value: doc.note }] : []),
          ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "counts") }]} />
      <CountSheet companyId={ctx.companyId} lines={sheet} canCount={ctx.can.count && covers(ctx, doc.branchId)} canPost={ctx.can.countPost && covers(ctx, doc.branchId)} preview={preview}
        count={{ id: doc.id, number: doc.number, status: doc.status, branchId: doc.branchId, warehouseId: doc.warehouseId }} />
      {review ? (
        <Card>
          <Stack>
            <Heading>{tc("lines")}</Heading>
            <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} rowState={(l) => (l.diffQty && l.diffQty !== "0" ? "bad" : undefined)} columns={[
              { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
              { key: "batch", header: tc("batch"), cell: (l) => (l.batchId ? names.batches[l.batchId]?.batchNo ?? "—" : "—") },
              { key: "book", header: t("book"), kind: "num", cell: (l) => `${fmtNum(l.bookQty ?? null)} ${unit(l.itemId)}` },
              { key: "counted", header: t("counted"), kind: "num", cell: (l) => (l.countedQty === null ? t("notCounted") : `${fmtNum(l.countedQty)} ${unit(l.itemId)}`) },
              { key: "after", header: t("movesAfter"), kind: "num", hidden: doc.status !== "posted", cell: (l) => fmtNum(l.movesAfterQty) },
              { key: "diff", header: t("diff"), kind: "num", hidden: doc.status !== "posted", cell: (l) => fmtNum(l.diffQty) },
            ]} />
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}

