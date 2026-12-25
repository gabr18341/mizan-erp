// The printed slip (T011): one sheet for one warehouse, signed by who hands over and who takes. It says what and how much, NEVER a price, a cost or a
// total: this component is not given the slip's values at all (paperOf), so none can reach the sheet.
import { getTranslations } from "next-intl/server";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { PrintTerm } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import type { SlipLine, SlipRow } from "@/types/slip";
import { fmtDay, fmtIsoDate, fmtNum, unbroken } from "../stock/stock-format";
import { slipWords } from "./slip-words";

type PaperLine = Omit<SlipLine, "value">;
export type PaperSlip = Omit<SlipRow, "value" | "lines"> & { lines: PaperLine[] };

/** The slip as its paper takes it: without any value. */
export function paperOf(slip: SlipRow): PaperSlip {
  const { value: _v, lines, ...rest } = slip;
  void _v;
  return { ...rest, lines: (lines ?? []).map(({ value: _l, ...l }) => { void _l; return l; }) };
}

/** What every sheet says beside its page number: the slip's kind and its document. */
export async function paperRunning(slip: SlipRow): Promise<string> {
  const w = await slipWords();
  return [slip.cancelled ? w.t("cancelled") : null, w.kind(slip), w.document(slip)].filter(Boolean).join(" · ");
}

export async function SlipPaper({ slip: given, letterhead, branchName, screen = false }: { slip: SlipRow; letterhead: Letterhead; branchName?: string; /** the sheet itself on screen (its print page) */ screen?: boolean }) {
  const slip = paperOf(given);
  const [w, tp] = await Promise.all([slipWords(), getTranslations("printDoc")]);
  const { t } = w;
  const out = slip.direction === "out";
  const document = w.document(slip);
  const party = w.party(slip);
  const day = fmtDay(slip.at);
  const remains = slip.lines.some((l) => l.remaining !== undefined);
  const rows: PrintTerm[] = [
    { term: t("paper.source"), value: <bdi>{w.source(slip)}{slip.reversal ? ` (${t("reversal")})` : ""}</bdi> },
    ...(document ? [{ term: t(slip.shift ? "paper.shift" : slip.number ? "paper.number" : "paper.document"), value: <bdi>{document}</bdi>, testId: "slip-paper-document" }] : []),
    { term: t("paper.date"), value: <bdi dir="ltr">{day}</bdi> },
    // T012: a delivery note names its invoice; the slip of an invoice that delivered at once, the note it was given
    ...(slip.note?.kind === "later" && slip.note.invoiceNumber ? [{ term: t("paper.invoice"), value: <bdi dir="ltr">{slip.note.invoiceNumber}</bdi> }] : []),
    ...(slip.note?.kind === "immediate" ? [{ term: t("paper.note"), value: <bdi dir="ltr">{slip.note.number}</bdi> }] : []),
    ...(slip.docDate && fmtIsoDate(slip.docDate) !== day ? [{ term: t("paper.docDate"), value: <bdi dir="ltr">{fmtIsoDate(slip.docDate)}</bdi> }] : []),
  ];
  return (
    <PrintDocument
      {...letterhead}
      screen={screen}
      testId="slip-paper"
      title={w.kind(slip)}
      data={{ title: tp("box.stockVoucher"), rows }}
      party={{ title: tp("box.warehouse"), rows: [
        { term: t("paper.warehouse"), value: <bdi>{w.warehouse(slip)}</bdi> },
        ...(branchName ? [{ term: letterhead.labels.branch, value: <bdi>{branchName}</bdi> }] : []),
        ...(party && slip.party ? [{ term: t(slip.party.kind === "warehouse" ? (out ? "paper.toWarehouse" : "paper.fromWarehouse") : `paper.${slip.party.kind}`), value: <bdi>{party}</bdi> }] : []),
        ...(slip.note?.receiverName ? [{ term: t("paper.receiver"), value: <bdi>{slip.note.receiverName}</bdi> }] : []),
      ] }}
      // a slip of a document that was cancelled since is not in force: the word stands across the sheet, as on the document's own paper
      status={slip.cancelled ? { label: t("cancelled"), tone: "void" } : undefined}
      notice={slip.cancelled ? t("cancelledNotice") : null}
      signatures={out ? [tp("sign.storekeeper"), tp("sign.receiver")] : [tp("sign.storekeeper"), tp("sign.deliverer")]}
      signFields={[t("paper.signName"), t("paper.signDate")]}
      footer={letterhead.footer}
    >
      {(close) => (
        <PrintTable close={close} label={t("lines")} rows={slip.lines} rowKey={(l) => l.key} numbered columns={[
          { key: "item", header: t("columns.item"), cell: (l) => <><bdi>{w.name(l)}</bdi> <bdi dir="ltr">{unbroken(l.code)}</bdi></> },
          { key: "unit", header: t("columns.unit"), cell: (l) => <bdi>{w.name({ nameAr: l.unitAr, nameEn: l.unitEn })}</bdi> },
          { key: "qty", header: t("columns.qty"), num: true, cell: (l) => <bdi dir="ltr">{fmtNum(l.qty)}</bdi> },
          // what is left of the invoice's line after this note; a line of several batches says it once
          { key: "remaining", header: t("columns.remaining"), num: true, hidden: !remains, cell: (l) => (l.remaining === undefined ? "" : <bdi dir="ltr">{fmtNum(l.remaining)}</bdi>) },
          { key: "batch", header: t("columns.batch"), hidden: slip.lines.every((l) => !l.batchNo), cell: (l) => (l.batchNo ? <bdi dir="ltr">{unbroken(l.batchNo)}</bdi> : "—") },
          { key: "expiry", header: t("columns.expiry"), hidden: slip.lines.every((l) => !l.expiryDate), cell: (l) => (l.expiryDate ? <bdi dir="ltr">{fmtIsoDate(l.expiryDate)}</bdi> : "—") },
        ]} />
      )}
    </PrintDocument>
  );
}
