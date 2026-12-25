// «مبيعات لم تُسلَّم» and a delivery note's page (T012), server views: the pages read, the design preview passes samples. Quantities only, for everyone.
import { getTranslations } from "next-intl/server";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { Alert } from "@/components/ui/Alert";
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
import type { BranchScope } from "@/lib/branch/list-scope";
import { WAITING_DAYS, deliverHref, deliveriesHref } from "@/lib/inventory/deliveries";
import type { UndeliveredFilterKey, UndeliveredQuery } from "@/lib/inventory/deliveries";
import { slipHref, sourceHref } from "@/lib/inventory/slips";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DeliveryNote, UndeliveredList } from "@/types/delivery";
import type { SlipRow } from "@/types/slip";
import type { WarehouseOption } from "@/types/stock";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { SlipPaper, paperRunning } from "../slips/SlipPaper";
import { slipWords } from "../slips/slip-words";
import type { SlipCtx } from "../slips/slip-words";
import { NoteReverse } from "./NoteReverse";

/** The invoice's page, or null for a member who may not open it (the storekeeper): he then sees its number. */
const invoiceLink = (ctx: SlipCtx, id: string) => {
  const to = sourceHref(ctx.companyId, { sourceType: "sales_invoice", sourceId: id, direction: "out" }, ctx);
  return to ? hrefWithBranch(to, ctx.branch) : null;
};

export type UndeliveredState = { query: UndeliveredQuery; errors: Partial<Record<UndeliveredFilterKey | "after", string>>; raw: Partial<Record<UndeliveredFilterKey, string>>; filtered: boolean; /** the page's search, the key of the form */ search: string };

