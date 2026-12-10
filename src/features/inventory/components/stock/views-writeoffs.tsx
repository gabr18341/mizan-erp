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
import type { AdjustmentDetail, AdjustmentRow, ApproverOption, DocNames, WarehouseOption } from "@/types/stock";
import { WriteOffActions } from "./WriteOffActions";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { WriteOffEditor } from "./WriteOffEditor";
import type { WriteOffDraftValues } from "./WriteOffEditor";
import { base, withBranch, covers, words, step, toEditorLines } from "./views-common";
import type { StockCtx } from "./views-common";
import { STOCK_LIST_CAP, listIsCapped, statusTone } from "./stock-model";
import { initialDocDate } from "./doc-date";
import { fmtDay, fmtIsoDate, fmtNum, itemLabel, unitLabel, warehouseLabel, unbroken } from "./stock-format";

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
            { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={statusTone("writeOff", r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
            // the document date first (a draft without one shows «—»: it takes the day it is carried out); the day it was made stays beside it
            { key: "date", header: tc("docDate"), cell: (r) => fmtIsoDate(r.docDate) || "—", cellTestId: (r) => `writeoff-date-${r.number}` },
            { key: "created", header: t("columns.created"), cell: (r) => fmtDay(r.createdAt) },
          ]} />
        )}
        {listIsCapped(rows.length) ? <Text variant="meta" testId="list-capped">{tc("latestOnly", { count: STOCK_LIST_CAP })}</Text> : null}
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
      <WriteOffEditor today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { warehouseId: defaultWarehouseId, reason: "damaged", note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

export async function WriteOffDocView({ ctx, doc, names, warehouses, approvers, preview, editorPreview }: {
  ctx: StockCtx; doc: AdjustmentDetail; names: DocNames; warehouses: WarehouseOption[]; approvers: ApproverOption[];
  preview?: Parameters<typeof WriteOffActions>[0]["preview"];
  /** Design previews only (the editor's preview save). */
  editorPreview?: Parameters<typeof WriteOffEditor>[0]["preview"];
}) {
  const [t, { locale, tc, who }] = await Promise.all([getTranslations("inventory.stock.writeOffs"), words()]);
  const warehouse = warehouseLabel(names, doc.warehouseId, locale);
  const timeline: TimelineStep[] = [step("created", t("steps.created"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.updatedBy && doc.makers.length > 1) timeline.push(step("edited", t("steps.edited"), names, doc.updatedBy, null, ctx, who));
  if (doc.postedAt) timeline.push(step("posted", doc.kind === "reversal" ? t("steps.reversed") : t("steps.posted"), names, doc.postedBy, doc.postedAt, ctx, who));
  if (doc.approvedBy) timeline.push({ ...step("approved", t("steps.approved"), names, doc.approvedBy, null, ctx, who) });
  else if (doc.selfApproved) timeline.push({ key: "self", label: t("selfApproved") });
  if (doc.status === "reversed") timeline.push(step("reversed", t("steps.reversed"), names, doc.reversedBy, doc.reversedAt, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const links = [{ label: t("title"), href: base(ctx, "write-offs") }];
  if (doc.reversesId) links.unshift({ label: t("reversalOf", { number: doc.reversesNumber ?? "" }), href: base(ctx, `write-offs/${doc.reversesId}`) });
  if (doc.reversedById) links.unshift({ label: t("reversedBy", { number: doc.reversedByNumber ?? "" }), href: base(ctx, `write-offs/${doc.reversedById}`) });
  const unitOf = (id: string) => unitLabel(names, id, locale);
  const linesTable = (
    <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} columns={[
      { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
      { key: "batch", header: tc("batch"), cell: (l) => (l.batchId ? <bdi>{unbroken(names.batches[l.batchId]?.batchNo ?? "—")}</bdi> : "—") },
      { key: "qty", header: tc("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${unitOf(l.unitId)}`}</bdi> },
      { key: "reason", header: t("reason"), cell: (l) => t(`reasons.${l.reason}`) },
      { key: "note", header: tc("note"), cell: (l) => l.note ?? "—" },
    ]} />
  );
  const editing = doc.status === "draft" && doc.kind === "write_off" && ctx.can.transfer && covers(ctx, doc.branchId);
  return (
    <DraftScope version={String(doc.version)}>
    <Stack gap="lg">
      <DocumentHeader eyebrow={t(`kind.${doc.kind}`)} title={doc.number} status={{ tone: statusTone("writeOff", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: t("facts.warehouse"), value: withBranch(warehouse, ctx, doc.branchId) },
          { term: t("facts.reason"), value: doc.kind === "reversal" ? t("kind.reversal") : t(`reasons.${doc.reason}`) },
          { term: tc("docDate"), value: fmtIsoDate(doc.docDate) || tc("docDateUnset") },
          { term: t("facts.created"), value: fmtDay(doc.createdAt) },
          ...(doc.postedAt ? [{ term: t("facts.posted"), value: fmtDay(doc.postedAt) }] : []),
          ...(doc.status === "draft" ? [{ term: t("facts.version"), value: String(doc.version) }] : []),
          ...(doc.note ? [{ term: t("facts.note"), value: doc.note }] : []),
          ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={links} />
      {editing ? (
        <>
          {/* keyed on the stored version: a read at a new version starts the editor from it (I-A, the «version changed» path) */}
          <WriteOffEditor key={doc.version} today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave preview={editorPreview}
            initial={{ id: doc.id, warehouseId: doc.warehouseId, reason: doc.reason, note: doc.note ?? "", docDate: initialDocDate(doc.docDate), lines: toEditorLines(doc.lines, names, locale, ctx.fractions, doc.reason) }} />
          {/* outside the key: my own save's confirmation outlasts the remount its re-read causes (R3-1) */}
          <DraftSavedNotice />
        </>
      ) : (
        <Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>
      )}
      <WriteOffActions today={ctx.today} docDate={doc.docDate} lineItems={doc.lines.map((l) => itemLabel(names, l.itemId, locale))} companyId={ctx.companyId} me={ctx.me} canDraft={ctx.can.transfer && covers(ctx, doc.branchId)} canAdjust={ctx.can.adjust} approvers={approvers}
        warehouse={warehouse} reverseLink={{ prefix: `/${ctx.companyId}/inventory/write-offs/`, branch: ctx.branch }} preview={preview}
        doc={{ id: doc.id, number: doc.number, kind: doc.kind, status: doc.status, version: doc.version, makers: doc.makers, postedBy: doc.postedBy, approvedBy: doc.approvedBy }}
        summary={linesTable} />
    </Stack>
    </DraftScope>
  );
}

