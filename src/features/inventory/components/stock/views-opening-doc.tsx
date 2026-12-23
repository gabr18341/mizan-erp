// Server view of one opening stock document (its page and the design preview). Split from views-opening.tsx so the document page does
// not ship the entry screen's client code (review C1, bundle budget).
import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Heading, Text } from "@/components/ui/text";
import type { DocNames, OpeningDetail } from "@/types/stock";
import { OpeningUndo } from "./OpeningUndo";
import { base, printItem, printBatch, printRunning, printTone, printTrail, words, step } from "./views-common";
import type { StockCtx } from "./views-common";
import { statusTone } from "./stock-model";
import { fmtIsoDate, fmtNum, itemLabel, unitLabel, warehouseLabel } from "./stock-format";

export async function OpeningDocView({ ctx, doc, names, preview, letterhead }: {
  ctx: StockCtx; doc: OpeningDetail; names: DocNames; preview?: Parameters<typeof OpeningUndo>[0]["preview"];
  /** unified printing: the company's letterhead (identity and logo) on the printed opening stock */
  letterhead: Letterhead;
}) {
  const [t, { locale, tc, who }, tp] = await Promise.all([getTranslations("inventory.stock.opening"), words(), getTranslations("printDoc")]);
  const timeline: TimelineStep[] = [step("applied", t("steps.applied"), names, doc.createdBy, doc.createdAt, ctx, who)];
  if (doc.undoneAt) timeline.push(step("undone", t("steps.undone"), names, doc.undoneBy, doc.undoneAt, ctx, who));
  const owner = ctx.me?.role === "owner";
  let actions: ReactNode = null;
  if (doc.status === "posted") actions = owner ? <OpeningUndo companyId={ctx.companyId} openingId={doc.id} entryDate={fmtIsoDate(doc.entryDate)} preview={preview} /> : <Text variant="meta">{t("ownerOnly")}</Text>;
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={`${t("title")} — ${fmtIsoDate(doc.entryDate)}`} status={{ tone: statusTone("opening", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: t("facts.date"), value: fmtIsoDate(doc.entryDate) },
          { term: t("facts.rows"), value: String(doc.rowCount) },
          ...(doc.undoneReason ? [{ term: t("facts.undoReason"), value: doc.undoneReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "opening") }]} actions={actions} />
      <Row><PrintAction label={tp("print")} paper="a4" scope="document" running={printRunning(doc.status, t(`status.${doc.status}`), t("title"))} /></Row>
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
      </NoPrint>
      {/* unified printing: the opening stock on paper (quantities in each item's base unit) */}
      <PrintDocument
        {...letterhead}
        title={tp("kind.opening")}
        data={{ title: tp("box.opening"), rows: [{ term: t("facts.date"), value: <bdi dir="ltr">{fmtIsoDate(doc.entryDate)}</bdi> }, { term: t("facts.rows"), value: <bdi dir="ltr">{String(doc.rowCount)}</bdi> }] }}
        status={{ label: t(`status.${doc.status}`), tone: printTone(doc.status) }}
        notice={doc.undoneReason ? `${t("facts.undoReason")}: ${doc.undoneReason}` : null}
        trail={printTrail(timeline, names, ctx, who)}
        signatures={[tp("sign.preparedBy"), tp("sign.storekeeper"), tp("sign.approvedBy")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={t("moves")} rows={doc.moves} rowKey={(m) => m.id} numbered columns={[
            { key: "item", header: tc("item"), cell: (m) => printItem(names, m.itemId, locale) },
            { key: "wh", header: tc("warehouse"), cell: (m) => <bdi>{warehouseLabel(names, m.warehouseId, locale)}</bdi> },
            { key: "batch", header: tc("batch"), hidden: doc.moves.every((m) => !m.batchId), cell: (m) => printBatch(names, m.batchId) },
            { key: "unit", header: tc("unit"), cell: (m) => <bdi>{unitLabel(names, names.items[m.itemId]?.baseUnitId, locale)}</bdi> },
            { key: "qty", header: tc("qty"), num: true, cell: (m) => <bdi dir="ltr">{fmtNum(m.qty)}</bdi> },
          ]} />
        )}
      </PrintDocument>
    </Stack>
  );
}
