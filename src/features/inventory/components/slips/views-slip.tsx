// One stock slip (T011): what it is, its lines and, for a POS shift, the sales it groups; its paper prints from here (server view).
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Pagination } from "@/components/ui/Pagination";
import { PrintAction } from "@/components/ui/PrintAction";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { Letterhead } from "@/components/print-letterhead";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { slipHref } from "@/lib/inventory/slips";
import type { SlipList, SlipRow } from "@/types/slip";
import { fmtDay, fmtIsoDate, fmtNum, fmtWhen, unbroken } from "../stock/stock-format";
import { SlipPaper, paperRunning } from "./SlipPaper";
import { KindBadge, SourceOf, link, slipWords } from "./slip-words";
import type { SlipCtx } from "./slip-words";

export async function SlipView({ ctx, slip, letterhead, sales }: {
  ctx: SlipCtx; slip: SlipRow; letterhead: Letterhead;
  /** a shift's slip: its sales, a page of them, each a slip */
  sales?: { list: SlipList; nextHref: string | null; firstHref: string | null } | null;
}) {
  const w = await slipWords();
  const { t } = w;
  const cost = slip.value !== undefined ? await getTranslations("inventoryCost.reports") : null;
  const branch = ctx.branchNames[slip.branchId];
  const party = w.party(slip);
  const lines = slip.lines ?? [];
  // the base quantity only where a line is in another unit
  const others = lines.some((l) => l.unitAr !== l.baseUnitAr);
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack gap="lg">
          <PageHeader eyebrow={t("title")} title={[w.kind(slip), w.document(slip)].filter(Boolean).join(" · ")}
            actions={<><PrintAction label={t("print")} paper="a4" scope="document" running={await paperRunning(slip)} /><Button variant="ghost" href={link(ctx, "inventory/slips")}>{t("all")}</Button></>} />
          <Card>
            <FactGrid items={[
              { label: t("columns.kind"), value: <KindBadge slip={slip} w={w} /> },
              { label: t("columns.source"), value: <SourceOf slip={slip} ctx={ctx} w={w} /> },
              { label: t("columns.warehouse"), value: branch ? `${w.warehouse(slip)} — ${branch}` : w.warehouse(slip) },
              ...(party && slip.party ? [{ label: t(slip.party.kind === "warehouse" ? "facts.otherWarehouse" : `paper.${slip.party.kind}`), value: <bdi>{party}</bdi> }] : []),
              ...(slip.note ? [{ label: t(slip.note.kind === "later" ? "paper.invoice" : "paper.note"), value: <bdi dir="ltr">{slip.note.kind === "later" ? slip.note.invoiceNumber : slip.note.number}</bdi> }] : []),
              { label: t("columns.date"), value: <bdi dir="ltr">{slip.shift ? fmtWhen(slip.at) : fmtDay(slip.at)}</bdi>, hint: slip.shift ? t("facts.lastSale") : undefined },
              { label: t("columns.items"), value: slip.items },
              ...(cost ? [{ label: cost("value"), value: <bdi dir="ltr">{fmtNum(slip.value)}</bdi> }] : []),
              { label: t("columns.by"), value: <bdi>{w.person(ctx, slip)}</bdi> },
            ]} />
          </Card>
          {slip.cancelled ? <Alert tone="warning">{t("cancelledNotice")}</Alert> : null}
          {sales ? (
            <Card>
              <Stack>
                <Heading>{t("shiftSales", { count: slip.documents })}</Heading>
                <DataTable label={t("shiftSales", { count: slip.documents })} rows={sales.list.rows} rowKey={(s) => s.id} rowAttrs={(s) => ({ "data-testid": `sale-${s.number ?? s.id}` })} columns={[
                  { key: "source", header: t("columns.source"), kind: "name", cell: (s) => <SourceOf slip={s} ctx={ctx} w={w} /> },
                  { key: "at", header: t("columns.time"), cell: (s) => <bdi dir="ltr">{fmtWhen(s.at)}</bdi> },
                  { key: "items", header: t("columns.items"), kind: "num", cell: (s) => s.items },
                  { key: "value", header: cost?.("value") ?? "", kind: "num", hidden: !cost, cell: (s) => (s.value === undefined ? "—" : <bdi dir="ltr">{fmtNum(s.value)}</bdi>) },
                  { key: "open", header: t("columns.open"), kind: "actions", cell: (s) => <Button href={hrefWithBranch(slipHref(ctx.companyId, s.id), ctx.branch)}>{t("open")}</Button> },
                ]} />
                <Pagination label={t("pages")} firstHref={sales.firstHref} nextHref={sales.nextHref} firstLabel={t("newest")} nextLabel={t("older")} />
              </Stack>
            </Card>
          ) : null}
          <Card>
            <Stack>
              <Heading>{t("lines")}</Heading>
              <DataTable label={t("lines")} rows={lines} rowKey={(l) => l.key} rowAttrs={(l) => ({ "data-testid": `line-${l.code}` })} columns={[
                { key: "item", header: t("columns.item"), kind: "name", cell: (l) => (
                  <Link href={link(ctx, `inventory/reports/item-card?item=${encodeURIComponent(l.code)}`)}>{w.name(l)} <Text variant="code" as="span">{unbroken(l.code)}</Text></Link>
                ) },
                { key: "qty", header: t("columns.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${w.name({ nameAr: l.unitAr, nameEn: l.unitEn })}`}</bdi> },
                { key: "base", header: t("columns.baseQty"), kind: "num", hidden: !others, cell: (l) => <bdi dir="ltr">{`${fmtNum(l.baseQty)} ${w.name({ nameAr: l.baseUnitAr, nameEn: l.baseUnitEn })}`}</bdi> },
                { key: "remaining", header: t("columns.remaining"), kind: "num", hidden: lines.every((l) => l.remaining === undefined), cell: (l) => (l.remaining === undefined ? "" : <bdi dir="ltr">{fmtNum(l.remaining)}</bdi>) },
                { key: "batch", header: t("columns.batch"), hidden: lines.every((l) => !l.batchNo), cell: (l) => (l.batchNo ? <bdi>{unbroken(l.batchNo)}</bdi> : "—") },
                { key: "expiry", header: t("columns.expiry"), hidden: lines.every((l) => !l.expiryDate), cell: (l) => (l.expiryDate ? <bdi dir="ltr">{fmtIsoDate(l.expiryDate)}</bdi> : "—") },
                { key: "value", header: cost?.("value") ?? "", kind: "num", hidden: !cost, cell: (l) => (l.value === undefined ? "—" : <bdi dir="ltr">{fmtNum(l.value)}</bdi>) },
              ]} />
            </Stack>
          </Card>
        </Stack>
      </NoPrint>
      <SlipPaper slip={slip} letterhead={letterhead} branchName={branch} />
    </Stack>
  );
}

/** The slip's print page: the sheet itself on screen, its print button and the way back. */
export async function SlipPrintView({ ctx, slip, letterhead }: { ctx: SlipCtx; slip: SlipRow; letterhead: Letterhead }) {
  const { t } = await slipWords();
  return (
    <Stack gap="lg">
      <NoPrint><Row>
        <PrintAction label={t("print")} paper="a4" running={await paperRunning(slip)} />
        <Button variant="ghost" href={hrefWithBranch(slipHref(ctx.companyId, slip.id), ctx.branch)}>{t("backToSlip")}</Button>
      </Row></NoPrint>
      <SlipPaper slip={slip} letterhead={letterhead} branchName={ctx.branchNames[slip.branchId]} screen />
    </Stack>
  );
}
