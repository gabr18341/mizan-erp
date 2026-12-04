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
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { ApproverOption, DocNames, TransferDetail, TransferRow, WarehouseOption } from "@/types/stock";
import { TransferActions } from "./TransferActions";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { TransferEditor } from "./TransferEditor";
import type { TransferDraftValues } from "./TransferEditor";
import { base, withBranch, covers, words, step, toEditorLines } from "./views-common";
import type { StockCtx } from "./views-common";
import { STOCK_LIST_CAP, listIsCapped, qtyDecimalsFor, statusTone } from "./stock-model";
import { initialDocDate } from "./doc-date";
import { fmtDay, fmtIsoDate, fmtNum, itemLabel, unitLabel, warehouseLabel, unbroken } from "./stock-format";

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

export async function TransferNewView({ ctx, warehouses, destinations, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; destinations: WarehouseOption[]; defaultWarehouseId: string; initial?: TransferDraftValues; preview?: Parameters<typeof TransferEditor>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.transfers");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} />
      <TransferEditor today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} destinations={destinations} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { sourceWarehouseId: defaultWarehouseId, destWarehouseId: "", staged: false, note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

export async function TransferDocView({ ctx, doc, names, warehouses, destinations, approvers, preview }: {
  ctx: StockCtx; doc: TransferDetail; names: DocNames; warehouses: WarehouseOption[]; destinations: WarehouseOption[]; approvers: ApproverOption[];
  preview?: { actions?: Parameters<typeof TransferActions>[0]["preview"]; editor?: Parameters<typeof TransferEditor>[0]["preview"] };
}) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.transfers"), words()]);
  // a warehouse of a branch the member cannot see has no readable name (until migration 12's names-only read, I-4)
  const from = warehouseLabel(names, doc.sourceWarehouseId, locale, tc("otherBranchWarehouse"));
  const to = warehouseLabel(names, doc.destWarehouseId, locale, tc("otherBranchWarehouse"));
  const timeline: TimelineStep[] = [step("created", t("steps.created"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.sentAt) timeline.push(step("sent", t("steps.sent"), names, doc.sentBy, doc.sentAt, ctx, who));
  if (doc.receivedAt) timeline.push(step("received", t("steps.received"), names, doc.receivedBy, doc.receivedAt, ctx, who));
  if (doc.shortageApprovedBy) timeline.push(step("short", t("steps.shortApproved"), names, doc.shortageApprovedBy, doc.receivedAt, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const meta = [
    { term: t("facts.from"), value: withBranch(from, ctx, doc.sourceBranchId) },
    { term: t("facts.to"), value: withBranch(to, ctx, doc.destBranchId) },
    { term: t("facts.sendDate"), value: fmtIsoDate(doc.docDate) || t("facts.sendDateUnset") },
    ...(doc.receiveDate ? [{ term: t("facts.receiveDate"), value: fmtIsoDate(doc.receiveDate) }] : []),
    { term: t("facts.created"), value: fmtDay(doc.createdAt) },
    ...(doc.note ? [{ term: tc("docNote"), value: doc.note }] : []),
    ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
  ];
  const canSend = ctx.can.transfer && covers(ctx, doc.sourceBranchId);
  const canReceive = ctx.can.transfer && covers(ctx, doc.destBranchId);
  const unitOf = (l: TransferDetail["lines"][number]) => unitLabel(names, l.unitId, locale);
  const batchOf = (id: string | null) => (id ? names.batches[id]?.batchNo ?? "" : "");
  const editing = doc.status === "draft" && canSend;
  const linesTable = (
    <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} columns={[
      { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
      { key: "batch", header: tc("batch"), cell: (l) => (l.batchId ? <bdi>{unbroken(batchOf(l.batchId))}</bdi> : "—") },
      { key: "sent", header: t("sentQty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${unitOf(l)}`}</bdi> },
      { key: "received", header: t("receivedQty"), kind: "num", hidden: doc.status !== "received", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qtyReceived)} ${unitOf(l)}`}</bdi> },
      { key: "note", header: tc("note"), cell: (l) => [l.note, l.receiveNote].filter(Boolean).join(" — ") || "—" },
    ]} />
  );
  return (
    <DraftScope version={doc.updatedAt}>
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={doc.number} status={{ tone: statusTone("transfer", doc.status), label: t(`status.${doc.status}`) }}
        meta={meta} timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "transfers") }]} />
      {editing ? (
        <>
          {/* keyed on the stored version: a read after a save here or elsewhere starts the editor from what the server holds (I-A) */}
          <TransferEditor key={doc.updatedAt} today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} destinations={destinations} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave
            preview={preview?.editor}
            initial={{ id: doc.id, sourceWarehouseId: doc.sourceWarehouseId, destWarehouseId: doc.destWarehouseId, staged: !doc.autoReceive, note: doc.note ?? "", docDate: initialDocDate(doc.docDate), lines: toEditorLines(doc.lines, names, locale, ctx.fractions) }} />
          {/* outside the key: my own save's confirmation outlasts the remount its re-read causes (R3-1) */}
          <DraftSavedNotice />
        </>
      ) : doc.status === "sent" && canReceive ? null : (
        <Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>
      )}
      <TransferActions today={ctx.today} companyId={ctx.companyId} me={ctx.me} canSend={canSend} canReceive={canReceive} approvers={approvers} preview={preview?.actions}
        transfer={{ id: doc.id, number: doc.number, status: doc.status, from, to, lineCount: doc.lines.length, updatedAt: doc.updatedAt, sendDate: doc.docDate, toId: doc.destWarehouseId }}
        names={{ lines: tc("lineCount", { count: doc.lines.length }) }} summary={doc.status === "draft" ? linesTable : undefined}
        rows={doc.lines.map((l) => ({
          lineId: l.id, lineNo: l.lineNo, item: itemLabel(names, l.itemId, locale), batch: l.batchId ? batchOf(l.batchId) : null, unit: unitOf(l), sent: l.qty,
          decimals: qtyDecimalsFor({ isWeighed: !!names.items[l.itemId]?.isWeighed, baseUnitId: names.items[l.itemId]?.baseUnitId ?? null }, l.unitId, ctx.fractions),
          ...receiveBase(l, names, locale, ctx.fractions),
        }))} />
    </Stack>
    </DraftScope>
  );
}

/** R54: the receive row's base rule, only on a whole-only base when the line is in another unit (the received quantity x factor must be whole) */
function receiveBase(l: { itemId: string; unitId: string; factor: string }, names: DocNames, locale: string, fractions: Record<string, boolean>) {
  const item = names.items[l.itemId];
  if (!item || item.baseUnitId === l.unitId || fractions[item.baseUnitId] !== false) return {};
  return { base: { factor: l.factor, unit: unitLabel(names, item.baseUnitId, locale), isWeighed: item.isWeighed } };
}
