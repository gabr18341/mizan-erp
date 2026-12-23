// One voucher: server view of the manual stock vouchers (إذن صرف / إذن إضافة): one implementation for both directions. The pages read data (service),
// the design previews pass samples; both render these. Cost appears only when the RPC gave it (cost_visible).
import { getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { moneyOn } from "@/lib/print/money";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Heading, Text } from "@/components/ui/text";
import type { DocNames, WarehouseOption } from "@/types/stock";
import type { VoucherDetail, VoucherReason } from "@/types/voucher";
import { DraftSavedNotice, DraftScope } from "./DraftScope";
import { VoucherActions } from "./VoucherActions";
import type { VoucherEditor } from "./VoucherEditor";
import { VoucherEditorLazy } from "./DraftEditorsLazy";
import { initialDocDate } from "./doc-date";
import { fmtDay, fmtIsoDate, fmtNum, unbroken } from "./stock-format";
import { base, covers, printRunning, printTone, printTrail, step, warehouseRows, withBranch, words } from "./views-common";
import type { StockCtx } from "./views-common";
import { batchLabel, toVoucherEditorLines } from "./voucher-lines";
import { voucherPath } from "./voucher-model";

import { TONE, costWords } from "./views-vouchers-common";

// ====================================================================== one voucher
export async function VoucherDocView({ ctx, doc, names, warehouses, reasons, averages, preview, editorPreview, letterhead }: {
  ctx: StockCtx; doc: VoucherDetail; names: DocNames; warehouses: WarehouseOption[]; reasons: VoucherReason[]; averages: Record<string, string | null> | null;
  /** unified printing: the company's letterhead (identity and logo) on the printed voucher */
  letterhead: Letterhead;
  preview?: Parameters<typeof VoucherActions>[0]["preview"];
  /** Design previews only (the editor's preview save). */
  editorPreview?: Parameters<typeof VoucherEditor>[0]["preview"];
}) {
  const [t, { locale, tc, who }, tcost, tp] = await Promise.all([getTranslations("inventory.stock.vouchers"), words(), doc.costVisible ? getTranslations("inventoryCost.vouchers") : Promise.resolve(null), getTranslations("printDoc")]);
  const dir = doc.direction;
  const pm = moneyOn(locale === "en");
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
      <NoPrint>
    <Stack gap="lg">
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
      <Row><PrintAction label={t("print")} paper="a4" scope="document" running={printRunning(doc.status, t(`status.${doc.status}`), doc.number)} /></Row>
      {editing ? (
        <>
          {/* keyed on the stored update time: a read that brings another save starts the editor from it */}
          <VoucherEditorLazy fallback={<Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>} key={doc.updatedAt ?? doc.createdAt} today={ctx.today} companyId={ctx.companyId} direction={dir} warehouses={warehouses} reasons={reasons} fractions={ctx.fractions} branchNames={ctx.branchNames}
            canSave costVisible={doc.costVisible} costLabels={costLabels} preview={editorPreview}
            initial={{ id: doc.id, warehouseId: doc.warehouseId, reasonId: doc.reasonId, note: doc.note ?? "", docDate: initialDocDate(doc.docDate), lines: toVoucherEditorLines(doc, names, locale, ctx.fractions, averages) }} />
          <DraftSavedNotice />
        </>
      ) : (
        <Card><Stack><Heading>{tc("lines")}</Heading>{linesTable}</Stack></Card>
      )}
      <VoucherActions today={ctx.today} docDate={doc.docDate} companyId={ctx.companyId} doc={{ id: doc.id, number: doc.number, status: doc.status, direction: dir }} costVisible={doc.costVisible} preview={preview}
          lines={doc.lines.map((l) => ({ itemId: l.itemId, itemName: l.itemNameAr, batchId: l.batchId ?? "" }))}
          canDraft={ctx.can.voucher && covers(ctx, doc.branchId)} canPost={ctx.can.voucherPost && covers(ctx, doc.branchId)} summary={linesTable} />
    </Stack>
      </NoPrint>
      {/* unified printing: the voucher on paper, signed by the storekeeper and whoever takes or brings the goods */}
      <PrintDocument
        {...letterhead}
        title={tp(dir === "issue" ? "kind.issueVoucher" : "kind.receiptVoucher")}
        number={doc.number}
        data={{ title: tp("box.stockVoucher"), rows: [
          { term: t("facts.docDate"), value: <bdi dir="ltr">{fmtIsoDate(doc.docDate) || t("facts.docDateUnset")}</bdi> },
          ...(doc.postedAt ? [{ term: t("facts.posted"), value: <bdi dir="ltr">{fmtDay(doc.postedAt)}</bdi> }] : []),
          { term: t("facts.reason"), value: <bdi>{reason}</bdi> },
        ] }}
        party={{ title: tp("box.warehouse"), rows: warehouseRows(t("facts.warehouse"), doc.warehouseNameAr, ctx, doc.branchId, letterhead.labels.branch) }}
        status={{ label: t(`status.${doc.status}`), tone: printTone(doc.status) }}
        notice={doc.status === "cancelled" ? `${t("status.cancelled")}${doc.cancelReason ? ` — ${t("facts.cancelReason")}: ${doc.cancelReason}` : ""}` : null}
        totals={doc.costVisible && posted && doc.totalCost ? [{ term: t("facts.totalCost"), value: <bdi dir="ltr">{pm(doc.totalCost)}</bdi>, grand: true }] : []}
        notes={doc.note ? [{ label: tp("notes"), value: <bdi>{doc.note}</bdi> }] : []}
        trail={printTrail(timeline, names, ctx, who)}
        signatures={dir === "issue" ? [tp("sign.storekeeper"), tp("sign.receiver")] : [tp("sign.deliverer"), tp("sign.storekeeper")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={tc("lines")} rows={doc.lines} rowKey={(l) => l.lineId} numbered columns={[
            { key: "item", header: tc("item"), cell: (l) => <><bdi>{l.itemNameAr}</bdi> <bdi dir="ltr">{unbroken(l.itemCode)}</bdi></> },
            { key: "unit", header: tc("unit"), cell: (l) => <bdi>{l.unitNameAr}</bdi> },
            { key: "qty", header: tc("qty"), num: true, cell: (l) => <bdi dir="ltr">{fmtNum(l.qty)}</bdi> },
            { key: "batch", header: tc("batch"), hidden: doc.lines.every((l) => l.batches.length === 0 && !l.batchNo), cell: (l) => {
              const shown = l.batches.length > 0 ? l.batches.map((b) => batchLabel(b, (d) => t("expiresOn", { date: d }))) : l.batchNo ? [batchLabel({ batchNo: l.batchNo, expiryDate: l.expiryDate }, (d) => t("expiresOn", { date: d }))] : [];
              return shown.length === 0 ? "—" : shown.map((x) => unbroken(x)).join("، ");
            } },
            { key: "cost", header: tcost?.("unitCost") ?? "", num: true, hidden: !showCost, cell: (l) => (l.unitCost ? <bdi dir="ltr">{fmtNum(l.unitCost)}</bdi> : l.costKnown === false ? tcost?.("costMissing") : tcost?.("costAverageUsed")) },
            { key: "amount", header: tcost?.("lineCost") ?? "", num: true, hidden: !(doc.costVisible && posted), cell: (l) => (l.costAmount ? <bdi dir="ltr">{pm(l.costAmount)}</bdi> : "—") },
            { key: "note", header: tc("note"), hidden: doc.lines.every((l) => !l.note), cell: (l) => (l.note ? <bdi>{l.note}</bdi> : "—") },
          ]} />
        )}
      </PrintDocument>
    </Stack>
    </DraftScope>
  );
}
