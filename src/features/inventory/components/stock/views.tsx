// Server views of the stock document screens: lists and document pages. Pages read the data (service) and the design previews pass
// sample data; both render these, so what the owner reviews in a screenshot is what members get. No cost is ever passed in.
import { getLocale, getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { Link } from "@/components/ui/Link";
import { Restricted } from "@/components/ui/Restricted";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { EmptyState } from "@/components/ui/states";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type {
  AdjustmentDetail, AdjustmentRow, ApproverOption, CountDetail, CountRow, DocNames, Me, OpeningDetail, OpeningRow, TransferDetail, TransferRow, WarehouseOption,
} from "@/types/stock";
import type { CategoryRow } from "@/types/inventory";
import { CountSheet } from "./CountSheet";
import type { SheetLine } from "./CountSheet";
import { CountStart } from "./CountStart";
import type { EditorLine } from "./DocLinesEditor";
import { OpeningEntry } from "./OpeningEntry";
import type { OpeningCostLabels } from "./OpeningEntry";
import { OpeningUndo } from "./OpeningUndo";
import { TransferActions } from "./TransferActions";
import { TransferEditor } from "./TransferEditor";
import type { TransferDraftValues } from "./TransferEditor";
import { WriteOffActions } from "./WriteOffActions";
import { WriteOffEditor } from "./WriteOffEditor";
import type { WriteOffDraftValues } from "./WriteOffEditor";
import { qtyDecimals, statusTone } from "./stock-model";
import { fmtDay, fmtIsoDate, fmtNum, fmtWhen, itemLabel, nameOf, personLabel, unitLabel, warehouseLabel } from "./stock-format";

/** What every document page knows about the caller and the company. */
export type StockCtx = {
  companyId: string; me: Me | null; branch: string | null; branchNames: Record<string, string>; accessible: Set<string> | "all";
  can: { transfer: boolean; count: boolean; countPost: boolean; adjust: boolean; opening: boolean; costView: boolean };
};

const base = (ctx: StockCtx, path: string) => hrefWithBranch(`/${ctx.companyId}/inventory/${path}`, ctx.branch);
/** "warehouse — branch", or the warehouse alone when the branch is not one the member can see (its name is not readable). */
const withBranch = (warehouse: string, ctx: StockCtx, branchId: string) => (ctx.branchNames[branchId] ? `${warehouse} — ${ctx.branchNames[branchId]}` : warehouse);
const covers = (ctx: StockCtx, branchId: string) => ctx.accessible === "all" || ctx.accessible.has(branchId);

async function words() {
  const [locale, tc, roles] = await Promise.all([getLocale(), getTranslations("inventory.stock.common"), getTranslations("roles")]);
  return { locale, tc, who: { you: tc("you"), someone: tc("someone"), role: (r: string) => (roles.has(r) ? roles(r) : r) } };
}

function step(key: string, label: string, names: DocNames, by: string | null | undefined, at: string | null | undefined, ctx: StockCtx, who: Parameters<typeof personLabel>[3]): TimelineStep {
  return { key, label, who: personLabel(names, by, ctx.me, who), when: fmtWhen(at) };
}

// ====================================================================== transfers
export async function TransferListView({ ctx, rows, names, tab }: { ctx: StockCtx; rows: TransferRow[]; names: DocNames; tab: "outgoing" | "incoming" | "all" }) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.transfers"), words()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")}
        actions={ctx.can.transfer ? <Button variant="primary" href={base(ctx, "transfers/new")}>{t("new")}</Button> : undefined} />
      <Tabs label={t("tabs.label")} active={tab} items={(["outgoing", "incoming", "all"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/transfers?tab=${id}`, ctx.branch) }))} />
      <Card>
        {rows.length === 0 ? <EmptyState>{tc("empty")}</EmptyState> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `transfer-${r.number}` })} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `transfers/${r.id}`)}>{r.number}</Link> },
            { key: "from", header: t("columns.from"), cell: (r) => warehouseLabel(names, r.sourceWarehouseId, locale) },
            { key: "to", header: t("columns.to"), cell: (r) => warehouseLabel(names, r.destWarehouseId, locale) },
            { key: "status", header: t("columns.status"), cell: (r) => t(`status.${r.status}`) },
            { key: "date", header: t("columns.date"), cell: (r) => fmtDay(r.sentAt ?? r.createdAt) },
          ]} />
        )}
      </Card>
    </Stack>
  );
}

export function toEditorLines(lines: { id: string; itemId: string; unitId: string; qty: string; batchId: string | null; note: string | null; reason?: string }[], names: DocNames, locale: string, docReason?: string): EditorLine[] {
  return lines.map((l) => {
    const item = names.items[l.itemId];
    return {
      key: l.id, itemId: l.itemId, itemLabel: itemLabel(names, l.itemId, locale), itemCode: item?.code ?? "", unitId: l.unitId,
      units: [{ value: l.unitId, label: unitLabel(names, l.unitId, locale) }], qty: l.qty, batchId: l.batchId ?? "", trackBatches: !!item?.trackBatches,
      batches: l.batchId ? [{ id: l.batchId, batchNo: names.batches[l.batchId]?.batchNo ?? "", expiryDate: names.batches[l.batchId]?.expiryDate ?? null, qty: null }] : [],
      decimals: qtyDecimals({ isWeighed: !!item?.isWeighed }), note: l.note ?? "", reason: l.reason && l.reason !== docReason ? l.reason : "",
    };
  });
}

export async function TransferNewView({ ctx, warehouses, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; defaultWarehouseId: string; initial?: TransferDraftValues; preview?: Parameters<typeof TransferEditor>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.transfers");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} />
      <TransferEditor companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { sourceWarehouseId: defaultWarehouseId, destWarehouseId: "", staged: false, note: "", lines: [] }} />
    </Stack>
  );
}

export async function TransferDocView({ ctx, doc, names, warehouses, approvers, preview }: {
  ctx: StockCtx; doc: TransferDetail; names: DocNames; warehouses: WarehouseOption[]; approvers: ApproverOption[];
  preview?: { actions?: Parameters<typeof TransferActions>[0]["preview"] };
}) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.transfers"), words()]);
  const from = warehouseLabel(names, doc.sourceWarehouseId, locale);
  const to = warehouseLabel(names, doc.destWarehouseId, locale);
  const timeline: TimelineStep[] = [step("created", t("steps.created"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.sentAt) timeline.push(step("sent", t("steps.sent"), names, doc.sentBy, doc.sentAt, ctx, who));
  if (doc.receivedAt) timeline.push(step("received", t("steps.received"), names, doc.receivedBy, doc.receivedAt, ctx, who));
  if (doc.shortageApprovedBy) timeline.push(step("short", t("steps.shortApproved"), names, doc.shortageApprovedBy, null, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const meta = [
    { term: t("facts.from"), value: withBranch(from, ctx, doc.sourceBranchId) },
    { term: t("facts.to"), value: withBranch(to, ctx, doc.destBranchId) },
    ...(doc.note ? [{ term: tc("docNote"), value: doc.note }] : []),
    ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
  ];
  const canSend = ctx.can.transfer && covers(ctx, doc.sourceBranchId);
  const canReceive = ctx.can.transfer && covers(ctx, doc.destBranchId);
  const unitOf = (l: TransferDetail["lines"][number]) => unitLabel(names, l.unitId, locale);
  const batchOf = (id: string | null) => (id ? names.batches[id]?.batchNo ?? "" : "");
  const editing = doc.status === "draft" && canSend;
  return (
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={doc.number} status={{ tone: statusTone("transfer", doc.status), label: t(`status.${doc.status}`) }}
        meta={meta} timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "transfers") }]} />
      {editing ? (
        <TransferEditor companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} canSave
          initial={{ id: doc.id, sourceWarehouseId: doc.sourceWarehouseId, destWarehouseId: doc.destWarehouseId, staged: !doc.autoReceive, note: doc.note ?? "", lines: toEditorLines(doc.lines, names, locale) }} />
      ) : doc.status === "sent" && canReceive ? null : (
        <Card>
          <Stack>
            <Heading>{tc("lines")}</Heading>
            <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} columns={[
              { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
              { key: "batch", header: tc("batch"), cell: (l) => batchOf(l.batchId) || "—" },
              { key: "sent", header: t("sentQty"), kind: "num", cell: (l) => `${fmtNum(l.qty)} ${unitOf(l)}` },
              { key: "received", header: t("receivedQty"), kind: "num", hidden: doc.status !== "received", cell: (l) => `${fmtNum(l.qtyReceived)} ${unitOf(l)}` },
              { key: "note", header: tc("note"), cell: (l) => [l.note, l.receiveNote].filter(Boolean).join(" — ") || "—" },
            ]} />
          </Stack>
        </Card>
      )}
      <TransferActions companyId={ctx.companyId} me={ctx.me} canSend={canSend} canReceive={canReceive} approvers={approvers} preview={preview?.actions}
        transfer={{ id: doc.id, number: doc.number, status: doc.status, from, to, lineCount: doc.lines.length }}
        names={{ lines: tc("lineCount", { count: doc.lines.length }) }}
        rows={doc.lines.map((l) => ({
          lineId: l.id, lineNo: l.lineNo, item: `${itemLabel(names, l.itemId, locale)}${l.batchId ? ` · ${batchOf(l.batchId)}` : ""}`, unit: unitOf(l), sent: l.qty,
          decimals: qtyDecimals({ isWeighed: !!names.items[l.itemId]?.isWeighed }),
        }))} />
    </Stack>
  );
}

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

// ====================================================================== write-offs
export async function WriteOffListView({ ctx, rows, names, tab }: { ctx: StockCtx; rows: AdjustmentRow[]; names: DocNames; tab: "drafts" | "posted" | "all" }) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.writeOffs"), words()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")}
        actions={ctx.can.transfer ? <Button variant="primary" href={base(ctx, "write-offs/new")}>{t("new")}</Button> : undefined} />
      <Tabs label={t("tabs.label")} active={tab} items={(["drafts", "posted", "all"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/write-offs?tab=${id}`, ctx.branch) }))} />
      <Card>
        {rows.length === 0 ? <EmptyState>{tc("empty")}</EmptyState> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `write-offs/${r.id}`)}>{r.number}</Link> },
            { key: "warehouse", header: t("columns.warehouse"), cell: (r) => warehouseLabel(names, r.warehouseId, locale) },
            { key: "reason", header: t("columns.reason"), cell: (r) => (r.kind === "reversal" ? t("kind.reversal") : t(`reasons.${r.reason}`)) },
            { key: "status", header: t("columns.status"), cell: (r) => t(`status.${r.status}`) },
            { key: "date", header: t("columns.date"), cell: (r) => fmtDay(r.postedAt ?? r.createdAt) },
          ]} />
        )}
      </Card>
    </Stack>
  );
}

