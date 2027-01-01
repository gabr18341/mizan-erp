// The numbered receipt note of a purchase (T013), server views: the pages read, the design preview passes samples. Quantities only, for everyone.
import type { ReactNode } from "react";
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintPapers } from "@/components/ui/PrintDocument";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { Letterhead } from "@/components/print-letterhead";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { receiptsHref, receiveHref } from "@/lib/inventory/receipts";
import { slipHref } from "@/lib/inventory/slips";
import type { ReceiptNote } from "@/types/receipt";
import type { SlipRow } from "@/types/slip";
import { SlipPaper, paperRunning } from "../slips/SlipPaper";
import { docHref, slipWords } from "../slips/slip-words";
import type { SlipCtx } from "../slips/slip-words";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { ReceiptReverse } from "./ReceiptReverse";

/** The purchase's page, or null for a member who may not open it (the storekeeper): he then sees its number. */
const invoiceLink = (ctx: SlipCtx, id: string) => docHref(ctx, { sourceType: "purchase_invoice", sourceId: id, direction: "in" });

/** One receipt note: whose goods, into which warehouse, on which day; its paper prints from here. The paper of goods that came in with their invoice is undone with it, not here. */
export async function ReceiptNoteView({ ctx, note, slip, letterhead, moreToReceive = false, expenses, reverseOpen }: {
  ctx: SlipCtx; note: ReceiptNote; /** T013: the expenses distributed over its shipment, drawn by the page for who sees costs */ expenses?: ReactNode; /** what came in with it, as the slips register keeps it */ slip: SlipRow; letterhead: Letterhead;
  /** something of its purchase is still to arrive */ moreToReceive?: boolean; /** design previews */ reverseOpen?: boolean;
}) {
  const [t, w] = await Promise.all([getTranslations("inventory.receipts.note"), slipWords()]);
  const { t: ts, locale } = w;
  const branch = ctx.branchNames[note.branchId];
  const invoice = invoiceLink(ctx, note.invoiceId);
  const number = <bdi dir="ltr">{slip.note?.invoiceNumber ?? "—"}</bdi>;
  const lines = slip.lines ?? [];
  const reversed = note.status === "reversed" || slip.cancelled;
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack gap="lg">
          <PageHeader eyebrow={t("eyebrow")} title={t("title", { number: note.number })} actions={<>
            <StatusBadge tone={reversed ? "cancelled" : "posted"}>{t(reversed ? "status.reversed" : "status.posted")}</StatusBadge>
            <PrintAction label={t("print")} paper="a4" scope="document" running={await paperRunning(slip)} />
          </>} />
          {reversed && note.reverseDate ? <Alert tone="warning">{t(note.kind === "later" ? "reversedLater" : "reversedNotice", { date: fmtIsoDate(note.reverseDate), reason: note.reverseReason ?? "" })}</Alert> : null}
          <Card>
            <FactGrid items={[
              { label: t("invoice"), value: invoice ? <Link href={invoice}>{number}</Link> : number },
              ...(slip.party ? [{ label: t("supplier"), value: <bdi>{w.party(slip)}</bdi> }] : []),
              { label: t("warehouse"), value: branch ? `${nameOf(note.warehouse, locale)} — ${branch}` : nameOf(note.warehouse, locale) },
              { label: t("date"), value: <bdi dir="ltr">{fmtIsoDate(note.noteDate)}</bdi> },
              ...(note.deliveredBy ? [{ label: t("deliveredBy"), value: <bdi>{note.deliveredBy}</bdi> }] : []),
              { label: t("by"), value: <bdi>{w.person(ctx, slip)}</bdi> },
              ...(note.notes ? [{ label: t("notes"), value: <bdi>{note.notes}</bdi> }] : []),
            ]} />
          </Card>
          <Card>
            <Stack>
              <Heading>{t("lines")}</Heading>
              <DataTable label={t("lines")} rows={lines} rowKey={(l) => l.key} rowAttrs={(l) => ({ "data-testid": `line-${l.code}` })} columns={[
                { key: "item", header: ts("columns.item"), kind: "name", cell: (l) => <Text as="span"><bdi>{nameOf(l, locale)}</bdi> <Text variant="code" as="span">{unbroken(l.code)}</Text></Text> },
                { key: "qty", header: ts("columns.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${nameOf({ nameAr: l.unitAr, nameEn: l.unitEn }, locale)}`}</bdi> },
                { key: "batch", header: ts("columns.batch"), hidden: lines.every((l) => !l.batchNo), cell: (l) => (l.batchNo ? <bdi>{unbroken(l.batchNo)}</bdi> : "—") },
                { key: "expiry", header: ts("columns.expiry"), hidden: lines.every((l) => !l.expiryDate), cell: (l) => (l.expiryDate ? <bdi dir="ltr">{fmtIsoDate(l.expiryDate)}</bdi> : "—") },
                { key: "remaining", header: ts("columns.remaining"), kind: "num", hidden: lines.every((l) => l.remaining === undefined), cell: (l) => (l.remaining === undefined ? "" : <bdi dir="ltr">{fmtNum(l.remaining)}</bdi>) },
              ]} />
              <Row>
                {ctx.can.goodsReceiptPost && moreToReceive ? <Button variant="primary" href={hrefWithBranch(receiveHref(ctx.companyId, note.invoiceId), ctx.branch)}>{t("receiveRest")}</Button> : null}
                {ctx.can.inventory ? <Button href={hrefWithBranch(slipHref(ctx.companyId, slip.id), ctx.branch)}>{t("slip")}</Button> : null}
                <Button variant="ghost" href={hrefWithBranch(receiptsHref(ctx.companyId), ctx.branch)}>{t("all")}</Button>
              </Row>
            </Stack>
          </Card>
          {expenses ? <Card>{expenses}</Card> : null}
          {note.kind === "immediate" ? <Text variant="meta">{t("immediate")}</Text>
            : ctx.can.goodsReceiptPost ? <ReceiptReverse companyId={ctx.companyId} noteId={note.id} number={note.number} warehouse={nameOf(note.warehouse, locale)} items={Object.fromEntries(lines.map((l) => [l.itemId, nameOf(l, locale)]))} active={!reversed} open={reverseOpen} /> : null}
        </Stack>
      </NoPrint>
      <SlipPaper slip={slip} letterhead={letterhead} branchName={branch} />
    </Stack>
  );
}

/** «اطبع كل الأذون»: a sheet for each paper of the purchase that stands. */
export async function ReceiptPapersView({ ctx, slips, letterhead, invoiceId }: { ctx: SlipCtx; slips: SlipRow[]; letterhead: Letterhead; invoiceId: string }) {
  const t = await getTranslations("inventory.receipts.note");
  const back = invoiceLink(ctx, invoiceId);
  return (
    <Stack gap="lg">
      <NoPrint><Row>
        {slips.length > 0 ? <PrintAction label={t("printAll")} paper="a4" /> : null}
        {back ? <Button variant="ghost" href={back}>{t("backToInvoice")}</Button> : null}
      </Row></NoPrint>
      {slips.length === 0 ? <Alert tone="info">{t("noPapers")}</Alert> : (
        <PrintPapers>{slips.map((s) => <SlipPaper key={s.id} slip={s} letterhead={letterhead} branchName={ctx.branchNames[s.branchId]} screen />)}</PrintPapers>
      )}
    </Stack>
  );
}