export async function UndeliveredView({ ctx, scope, list, problem, filters: f, warehouses, customers, csvHref, nextHref, firstHref }: {
  ctx: SlipCtx; scope: BranchScope | null; /** null: nothing was read (a refused filter, or `problem`) */ list: UndeliveredList | null; problem?: string | null; filters: UndeliveredState;
  warehouses: WarehouseOption[]; /** none for a member who may not read the customers */ customers: { id: string; name: string }[]; csvHref: string | null; nextHref: string | null; firstHref: string | null;
}) {
  const [t, w] = await Promise.all([getTranslations("inventory.deliveries"), slipWords()]);
  const { locale } = w;
  const path = deliveriesHref(ctx.companyId);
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
            {customers.length > 0 || f.errors.customer ? (
              <SearchSelectField label={t("filters.customer")} name="customer" defaultValue={f.raw.customer ?? ""} placeholder={t("filters.allCustomers")} clearable error={f.errors.customer}
                options={kept(f.raw.customer, customers.map((c) => ({ value: c.id, label: c.name })))} />
            ) : f.raw.customer ? <HiddenInput name="customer" value={f.raw.customer} /> : null}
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
      {problem ? <Alert tone="error">{problem}</Alert> : null}
      {list ? (
        <Card>
          <Stack>
            {list.rows.length === 0 ? <BranchEmpty scope={scope} filtered={f.filtered}>{t(f.filtered ? "emptyFiltered" : "empty")}</BranchEmpty> : (
              <>
                <Text variant="meta" testId="undelivered-total">{t("total", { lines: list.lines, invoices: list.invoices })}</Text>
                <DataTable label={t("title")} rows={list.rows} rowKey={(r) => r.lineId} rowAttrs={(r) => ({ "data-testid": `undelivered-${r.invoiceNumber}-${r.code}` })} columns={[
                  { key: "customer", header: t("columns.customer"), kind: "name", cell: (r) => <bdi>{r.customer}</bdi> },
                  { key: "invoice", header: t("columns.invoice"), cell: (r) => { const to = invoiceLink(ctx, r.invoiceId); const n = <bdi dir="ltr">{unbroken(r.invoiceNumber)}</bdi>; return to ? <Link href={to}>{n}</Link> : n; } },
                  { key: "date", header: t("columns.date"), cell: (r) => <bdi dir="ltr">{fmtIsoDate(r.invoiceDate)}</bdi> },
                  { key: "days", header: t("columns.days"), kind: "num", cell: (r) => r.days },
                  { key: "item", header: t("columns.item"), cell: (r) => <Text as="span"><bdi>{nameOf(r, locale)}</bdi> <Text variant="code" as="span">{unbroken(r.code)}</Text></Text> },
                  { key: "warehouse", header: t("columns.warehouse"), cell: (r) => <bdi>{nameOf({ nameAr: r.warehouseAr, nameEn: r.warehouseEn }, locale)}</bdi> },
                  { key: "sold", header: t("columns.sold"), kind: "num", cell: (r) => <bdi dir="ltr">{fmtNum(r.sold)}</bdi> },
                  { key: "remaining", header: t("columns.remaining"), kind: "num", cell: (r) => <bdi dir="ltr">{`${fmtNum(r.remaining)} ${nameOf({ nameAr: r.unitAr, nameEn: r.unitEn }, locale)}`}</bdi> },
                  { key: "deliver", header: t("columns.actions"), kind: "actions", hidden: !ctx.can.deliveryPost, cell: (r) => <Button href={hrefWithBranch(deliverHref(ctx.companyId, r.invoiceId, r.warehouseId), ctx.branch)}>{t("deliver")}</Button> },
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

/** One delivery note: whose goods, from where, who took them; its paper prints from here. A note of an invoice that delivered at once is only a paper. */
export async function DeliveryNoteView({ ctx, note, slip, letterhead, saved, warnings = [], moreToDeliver, reverseOpen }: {
  ctx: SlipCtx; note: DeliveryNote; /** what left with it, as the slips register keeps it */ slip: SlipRow; letterhead: Letterhead; saved: boolean; warnings?: string[];
  /** something of its invoice is still to deliver */ moreToDeliver: boolean; /** design previews */ reverseOpen?: boolean;
}) {
  const [t, w] = await Promise.all([getTranslations("inventory.deliveries"), slipWords()]);
  const { locale } = w;
  const branch = ctx.branchNames[note.branchId];
  const invoice = invoiceLink(ctx, note.invoiceId);
  const number = <bdi dir="ltr">{slip.note?.invoiceNumber ?? "—"}</bdi>;
  const lines = slip.lines ?? [];
  const reversed = note.status === "reversed" || slip.cancelled;
  const codes = [...new Set(warnings)];
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack gap="lg">
          <PageHeader eyebrow={t("eyebrow")} title={t("note.title", { number: note.number })} actions={<>
            <StatusBadge tone={reversed ? "cancelled" : "posted"}>{t(reversed ? "note.status.reversed" : "note.status.posted")}</StatusBadge>
            <PrintAction label={t("note.print")} paper="a4" scope="document" running={await paperRunning(slip)} />
          </>} />
          {saved ? <Alert tone="success">{t("note.saved")}</Alert> : null}
          {saved ? codes.map((c) => <Alert key={c} tone="warning">{t(t.has(`warning.${c}`) ? `warning.${c}` : "warning.other")}</Alert>) : null}
          {reversed && note.reverseDate ? <Alert tone="warning">{t("note.reversedNotice", { date: fmtIsoDate(note.reverseDate), reason: note.reverseReason ?? "" })}</Alert> : null}
          <Card>
            <FactGrid items={[
              { label: t("note.invoice"), value: invoice ? <Link href={invoice}>{number}</Link> : number },
              ...(slip.party ? [{ label: t("note.customer"), value: <bdi>{w.party(slip)}</bdi> }] : []),
              { label: t("note.warehouse"), value: branch ? `${nameOf(note.warehouse, locale)} — ${branch}` : nameOf(note.warehouse, locale) },
              { label: t("note.date"), value: <bdi dir="ltr">{fmtIsoDate(note.noteDate)}</bdi> },
              ...(note.receiverName ? [{ label: t("note.receiver"), value: <bdi>{note.receiverName}</bdi> }] : []),
              { label: t("note.by"), value: <bdi>{w.person(ctx, slip)}</bdi> },
              ...(note.notes ? [{ label: t("note.notes"), value: <bdi>{note.notes}</bdi> }] : []),
            ]} />
          </Card>
          <Card>
            <Stack>
              <Heading>{t("note.lines")}</Heading>
              <DataTable label={t("note.lines")} rows={lines} rowKey={(l) => l.key} rowAttrs={(l) => ({ "data-testid": `line-${l.code}` })} columns={[
                { key: "item", header: t("columns.item"), kind: "name", cell: (l) => <Text as="span"><bdi>{nameOf(l, locale)}</bdi> <Text variant="code" as="span">{unbroken(l.code)}</Text></Text> },
                { key: "qty", header: t("form.qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${fmtNum(l.qty)} ${nameOf({ nameAr: l.unitAr, nameEn: l.unitEn }, locale)}`}</bdi> },
                { key: "batch", header: w.t("columns.batch"), hidden: lines.every((l) => !l.batchNo), cell: (l) => (l.batchNo ? <bdi>{unbroken(l.batchNo)}</bdi> : "—") },
                { key: "expiry", header: w.t("columns.expiry"), hidden: lines.every((l) => !l.expiryDate), cell: (l) => (l.expiryDate ? <bdi dir="ltr">{fmtIsoDate(l.expiryDate)}</bdi> : "—") },
                { key: "remaining", header: t("columns.remaining"), kind: "num", hidden: lines.every((l) => l.remaining === undefined), cell: (l) => (l.remaining === undefined ? "" : <bdi dir="ltr">{fmtNum(l.remaining)}</bdi>) },
              ]} />
              <Row>
                {ctx.can.deliveryPost && moreToDeliver ? <Button variant="primary" href={hrefWithBranch(deliverHref(ctx.companyId, note.invoiceId), ctx.branch)}>{t("note.deliverRest")}</Button> : null}
                {ctx.can.inventory ? <Button href={hrefWithBranch(slipHref(ctx.companyId, slip.id), ctx.branch)}>{t("note.slip")}</Button> : null}
                <Button variant="ghost" href={hrefWithBranch(deliveriesHref(ctx.companyId), ctx.branch)}>{t("all")}</Button>
              </Row>
            </Stack>
          </Card>
          {note.kind === "immediate" ? <Text variant="meta">{t("note.immediate")}</Text>
            : ctx.can.deliveryPost ? <NoteReverse companyId={ctx.companyId} noteId={note.id} number={note.number} warehouse={nameOf(note.warehouse, locale)} active={!reversed} open={reverseOpen} /> : null}
        </Stack>
      </NoPrint>
      <SlipPaper slip={slip} letterhead={letterhead} branchName={branch} />
    </Stack>
  );
}

/** «اطبع كل الأذون»: a sheet for each paper of the sale that stands. */
export async function NotePapersView({ ctx, slips, letterhead, invoiceId }: { ctx: SlipCtx; slips: SlipRow[]; letterhead: Letterhead; invoiceId: string }) {
  const tn = await getTranslations("inventory.deliveries.note");
  const back = invoiceLink(ctx, invoiceId);
  return (
    <Stack gap="lg">
      <NoPrint><Row>
        {slips.length > 0 ? <PrintAction label={tn("printAll")} paper="a4" /> : null}
        {back ? <Button variant="ghost" href={back}>{tn("backToInvoice")}</Button> : null}
      </Row></NoPrint>
      {slips.length === 0 ? <Alert tone="info">{tn("noPapers")}</Alert> : (
        <PrintPapers>{slips.map((s) => <SlipPaper key={s.id} slip={s} letterhead={letterhead} branchName={ctx.branchNames[s.branchId]} screen />)}</PrintPapers>
      )}
    </Stack>
  );
}
