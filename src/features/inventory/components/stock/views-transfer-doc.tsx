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
import type { ApproverOption, DocNames, TransferDetail, WarehouseOption } from "@/types/stock";
import { loadRows, loadWords } from "@/components/print-load";
import { loadTotals } from "@/lib/inventory/load-totals";
import { TransferActions } from "./TransferActions";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import type { TransferEditor } from "./TransferEditor";
import { TransferEditorLazy } from "./DraftEditorsLazy";
import { base, withBranch, covers, printItem, printBatch, printRunning, printTone, printTrail, words, step, toEditorLines } from "./views-common";
import type { StockCtx } from "./views-common";
import { qtyDecimalsFor, statusTone } from "./stock-model";
import { initialDocDate } from "./doc-date";
import { fmtDay, fmtIsoDate, fmtNum, itemLabel, unitLabel, warehouseLabel, unbroken } from "./stock-format";

// (nav N4a round 1: each page imports its own view module, so a page ships only its own client parts)
export async function TransferDocView({ ctx, doc, names, warehouses, destinations, approvers, preview, letterhead }: {
  ctx: StockCtx; doc: TransferDetail; names: DocNames; warehouses: WarehouseOption[]; destinations: WarehouseOption[]; approvers: ApproverOption[];
  /** unified printing: the company's letterhead (identity and logo) on the printed transfer */
  letterhead: Letterhead;
  preview?: { actions?: Parameters<typeof TransferActions>[0]["preview"]; editor?: Parameters<typeof TransferEditor>[0]["preview"] };
}) {
  const [t, { locale, tc, who }, tp] = await Promise.all([getTranslations("inventory.stock.transfers"), words(), getTranslations("printDoc")]);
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
      <NoPrint>
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={doc.number} status={{ tone: statusTone("transfer", doc.status), label: t(`status.${doc.status}`) }}
        meta={meta} timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "transfers") }]} />
      <Row><PrintAction label={tp("print")} paper="a4" scope="document" running={printRunning(doc.status, t(`status.${doc.status}`), doc.number)} /></Row>
      {editing ? (
        <>
          {/* keyed on the stored version: a read after a save here or elsewhere starts the editor from what the server holds (I-A) */}
          <TransferEditorLazy fallback={<Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>} key={doc.updatedAt} today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} destinations={destinations} fractions={ctx.fractions} branchNames={ctx.branchNames} canSave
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
      </NoPrint>
      {/* unified printing: the transfer on paper, signed by the source's storekeeper, whoever carries it and whoever receives it */}
      <PrintDocument
        {...letterhead}
        title={tp("kind.transfer")}
        number={doc.number}
        data={{ title: tp("box.stockVoucher"), rows: [
          { term: t("facts.sendDate"), value: <bdi dir="ltr">{fmtIsoDate(doc.docDate) || t("facts.sendDateUnset")}</bdi> },
          ...(doc.receiveDate ? [{ term: t("facts.receiveDate"), value: <bdi dir="ltr">{fmtIsoDate(doc.receiveDate)}</bdi> }] : []),
          ...loadRows(loadTotals(doc.lines.map((l) => ({ baseQty: l.baseQty, weightKg: names.items[l.itemId]?.weightKg, volumeM3: names.items[l.itemId]?.volumeM3 }))), loadWords(tp)),
        ] }}
        party={{ title: tp("box.warehouses"), rows: [
          { term: t("facts.from"), value: <bdi>{withBranch(from, ctx, doc.sourceBranchId)}</bdi> },
          ...place(tp("fromAddress"), names.warehouses[doc.sourceWarehouseId]?.address),
          { term: t("facts.to"), value: <bdi>{withBranch(to, ctx, doc.destBranchId)}</bdi> },
          ...place(tp("delivery"), names.warehouses[doc.destWarehouseId]?.address),
        ] }}
        status={{ label: t(`status.${doc.status}`), tone: printTone(doc.status) }}
        notice={doc.status === "cancelled" ? `${t("status.cancelled")}${doc.cancelReason ? ` — ${t("facts.cancelReason")}: ${doc.cancelReason}` : ""}` : null}
        notes={doc.note ? [{ label: tc("docNote"), value: <bdi>{doc.note}</bdi> }] : []}
        trail={printTrail(timeline, names, ctx, who)}
        signatures={[`${tp("sign.sourceStorekeeper")} — ${from}`, tp("sign.deliverer"), tp("sign.receiver")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} numbered columns={[
            { key: "item", header: tc("item"), cell: (l) => printItem(names, l.itemId, locale) },
            { key: "batch", header: tc("batch"), hidden: doc.lines.every((l) => !l.batchId), cell: (l) => printBatch(names, l.batchId) },
            { key: "unit", header: tc("unit"), cell: (l) => <bdi>{unitOf(l)}</bdi> },
            { key: "sent", header: t("sentQty"), num: true, cell: (l) => <bdi dir="ltr">{fmtNum(l.qty)}</bdi> },
            { key: "received", header: t("receivedQty"), num: true, hidden: doc.status !== "received", cell: (l) => <bdi dir="ltr">{fmtNum(l.qtyReceived)}</bdi> },
            { key: "note", header: tc("note"), hidden: doc.lines.every((l) => !l.note && !l.receiveNote), cell: (l) => [l.note, l.receiveNote].filter(Boolean).join(" — ") || "—" },
          ]} />
        )}
      </PrintDocument>
    </Stack>
    </DraftScope>
  );
}

/** T009: a warehouse's address on the paper, when it has one (and the member reads that warehouse) */
const place = (term: string, address: string | undefined) => (address ? [{ term, value: <bdi>{address}</bdi> }] : []);

/** R54: the receive row's base rule, only on a whole-only base when the line is in another unit (the received quantity x factor must be whole) */
function receiveBase(l: { itemId: string; unitId: string; factor: string }, names: DocNames, locale: string, fractions: Record<string, boolean>) {
  const item = names.items[l.itemId];
  if (!item || item.baseUnitId === l.unitId || fractions[item.baseUnitId] !== false) return {};
  return { base: { factor: l.factor, unit: unitLabel(names, item.baseUnitId, locale), isWeighed: item.isWeighed } };
}
