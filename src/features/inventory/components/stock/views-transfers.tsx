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
import { Heading, PageHeader } from "@/components/ui/text";
import type { ApproverOption, DocNames, TransferDetail, TransferRow, WarehouseOption } from "@/types/stock";
import { TransferActions } from "./TransferActions";
import { TransferEditor } from "./TransferEditor";
import type { TransferDraftValues } from "./TransferEditor";
import { base, withBranch, covers, words, step, toEditorLines } from "./views-common";
import type { StockCtx } from "./views-common";
import { qtyDecimals, statusTone } from "./stock-model";
import { fmtDay, fmtNum, itemLabel, unitLabel, warehouseLabel } from "./stock-format";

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

