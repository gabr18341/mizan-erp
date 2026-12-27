// «مشتريات لم تُستلم» and the numbered receipt note of a purchase (T013), server views: the pages read, the design preview passes samples. Quantities only; the list alone adds what the goods on the way are worth, for who sees costs.
import { getTranslations } from "next-intl/server";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { Alert, PageState } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { FactGrid } from "@/components/ui/FactGrid";
import { Form } from "@/components/ui/Form";
import { CodeInput, HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar, NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Pagination } from "@/components/ui/Pagination";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintPapers } from "@/components/ui/PrintDocument";
import { SearchSelectField } from "@/components/ui/SearchSelectField";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { Letterhead } from "@/components/print-letterhead";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { BranchScope } from "@/lib/branch/list-scope";
import { WAITING_DAYS } from "@/lib/inventory/deliveries";
import { receiptsHref, receiveHref } from "@/lib/inventory/receipts";
import type { UnreceivedFilterKey, UnreceivedQuery } from "@/lib/inventory/receipts";
import { slipHref } from "@/lib/inventory/slips";
import type { ReceiptNote, UnreceivedList } from "@/types/receipt";
import type { SlipRow } from "@/types/slip";
import type { WarehouseOption } from "@/types/stock";
import { SlipPaper, paperRunning } from "../slips/SlipPaper";
import { docHref, slipWords } from "../slips/slip-words";
import type { SlipCtx } from "../slips/slip-words";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { ReceiptReverse } from "./ReceiptReverse";

/** Pounds with two decimals. */
const money = (v: string) => { const [i, f = ""] = fmtNum(v).split("."); return `${i}.${(f + "00").slice(0, 2)}`; };

/** The purchase's page, or null for a member who may not open it (the storekeeper): he then sees its number. */
const invoiceLink = (ctx: SlipCtx, id: string) => docHref(ctx, { sourceType: "purchase_invoice", sourceId: id, direction: "in" });

export type UnreceivedState = { query: UnreceivedQuery; errors: Partial<Record<UnreceivedFilterKey | "after", string>>; raw: Partial<Record<UnreceivedFilterKey, string>>; filtered: boolean; /** the page's search, the key of the form */ search: string };

