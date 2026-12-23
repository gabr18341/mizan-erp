// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Heading } from "@/components/ui/text";
import type { AdjustmentDetail, ApproverOption, DocNames, WarehouseOption } from "@/types/stock";
import { WriteOffActions } from "./WriteOffActions";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import type { WriteOffEditor } from "./WriteOffEditor";
import { WriteOffEditorLazy } from "./DraftEditorsLazy";
import { base, warehouseRows, withBranch, covers, printItem, printBatch, printRunning, printTone, printTrail, words, step, toEditorLines } from "./views-common";
import type { StockCtx } from "./views-common";
import { statusTone } from "./stock-model";
import { initialDocDate } from "./doc-date";
import { fmtDay, fmtIsoDate, fmtNum, itemLabel, unitLabel, warehouseLabel, unbroken } from "./stock-format";

// (nav N4a round 1: each page imports its own view module, so a page ships only its own client parts)
export async function WriteOffDocView({ ctx, doc, names, warehouses, approvers, preview, editorPreview, letterhead }: {
  ctx: StockCtx; doc: AdjustmentDetail; names: DocNames; warehouses: WarehouseOption[]; approvers: ApproverOption[];
  preview?: Parameters<typeof WriteOffActions>[0]["preview"];
  /** Design previews only (the editor's preview save). */
  editorPreview?: Parameters<typeof WriteOffEditor>[0]["preview"];
  /** unified printing: the company's letterhead (identity and logo) on the printed write-off */
  letterhead: Letterhead;
}) {
  const [t, { locale, tc, who }, tp] = await Promise.all([getTranslations("inventory.stock.writeOffs"), words(), getTranslations("printDoc")]);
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
      <NoPrint>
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
      <Row><PrintAction label={tp("print")} paper="a4" scope="document" running={printRunning(doc.status, t(`status.${doc.status}`), doc.number)} /></Row>
      {editing ? (
        <>
          {/* keyed on the stored version: a read at a new version starts the editor from it (I-A, the «version changed» path) */}
          <WriteOffEditorLazy fallback={<Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>} key={doc.version} today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave preview={editorPreview}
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
      </NoPrint>
      {/* unified printing: the write-off (or its reversal) on paper, signed by who prepared it, the storekeeper and the approver */}
      <PrintDocument
        {...letterhead}
        title={doc.kind === "reversal" ? t("kind.reversal") : tp("kind.writeOff")}
        number={doc.number}
        data={{ title: tp("box.stockVoucher"), rows: [
          { term: tc("docDate"), value: <bdi dir="ltr">{fmtIsoDate(doc.docDate) || tc("docDateUnset")}</bdi> },
          ...(doc.postedAt ? [{ term: t("facts.posted"), value: <bdi dir="ltr">{fmtDay(doc.postedAt)}</bdi> }] : []),
          { term: t("facts.reason"), value: doc.kind === "reversal" ? t("kind.reversal") : t(`reasons.${doc.reason}`) },
        ] }}
        party={{ title: tp("box.warehouse"), rows: warehouseRows(t("facts.warehouse"), warehouse, ctx, doc.branchId, letterhead.labels.branch) }}
        status={{ label: t(`status.${doc.status}`), tone: printTone(doc.status) }}
        notice={[
          doc.reversesId ? t("reversalOf", { number: doc.reversesNumber ?? "" }) : null,
          doc.reversedById ? t("reversedBy", { number: doc.reversedByNumber ?? "" }) : null,
          doc.cancelReason ? `${t("facts.cancelReason")}: ${doc.cancelReason}` : null,
        ].filter(Boolean).join(" · ") || null}
        notes={doc.note ? [{ label: tp("notes"), value: <bdi>{doc.note}</bdi> }] : []}
        trail={printTrail(timeline, names, ctx, who)}
        signatures={[tp("sign.preparedBy"), tp("sign.storekeeper"), tp("sign.approvedBy")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} numbered columns={[
            { key: "item", header: tc("item"), cell: (l) => printItem(names, l.itemId, locale) },
            { key: "batch", header: tc("batch"), hidden: doc.lines.every((l) => !l.batchId), cell: (l) => printBatch(names, l.batchId) },
            { key: "unit", header: tc("unit"), cell: (l) => <bdi>{unitOf(l.unitId)}</bdi> },
            { key: "qty", header: tc("qty"), num: true, cell: (l) => <bdi dir="ltr">{fmtNum(l.qty)}</bdi> },
            { key: "reason", header: t("reason"), cell: (l) => t(`reasons.${l.reason}`) },
            { key: "note", header: tc("note"), hidden: doc.lines.every((l) => !l.note), cell: (l) => (l.note ? <bdi>{l.note}</bdi> : "—") },
          ]} />
        )}
      </PrintDocument>
    </Stack>
    </DraftScope>
  );
}

