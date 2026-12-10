// Server views of the manual stock vouchers (إذن صرف / إذن إضافة): one implementation for both directions. The pages read data (service),
// the design previews pass samples; both render these. Cost appears only when the RPC gave it (cost_visible).
import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { Link } from "@/components/ui/Link";
import { NoPrint, PrintOnly, Row, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tabs } from "@/components/ui/Tabs";
import { EmptyState } from "@/components/ui/states";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DocNames, WarehouseOption } from "@/types/stock";
import type { VoucherDetail, VoucherDirection, VoucherList, VoucherReason, VoucherStatus } from "@/types/voucher";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import { VoucherActions } from "./VoucherActions";
import { VoucherEditor } from "./VoucherEditor";
import { VoucherWarehouseFilter } from "./VoucherWarehouseFilter";
import type { VoucherDraftValues } from "./VoucherEditor";
import { initialDocDate } from "./doc-date";
import { STOCK_LIST_CAP, listIsCapped } from "./stock-model";
import { fmtDay, fmtIsoDate, fmtNum, nameOf, unbroken } from "./stock-format";
import { base, covers, step, withBranch, words } from "./views-common";
import type { StockCtx } from "./views-common";
import { batchLabel, toVoucherEditorLines } from "./voucher-lines";
import { voucherPath } from "./voucher-model";
import type { VoucherCostLabels } from "./voucher-model";

export type VoucherTab = "drafts" | "posted" | "all";
const TONE: Record<VoucherStatus, "draft" | "posted" | "cancelled"> = { draft: "draft", posted: "posted", cancelled: "cancelled" };
/** the statuses a list tab asks for */
export const TAB_STATUS: Record<VoucherTab, VoucherStatus[] | undefined> = { drafts: ["draft"], posted: ["posted"], all: undefined };

/** The cost words, read for a cost holder only (server-only messages): everyone else gets none, so none can reach their page. */
async function costWords(costVisible: boolean): Promise<VoucherCostLabels | undefined> {
  if (!costVisible) return undefined;
  const tk = await getTranslations("inventoryCost.vouchers");
  return { unitCost: tk("unitCost"), average: tk("costAverage"), unknown: tk("costUnknown") };
}