export async function UnreceivedView({ ctx, scope, list, problem, filters: f, warehouses, suppliers, csvHref, nextHref, firstHref }: {
  ctx: SlipCtx; scope: BranchScope | null; /** null: nothing was read (a refused filter, or `problem`) */ list: UnreceivedList | null; problem?: string | null; filters: UnreceivedState;
  warehouses: WarehouseOption[]; /** none for a member who may not read them */ suppliers: { id: string; name: string }[]; csvHref: string | null; nextHref: string | null; firstHref: string | null;
}) {
  const [t, w] = await Promise.all([getTranslations("inventory.receipts"), slipWords()]);
  const { locale } = w;
  const path = receiptsHref(ctx.companyId);
  const kept = (value: string | undefined, options: { value: string; label: string }[]) => (value && !options.some((o) => o.value === value) ? [...options, { value, label: value }] : options);
  const days = [...new Set([...WAITING_DAYS, ...(f.query.minDays ? [f.query.minDays] : [])])].sort((a, b) => a - b);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <BranchNote scope={scope} />
      <NoPrint><Card>
        {/* a plain GET form: it works before JavaScript, and the address is the state */}
        <Form key={f.search} action={path}>
          {ctx.branch ? <HiddenInput name="branch" value={ctx.branch} /> : null}
          <FilterBar>
            {warehouses.length > 1 || f.errors.warehouse ? (
              <SearchSelectField label={t("filters.warehouse")} name="warehouse" defaultValue={f.raw.warehouse ?? ""} placeholder={t("filters.allWarehouses")} clearable error={f.errors.warehouse}
                options={kept(f.raw.warehouse, warehouses.map((x) => ({ value: x.id, label: nameOf(x, locale) })))} />
            ) : null}
            {suppliers.length > 0 || f.errors.supplier ? (
              <SearchSelectField label={t("filters.supplier")} name="supplier" defaultValue={f.raw.supplier ?? ""} placeholder={t("filters.allSuppliers")} clearable error={f.errors.supplier}
                options={kept(f.raw.supplier, suppliers.map((c) => ({ value: c.id, label: c.name })))} />
            ) : f.raw.supplier ? <HiddenInput name="supplier" value={f.raw.supplier} /> : null}
            <CodeInput label={t("filters.item")} name="item" defaultValue={f.raw.item ?? ""} maxLength={60} error={f.errors.item} />
            <Select label={t("filters.days")} name="days" defaultValue={f.query.minDays ? String(f.query.minDays) : ""} error={f.errors.days}>
              <option value="">{t("filters.anyDays")}</option>
              {days.map((d) => <option key={d} value={d}>{t("filters.daysMore", { days: d })}</option>)}
            </Select>
          </FilterBar>
          <Row>
            <Button type="submit" variant="primary">{t("filters.show")}</Button>
            {csvHref ? <DownloadLink href={csvHref} variant="button">{t("download")}</DownloadLink> : null}
            {f.filtered ? <Button variant="ghost" href={hrefWithBranch(path, ctx.branch)}>{t("filters.clear")}</Button> : null}
          </Row>
        </Form>
      </Card></NoPrint>
      {f.errors.after ? <Alert tone="warning">{t("badAfter")}</Alert> : null}
      {problem ? <PageState tone="error">{problem}</PageState> : null}
      {list ? (
        <Card>
          <Stack>
            {list.rows.length === 0 ? <BranchEmpty scope={scope} filtered={f.filtered}>{t(f.filtered ? "emptyFiltered" : "empty")}</BranchEmpty> : (
              <>
                <Text variant="meta" testId="unreceived-total">{t("total", { lines: list.lines, invoices: list.invoices })}{list.value !== undefined ? <> · {t.rich("totalValue", { value: () => <Amount value={money(list.value!)} /> })}</> : null}</Text>
                <DataTable label={t("title")} rows={list.rows} rowKey={(r) => r.lineId} rowAttrs={(r) => ({ "data-testid": `unreceived-${r.invoiceNumber}-${r.code}` })} columns={[
                  { key: "supplier", header: t("columns.supplier"), kind: "name", cell: (r) => <bdi>{r.supplier}</bdi> },
                  { key: "invoice", header: t("columns.invoice"), cell: (r) => { const to = invoiceLink(ctx, r.invoiceId); const n = <bdi dir="ltr">{unbroken(r.invoiceNumber)}</bdi>; return to ? <Link href={to}>{n}</Link> : n; } },
                  { key: "date", header: t("columns.date"), cell: (r) => <bdi dir="ltr">{fmtIsoDate(r.invoiceDate)}</bdi> },
                  { key: "expected", header: t("columns.expected"), hidden: list.rows.every((r) => !r.expectedDate), cell: (r) => (r.expectedDate ? <bdi dir="ltr">{fmtIsoDate(r.expectedDate)}</bdi> : "—") },
                  { key: "days", header: t("columns.days"), kind: "num", cell: (r) => r.days },
                  { key: "item", header: t("columns.item"), cell: (r) => <Text as="span"><bdi>{nameOf(r, locale)}</bdi> <Text variant="code" as="span">{unbroken(r.code)}</Text></Text> },
                  { key: "warehouse", header: t("columns.warehouse"), cell: (r) => <bdi>{nameOf({ nameAr: r.warehouseAr, nameEn: r.warehouseEn }, locale)}</bdi> },
                  { key: "ordered", header: t("columns.ordered"), kind: "num", cell: (r) => <bdi dir="ltr">{fmtNum(r.ordered)}</bdi> },
                  { key: "received", header: t("columns.received"), kind: "num", cell: (r) => <bdi dir="ltr">{fmtNum(r.received)}</bdi> },
                  { key: "remaining", header: t("columns.remaining"), kind: "num", cell: (r) => <bdi dir="ltr">{`${fmtNum(r.remaining)} ${nameOf({ nameAr: r.unitAr, nameEn: r.unitEn }, locale)}`}</bdi> },
                  // the RPC answers it to who sees costs alone
                  { key: "value", header: t("columns.value"), kind: "num", hidden: list.value === undefined, cell: (r) => (r.value === undefined ? "" : <Amount value={money(r.value)} />) },
                  { key: "receive", header: t("columns.actions"), kind: "actions", hidden: !ctx.can.goodsReceiptPost, cell: (r) => <Button href={hrefWithBranch(receiveHref(ctx.companyId, r.invoiceId, r.warehouseId), ctx.branch)}>{t("receive")}</Button> },
                ]} />
              </>
            )}
            <Pagination label={t("pages")} firstHref={firstHref} nextHref={nextHref} firstLabel={t("first")} nextLabel={t("next")} />
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}

/** One receipt note: whose goods, into which warehouse, on which day; its paper prints from here. The paper of goods that came in with their invoice is undone with it, not here. */
export async function ReceiptNoteView({ ctx, note, slip, letterhead, moreToReceive = false, reverseOpen }: {
  ctx: SlipCtx; note: ReceiptNote; /** what came in with it, as the slips register keeps it */ slip: SlipRow; letterhead: Letterhead;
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