export async function WriteOffNewView({ ctx, warehouses, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; defaultWarehouseId: string; initial?: WriteOffDraftValues; preview?: Parameters<typeof WriteOffEditor>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.writeOffs");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} intro={t("intro")} />
      <WriteOffEditor companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { warehouseId: defaultWarehouseId, reason: "damaged", note: "", lines: [] }} />
    </Stack>
  );
}

export async function WriteOffDocView({ ctx, doc, names, warehouses, approvers, preview }: {
  ctx: StockCtx; doc: AdjustmentDetail; names: DocNames; warehouses: WarehouseOption[]; approvers: ApproverOption[];
  preview?: Parameters<typeof WriteOffActions>[0]["preview"];
}) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.writeOffs"), words()]);
  const warehouse = warehouseLabel(names, doc.warehouseId, locale);
  const timeline: TimelineStep[] = [step("created", t("steps.created"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.updatedBy && doc.makers.length > 1) timeline.push(step("edited", t("steps.edited"), names, doc.updatedBy, null, ctx, who));
  if (doc.postedAt) timeline.push(step("posted", doc.kind === "reversal" ? t("steps.reversed") : t("steps.posted"), names, doc.postedBy, doc.postedAt, ctx, who));
  if (doc.approvedBy) timeline.push({ ...step("approved", t("steps.approved"), names, doc.approvedBy, null, ctx, who) });
  else if (doc.selfApproved) timeline.push({ key: "self", label: t("selfApproved") });
  if (doc.status === "reversed") timeline.push({ key: "reversed", label: t("steps.reversed") });
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const links = [{ label: t("title"), href: base(ctx, "write-offs") }];
  if (doc.reversesId) links.unshift({ label: t("reversalOf", { number: doc.reversesNumber ?? "" }), href: base(ctx, `write-offs/${doc.reversesId}`) });
  if (doc.reversedById) links.unshift({ label: t("reversedBy", { number: doc.reversedByNumber ?? "" }), href: base(ctx, `write-offs/${doc.reversedById}`) });
  const unitOf = (id: string) => unitLabel(names, id, locale);
  const linesTable = (
    <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} columns={[
      { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
      { key: "batch", header: tc("batch"), cell: (l) => (l.batchId ? names.batches[l.batchId]?.batchNo ?? "—" : "—") },
      { key: "qty", header: tc("qty"), kind: "num", cell: (l) => `${fmtNum(l.qty)} ${unitOf(l.unitId)}` },
      { key: "reason", header: t("reason"), cell: (l) => t(`reasons.${l.reason}`) },
      { key: "note", header: tc("note"), cell: (l) => l.note ?? "—" },
    ]} />
  );
  const editing = doc.status === "draft" && doc.kind === "write_off" && ctx.can.transfer && covers(ctx, doc.branchId);
  return (
    <Stack gap="lg">
      <DocumentHeader eyebrow={t(`kind.${doc.kind}`)} title={doc.number} status={{ tone: statusTone("writeOff", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: t("facts.warehouse"), value: withBranch(warehouse, ctx, doc.branchId) },
          { term: t("facts.reason"), value: doc.kind === "reversal" ? t("kind.reversal") : t(`reasons.${doc.reason}`) },
          ...(doc.status === "draft" ? [{ term: t("facts.version"), value: String(doc.version) }] : []),
          ...(doc.note ? [{ term: t("facts.note"), value: doc.note }] : []),
          ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={links} />
      {editing ? (
        <WriteOffEditor companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} canSave
          initial={{ id: doc.id, warehouseId: doc.warehouseId, reason: doc.reason, note: doc.note ?? "", lines: toEditorLines(doc.lines, names, locale, doc.reason) }} />
      ) : (
        <Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>
      )}
      <WriteOffActions companyId={ctx.companyId} me={ctx.me} canDraft={ctx.can.transfer && covers(ctx, doc.branchId)} canAdjust={ctx.can.adjust} approvers={approvers}
        warehouse={warehouse} reverseLink={{ prefix: `/${ctx.companyId}/inventory/write-offs/`, branch: ctx.branch }} preview={preview}
        doc={{ id: doc.id, number: doc.number, kind: doc.kind, status: doc.status, version: doc.version, makers: doc.makers, postedBy: doc.postedBy, approvedBy: doc.approvedBy }}
        summary={linesTable} />
    </Stack>
  );
}

// ====================================================================== opening stock
export async function OpeningRestrictedView() {
  const t = await getTranslations("inventory.stock.opening");
  return <Stack gap="lg"><PageHeader eyebrow={t("eyebrow")} title={t("title")} /><Restricted title={t("title")}>{t("restricted")}</Restricted></Stack>;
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
              { key: "status", header: t("columns.status"), cell: (r) => t(`status.${r.status}`) },
              { key: "created", header: t("columns.created"), cell: (r) => fmtWhen(r.createdAt) ?? "" },
            ]} />
          )}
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