/** The page's intro; a receipt's adds the sentence about the cost for a cost holder only (the other members' page never mentions cost). */
async function introOf(direction: VoucherDirection, costVisible: boolean): Promise<string> {
  const t = await getTranslations("inventory.stock.vouchers");
  if (!costVisible || direction !== "receipt") return t(`${direction}.intro`);
  const tk = await getTranslations("inventoryCost.vouchers");
  return `${t("receipt.intro")} ${tk("receiptIntro")}`;
}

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
      <Tabs label={t("tabs.label")} active={tab} items={(["drafts", "posted", "all"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/${path}?tab=${id}${warehouseId ? `&warehouse=${warehouseId}` : ""}`, ctx.branch) }))} />
      {warehouses.length > 1 ? (
        <VoucherWarehouseFilter label={t("filter.warehouse")} allLabel={t("filter.allWarehouses")} companyId={ctx.companyId} path={path} tab={tab} branch={ctx.branch} value={warehouseId}
          options={warehouses.map((w) => ({ value: w.id, label: nameOf(w, locale) }))} />
      ) : null}
      <Card>
        {list.rows.length === 0 ? <EmptyState>{tc("empty")}</EmptyState> : (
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

// ====================================================================== new
export async function VoucherNewView({ ctx, direction, warehouses, reasons, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; direction: VoucherDirection; warehouses: WarehouseOption[]; reasons: VoucherReason[]; defaultWarehouseId: string; initial?: VoucherDraftValues;
  preview?: Parameters<typeof VoucherEditor>[0]["preview"];
}) {
  const [t, costLabels, intro] = await Promise.all([getTranslations("inventory.stock.vouchers"), costWords(ctx.can.costView && direction === "receipt"), introOf(direction, ctx.can.costView)]);
  // a new voucher starts on the first reason a voucher can post with (else none: the person picks, and is told)
  const first = reasons.find((r) => r.isActive && r.usable) ?? reasons.find((r) => r.isActive);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t(`${direction}.newTitle`)} intro={intro} />
      <VoucherEditor today={ctx.today} companyId={ctx.companyId} direction={direction} warehouses={warehouses} reasons={reasons} fractions={ctx.fractions} branchNames={ctx.branchNames}
        canSave={ctx.can.voucher} costVisible={ctx.can.costView} costLabels={costLabels} preview={preview}
        initial={initial ?? { warehouseId: defaultWarehouseId, reasonId: first?.id ?? "", note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

// ====================================================================== one voucher
export async function VoucherDocView({ ctx, doc, names, warehouses, reasons, averages, preview, editorPreview }: {
  ctx: StockCtx; doc: VoucherDetail; names: DocNames; warehouses: WarehouseOption[]; reasons: VoucherReason[]; averages: Record<string, string | null> | null;
  preview?: Parameters<typeof VoucherActions>[0]["preview"];
  /** Design previews only (the editor's preview save). */
  editorPreview?: Parameters<typeof VoucherEditor>[0]["preview"];
}) {
  const [t, { locale, tc, who }, tcost] = await Promise.all([getTranslations("inventory.stock.vouchers"), words(), doc.costVisible ? getTranslations("inventoryCost.vouchers") : Promise.resolve(null)]);
  const dir = doc.direction;
  const costLabels = await costWords(doc.costVisible && dir === "receipt");
  const path = voucherPath(dir);
  const warehouse = withBranch(doc.warehouseNameAr, ctx, doc.branchId);
  const reason = locale === "en" && doc.reasonNameEn ? doc.reasonNameEn : doc.reasonNameAr;
  const timeline: TimelineStep[] = [step("created", t("steps.created"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.postedAt) timeline.push(step("posted", t("steps.posted"), names, doc.postedBy, doc.postedAt, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const posted = doc.status === "posted";
  const showCost = doc.costVisible && dir === "receipt";
  const linesTable = (
    <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.lineId} columns={[
      { key: "item", header: tc("item"), kind: "name", cell: (l) => <Stack><Text as="span">{l.itemNameAr}</Text><Text variant="code">{l.itemCode}</Text></Stack> },
      { key: "qty", header: tc("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${l.unitNameAr}`}</bdi> },
      {
        key: "batch", header: tc("batch"), cell: (l) => {
          // a posted line shows the batch of every move (an issue that took the oldest first may span several)
          const shown = l.batches.length > 0 ? l.batches.map((b) => batchLabel(b, (d) => t("expiresOn", { date: d }))) : l.batchNo ? [batchLabel({ batchNo: l.batchNo, expiryDate: l.expiryDate }, (d) => t("expiresOn", { date: d }))] : [];
          return shown.length === 0 ? "—" : <Stack>{shown.map((s) => <bdi key={s}>{unbroken(s)}</bdi>)}</Stack>;
        },
      },
      { key: "cost", header: tcost?.("unitCost") ?? "", kind: "num", hidden: !showCost, cell: (l) => (l.unitCost ? <bdi dir="ltr">{fmtNum(l.unitCost)}</bdi> : <Text variant="meta" as="span">{l.costKnown === false ? tcost?.("costMissing") : tcost?.("costAverageUsed")}</Text>) },
      { key: "amount", header: tcost?.("lineCost") ?? "", kind: "num", hidden: !(doc.costVisible && posted), cell: (l) => (l.costAmount ? <bdi dir="ltr">{fmtNum(l.costAmount)}</bdi> : "—") },
      { key: "note", header: tc("note"), cell: (l) => l.note ?? "—" },
    ]} />
  );
  const editing = doc.status === "draft" && ctx.can.voucher && covers(ctx, doc.branchId);
  return (
    <DraftScope version={doc.updatedAt ?? doc.createdAt}>
    <Stack gap="lg">
      <PrintOnly><Text>{t(`${dir}.title`)} — {doc.number}</Text></PrintOnly>
      <DocumentHeader eyebrow={t(`${dir}.one`)} title={doc.number} status={{ tone: TONE[doc.status], label: t(`status.${doc.status}`) }}
        meta={[
          { term: t("facts.warehouse"), value: warehouse },
          { term: t("facts.reason"), value: reason },
          { term: t("facts.docDate"), value: fmtIsoDate(doc.docDate) || t("facts.docDateUnset") },
          { term: t("facts.created"), value: fmtDay(doc.createdAt) },
          ...(doc.postedAt ? [{ term: t("facts.posted"), value: fmtDay(doc.postedAt) }] : []),
          ...(doc.note ? [{ term: t("facts.note"), value: doc.note }] : []),
          ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
          ...(doc.costVisible && posted && doc.totalCost ? [{ term: t("facts.totalCost"), value: <bdi dir="ltr">{fmtNum(doc.totalCost)}</bdi> }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t(`${dir}.title`), href: base(ctx, path) }]} />
      <NoPrint><Row><PrintAction label={t("print")} pageCss="size: A4; margin: 12mm;" /></Row></NoPrint>
      {editing ? (
        <>
          {/* keyed on the stored update time: a read that brings another save starts the editor from it */}
          <VoucherEditor key={doc.updatedAt ?? doc.createdAt} today={ctx.today} companyId={ctx.companyId} direction={dir} warehouses={warehouses} reasons={reasons} fractions={ctx.fractions} branchNames={ctx.branchNames}
            canSave costVisible={doc.costVisible} costLabels={costLabels} preview={editorPreview}
            initial={{ id: doc.id, warehouseId: doc.warehouseId, reasonId: doc.reasonId, note: doc.note ?? "", docDate: initialDocDate(doc.docDate), lines: toVoucherEditorLines(doc, names, locale, ctx.fractions, averages) }} />
          <DraftSavedNotice />
        </>
      ) : (
        <Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>
      )}
      <NoPrint>
        <VoucherActions today={ctx.today} docDate={doc.docDate} companyId={ctx.companyId} doc={{ id: doc.id, number: doc.number, status: doc.status, direction: dir }} costVisible={doc.costVisible} preview={preview}
          lines={doc.lines.map((l) => ({ itemId: l.itemId, itemName: l.itemNameAr, batchId: l.batchId ?? "" }))}
          canDraft={ctx.can.voucher && covers(ctx, doc.branchId)} canPost={ctx.can.voucherPost && covers(ctx, doc.branchId)} summary={linesTable} />
      </NoPrint>
    </Stack>
    </DraftScope>
  );
}
